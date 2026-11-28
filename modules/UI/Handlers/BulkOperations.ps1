<#
.SYNOPSIS
    Maps a line of winget output to a bulk-operation progress phase.
.DESCRIPTION
    Recognizes English and localized winget progress markers. Localized markers are
    written as \uXXXX escapes and materialized with [regex]::Unescape so this file
    stays pure ASCII: Windows PowerShell 5.1 decodes BOM-less source as ANSI, which
    previously turned these literals into mojibake that could never match.
.PARAMETER OutputLine
    A single line of winget output.
#>
function Get-WinGetProgressPhase {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$OutputLine)

    $phase = $null
    $detail = ''

    if ([string]::IsNullOrWhiteSpace($OutputLine)) {
        return [PSCustomObject]@{ Phase = $phase; Detail = $detail }
    }

    $zhFound    = [regex]::Unescape('\u5DF2\u627E\u5230')   # "found"
    $zhDownload = [regex]::Unescape('\u4E0B\u8F7D')         # "download"
    $zhVerify   = [regex]::Unescape('\u9A8C\u8BC1')         # "verify"
    $zhStart    = [regex]::Unescape('\u5F00\u59CB')         # "start"
    $zhInstall  = [regex]::Unescape('\u5B89\u88C5')         # "install"
    $zhSuccess  = [regex]::Unescape('\u6210\u529F')         # "success"

    $firstLine = ($OutputLine.Trim() -split "`n")[0]

    if ($OutputLine -match "(?i)Found|$zhFound") {
        $phase = 'Found'; $detail = $firstLine
    }
    elseif ($OutputLine -match "(?i)Download|$zhDownload") {
        $phase = 'Downloading'; $detail = $firstLine
    }
    elseif ($OutputLine -match "(?i)Successfully verified|$zhVerify") {
        $phase = 'Verified'; $detail = $firstLine
    }
    elseif ($OutputLine -match "(?i)Starting package install|$zhStart.*$zhInstall|Installing\.\.\.") {
        $phase = 'Installing'; $detail = $firstLine
    }
    elseif ($OutputLine -match "(?i)Successfully installed|$zhSuccess.*$zhInstall|successfully") {
        $phase = 'Installed'; $detail = $firstLine
    }
    elseif ($OutputLine -match '([\d.]+)\s*(KB|MB|GB)\s*/\s*([\d.]+)\s*(KB|MB|GB)') {
        $phase = 'Downloading'
        $detail = "Downloaded $($Matches[1]) $($Matches[2]) / $($Matches[3]) $($Matches[4])"
    }

    return [PSCustomObject]@{ Phase = $phase; Detail = $detail }
}

<#
.SYNOPSIS
    Initiates a bulk install or uninstall operation.
.DESCRIPTION
    Runs preflight checks, then executes install/uninstall operations
    for multiple applications via a background runspace with progress tracking.
.PARAMETER Applications
    Array of ApplicationInfo objects to operate on.
.PARAMETER OperationType
    The operation to perform: "Install" or "Uninstall".
