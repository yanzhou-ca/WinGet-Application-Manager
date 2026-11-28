<#
.SYNOPSIS
    Initializes the application runtime environment.
.DESCRIPTION
    Sets up observability, UI resources, application state restoration, and operation
    context tracking. Called once at application startup before UI mode selection.
#>
function Initialize-ApplicationRuntime {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param()

try {
    # ApplicationState is a process-lifetime singleton, so RefreshInProgress carries over from
    # one Start-ApplicationManager call to the next in the same PowerShell session. Clear it
    # here: no refresh can be in flight before this session has a window, and a flag left set
    # by a previous session wedges the guard in Start-ApplicationDatabaseBackgroundRefresh --
    # every refresh then logs "Refresh already in progress." and starts no job, so nothing is
    # left to reset it and the app never loads its database again.
    $Script:State.RefreshInProgress = $false

    try {
        [AppConfiguration]::UseSystemThemeDetection = ($UIMode -eq 'GUI')
    }
    catch {
        Write-Debug "Unable to set theme detection mode: $($_.Exception.Message)"
    }

    if (Get-Command -Name Initialize-Observability -ErrorAction SilentlyContinue) {
        Initialize-Observability
    }

    # Optional deployment policy (WINGETAPP_DEPLOYMENT_POLICY=<path to policy.json>); fails closed if it cannot be loaded.
    if (Get-Command -Name Initialize-DeploymentPolicyFromEnvironment -ErrorAction SilentlyContinue) {
        Initialize-DeploymentPolicyFromEnvironment
    }

    if (Get-Command -Name Initialize-UIResources -ErrorAction SilentlyContinue) {
        Initialize-UIResources
    }

    if (Get-Command -Name Restore-ApplicationState -ErrorAction SilentlyContinue) {
        Restore-ApplicationState
    }

    if (Get-Command -Name Start-OperationContext -ErrorAction SilentlyContinue) {
        $Script:State.CurrentOperation = Start-OperationContext -OperationName "ApplicationRuntime" -Metadata @{ UIMode = $UIMode }
    }

    return $true
}
catch {
    Write-Information "Failed to initialize application runtime: $($_.Exception.Message)" -InformationAction Continue
    return $false
}

}

<#
.SYNOPSIS
    Completes the application runtime and performs cleanup operations.
.DESCRIPTION
    Finalizes the operation context, saves application state, and exports operational
    KPI snapshots. Called at application shutdown regardless of success status.
.PARAMETER Success
    Indicates whether the application completed successfully. Defaults to true.
#>
function Complete-ApplicationRuntime {
    [CmdletBinding()]
    param(
        [bool]$Success = $true
    )

try {
    if ($Script:State.CurrentOperation -and (Get-Command -Name Complete-OperationContext -ErrorAction SilentlyContinue)) {
        Complete-OperationContext -Context $Script:State.CurrentOperation -Success:$Success
    }

    if (Get-Command -Name Save-ApplicationState -ErrorAction SilentlyContinue) {
        Save-ApplicationState -Force
    }

    if (Get-Command -Name Export-OperationalKpiSnapshot -ErrorAction SilentlyContinue) {
        Export-OperationalKpiSnapshot
    }

    if (Get-Command -Name Close-Observability -ErrorAction SilentlyContinue) {
        Close-Observability
    }

    # DispatcherTimer is WPF-only. Console hosts must not resolve that type during cleanup.
    $dispatcherTimerType = $null
    if ($UIMode -eq 'GUI') {
        try { $dispatcherTimerType = [System.Windows.Threading.DispatcherTimer] }
        catch { Write-Debug "DispatcherTimer is unavailable; skipping WPF timer cleanup." }
    }
    if ($dispatcherTimerType -and $Script:StateSaveTimer -is $dispatcherTimerType) {
        $Script:StateSaveTimer.Stop()
        $Script:StateSaveTimer = $null
    }
}
catch {
    Write-Debug "Finalize runtime failed: $($_.Exception.Message)"
}
finally {
    # The manager and refresh flag are host-independent and must be released even when an
    # earlier cleanup step (or StopAutoSave itself) fails.
    try {
        if ($Script:IncrementalStateManager) { $Script:IncrementalStateManager.StopAutoSave() }
    }
    catch { Write-Debug "Incremental state manager cleanup failed: $($_.Exception.Message)" }
    finally { $Script:IncrementalStateManager = $null }
    try { $Script:State.RefreshInProgress = $false }
    catch { Write-Debug "Unable to reset RefreshInProgress during finalization: $($_.Exception.Message)" }
}

}

#endregion 2.5 Composition Root and Startup Wiring
