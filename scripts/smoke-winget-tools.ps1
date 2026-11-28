<#
.SYNOPSIS
    Runs manual smoke checks against the real WinGet CLI.
.DESCRIPTION
    This script is read-only by default. It verifies that the local WinGet CLI
    can execute the deployment-manager surfaces added by this project without
    installing, upgrading, uninstalling, changing sources, changing settings, or
    applying configuration state.

    Optional file-based checks run only when the corresponding path is supplied.
    Configuration checks use show/validate/test only; apply/history execution is
    intentionally excluded from this smoke script.
#>
[CmdletBinding()]
param(
    [string]$InstallerPath,
    [switch]$InstallerIsMsix,
    [string]$ManifestPath,
    [string]$ConfigurationPath,
    [switch]$IncludeDscV3,
    [switch]$AsJson
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

function New-SmokeResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [string[]]$Arguments = @(),
        [Parameter(Mandatory)][bool]$Success,
        [int]$ExitCode = 0,
        [bool]$Required = $true,
        [int]$DurationMs = 0,
        [string]$Output = '',
        [string]$ErrorMessage = ''
    )

    return [PSCustomObject]@{
        Name         = $Name
        Arguments    = ($Arguments -join ' ')
        Success      = $Success
        ExitCode     = $ExitCode
        Required     = $Required
        DurationMs   = $DurationMs
        Output       = $Output
        ErrorMessage = $ErrorMessage
    }
}

function Invoke-WinGetSmokeCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string[]]$Arguments,
        [bool]$Required = $true
    )

    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $outputLines = & winget @Arguments 2>&1
        $exitCode = $LASTEXITCODE
        $timer.Stop()

        if ($null -eq $exitCode) {
            $exitCode = 0
        }

        $output = (($outputLines | Out-String -Width 240).Trim())
        return New-SmokeResult -Name $Name -Arguments $Arguments -Success ($exitCode -eq 0) -ExitCode $exitCode -Required $Required -DurationMs ([int]$timer.ElapsedMilliseconds) -Output $output
    }
    catch {
        $timer.Stop()
        return New-SmokeResult -Name $Name -Arguments $Arguments -Success $false -ExitCode -1 -Required $Required -DurationMs ([int]$timer.ElapsedMilliseconds) -ErrorMessage $_.Exception.Message
    }
}

function Resolve-SmokeFilePath {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $null
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "$Name path does not exist: $Path"
    }

    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

$results = [System.Collections.Generic.List[object]]::new()

$wingetCommand = Get-Command winget -ErrorAction SilentlyContinue
if (-not $wingetCommand) {
    $results.Add((New-SmokeResult -Name 'winget present' -Success $false -ExitCode -1 -ErrorMessage 'winget was not found on PATH.')) | Out-Null
}
else {
    $results.Add((Invoke-WinGetSmokeCommand -Name 'winget version' -Arguments @('--version'))) | Out-Null
    $results.Add((Invoke-WinGetSmokeCommand -Name 'source list' -Arguments @('source', 'list'))) | Out-Null
    $results.Add((Invoke-WinGetSmokeCommand -Name 'pin list' -Arguments @('pin', 'list'))) | Out-Null
    $results.Add((Invoke-WinGetSmokeCommand -Name 'settings export' -Arguments @('settings', 'export'))) | Out-Null
    $results.Add((Invoke-WinGetSmokeCommand -Name 'configure list' -Arguments @('configure', 'list'))) | Out-Null
    $results.Add((Invoke-WinGetSmokeCommand -Name 'features' -Arguments @('features'))) | Out-Null

    if ($IncludeDscV3) {
        foreach ($resource in @('package', 'source', 'user-settings-file', 'admin-settings')) {
            $results.Add((Invoke-WinGetSmokeCommand -Name "dscv3 $resource manifest" -Arguments @('dscv3', $resource, '--manifest') -Required $false)) | Out-Null
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($InstallerPath)) {
        try {
            $resolvedInstallerPath = Resolve-SmokeFilePath -Name 'Installer' -Path $InstallerPath
            $hashArgs = @('hash', '--file', $resolvedInstallerPath)
            if ($InstallerIsMsix) {
                $hashArgs += '--msix'
            }
            $results.Add((Invoke-WinGetSmokeCommand -Name 'hash installer' -Arguments $hashArgs)) | Out-Null
        }
        catch {
            $results.Add((New-SmokeResult -Name 'hash installer' -Success $false -ExitCode -1 -ErrorMessage $_.Exception.Message)) | Out-Null
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ManifestPath)) {
        try {
            $resolvedManifestPath = Resolve-SmokeFilePath -Name 'Manifest' -Path $ManifestPath
            $results.Add((Invoke-WinGetSmokeCommand -Name 'validate manifest' -Arguments @('validate', '--manifest', $resolvedManifestPath))) | Out-Null
        }
        catch {
            $results.Add((New-SmokeResult -Name 'validate manifest' -Success $false -ExitCode -1 -ErrorMessage $_.Exception.Message)) | Out-Null
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ConfigurationPath)) {
        try {
            $resolvedConfigurationPath = Resolve-SmokeFilePath -Name 'Configuration' -Path $ConfigurationPath
            $results.Add((Invoke-WinGetSmokeCommand -Name 'configure show' -Arguments @('configure', 'show', '--file', $resolvedConfigurationPath))) | Out-Null
            $results.Add((Invoke-WinGetSmokeCommand -Name 'configure validate' -Arguments @('configure', 'validate', '--file', $resolvedConfigurationPath))) | Out-Null
            $results.Add((Invoke-WinGetSmokeCommand -Name 'configure test' -Arguments @('configure', 'test', '--file', $resolvedConfigurationPath) -Required $false)) | Out-Null
        }
        catch {
            $results.Add((New-SmokeResult -Name 'configure file checks' -Success $false -ExitCode -1 -ErrorMessage $_.Exception.Message)) | Out-Null
        }
    }
}

if ($AsJson) {
    $results | ConvertTo-Json -Depth 6
}
else {
    $results | Select-Object Name, Success, ExitCode, Required, DurationMs, ErrorMessage | Format-Table -AutoSize

    $failedDetails = @($results | Where-Object { -not $_.Success -and -not [string]::IsNullOrWhiteSpace($_.Output) })
    foreach ($item in $failedDetails) {
        Write-Host ""
        Write-Host "Output for failed check: $($item.Name)"
        Write-Host $item.Output
    }
}

$requiredFailures = @($results | Where-Object { $_.Required -and -not $_.Success })
if ($requiredFailures.Count -gt 0) {
    exit 1
}

exit 0
