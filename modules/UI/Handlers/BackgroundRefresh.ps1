<#
.SYNOPSIS
    Clears the application refresh cache and cached update candidates.
#>
function Clear-ApplicationRefreshCache {
    [CmdletBinding()]
    param()

    $Script:State.LastRefreshTime = [datetime]::MinValue
    $Script:State._CachedUpdateCandidates = $null
    $Script:State._FilterCacheKey = $null
    $Script:State._FilterCacheResult = $null

    if ($Script:State.BulkOperationProgress) {
        $Script:State.BulkOperationProgress = $null
    }
}

<#
.SYNOPSIS
    How long a background refresh may run before it is considered hung.
.DESCRIPTION
    The refresh job runs two winget list queries (installed apps and upgrade candidates), each allowed
    the configured WinGetList timeout. A fixed 120 s limit aborted every slow-but-healthy refresh and
    orphaned its winget.exe, so the limit follows the configured timeout: two queries plus a minute.
#>
function Get-RefreshWatchdogSeconds {
    [CmdletBinding()]
    [OutputType([System.Int32])]
    param()

    $listTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetList' -FallbackSeconds 360
    return [int][Math]::Max(120, (2 * $listTimeout) + 60)
}

<#
.SYNOPSIS
    Creates an asynchronous snapshot of all current application states.
.DESCRIPTION
    Captures the current state of all applications in the AllApplications hashtable
    into a static snapshot for use in background search operations.
#>
function New-AsyncApplicationSnapshot {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param()

    $snapshot = @{}
    $appCopy = $Script:State.GetApplicationsCopy()
    foreach ($packageId in $appCopy.Keys) {
        $app = $appCopy[$packageId]
        if (-not $app) {
            continue
        }

        $snapshot[$packageId] = [PSCustomObject]@{
            Name             = $app.Name
            PackageId        = $app.PackageId
            Category         = $app.Category
            Priority         = $app.Priority
            CurrentVersion   = $app.CurrentVersion
            AvailableVersion = $app.AvailableVersion
            DesiredVersion   = $app.DesiredVersion
            Publisher        = $app.Publisher
            Source           = $app.Source
            IsInstalled      = [bool]$app.IsInstalled
            HasUpdate        = [bool]$app.HasUpdate
            IsInMyList       = [bool]$app.IsInMyList
        }
    }

    return $snapshot
}

<#
.SYNOPSIS
    Updates local application state from bulk operation results.
.DESCRIPTION
    Applies state changes (install/uninstall) to all application references
    across search results, open documents, and the master application list.
.PARAMETER PerAppResults
    Array of operation results containing PackageId, Success, and error information.
.PARAMETER OperationType
    The type of operation performed: "Install" or "Uninstall".
