if (-not $Script:WinGetCapabilities) {
    $Script:WinGetCapabilities = [PSCustomObject]@{
        Version                   = "Unknown"
        SupportsSourceAgreements  = $false
        SupportsPackageAgreements = $false
    }
}

function Test-WinGetElevatedSession {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param()

    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch {
        Write-Debug "Failed to determine elevation state: $($_.Exception.Message)"
        return $false
    }
}

<#
.SYNOPSIS
    Builds the command line that restarts the application elevated with the same options.
.DESCRIPTION
    The relaunch used to pass only -UIMode, silently dropping -JsonFilePath, -ShowDiscoveredApps and
    -DebugMode. Switches are forwarded when set; values are quoted for the Windows command line.
.PARAMETER ScriptPath
    The entry script to run.
.PARAMETER BoundParameters
    The entry script's $PSBoundParameters.
.PARAMETER UIMode
    Interface mode to pass explicitly.
#>
function Get-ElevationRelaunchArguments {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [hashtable]$BoundParameters = @{},
        [string]$UIMode = 'GUI'
    )

    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($fixed in @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath, '-UIMode', $UIMode)) {
        [void]$parts.Add($fixed)
    }

    foreach ($name in @($BoundParameters.Keys | Sort-Object)) {
        if ($name -eq 'UIMode') { continue }
        $value = $BoundParameters[$name]
        if ($null -eq $value) { continue }

        if ($value -is [System.Management.Automation.SwitchParameter] -or $value -is [bool]) {
            if ([bool]$value) { [void]$parts.Add("-$name") }
            continue
        }

        [void]$parts.Add("-$name")
        [void]$parts.Add((@($value) | ForEach-Object { [string]$_ }) -join ',')
    }

    return (ConvertTo-WinGetArgumentString -Arguments $parts.ToArray())
}

<#
.SYNOPSIS
    The PowerShell executable to restart the application with (the one running now).
#>
function Get-ElevationHostExecutable {
    [CmdletBinding()]
    [OutputType([System.String])]
    param()

    try {
        $path = (Get-Process -Id $PID -ErrorAction Stop).Path
        if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path)) {
            return $path
        }
    }
    catch {
        Write-Debug "Could not resolve the current PowerShell executable: $($_.Exception.Message)"
    }
    return 'powershell.exe'
}

function Request-Elevation {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [string]$UIMode = 'GUI',
        [switch]$Silent
    )

    if (Test-WinGetElevatedSession) {
        return $true
    }

    Write-LogMessage "Running without Administrator privileges. Some packages may fail to install." -Level Warning
    if ($Silent) {
        return $false
    }

    if ($UIMode -eq 'GUI' -and -not $Script:ElevationPromptShown) {
        $Script:ElevationPromptShown = $true
        try {
            $result = [System.Windows.MessageBox]::Show(
                "Running without Administrator privileges.`n`nSome packages require elevation to install.`n`nWould you like to restart as Administrator?",
                "Elevation Recommended",
                "YesNo",
                "Warning"
            )

            if ($result -eq "Yes") {
                $scriptPath = $script:ApplicationEntryPath
                if ([string]::IsNullOrWhiteSpace($scriptPath)) {
                    $scriptPath = $PSCommandPath
                }

                if (-not [string]::IsNullOrWhiteSpace($scriptPath) -and (Test-Path -LiteralPath $scriptPath)) {
                    $boundParameters = @{}
                    if ($script:ApplicationBoundParameters) { $boundParameters = $script:ApplicationBoundParameters }
                    $startArgs = Get-ElevationRelaunchArguments -ScriptPath $scriptPath -BoundParameters $boundParameters -UIMode $UIMode
                    Start-Process -FilePath (Get-ElevationHostExecutable) -Verb RunAs -ArgumentList $startArgs
                    exit 0
                }
            }
        }
        catch {
            Write-Debug "Elevation prompt failed: $($_.Exception.Message)"
        }
    }
    elseif ($UIMode -ne 'GUI') {
        Write-Host "Warning: Running without Administrator privileges. Some packages may fail to install." -ForegroundColor Yellow
    }

    return $false
}