#>
function Start-BulkOperation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ApplicationInfo[]]$Applications,
        [Parameter(Mandatory)][ValidateSet("Install", "Uninstall")][string]$OperationType
    )

    try {
        if ($Script:ActiveBulkOperation) {
            Write-LogMessage "A bulk $($Script:ActiveBulkOperation.OperationType) operation is already in progress." -Level Warning
            return
        }
        $appsToAction = Get-EligibleApplicationsForOperation -Applications $Applications -OperationType $OperationType

        if ($appsToAction.Count -eq 0) {
            Write-LogMessage "No selected applications are eligible for this operation." -Level Info
            return
        }

        $preflight = Test-DeploymentPreflight -Applications $appsToAction -OperationType $OperationType
        if (-not (Confirm-DeploymentPreflight -PreflightResult $preflight)) {
            $failureMsg = "Operation cannot proceed due to the following:`n`n"
            foreach ($err in $preflight.Errors) {
                $failureMsg += "  - $err`n"
            }
            if ($preflight.Warnings.Count -gt 0) {
                $failureMsg += "`nWarnings:`n"
                foreach ($warn in $preflight.Warnings) {
                    $failureMsg += "  - $warn`n"
                }
            }
            [System.Windows.MessageBox]::Show($failureMsg, "Preflight Check Failed", "OK", "Warning")
            return
        }

        $Script:ActiveBulkOperation = [PSCustomObject]@{
            OperationType = $OperationType
            StartedAtUtc = [datetime]::UtcNow.ToString('o')
            Timer = $null
            RunspaceInfo = $null
        }
        Show-Progress -WithCancel
        $Script:State.CancelBulkOp = $false
        $Script:State.LastBulkFailedApplications = @()
        if ($Script:State.GUI.RetryFailedBtn) {
            $Script:State.GUI.RetryFailedBtn.Visibility = "Collapsed"
        }
        Write-LogMessage "Starting $OperationType for $($appsToAction.Count) application(s)..." -Level Info

        $bulkProgress = [hashtable]::Synchronized(@{
                Current      = 0
                Total        = $appsToAction.Count
                Percent      = 0.0
                AppName      = ""
                Operation    = $OperationType
                Phase        = "Queued"
                LastMessage  = "Preparing $OperationType workflow..."
                WinGetOutput = ""
            })

        $operationContext = $null
        if (Get-Command -Name Start-OperationContext -ErrorAction SilentlyContinue) {
            $operationContext = Start-OperationContext -OperationName "GUI.$OperationType" -Metadata @{ Count = $appsToAction.Count }
        }

        $runspaceInfo = Initialize-BulkOperationRunspace -Applications $appsToAction -OperationType $OperationType -BulkProgress $bulkProgress
        $Script:ActiveBulkOperation.RunspaceInfo = $runspaceInfo

        $asyncResult = $runspaceInfo.PowerShell.BeginInvoke()

        $bulkStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $lastProgressMessage = ""
        $lastWinGetOutput = ""
        $lastPhaseText = ""

        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(250)
        $Script:ActiveBulkOperation.Timer = $timer
        # DispatcherTimer ticks do NOT capture the enclosing function's locals -- they fire after
        # Start-BulkOperation returns, in a scope where $asyncResult/$runspaceInfo/etc. are $null,
        # so the old tick's completion branch never ran (overlay hung forever, runspace leaked: A-C1).
        # Carry state on the timer's Tag and re-hydrate it into the tick's locals each fire; write the
        # mutable progress-dedup fields back to the Tag (below) so they persist across ticks.
        $timer.Tag = [PSCustomObject]@{
            AsyncResult         = $asyncResult
            RunspaceInfo        = $runspaceInfo
            BulkProgress        = $bulkProgress
            BulkStopwatch       = $bulkStopwatch
            OperationContext    = $operationContext
            AppsToAction        = $appsToAction
            OperationType       = $OperationType
            LastProgressMessage = $lastProgressMessage
            LastWinGetOutput    = $lastWinGetOutput
            LastPhaseText       = $lastPhaseText
        }
        $timer.Add_Tick({
            $ctx                 = $this.Tag
            $timer               = $this
            $asyncResult         = $ctx.AsyncResult
            $runspaceInfo        = $ctx.RunspaceInfo
            $bulkProgress        = $ctx.BulkProgress
            $bulkStopwatch       = $ctx.BulkStopwatch
            $operationContext    = $ctx.OperationContext
            $appsToAction        = $ctx.AppsToAction
            $OperationType       = $ctx.OperationType
            $lastProgressMessage = $ctx.LastProgressMessage
            $lastWinGetOutput    = $ctx.LastWinGetOutput
            $lastPhaseText       = $ctx.LastPhaseText
            if ($asyncResult.IsCompleted) {
                $timer.Stop()
                try {
                    $operationResult = $runspaceInfo.PowerShell.EndInvoke($asyncResult)
                    $results = $operationResult.Results
                    $total = $operationResult.Total

                    Hide-Progress
                    if ($Script:State.GUI.ProgressBar) {
                        $Script:State.GUI.ProgressBar.IsIndeterminate = $false
                        $Script:State.GUI.ProgressBar.Value = 0
                    }

                    $summary = "$OperationType completed: $($results.Success) succeeded"
                    if ($results.Failed -gt 0) { $summary += ", $($results.Failed) failed" }

                    $failedApps = @($operationResult.PerAppResults | Where-Object { -not $_.Success })
                    if ($failedApps.Count -gt 0) {
                        $failureDetails = "Failed applications:`n"
                        foreach ($failed in $failedApps) {
                            $failureDetails += "  - $($failed.Name): $($failed.ErrorMessage)`n"
                        }
                        Write-LogMessage $failureDetails -Level Error
                    }

                    # E13: post-operation "what changed" summary with an inline export (replaces the
                    # former failure-only MessageBox). The cancelled path keeps its own notice below.
                    if (-not $operationResult.Cancelled) {
                        $summaryReport = [PSCustomObject]@{
                            OperationType  = $OperationType
                            SuccessCount   = $results.Success
                            FailureCount   = $results.Failed
                            AttemptedCount = ($results.Success + $results.Failed)
                            Results        = @($operationResult.PerAppResults)
                        }
                        Show-OperationSummaryDialog -Report $summaryReport
                    }

                    if ($operationResult.Cancelled) {
                        $remaining = $total - ($results.Success + $results.Failed)
                        if ($remaining -gt 0) { $summary += ", $remaining not attempted" }
                        [System.Windows.MessageBox]::Show(
                            "Operation cancelled.`n`n$($results.Success) of $total completed.`n$($results.Failed) failed.",
                            "$OperationType Cancelled", "OK", "Warning"
                        )
                    }

                    Write-LogMessage $summary -Level $(if ($results.Failed -eq 0) { "Success" } else { "Warning" })
                    if ($Script:State.GUI.OperationDetail) {
                        $Script:State.GUI.OperationDetail.Visibility = "Visible"
                        $Script:State.GUI.OperationDetail.Text = "Phase: Completed | Progress: $total/$total | Result: $($results.Success) ok, $($results.Failed) failed"
                    }

                    if ($failedApps.Count -gt 0) {
                        $failedMap = @{}
                        foreach ($f in $failedApps) {
                            if (-not [string]::IsNullOrWhiteSpace($f.PackageId)) {
                                $failedMap[$f.PackageId] = $true
                            }
                        }
                        $retryTargets = @($appsToAction | Where-Object { $_ -and $_.PackageId -and $failedMap.ContainsKey($_.PackageId) })
                        $Script:State.LastBulkFailedApplications = $retryTargets
                        if ($Script:State.GUI.RetryFailedBtn -and $retryTargets.Count -gt 0) {
                            $Script:State.GUI.RetryFailedBtn.Content = "Retry Failed ($($retryTargets.Count))"
                            $Script:State.GUI.RetryFailedBtn.Visibility = "Visible"
                        }
                    }

                    $Script:State.LastBulkOperationReport = [PSCustomObject]@{
                        OperationType  = $OperationType
                        StartedAtUtc   = [datetime]::UtcNow.ToString('o')
                        Cancelled      = $operationResult.Cancelled
                        SuccessCount   = $results.Success
                        FailedCount    = $results.Failed
                        TotalCount     = $total
                        PerApplication = $operationResult.PerAppResults
                    }

                    Update-LocalApplicationStateFromOperationResults -PerAppResults $operationResult.PerAppResults -OperationType $OperationType
                    [void](Start-ApplicationDatabaseBackgroundRefresh -SuppressAlreadyInProgressMessage)

                    if ($operationContext -and (Get-Command -Name Complete-OperationContext -ErrorAction SilentlyContinue)) {
                        Complete-OperationContext -Context $operationContext -Success:($results.Failed -eq 0)
                    }
                }
                catch {
                    Write-LogMessage "Error during bulk $($OperationType): $($_.Exception.Message)" -Level Error
                    Hide-Progress
                }
                finally {
                    $runspaceInfo.PowerShell.Dispose()
                    $runspaceInfo.Runspace.Close()
                    $runspaceInfo.Runspace.Dispose()
                    if ($Script:ActiveBulkOperation -and $Script:ActiveBulkOperation.RunspaceInfo -eq $runspaceInfo) {
                        $Script:ActiveBulkOperation = $null
                    }
                }
            }
            else {
                $appTotal = [Math]::Max(1, [int]$bulkProgress.Total)
                $appCurrent = [Math]::Max(0, [int]$bulkProgress.Current)
                $elapsedSec = [Math]::Floor($bulkStopwatch.Elapsed.TotalSeconds)
                $progressPercent = [Math]::Min(100, [Math]::Max(0, [double]$bulkProgress.Percent))

                if ($Script:State.GUI.ProgressBar) {
                    if ($progressPercent -gt 0) {
                        $Script:State.GUI.ProgressBar.IsIndeterminate = $false
                        $Script:State.GUI.ProgressBar.Value = $progressPercent
                    }
                    else {
                        $Script:State.GUI.ProgressBar.IsIndeterminate = $true
                        $Script:State.GUI.ProgressBar.Value = 0
                    }
                }

                $winGetLine = if ($bulkProgress.WinGetOutput) { [string]$bulkProgress.WinGetOutput } else { "" }
                if ($winGetLine -and ($winGetLine -ne $lastWinGetOutput)) {
                    $lastWinGetOutput = [string]$winGetLine
                    $phaseResult = Get-WinGetProgressPhase -OutputLine $winGetLine
                    if ($phaseResult.Phase) {
                        $bulkProgress.Phase = $phaseResult.Phase
                        $lastPhaseText = $phaseResult.Detail
                    }
                }

                if ($bulkProgress.LastMessage -and ($bulkProgress.LastMessage -ne $lastProgressMessage)) {
                    $lastProgressMessage = [string]$bulkProgress.LastMessage
                    if ($Script:State.GUI.StatusMessage) {
                        $Script:State.GUI.StatusMessage.Text = $lastProgressMessage
                    }
                    Write-LogMessage $lastProgressMessage -Level Info
                }

                if ($Script:State.GUI.OperationDetail) {
                    $Script:State.GUI.OperationDetail.Visibility = "Visible"
                    $phase = [string]$bulkProgress.Phase
                    # `u{XXXX} is PowerShell 6+ syntax. Under Windows PowerShell 5.1 it is not an
                    # escape at all, so these rendered as the literal text "u{2B07}" next to every
                    # phase. [char]::ConvertFromUtf32 works on 5.1, handles astral code points such
                    # as U+1F50D, and keeps this file pure ASCII.
                    $phaseIcon = switch ($phase) {
                        "Queued"      { [char]::ConvertFromUtf32(0x23F3) }
                        "Running"     { [char]::ConvertFromUtf32(0x23F3) }
                        "Found"       { [char]::ConvertFromUtf32(0x1F50D) }
                        "Downloading" { [char]::ConvertFromUtf32(0x2B07) }
                        "Verified"    { [char]::ConvertFromUtf32(0x2705) }
                        "Installing"  { [char]::ConvertFromUtf32(0x2699) }
                        "Installed"   { [char]::ConvertFromUtf32(0x2705) }
                        "Completed"   { [char]::ConvertFromUtf32(0x2705) }
                        "Failed"      { [char]::ConvertFromUtf32(0x274C) }
                        default       { [char]::ConvertFromUtf32(0x23F3) }
                    }
                    $detail = if ($lastPhaseText) { " - $lastPhaseText" } else { "" }
                    $Script:State.GUI.OperationDetail.Text = "$phaseIcon $phase ($appCurrent/$appTotal) ${elapsedSec}s${detail}"
                }

                # Persist progress-dedup state back onto the Tag so the next tick sees it.
                $ctx.LastProgressMessage = $lastProgressMessage
                $ctx.LastWinGetOutput    = $lastWinGetOutput
                $ctx.LastPhaseText       = $lastPhaseText
            }
        })

        $timer.Start()
    }
    catch {
        if ($Script:ActiveBulkOperation) {
            $Script:State.CancelBulkOp = $true
            Stop-ActiveBulkOperation
        }
        Write-LogMessage "Error starting bulk $($OperationType): $($_.Exception.Message)" -Level Error
        Hide-Progress
        [System.Windows.MessageBox]::Show(
            "Failed to start $($OperationType) operation.`n`n$($_.Exception.Message)",
            "$OperationType Error", "OK", "Error"
        )
    }
}

