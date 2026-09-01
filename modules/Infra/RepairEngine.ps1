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
