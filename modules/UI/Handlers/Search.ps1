# PSScriptAnalyzer false positive: ScriptBlock variables ARE passed via -ArgumentList
<#
.SYNOPSIS
    Executes a WinGet application search operation.
.DESCRIPTION
    Runs a background search job via WinGet, displays progress,
    and updates the search results list when complete.
#>
function Invoke-SearchCommand {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseUsingScopeModifierInNewRunspaces', '')]
    param()

    try {
        $searchTerm = $Script:State.GUI.SearchBox.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($searchTerm)) {
            Write-LogMessage "Please enter a search term." -Level Warning
            return
        }

        if ($searchTerm.Length -lt 2) {
            Write-LogMessage "Search term must be at least 2 characters." -Level Warning
            return
        }

        # Add maximum search term length to prevent UI/parsing issues with very long input
        $MAX_SEARCH_LENGTH = 100
        if ($searchTerm.Length -gt $MAX_SEARCH_LENGTH) {
            Write-LogMessage "Search term is too long (maximum $MAX_SEARCH_LENGTH characters)." -Level Warning
            return
        }

        # Use a session-scoped (Local\) mutex to prevent concurrent search operations within this
        # session. A Global\ mutex is machine-wide, so on a multi-user/RDP host one user's ~90s
        # search silently blocked every other user's search button (M2).
        $searchMutexName = "Local\WinGetAppManagerSearch"
        $searchMutex = [System.Threading.Mutex]::new($false, $searchMutexName)
        $searchMutexAcquired = $false
        if (-not $searchMutex.WaitOne(0)) {
            $searchMutex.Dispose()
            Write-Debug "Search already in progress, ignoring duplicate request."
            return
        }
        $searchMutexAcquired = $true
        $Script:SearchGeneration++

        # Atomically check and update search state
        if ($Script:State.LastSearchTerm -ne $searchTerm) {
            $Script:State.SearchOffset = 0
            $Script:State.LastSearchTerm = $searchTerm
        }

        # Prevent overlapping search operations
        $Script:State.GUI.SearchBtn.IsEnabled = $false
        $Script:State.GUI.SearchBox.IsEnabled = $false

        Show-Progress
        Write-LogMessage "Searching for '$searchTerm'..." -Level Info

        # Run search on background thread to avoid freezing UI (WinGet search can take 90s)
        $searchOffset = $Script:State.SearchOffset
        $searchPageSize = $Script:State.SearchPageSize
        $moduleRootAbsolute = Get-BackgroundModuleRootAbsolute
        $appSnapshot = New-AsyncApplicationSnapshot
        $wingetCapabilitiesSnapshot = $Script:WinGetCapabilities
        $circuitBreakerSnapshot = if (Get-Command -Name Get-CircuitBreakerSnapshot -ErrorAction SilentlyContinue) { Get-CircuitBreakerSnapshot } else { $null }

        $job = Start-Job -ScriptBlock {
            param($Term, $Offset, $MaxResults, $ModuleRootAbsolute, $ApplicationSnapshot, $WinGetCapabilitiesSnapshot, $CircuitBreakerSnapshot)
            # Dot-source required modules in job context
            $modulesToLoad = @(
                "Core/Types.ps1", "Core/State.ps1", "Observability/Observability.ps1",
                "Core/Utilities.ps1", "Core/Config.ps1", "Core/CacheOptimizer.ps1",
                "Infra/Parser.ps1", "Infra/WinGet.ps1", "Infra/CacheManager.ps1",
                "Infra/StateStore.ps1", "Infra/DependencyResolver.ps1", "Infra/RepairEngine.ps1",
                "App/Services.ps1", "App/Security.ps1"
            )
            foreach ($m in $modulesToLoad) {
                $mPath = Join-Path $ModuleRootAbsolute $m
                if (Test-Path $mPath) { . $mPath }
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
            if ($ApplicationSnapshot) {
                $Script:State.AllApplications = $ApplicationSnapshot
            }

            [PSCustomObject]@{
                SearchResults = @(Search-WinGetApplications -SearchTerm $Term -Offset $Offset -MaxResults $MaxResults)
                CircuitBreaker = if (Get-Command -Name Get-CircuitBreakerSnapshot -ErrorAction SilentlyContinue) { Get-CircuitBreakerSnapshot } else { $null }
                Success = $true
            }
        } -ArgumentList $searchTerm, $searchOffset, $searchPageSize, $moduleRootAbsolute, $appSnapshot, $wingetCapabilitiesSnapshot, $circuitBreakerSnapshot
        Register-UiBackgroundJob -Job $job -Name 'ApplicationSearch' | Out-Null

        # Update tab header immediately to show "Searching..." state
        $searchTab = $Script:State.GUI.MainTabControl.Items | Where-Object {
            $_.Content -eq $Script:State.GUI.SearchResultsList
        }
        if ($searchTab) {
            $searchTab.Header = "Searching for '$searchTerm'..."
        }

        # Poll via DispatcherTimer -- keeps UI responsive
        $searchTimer = New-Object System.Windows.Threading.DispatcherTimer
        $searchTimer.Interval = [TimeSpan]::FromMilliseconds(200)
        $searchTimer.Tag = [PSCustomObject]@{
            Job = $job
            Mutex = $searchMutex
            MutexAcquired = $searchMutexAcquired
            SearchTerm = $searchTerm
            Generation = $Script:SearchGeneration
        }

        $searchTimer.Add_Tick({
            $searchState = $this.Tag
            $searchTerm = $searchState.SearchTerm
            $bgJob = $searchState.Job
            if ($bgJob.State -eq 'Completed' -or $bgJob.State -eq 'Failed') {
                $this.Stop()
                if ($searchState.Generation -ne $Script:SearchGeneration) {
                    Unregister-UiBackgroundJob -Job $bgJob
                    Remove-Job -Job $bgJob -Force -ErrorAction SilentlyContinue
                    if ($searchState.MutexAcquired -and $searchState.Mutex) {
                        try { $searchState.Mutex.ReleaseMutex() | Out-Null } catch { Write-Debug "Search mutex release failed: $($_.Exception.Message)" }
                        $searchState.Mutex.Dispose()
                    }
                    Hide-Progress
                    if ($Script:State.GUI.SearchBtn) { $Script:State.GUI.SearchBtn.IsEnabled = $true }
                    if ($Script:State.GUI.SearchBox) { $Script:State.GUI.SearchBox.IsEnabled = $true }
                    return
                }

                try {
                    if ($bgJob.State -eq 'Completed') {
# Properly capture errors from background job
                        $jobErrors = $null
                        $jobOutput = @(Receive-Job -Job $bgJob -ErrorVariable jobErrors -WarningAction SilentlyContinue)
                        if ($jobErrors -and $jobErrors.Count -gt 0) {
                            $errorSummary = ($jobErrors | ForEach-Object { $_.ToString() }) -join "; "
                            Write-LogMessage "Search completed with warnings: $errorSummary" -Level Warning
                        }

                        $payload = $null
                        foreach ($item in $jobOutput) {
                            if ($item -and $item.PSObject.Properties['SearchResults']) {
                                $payload = $item
                                break
                            }
                        }

                        if ($payload) {
                            if ($payload.PSObject.Properties['CircuitBreaker'] -and $payload.CircuitBreaker -and
                                (Get-Command -Name Sync-CircuitBreakerState -ErrorAction SilentlyContinue)) {
                                Sync-CircuitBreakerState -CircuitBreaker $payload.CircuitBreaker
                            }
                            $searchResults = @($payload.SearchResults)
                        }
                        else {
                            $searchResults = $jobOutput
                        }

                        # Rows come back from Start-Job as Deserialized.ApplicationInfo bags; rebuild live
                        # objects so Install/Uninstall/Details/Download can bind them.
                        $localResults = @{}
                        foreach ($row in $searchResults) {
                            $app = ConvertTo-LiveApplicationInfo -InputObject $row
                            if ($app) {
                                $localResults[$app.PackageId] = $app
                            }
                        }
                        $Script:State.SearchResults = $localResults

                        $searchTab = $Script:State.GUI.MainTabControl.Items | Where-Object {
                            $_.Content -eq $Script:State.GUI.SearchResultsList
                        }
                        if ($searchTab) {
                            $searchTab.Header = Get-LocalizedFormattedText -Key "SearchResultsFormat" -Arguments @($searchTerm, $localResults.Count) -Fallback "Results: '{0}' ({1})"
                            $Script:State.GUI.MainTabControl.SelectedItem = $searchTab
                        }

                        Update-AllUIElements
                        if ($localResults.Count -eq 0) {
                            Write-LogMessage "No applications found matching '$searchTerm'." -Level Info
                            # Show visible empty state message in the search tab
                            if ($searchTab) {
                                $searchTab.Header = "No results for '$searchTerm'"
                            }
                            # Also show in status bar for visibility
                            if ($Script:State.GUI.StatusMessage) {
                                $Script:State.GUI.StatusMessage.Text = "No applications found matching '$searchTerm'. Try a different search term."
                            }
                        } else {
                            Write-LogMessage "Found $($localResults.Count) results." -Level Success
                        }
                    } else {
                        # Capture actual error output from failed job
                        $errOutput = ""
                        try {
                            $errOutput = ($bgJob | Receive-Job -ErrorAction SilentlyContinue 2>&1 | Out-String)
                        } catch { $errOutput = "Unknown error" }
                        $errMsg = if ([string]::IsNullOrWhiteSpace($errOutput)) { "Search operation failed" } else { $errOutput }
                        Write-LogMessage "Search failed: $errMsg" -Level Error
                        [System.Windows.MessageBox]::Show(
                            "Search failed:`n$errMsg`n`nPlease try again or check the log for details.",
                            "Search Error",
                            "OK",
                            "Error"
                        )
                    }
                }
                catch {
                    Write-LogMessage "Search command error: $($_.Exception.Message)" -Level Error
                }
                finally {
                    Unregister-UiBackgroundJob -Job $bgJob
                    Remove-Job -Job $bgJob -Force -ErrorAction SilentlyContinue
                    if ($searchState.MutexAcquired -and $searchState.Mutex) {
                        try { $searchState.Mutex.ReleaseMutex() | Out-Null } catch { Write-Debug "Search mutex release failed: $($_.Exception.Message)" }
                        $searchState.Mutex.Dispose()
                    }
                    Hide-Progress
                    $Script:State.GUI.SearchBtn.IsEnabled = $true
                    $Script:State.GUI.SearchBox.IsEnabled = $true
                    $null = $Script:State.GUI.SearchBox.Focus()
                }
            }
        })

        $searchTimer.Start()
    }
    catch {
        Write-LogMessage "Search command error: $($_.Exception.Message)" -Level Error
        if ($searchMutexAcquired -and $searchMutex) {
            try { $searchMutex.ReleaseMutex() | Out-Null } catch { Write-Debug "Search mutex release failed: $($_.Exception.Message)" }
            $searchMutex.Dispose()
        }

        # Restore search tab header on error so it doesn't remain stuck on "Searching..."
        $searchTab = $Script:State.GUI.MainTabControl.Items | Where-Object {
            $_.Content -eq $Script:State.GUI.SearchResultsList
        }
        if ($searchTab -and $searchTab.Header -match "^Searching for") {
            $searchTab.Header = Get-LocalizedText -Key "SearchTab" -Fallback "Search Results"
        }

        Hide-Progress
        $Script:State.GUI.SearchBtn.IsEnabled = $true
        $Script:State.GUI.SearchBox.IsEnabled = $true
    }

}