<#
.SYNOPSIS
    Initializes a runspace for bulk operations.
.DESCRIPTION
    Creates a new runspace with all required modules loaded and
    prepares it to execute application operations sequentially.
.PARAMETER Applications
    Array of ApplicationInfo objects to process.
.PARAMETER OperationType
    The operation type: "Install" or "Uninstall".
.PARAMETER BulkProgress
    Synchronized hashtable for progress reporting.
#>
function ConvertTo-BulkOperationAppBag {
    [CmdletBinding()]
    [OutputType([System.Management.Automation.PSObject])]
    param([Parameter(Mandatory)]$Application)

    # The worker runspace has its own empty pin registry, so the pinned version is resolved here, in the
    # runspace that owns the registry, and travels with the app.
    $pinnedVersion = $null
    if (Get-Command -Name Get-PinnedVersion -ErrorAction SilentlyContinue) {
        $pinnedVersion = Get-PinnedVersion -PackageId $Application.PackageId
    }

    return [PSCustomObject]@{
        PackageId        = $Application.PackageId
        Name             = $Application.Name
        IsInstalled      = [bool]$Application.IsInstalled
        HasUpdate        = [bool]$Application.HasUpdate
        Source           = $Application.Source
        AvailableVersion = $Application.AvailableVersion
        CurrentVersion   = $Application.CurrentVersion
        DesiredVersion   = $Application.DesiredVersion
        PinnedVersion    = $pinnedVersion
    }
}