<#
.SYNOPSIS
    Checks system prerequisites for WinGet Application Manager.

.DESCRIPTION
    Verifies that PowerShell 5.1+, WinGet, and optionally WPF components are available
    and working. Displays error dialogs in GUI mode if checks fail.
#>
function Test-Prerequisites {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param()

    Write-Debug "Checking prerequisites."

    if ($PSVersionTable.PSVersion.Major -lt 5) {
        $msg = "PowerShell 5.1+ is required (Current: $($PSVersionTable.PSVersion))."
        Write-LogMessage $msg -Level Error
        if ($UIMode -eq 'GUI') {
            [System.Windows.MessageBox]::Show($msg, "Prerequisites Check Failed", "OK", "Error")
        }
        return $false
    }

    $null = Request-Elevation -UIMode $UIMode

    try {
        $versionTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetVersion' -FallbackSeconds 15
        $result = Invoke-WinGetCommand -Arguments @('--version') -TimeoutSeconds $versionTimeout -RetryCount 1 -RetryDelaySeconds 1
        if (-not $result.Success) {
            $msg = "WinGet is not installed or not working correctly."
            Write-LogMessage $msg -Level Error
            if ($UIMode -eq 'GUI') {
                [System.Windows.MessageBox]::Show($msg, "Prerequisites Check Failed", "OK", "Error")
            }
            return $false
        }
        $Script:WinGetCapabilities.Version = $result.Output.Trim()
    }
    catch {
        Write-LogMessage "Failed to execute WinGet: $($_.Exception.Message)" -Level Error
        return $false
    }

    if ($UIMode -eq 'GUI') {
        try {
            # Verify .NET Framework / WPF version
            $wpfVersion = [System.Windows.Markup.XamlReader].Assembly.GetName().Version
            if ($wpfVersion.Major -lt 4) {
                $msg = "WPF 4.0+ is required (Current: $wpfVersion). Ensure .NET Framework 4.5+ is installed."
                Write-LogMessage $msg -Level Error
                [System.Windows.MessageBox]::Show($msg, "Prerequisites Check Failed", "OK", "Error")
                return $false
            }
            $null = New-Object System.Windows.Window
        }
        catch {
            Write-LogMessage "WPF components are unavailable: $($_.Exception.Message)" -Level Error
            return $false
        }
    }

    Write-LogMessage "All prerequisites satisfied." -Level Success
    return $true

}

<#
.SYNOPSIS
    Detects WinGet version and capability features.

.DESCRIPTION
    Queries WinGet version and determines supported features such as source agreements
    and package agreements. Results are cached in a script-level variable for reuse.
#>
function Test-WinGetCapabilities {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param()

    try {
        Write-Debug "Detecting WinGet capabilities."
        $versionString = $Script:WinGetCapabilities.Version
        if ($versionString -eq "Unknown") {
            $capabilityTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetCapability' -FallbackSeconds 10
            $result = Invoke-WinGetCommand -Arguments @('--version') -TimeoutSeconds $capabilityTimeout -RetryCount 1 -RetryDelaySeconds 1
            if ($result.Success) { $versionString = $result.Output.Trim() }
        }

        if ($versionString -ne "Unknown" -and $versionString -match 'v?(\d+)\.(\d+)(?:\.(\d+))?(?:[-.](\w+))?') {
            $major = [int]$matches[1]
            $minor = [int]$matches[2]

            $Script:WinGetCapabilities.Version = $versionString
            $Script:WinGetCapabilities.SupportsSourceAgreements = ($major -gt 1) -or ($major -eq 1 -and $minor -ge 2)
            $Script:WinGetCapabilities.SupportsPackageAgreements = ($major -gt 1) -or ($major -eq 1 -and $minor -ge 4)
        }
        else {
            Write-Debug "Could not parse WinGet version '$versionString'. Assuming no agreement support."
            $Script:WinGetCapabilities.SupportsSourceAgreements = $false
            $Script:WinGetCapabilities.SupportsPackageAgreements = $false
        }

        Write-Debug "WinGet capabilities: SourceAgreements=$($Script:WinGetCapabilities.SupportsSourceAgreements), PackageAgreements=$($Script:WinGetCapabilities.SupportsPackageAgreements)"
        return $true
    }
    catch {
        Write-LogMessage "Failed to detect WinGet capabilities: $($_.Exception.Message)" -Level Error
        return $false
    }

}