<#
.SYNOPSIS
    Resets the view to default state.
.DESCRIPTION
    Clears the search box, resets filters to "All Applications",
    clears selections, and returns to the first tab.
#>
function Invoke-ResetView {
    [CmdletBinding()]
    param()

    Write-Debug "Resetting view to default state."

    $Script:State.CurrentFilter = "All Applications"
    $Script:State.GUI.FilterCombo.SelectedItem = $Script:State.GUI.FilterCombo.Items | Where-Object { $_.Content -eq "All Applications" } | Select-Object -First 1
    $Script:State.GUI.MainTabControl.SelectedIndex = 0

    if ($Script:State.GUI.SearchBox) {
        $Script:State.GUI.SearchBox.Clear()
    }

    $Script:State.SearchOffset = 0
    $Script:State.LastSearchTerm = ""
    $Script:State.SearchResults = @{}

    # Clear the search results list and reset the tab header
    if ($Script:State.GUI.SearchResultsList) {
        Update-UIElement -Element "ListView" -ListView $Script:State.GUI.SearchResultsList -Apps @()
        $searchTab = $Script:State.GUI.MainTabControl.Items | Where-Object {
            $_.Content -eq $Script:State.GUI.SearchResultsList
        }
        if ($searchTab) { $searchTab.Header = (Get-LocalizedText -Key "SearchTab" -Fallback "Search Results") }
    }

    Clear-AllSelections
    Update-AllUIElements

    Write-LogMessage "View reset to defaults." -Level Success

}