function Invoke-BulkApplicationItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Application,
        [Parameter(Mandatory)][ValidateSet('Install', 'Uninstall')][string]$OperationType,
        [hashtable]$ProgressState
    )

    try {
        $result = Invoke-ApplicationOperation -Application $Application -OperationType $OperationType -RetryCount 1 -ProgressState $ProgressState
        if (-not $result) { throw 'Application operation returned no result.' }
        return $result
    }
    catch {
        return [PSCustomObject]@{
            Name         = $Application.Name
            PackageId    = $Application.PackageId
            Operation    = $OperationType
            Success      = $false
            ExitCode     = -1
            DurationMs   = 0
            ErrorMessage = $_.Exception.Message
        }
    }
}

function Stop-ActiveBulkOperation {
    [CmdletBinding()]
    param()

    $context = $Script:ActiveBulkOperation
    if (-not $context) { return }
    $Script:State.CancelBulkOp = $true
    if ($context.Timer) { try { $context.Timer.Stop() } catch { Write-Debug "Bulk timer stop failed: $($_.Exception.Message)" } }
    if ($context.RunspaceInfo) {
        try { $context.RunspaceInfo.PowerShell.Stop() } catch { Write-Debug "Bulk PowerShell stop failed: $($_.Exception.Message)" }
        try { $context.RunspaceInfo.PowerShell.Dispose() } catch { Write-Debug "Bulk PowerShell dispose failed: $($_.Exception.Message)" }
        try { $context.RunspaceInfo.Runspace.Close() } catch { Write-Debug "Bulk runspace close failed: $($_.Exception.Message)" }
        try { $context.RunspaceInfo.Runspace.Dispose() } catch { Write-Debug "Bulk runspace dispose failed: $($_.Exception.Message)" }
    }
    $Script:ActiveBulkOperation = $null
    Hide-Progress
}