#>
function Update-LocalApplicationStateFromOperationResults {
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyCollection()][array]$PerAppResults,
        [Parameter(Mandatory)][ValidateSet("Install", "Uninstall")][string]$OperationType
    )

    try {
        $successfulResults = @($PerAppResults | Where-Object { $_ -and $_.Success })
        if ($successfulResults.Count -eq 0) {
            return
        }

        $applyStateChange = {
            param(
                [Parameter(Mandatory)]$TargetApp,
                [Parameter(Mandatory)][string]$TargetOperation
            )

            switch ($TargetOperation) {
                "Install" {
                    $resolvedVersion = $TargetApp.AvailableVersion
                    if ([string]::IsNullOrWhiteSpace($resolvedVersion)) {
                        $resolvedVersion = $TargetApp.CurrentVersion
                    }
                    if ([string]::IsNullOrWhiteSpace($resolvedVersion)) {
                        $resolvedVersion = "Unknown"
                    }

                    $TargetApp.IsInstalled = $true
                    $TargetApp.HasUpdate = $false
                    $TargetApp.CurrentVersion = $resolvedVersion
                    $TargetApp.AvailableVersion = $resolvedVersion
                }
                "Uninstall" {
                    $TargetApp.IsInstalled = $false
                    $TargetApp.HasUpdate = $false
                    $TargetApp.CurrentVersion = ""
                }
            }

            if ($TargetApp.PSObject.Methods['UpdateComputedProperties']) {
                $TargetApp.UpdateComputedProperties()
            }
            elseif ($TargetApp.PSObject.Properties['StateLabel']) {
                $TargetApp.StateLabel = if ($TargetApp.HasUpdate) { "Update Available" } elseif ($TargetApp.IsInstalled) { "Installed" } else { "Available" }
            }
        }

        $stateChanged = $false
        foreach ($result in $successfulResults) {
            if ([string]::IsNullOrWhiteSpace($result.PackageId)) {
                continue
            }

            $packageId = $result.PackageId
            $targetApps = [System.Collections.Generic.List[object]]::new()

            if ($Script:State.AllApplications.ContainsKey($packageId)) {
                $targetApps.Add($Script:State.AllApplications[$packageId]) | Out-Null
            }
            else {
                $seedApp = $null
                if ($Script:State.SearchResults.ContainsKey($packageId)) {
                    $seedApp = $Script:State.SearchResults[$packageId]
                }
                else {
                    foreach ($doc in $Script:State.OpenDocuments) {
                        if ($doc -and $doc.Applications -and $doc.Applications.ContainsKey($packageId)) {
                            $seedApp = $doc.Applications[$packageId]
                            break
                        }
                    }
                }

                if ($seedApp) {
                    $masterApp = if ($seedApp.PSObject.Methods['Clone']) { $seedApp.Clone() } else { $seedApp }
                    $Script:State.AllApplications[$packageId] = $masterApp
                    $targetApps.Add($masterApp) | Out-Null
                }
            }

            if ($Script:State.SearchResults.ContainsKey($packageId)) {
                $targetApps.Add($Script:State.SearchResults[$packageId]) | Out-Null
            }

            foreach ($doc in $Script:State.OpenDocuments) {
                if ($doc -and $doc.Applications -and $doc.Applications.ContainsKey($packageId)) {
                    $targetApps.Add($doc.Applications[$packageId]) | Out-Null
                }
            }

            foreach ($targetApp in $targetApps) {
                if (-not $targetApp) {
                    continue
                }

                & $applyStateChange -TargetApp $targetApp -TargetOperation $OperationType
            }

            $stateChanged = $true
        }

        if ($stateChanged) {
            Clear-ApplicationRefreshCache
            if (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue) {
                Register-StateDirty -Domain "Applications"
            }
            Update-CachedApplicationStats
            Update-AllUIElements
        }
    }
    catch {
        Write-Debug "Failed to apply local bulk-operation state update: $($_.Exception.Message)"
    }
}

# PSScriptAnalyzer false positive: ScriptBlock variables ARE passed via -ArgumentList
<#
.SYNOPSIS
    Starts a background refresh of the application database.
.DESCRIPTION
    Launches a background job to discover installed applications and available
    updates, then merges results into the main application database.
.PARAMETER ReasonMessage
    Message to display while refresh is in progress.
.PARAMETER ShowProgressIndicator
    If specified, shows the progress UI during refresh.
.PARAMETER SuppressAlreadyInProgressMessage
    If specified, suppresses the warning when a refresh is already running.
.PARAMETER ResetUIOnComplete
    If specified, resets the UI state (filter, search, selections) after refresh completes.