<#
.SYNOPSIS
    Builds WinGet arguments with automatic agreement acceptance flags.

.DESCRIPTION
    Takes base WinGet arguments and automatically adds --accept-source-agreements and
    --accept-package-agreements flags based on detected WinGet capabilities. Performs
    argument safety validation before returning.

.PARAMETER BaseArgs
    The base arguments to build upon.

.PARAMETER CommandName
    The WinGet command name (e.g., 'install', 'upgrade') for determining which agreement flags apply.
#>
function Get-WinGetArguments {
    [CmdletBinding()]
    [OutputType([System.String[]])]
    param(
        [Parameter(Mandatory)][string[]]$BaseArgs,
        [string]$CommandName
    )

    try {
        $arguments = [System.Collections.Generic.List[string]]::new()
        foreach ($argument in $BaseArgs) {
            if ($null -ne $argument) {
                [void]$arguments.Add($argument)
            }
        }

        $normalizedCommandName = ""
        if (-not [string]::IsNullOrWhiteSpace($CommandName)) {
            $normalizedCommandName = $CommandName.Trim().ToLowerInvariant()
        }

        $subcommand = ""
        if ($arguments.Count -gt 1 -and -not [string]::IsNullOrWhiteSpace($arguments[1])) {
            $subcommand = ([string]$arguments[1]).Trim().ToLowerInvariant()
        }

        $addIfMissing = {
            param([string]$Argument)
            if ($arguments -notcontains $Argument) {
                [void]$arguments.Add($Argument)
            }
        }

        $sourceAgreementCommands = @('install', 'upgrade', 'uninstall', 'download', 'import', 'repair', 'search', 'show', 'list', 'pin')
        $sourceAgreementSupported = $normalizedCommandName -in $sourceAgreementCommands
        if ($normalizedCommandName -eq 'source') {
            $sourceAgreementSupported = $subcommand -in @('add', 'edit')
        }

        if ($Script:WinGetCapabilities.SupportsSourceAgreements -and $sourceAgreementSupported) {
            & $addIfMissing '--accept-source-agreements'
            Write-Debug "Added --accept-source-agreements flag."
        }

        if ($Script:WinGetCapabilities.SupportsPackageAgreements -and $normalizedCommandName -in @('install', 'upgrade', 'download', 'import', 'repair')) {
            & $addIfMissing '--accept-package-agreements'
            Write-Debug "Added --accept-package-agreements flag for '$CommandName' command."
        }

        if ($normalizedCommandName -eq 'configure') {
            $isConfigurationExecution = [string]::IsNullOrWhiteSpace($subcommand) -or $subcommand.StartsWith('-')
            if ($isConfigurationExecution) {
                & $addIfMissing '--accept-configuration-agreements'
                Write-Debug "Added --accept-configuration-agreements flag for configure execution."
            }
        }

        $argArray = $arguments.ToArray()
        $null = Test-ArgumentSafety -Arguments $argArray

        if (Get-Command -Name Protect-WinGetArgumentsForLog -ErrorAction SilentlyContinue) {
            Write-Debug "Final WinGet arguments: $((Protect-WinGetArgumentsForLog -Arguments $arguments.ToArray()) -join ' ')"
        }
        else {
            Write-Debug "Final WinGet arguments prepared for '$CommandName'."
        }
        return $argArray
    }
    catch {
        Write-LogMessage "Failed to build WinGet arguments: $($_.Exception.Message)" -Level Error
        throw
    }

}

#endregion 7 System Prerequisites and Validation