function Initialize-BulkOperationRunspace {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ApplicationInfo[]]$Applications,
        [Parameter(Mandatory)][string]$OperationType,
        [Parameter(Mandatory)][hashtable]$BulkProgress
    )

    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $iss.ApartmentState = [System.Threading.ApartmentState]::MTA
    $runspace = [runspacefactory]::CreateRunspace($iss)
    $runspace.Open()

    # Dot-source the module files INTO the runspace by absolute path. The previous approach
    # registered each file's content as a SessionStateFunctionEntry and invoked it, but functions
    # defined at the top level of an invoked function body live in that invocation's scope and
    # vanish on return -- so the runspace ended up with no Invoke-ApplicationOperation and every
    # GUI install/uninstall failed with CommandNotFound (A-C2). Real dot-sourcing defines them.
    $moduleRootAbsolute = Get-BackgroundModuleRootAbsolute
    $runspaceModuleFiles = @(
        "Core/Types.ps1", "Core/State.ps1", "Observability/Observability.ps1",
        "Core/Utilities.ps1", "Core/Config.ps1", "Infra/Parser.ps1",
        "Infra/WinGet.ps1", "Infra/RepairEngine.ps1", "App/Services.ps1", "App/Database.ps1", "App/Security.ps1",
        "UI/Handlers/BulkOperations.ps1"
    )
    $initPs = [powershell]::Create()
    $initPs.Runspace = $runspace
    $loadLines = ($runspaceModuleFiles | ForEach-Object { ". (Join-Path `$root '$_')" }) -join "`n"
    $loadScript = "param(`$root)`n$loadLines`nif (Get-Command Test-WinGetCapabilities -ErrorAction SilentlyContinue) { Test-WinGetCapabilities | Out-Null }"
    [void]$initPs.AddScript($loadScript).AddArgument($moduleRootAbsolute).Invoke()
    $initErrors = @($initPs.Streams.Error)
    $initPs.Dispose()
    if ($initErrors.Count -gt 0) {
        Write-LogMessage "Bulk runspace init reported $($initErrors.Count) error(s); first: $($initErrors[0])" -Level Warning
    }

    # Marshal apps as plain property bags. PowerShell classes are per-runspace types, so an
    # [ApplicationInfo] instance from this runspace cannot bind to the child runspace's
    # [ApplicationInfo]-typed parameters -- pass the properties the worker actually reads.
    $appBags = @($Applications | ForEach-Object { ConvertTo-BulkOperationAppBag -Application $_ })

    $runspace.SessionStateProxy.SetVariable("appsToAction", $appBags)
    $runspace.SessionStateProxy.SetVariable("OperationType", $OperationType)
    $runspace.SessionStateProxy.SetVariable("ScriptState", $Script:State)
    $runspace.SessionStateProxy.SetVariable("BulkProgress", $BulkProgress)

    $powershell = [powershell]::Create()
    $powershell.Runspace = $runspace

    [void]$powershell.AddScript({
        param($StateRef, $ProgressRef)

        $results = @{ Success = 0; Failed = 0 }
        $perAppResults = [System.Collections.Generic.List[PSObject]]::new()
        $total = @($appsToAction).Count
        $current = 0

        foreach ($app in $appsToAction) {
            if ($StateRef.CancelBulkOp) { break }
            $current++

            $progressPercent = ($current / $total) * 100
            $StateRef.BulkOperationProgress = [PSCustomObject]@{
                Current   = $current
                Total     = $total
                Percent   = $progressPercent
                AppName   = $app.Name
                Operation = $OperationType
            }

            $actionVerb = switch ($OperationType) {
                "Install" { if ($app.IsInstalled -and $app.HasUpdate) { "Upgrading" } else { "Installing" } }
                "Uninstall" { "Uninstalling" }
                default { "$OperationType" }
            }

            $ProgressRef.Current = $current
            $ProgressRef.Total = $total
            $ProgressRef.Percent = $progressPercent
            $ProgressRef.AppName = $app.Name
            $ProgressRef.Operation = $OperationType
            $ProgressRef.Phase = "Running"
            $ProgressRef.LastMessage = "$actionVerb '$($app.Name)' ($current/$total)..."

            $commandResult = Invoke-BulkApplicationItem -Application $app -OperationType $OperationType -ProgressState $ProgressRef

            if ($commandResult.Success) { $results.Success++ } else { $results.Failed++ }

            $perAppResults.Add([PSCustomObject]@{
                Name         = $app.Name
                PackageId    = $app.PackageId
                Operation    = $OperationType
                Success      = [bool]$commandResult.Success
                ExitCode     = $commandResult.ExitCode
                ErrorMessage = $commandResult.ErrorMessage
            }) | Out-Null

            $ProgressRef.Phase = if ($commandResult.Success) { "Completed" } else { "Failed" }
            $ProgressRef.LastMessage = if ($commandResult.Success) {
                "$actionVerb completed for '$($app.Name)' ($current/$total)."
            }
            else {
                "$actionVerb failed for '$($app.Name)' ($current/$total): $($commandResult.ErrorMessage)"
            }
        }

        return @{
            Results       = $results
            PerAppResults = $perAppResults.ToArray()
            Total         = $total
            Cancelled     = $StateRef.CancelBulkOp
        }
    }).AddArgument($Script:State).AddArgument($BulkProgress)

    return [PSCustomObject]@{
        PowerShell = $powershell
        Runspace   = $runspace
    }
}