#>
function Start-ApplicationDatabaseBackgroundRefresh {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseUsingScopeModifierInNewRunspaces', '')]
    param(
        [string]$ReasonMessage = "Refreshing application database in background...",
        [switch]$ShowProgressIndicator,
        [switch]$SuppressAlreadyInProgressMessage,
        [switch]$ResetUIOnComplete
    )

    $refreshJob = $null
    try {
        if ($Script:State.RefreshInProgress) {
            if (-not $SuppressAlreadyInProgressMessage) {
                Write-LogMessage "Refresh already in progress." -Level Info
            }
            return $false
        }

        Clear-ApplicationRefreshCache
        $Script:State.RefreshInProgress = $true

        if ($Script:State.GUI.StatusBar) {
            Update-UIElement -Element "StatusBar"
        }

        if ($Script:State.GUI.RefreshBtn) {
            $Script:State.GUI.RefreshBtn.IsEnabled = $false
            $Script:State.GUI.RefreshBtn.Content = (Get-LocalizedText -Key "RefreshingButton" -Fallback "Refreshing...")
        }

        if ($ShowProgressIndicator) {
            Show-Progress -Message $ReasonMessage
        }

        Write-LogMessage $ReasonMessage -Level Info

        $showDiscovered = $Script:State.ShowDiscoveredApps
        $moduleRootAbsolute = Get-BackgroundModuleRootAbsolute
        $applicationSnapshot = New-AsyncApplicationSnapshot
        $wingetCapabilitiesSnapshot = $Script:WinGetCapabilities
        $circuitBreakerSnapshot = if (Get-Command -Name Get-CircuitBreakerSnapshot -ErrorAction SilentlyContinue) { Get-CircuitBreakerSnapshot } else { $null }

        $refreshJob = Start-Job -ScriptBlock {
            param($ShowDiscoveredApps, $ModuleRootAbsolute, $ApplicationSnapshot, $WinGetCapabilitiesSnapshot, $CircuitBreakerSnapshot)
            $ErrorActionPreference = 'Stop'
            try {
                $modulesToLoad = @(
                    "Core/Types.ps1", "Core/State.ps1", "Observability/Observability.ps1",
                    "Core/Utilities.ps1", "Core/Config.ps1", "Core/CacheOptimizer.ps1",
                    "Infra/Parser.ps1", "Infra/WinGet.ps1", "Infra/CacheManager.ps1",
                    "Infra/StateStore.ps1", "Infra/DependencyResolver.ps1", "Infra/RepairEngine.ps1",
                    "App/Services.ps1", "App/Database.ps1", "App/Security.ps1"
                )
                foreach ($m in $modulesToLoad) {
                    $mPath = Join-Path $ModuleRootAbsolute $m
                    if (Test-Path $mPath) { . $mPath }
                    else { Write-Warning "Module not found: $mPath" }
                }

                if ($CircuitBreakerSnapshot -and (Get-Command -Name Sync-CircuitBreakerState -ErrorAction SilentlyContinue)) {
                    Sync-CircuitBreakerState -CircuitBreaker $CircuitBreakerSnapshot
                }

                $settings = Get-ApplicationSettings
                $Script:State.CategoryMappings = $settings.CategoryMappings
                Initialize-CategoryPatterns -CategoryMappings $settings.CategoryMappings

                if ($WinGetCapabilitiesSnapshot) {
                    $Script:WinGetCapabilities = [PSCustomObject]@{
                        Version                   = $WinGetCapabilitiesSnapshot.Version
                        SupportsSourceAgreements  = [bool]$WinGetCapabilitiesSnapshot.SupportsSourceAgreements
                        SupportsPackageAgreements = [bool]$WinGetCapabilitiesSnapshot.SupportsPackageAgreements
                    }
                }
                else {
                    Test-WinGetCapabilities | Out-Null
                }

                foreach ($entry in $ApplicationSnapshot.GetEnumerator()) {
                    $snapshot = $entry.Value
                    if (-not $snapshot -or [string]::IsNullOrWhiteSpace($snapshot.PackageId)) {
                        continue
                    }

                    $app = [ApplicationInfo]::new($snapshot.Name, $snapshot.PackageId)
                    $app.Category = if ($snapshot.Category) { $snapshot.Category } else { 'General' }
                    $app.Priority = if ($snapshot.Priority) { $snapshot.Priority } else { 'Medium' }
                    $app.CurrentVersion = if ($snapshot.CurrentVersion) { $snapshot.CurrentVersion } else { '' }
                    $app.AvailableVersion = if ($snapshot.AvailableVersion) { $snapshot.AvailableVersion } else { '' }
                    $app.DesiredVersion = if ($snapshot.DesiredVersion) { $snapshot.DesiredVersion } else { '' }
                    $app.Publisher = if ($snapshot.Publisher) { $snapshot.Publisher } else { 'Unknown' }
                    $app.Source = if ($snapshot.Source) { $snapshot.Source } else { '' }
                    $app.IsInstalled = [bool]$snapshot.IsInstalled
                    $app.HasUpdate = [bool]$snapshot.HasUpdate
                    $app.IsInMyList = [bool]$snapshot.IsInMyList
                    $app.UpdateComputedProperties()
                    $Script:State.AllApplications[$app.PackageId] = $app
                }

                $discoveredApps = @()
                $discoverySucceeded = $true
                if ($ShowDiscoveredApps) {
                    $discoveredApps = Get-InstalledApplication
                    if ($null -eq $discoveredApps) { $discoverySucceeded = $false; $discoveredApps = @() }
                }
                $updateCandidates = Get-AvailableUpdates

                return @{
                    DiscoveredApps   = $discoveredApps
                    DiscoverySucceeded = $discoverySucceeded
                    UpdateCandidates = $updateCandidates
                    CircuitBreaker = if (Get-Command -Name Get-CircuitBreakerSnapshot -ErrorAction SilentlyContinue) { Get-CircuitBreakerSnapshot } else { $null }
                    Success = $true
                }
            }
            catch {
                return @{
                    DiscoveredApps = @()
                    DiscoverySucceeded = $false
                    UpdateCandidates = @{}
                    CircuitBreaker = if (Get-Command -Name Get-CircuitBreakerSnapshot -ErrorAction SilentlyContinue) { Get-CircuitBreakerSnapshot } else { $null }
                    Success = $false
                    Error = $_.Exception.Message
                    StackTrace = $_.ScriptStackTrace
                }
            }
        } -ArgumentList $showDiscovered, $moduleRootAbsolute, $applicationSnapshot, $wingetCapabilitiesSnapshot, $circuitBreakerSnapshot
        Register-UiBackgroundJob -Job $refreshJob -Name 'ApplicationDatabaseRefresh' | Out-Null

        $refreshTimer = New-Object System.Windows.Threading.DispatcherTimer
        $refreshTimer.Interval = [TimeSpan]::FromMilliseconds(500)
        $refreshTimer.Tag = [PSCustomObject]@{
            Job                   = $refreshJob
            ShowProgressIndicator = [bool]$ShowProgressIndicator
            ResetUIOnComplete     = [bool]$ResetUIOnComplete
            StartedAtUtc          = [datetime]::UtcNow
            WatchdogSeconds       = (Get-RefreshWatchdogSeconds)
        }

        $refreshTimer.Add_Tick({
            $refreshContext = $this.Tag
            $bgJob = $refreshContext.Job
            try {
            # Watchdog: if the background job outlives its configured limit (see
            # Get-RefreshWatchdogSeconds) the winget call is hanging (no response, blocked network,
            # source outage). Without this the flag never resets and every later refresh hits the
            # "already in progress" guard until the process restarts. Force the reset so the UI stays usable.
            $elapsedSeconds = ([datetime]::UtcNow - $refreshContext.StartedAtUtc).TotalSeconds
            if ($elapsedSeconds -gt $refreshContext.WatchdogSeconds -and $bgJob.State -notin @('Completed', 'Failed')) {
                $this.Stop()
                try { Stop-Job -Job $bgJob -ErrorAction SilentlyContinue } catch {}
                Complete-RefreshBackgroundJob -Job $bgJob -ShowProgressIndicator:$refreshContext.ShowProgressIndicator
                Write-LogMessage "Refresh timed out after $([int]$elapsedSeconds)s (job state: $($bgJob.State)). Refresh flag reset." -Level Warning
                return
            }
            if ($bgJob.State -eq 'Completed' -or $bgJob.State -eq 'Failed') {
                $this.Stop()
                try {
                    if ($bgJob.State -eq 'Completed') {
                        $allJobOutput = @(Receive-Job -Job $bgJob -ErrorAction SilentlyContinue)

                        $rawResult = $null
                        foreach ($item in $allJobOutput) {
                            if ($null -eq $item) { continue }
                            if ($item -is [hashtable] -and $item.ContainsKey('DiscoveredApps')) {
                                $rawResult = $item
                                break
                            }
                            if ($item.PSObject -and $item.PSObject.Properties['DiscoveredApps']) {
                                $rawResult = $item
                                break
                            }
                            if ($item.PSObject -and $item.PSObject.Properties['Success']) {
                                $rawResult = $item
                                break
                            }
                        }

                        if ($null -ne $rawResult) {
                            if ($rawResult.PSObject.Properties['CircuitBreaker'] -and $rawResult.CircuitBreaker -and
                                (Get-Command -Name Sync-CircuitBreakerState -ErrorAction SilentlyContinue)) {
                                Sync-CircuitBreakerState -CircuitBreaker $rawResult.CircuitBreaker
                            }

                            if ($rawResult.PSObject.Properties['Success'] -and -not $rawResult.Success) {
                                Write-LogMessage "Background job failed: $($rawResult.Error)" -Level Error
                                # Write-LogMessage has no Debug level (the call used to throw here, before
                                # the "Refresh Failed" dialog could be shown).
                                Write-Debug "Stack trace: $($rawResult.StackTrace)"
                                [System.Windows.MessageBox]::Show(
                                    "Failed to refresh application database.`n`nError: $($rawResult.Error)`n`nPlease try again or check the log for details.",
                                    "Refresh Failed",
                                    "OK",
                                    "Error"
                                )
                            }
                            else {
                                $discoveredApps = @()
                                if ($rawResult -is [hashtable] -and $rawResult.ContainsKey('DiscoveredApps')) {
                                    $discoveredApps = @($rawResult['DiscoveredApps'] | Where-Object { $_ -ne $null })
                                }
                                elseif ($rawResult.PSObject.Properties['DiscoveredApps']) {
                                    $discoveredApps = @($rawResult.DiscoveredApps | Where-Object { $_ -ne $null })
                                }

                                $updateCandidates = @{}
                                if ($rawResult -is [hashtable] -and $rawResult.ContainsKey('UpdateCandidates')) {
                                    $updateCandidates = $rawResult['UpdateCandidates']
                                }
                                elseif ($rawResult.PSObject.Properties['UpdateCandidates']) {
                                    $updateCandidates = $rawResult.UpdateCandidates
                                }

                                # Default to succeeded=$true for older snapshots that omit the flag.
                                $discoverySucceeded = $true
                                if ($rawResult -is [hashtable] -and $rawResult.ContainsKey('DiscoverySucceeded')) {
                                    $discoverySucceeded = [bool]$rawResult['DiscoverySucceeded']
                                }
                                elseif ($rawResult.PSObject.Properties['DiscoverySucceeded']) {
                                    $discoverySucceeded = [bool]$rawResult.DiscoverySucceeded
                                }

                                Merge-ApplicationDatabaseResults -DiscoveredApps $discoveredApps -UpdateCandidates $updateCandidates -DiscoverySucceeded:$discoverySucceeded
                                Write-LogMessage "Application database updated successfully (Apps: $($discoveredApps.Count), Updates: $($updateCandidates.Count))." -Level Success
                            }
                        } else {
                            $outputTypes = @($allJobOutput | ForEach-Object { if ($null -eq $_) { 'null' } else { $_.GetType().FullName } }) -join ', '
                            Write-LogMessage "Refresh returned no data (job output: $($allJobOutput.Count) items; types: $outputTypes)." -Level Warning
                        }
                    } else {
                        Write-LogMessage "Background refresh failed." -Level Error
                        [System.Windows.MessageBox]::Show(
                            "Failed to refresh application database.`n`nPlease try again or check the log for details.",
                            "Refresh Failed",
                            "OK",
                            "Error"
                        )
                    }
                }
                catch {
                    $errMsg = "Error updating database: $($_.Exception.Message)"
                    Write-LogMessage $errMsg -Level Error
                    [System.Windows.MessageBox]::Show(
                        "Failed to refresh application database.`n`n$errMsg",
                        "Refresh Failed",
                        "OK",
                        "Error"
                    )
                }
                finally {
                    Complete-RefreshBackgroundJob -Job $bgJob -ShowProgressIndicator:$refreshContext.ShowProgressIndicator

                    # Reset UI state if requested (clear search box, filter, selections)
                    if ($refreshContext.ResetUIOnComplete) {
                        $Script:SearchGeneration++
                        $Script:State.CurrentFilter = "All Applications"
                        $Script:State.GUI.FilterCombo.SelectedItem = $Script:State.GUI.FilterCombo.Items | Where-Object { $_.Content -eq "All Applications" } | Select-Object -First 1
                        if ($Script:State.GUI.SearchBox) {
                            $Script:State.GUI.SearchBox.Clear()
                        }
                        $Script:State.SearchOffset = 0
                        $Script:State.LastSearchTerm = ""
                        $Script:State.SearchResults = @{}
                        Clear-AllSelections
                    }

                    try {
                        Update-UIElement -Element "All"
                    }
                    catch {
                        Write-LogMessage "Error updating UI elements: $($_.Exception.Message)" -Level Error
                    }
                }
            }
            }
            catch {
                $this.Stop()
                if ($bgJob) { Complete-RefreshBackgroundJob -Job $bgJob -ShowProgressIndicator:$refreshContext.ShowProgressIndicator }
                Write-Debug "Refresh timer tick error: $($_.Exception.Message)"
            }
        })

        $refreshTimer.Start()
        return $true
    }
    catch {
        if ($refreshJob) { Complete-RefreshBackgroundJob -Job $refreshJob -ShowProgressIndicator:$ShowProgressIndicator }
        $Script:State.RefreshInProgress = $false
        if ($Script:State.GUI.RefreshBtn) {
            $Script:State.GUI.RefreshBtn.IsEnabled = $true
            $Script:State.GUI.RefreshBtn.Content = (Get-LocalizedText -Key "RefreshButton" -Fallback "Refresh")
        }
        if ($ShowProgressIndicator) {
            Hide-Progress
        }
        Write-LogMessage "Failed to start background refresh: $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Register-UiBackgroundJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Management.Automation.Job]$Job,
        [string]$Name
    )

    if (-not [string]::IsNullOrWhiteSpace($Name)) {
        $Job.Name = $Name
    }
    if ($Script:State -and $Script:State.ActiveJobs) {
        $Script:State.ActiveJobs[$Job.Id] = $Job
    }
    return $Job
}

function Complete-RefreshBackgroundJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Management.Automation.Job]$Job,
        [switch]$ShowProgressIndicator
    )

    Unregister-UiBackgroundJob -Job $Job
    Remove-Job -Job $Job -Force -ErrorAction SilentlyContinue
    $Script:State.RefreshInProgress = $false
    if ($Script:State.GUI.RefreshBtn) {
        $Script:State.GUI.RefreshBtn.IsEnabled = $true
        $Script:State.GUI.RefreshBtn.Content = (Get-LocalizedText -Key "RefreshButton" -Fallback "Refresh")
    }
    if ($ShowProgressIndicator) { Hide-Progress }
}

function Unregister-UiBackgroundJob {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Management.Automation.Job]$Job)

    if ($Script:State -and $Script:State.ActiveJobs) {
        $Script:State.ActiveJobs.Remove($Job.Id) | Out-Null
    }
}
