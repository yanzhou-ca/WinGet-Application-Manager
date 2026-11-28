<#
.SYNOPSIS
    Repairs an installed application using WinGet repair command.

.DESCRIPTION
    Invokes WinGet repair command for the specified application with appropriate flags
    for silent operation and agreement acceptance. Returns a result object with success
    status, exit code, duration, and error message if applicable.

.PARAMETER Application
    The ApplicationInfo object representing the application to repair.

.PARAMETER Force
    When specified, passes --force flag to WinGet repair command.
#>
function Invoke-ApplicationRepair {
    [CmdletBinding()]
    param(
        # [object] not [ApplicationInfo]: reachable from Invoke-ApplicationOperation's repair
        # fallback with a cross-runspace property bag (A-C2). Only properties are read.
        [Parameter(Mandatory)][object]$Application,
        [switch]$Force
    )

    try {
        Write-LogMessage "Attempting repair for $($Application.Name) ($($Application.PackageId))..." -Level Info

        $repairCommandParts = [System.Collections.Generic.List[string]]::new()
        $repairCommandParts.Add('repair')
        $repairCommandParts.Add('--id')
        $repairCommandParts.Add($Application.PackageId)
        $repairCommandParts.Add('--exact')

        $source = [string]$Application.Source
        if ([string]::IsNullOrWhiteSpace($source) -or $source.Trim().Equals('unknown', [System.StringComparison]::OrdinalIgnoreCase)) {
            $source = 'winget'
        }
        $repairCommandParts.Add('--source')
        $repairCommandParts.Add($source.Trim())

        $versionToUse = $null
        $registryPinFound = $false
        if ($Script:State -and $Script:State.PinRegistry) {
            foreach ($pinKey in @($Script:State.PinRegistry.Keys)) {
                if ([string]$pinKey -eq [string]$Application.PackageId) {
                    $registryPinFound = $true
                    $versionToUse = [string]$Script:State.PinRegistry[$pinKey]
                    break
                }
            }
        }
        if (-not $registryPinFound) {
            if ($Application.PSObject.Properties['PinnedVersion'] -and -not [string]::IsNullOrWhiteSpace([string]$Application.PinnedVersion)) {
                $versionToUse = ([string]$Application.PinnedVersion).Trim()
            }
            elseif (Get-Command -Name Get-PinnedVersion -ErrorAction SilentlyContinue) {
                $versionToUse = Get-PinnedVersion -PackageId $Application.PackageId
            }
            if ([string]::IsNullOrWhiteSpace($versionToUse) -and -not [string]::IsNullOrWhiteSpace([string]$Application.DesiredVersion)) {
                $versionToUse = ([string]$Application.DesiredVersion).Trim()
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($versionToUse)) {
            $repairCommandParts.Add('--version')
            $repairCommandParts.Add($versionToUse.Trim())
        }

        $repairCommandParts.Add('--silent')
        $repairCommandParts.Add('--disable-interactivity')
        if ($Force) { $repairCommandParts.Add('--force') }

        $finalArgs = Get-WinGetArguments -BaseArgs $repairCommandParts.ToArray() -CommandName 'repair'
        $repairTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetInstall' -FallbackSeconds 300

        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $repairTimeout -RetryCount 0
        $stopwatch.Stop()

        if ($result.Success) {
            Write-LogMessage "Repair succeeded for $($Application.Name)." -Level Success
        }
        else {
            Write-LogMessage "Repair failed for $($Application.Name): $($result.ErrorMessage)" -Level Warning
        }

        return [PSCustomObject]@{
            Name         = $Application.Name
            PackageId    = $Application.PackageId
            Operation    = "Repair"
            Success      = [bool]$result.Success
            ExitCode     = $result.ExitCode
            DurationMs   = $stopwatch.ElapsedMilliseconds
            ErrorMessage = $result.ErrorMessage
        }
    }
    catch {
        Write-LogMessage "Repair exception for $($Application.Name): $($_.Exception.Message)" -Level Warning
        return [PSCustomObject]@{
            Name         = $Application.Name
            PackageId    = $Application.PackageId
            Operation    = "Repair"
            Success      = $false
            ExitCode     = -1
            DurationMs   = 0
            ErrorMessage = $_.Exception.Message
        }
    }
}

#endregion 14 Application Repair