# PSScriptAnalyzer false positive: IncludePinned is reserved for future use
<#
.SYNOPSIS
    Upgrades all applications with available updates.
.DESCRIPTION
    Gets all applications with pending updates, prompts for confirmation,
    runs preflight checks, then executes bulk upgrade via Start-BulkOperation.
.PARAMETER IncludePinned
    Reserved for future use to include pinned applications in upgrade.
#>
function Invoke-BulkUpgradeAllWithUpdates {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Updates)

    try {
        if ($null -eq $Updates) {
            [System.Windows.MessageBox]::Show("Unable to check for updates. Please try again.", "Update Check Failed", "OK", "Warning")
            return
        }
        if ($Updates.Count -eq 0) {
            [System.Windows.MessageBox]::Show("No updates available.", "No Updates", "OK", "Information")
            return
        }

        $confirmMsg = "A total of $($Updates.Count) package(s) have updates available.`n`nDo you want to upgrade all of them now?"
        $result = [System.Windows.MessageBox]::Show($confirmMsg, "Confirm Upgrade All", "YesNo", "Question")
        if ($result -ne "Yes") {
            Write-LogMessage "Bulk upgrade cancelled by user" -Level Info
            return
        }

        $upgradeApps = @(Get-UpgradeTargetApps -Updates $Updates -AllApplications $Script:State.AllApplications)
        if ($upgradeApps.Count -eq 0) {
            Write-LogMessage "No upgradable applications found." -Level Info
            return
        }
        $preflight = Test-DeploymentPreflight -Applications $upgradeApps -OperationType "Install"
        if (-not (Confirm-DeploymentPreflight -PreflightResult $preflight)) {
            $failureMsg = "Upgrade cannot proceed due to the following:`n`n"
            foreach ($err in $preflight.Errors) { $failureMsg += "  - $err`n" }
            [System.Windows.MessageBox]::Show($failureMsg, "Preflight Check Failed", "OK", "Warning")
            return
        }
        Start-BulkOperation -Applications $upgradeApps -OperationType "Install"
    }
    catch {
        Write-LogMessage "Error during bulk upgrade: $($_.Exception.Message)" -Level Error
        Hide-Progress
        [System.Windows.MessageBox]::Show("Bulk upgrade failed.`n`n$($_.Exception.Message)", "Error", "OK", "Error")
    }
}

function Invoke-BulkUpgradeAll {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'IncludePinned')]
    param([switch]$IncludePinned)

    try {
        $moduleRoot = Get-BackgroundModuleRootAbsolute
        $job = Start-Job -ScriptBlock {
            param($ModuleRoot)
            foreach ($module in @(
                'Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1',
                'Core/Config.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1','App/Database.ps1','App/Security.ps1'
            )) {
                . (Join-Path $ModuleRoot $module)
            }
            $updates = Get-AvailableUpdates
            return [pscustomobject]@{ Success = $null -ne $updates; Updates = $updates }
        } -ArgumentList $moduleRoot
        Register-UiBackgroundJob -Job $job -Name 'UpgradeAllCheck' | Out-Null
        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(200)
        $timer.Tag = [pscustomobject]@{ Job = $job }
        $timer.Add_Tick({
            $context = $this.Tag
            if ($context.Job.State -notin @('Completed','Failed','Stopped')) { return }
            $this.Stop()
            try {
                $payload = Receive-Job -Job $context.Job -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($payload -and $payload.Success) {
                    Invoke-BulkUpgradeAllWithUpdates -Updates $payload.Updates
                }
                else {
                    [System.Windows.MessageBox]::Show("Unable to check for updates. Please try again.", "Update Check Failed", "OK", "Warning")
                }
            }
            catch {
                Write-LogMessage "Upgrade check failed: $($_.Exception.Message)" -Level Error
            }
            finally {
                Unregister-UiBackgroundJob -Job $context.Job
                Remove-Job -Job $context.Job -Force -ErrorAction SilentlyContinue
            }
        })
        $timer.Start()
    }
    catch {
        Write-LogMessage "Unable to start upgrade check: $($_.Exception.Message)" -Level Error
    }
}
