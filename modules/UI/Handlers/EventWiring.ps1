<#
.SYNOPSIS
    Registers all UI event handlers for the main window.
.DESCRIPTION
    Sets up event handlers for tab selection changes, filter changes,
    and delegates to Register-ButtonHandlers and Register-SearchHandlers.
#>
function Register-EventHandlers {
    [CmdletBinding()]
    param()

    try {
        if (-not $Script:State.GUI.Window) { throw "Main window is not available for registering events." }
        Write-Debug "Registering all UI event handlers."



        Register-ButtonHandlers
        Register-SearchHandlers

        $Script:State.GUI.MainTabControl.Add_SelectionChanged({
                if ($_.OriginalSource -ne $this) {
                    return
                }

                # Refresh ListView on tab switch and re-apply sort state.
                $selectedTab = $this.SelectedItem
                if ($selectedTab -and $selectedTab.Content) {
                    $listView = $selectedTab.Content
                    if ($listView -is [System.Windows.Controls.ListView] -and $listView.ItemsSource) {
                        # Refresh to pick up any data changes that happened while tab was hidden
                        $listView.Items.Refresh()

                        # Re-apply sort after Refresh() -- SortDescriptions are preserved on
                        # the CollectionView but we call Refresh() explicitly to be safe
                        $sortKey = Get-ListViewSortStateKey -ListView $listView
                        $sortState = $Script:State.ViewSortState[$sortKey]
                        if ($sortState -and $sortState.LastSortedBy) {
                            $collectionView = [System.Windows.Data.CollectionViewSource]::GetDefaultView($listView.ItemsSource)
                            if ($collectionView) {
                                $collectionView.SortDescriptions.Clear()
                                $collectionView.SortDescriptions.Add(
                                    [System.ComponentModel.SortDescription]::new(
                                        $sortState.LastSortedBy,
                                        $sortState.LastDirection
                                    )
                                ) | Out-Null
                                $collectionView.Refresh()
                            }
                        }
                    }
                }

                Update-UIElement -Element "StatusBar"
                Update-UIElement -Element "Selection"
                Update-UIElement -Element "InstallButton"
            })

        $Script:State.GUI.FilterCombo.Add_SelectionChanged({
                $newFilter = $this.SelectedItem.Content.ToString()
                if ($Script:State.CurrentFilter -ne $newFilter) {
                    $Script:State.CurrentFilter = $newFilter
                    Update-AllUIElements
                }
            })

        Write-LogMessage "Event handlers registered successfully." -Level Success
    }
    catch {
        Write-LogMessage "Failed to register event handlers: $($_.Exception.Message)" -Level Error -ShowPopup $true
        throw
    }

}

function Start-ApplicationImport {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FilePath)

    $job = $null
    $timer = $null
    try {
        $packageCount = Get-WinGetImportPackageCount -FilePath $FilePath
        if ($packageCount -le 0) {
            [System.Windows.MessageBox]::Show("The selected file contains no packages to import.", "Nothing to Import", "OK", "Information")
            return
        }
        $confirm = [System.Windows.MessageBox]::Show(
            "Import and install $packageCount package(s) from:`n$FilePath`n`nContinue?",
            "Confirm Package Import", "YesNo", "Warning")
        if ($confirm -ne "Yes") { return }

        Show-Progress -Message "Importing $packageCount package(s)..."
        $moduleRoot = Get-BackgroundModuleRootAbsolute
        $job = Start-Job -ScriptBlock {
            param($ModuleRoot, $ImportPath, $PinRegistry)
            foreach ($module in @(
                'Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1',
                'Infra/Parser.ps1','Infra/WinGet.ps1','App/Security.ps1','App/Services.ps1'
            )) {
                . (Join-Path $ModuleRoot $module)
            }
            # Fresh process: without this the import preflight would run against the built-in
            # default policy and an empty pin registry instead of the configured ones.
            Initialize-BackgroundJobDeploymentContext -PinRegistry $PinRegistry
            return Import-WinGetPackages -FilePath $ImportPath
        } -ArgumentList $moduleRoot, $FilePath, (Get-PinRegistrySnapshot)
        Register-UiBackgroundJob -Job $job -Name 'ApplicationImport' | Out-Null

        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(200)
        $timer.Tag = [PSCustomObject]@{ Job = $job; FilePath = $FilePath; PackageCount = $packageCount }
        $timer.Add_Tick({
            $context = $this.Tag
            if ($context.Job.State -notin @('Completed','Failed','Stopped')) { return }
            $this.Stop()
            try {
                $result = Receive-Job -Job $context.Job -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($result -and $result.Success) {
                    [System.Windows.MessageBox]::Show("Import completed successfully.`n`nFile: $($context.FilePath)", "Import Complete", "OK", "Information")
                    [void](Start-ApplicationDatabaseBackgroundRefresh -ReasonMessage "Refreshing application database after import..." -ShowProgressIndicator)
                }
                else {
                    $message = if ($result -and $result.ErrorMessage) { $result.ErrorMessage } else { 'Import failed.' }
                    [System.Windows.MessageBox]::Show("Import failed:`n$message", "Import Error", "OK", "Error")
                }
            }
            catch {
                Write-LogMessage "Import failed: $($_.Exception.Message)" -Level Error
            }
            finally {
                Unregister-UiBackgroundJob -Job $context.Job
                Remove-Job -Job $context.Job -Force -ErrorAction SilentlyContinue
                Hide-Progress
            }
        })
        $timer.Start()
    }
    catch {
        if ($job) {
            try { Stop-Job -Job $job -ErrorAction SilentlyContinue; Remove-Job -Job $job -Force -ErrorAction SilentlyContinue } catch {}
        }
        if ($timer) { try { $timer.Stop() } catch {} }
        Hide-Progress
        Write-LogMessage "Unable to start import: $($_.Exception.Message)" -Level Error
    }
}

<#
.SYNOPSIS
    Registers click and interaction handlers for all UI buttons.
.DESCRIPTION
    Binds event handlers to buttons for list management, refresh,
    install/update operations, settings, and dialogs.
#>
function Register-ButtonHandlers {
    [CmdletBinding()]
    param()

    $Script:State.GUI.NewListBtn.Add_Click({ New-MyApplicationsList })
    $Script:State.GUI.OpenListBtn.Add_Click({ Open-MyApplicationsListFromFile })
    $Script:State.GUI.SaveListBtn.Add_Click({ Save-MyApplicationsList | Out-Null })
    $Script:State.GUI.ExportScriptBtn.Add_Click({ Export-DeploymentScript | Out-Null })
    $Script:State.GUI.ExportInstalledBtn.Add_Click({ Show-ExportInstalledAppsDialog })

    $Script:State.GUI.ImportBtn.Add_Click({
        $dialog = New-Object Microsoft.Win32.OpenFileDialog -Property @{
            Filter = "Winget Export Files (*.json)|*.json|All Files (*.*)|*.*"
            Title = "Import Packages from Winget Export"
        }
        if ($dialog.ShowDialog()) {
            Start-ApplicationImport -FilePath $dialog.FileName
        }
    })

    $Script:State.GUI.InstallSelectedBtn.Add_Click({
            $selectedApps = Get-CheckboxSelectedApps -ViewType "Current"
            if ($selectedApps.Count -eq 0) {
                Write-LogMessage "No applications selected for installation/update." -Level Warning
                return
            }

            $appsToAction = @($selectedApps | Where-Object { -not $_.IsInstalled -or $_.HasUpdate })

            if ($appsToAction.Count -eq 0) {
                Write-LogMessage "Selected applications are already installed and up-to-date." -Level Info
                return
            }

            # Count-based confirmation for larger batches, matching Invoke-BulkUpgradeAll and the
            # uninstall path. Prevents an accidental click from installing many packages at once.
            if ($appsToAction.Count -gt 5) {
                $confirm = [System.Windows.MessageBox]::Show(
                    "You are about to install/update $($appsToAction.Count) application(s).`n`nDo you want to continue?",
                    "Confirm Bulk Install",
                    "YesNo",
                    "Question"
                )
                if ($confirm -ne "Yes") {
                    Write-LogMessage "Bulk install cancelled by user." -Level Info
                    return
                }
            }

            Start-BulkOperation -Applications $appsToAction -OperationType "Install"
        })

    $Script:State.GUI.RefreshBtn.Add_Click({
        [void](Start-ApplicationDatabaseBackgroundRefresh -ShowProgressIndicator -ResetUIOnComplete)
    })
    $Script:State.GUI.RetryFailedBtn.Add_Click({
            $failedApps = @($Script:State.LastBulkFailedApplications | Where-Object { $_ })
            if ($failedApps.Count -eq 0) {
                Write-LogMessage "No failed applications are available to retry." -Level Info
                $Script:State.GUI.RetryFailedBtn.Visibility = "Collapsed"
                return
            }

            $opType = "Install"
            if ($Script:State.LastBulkOperationReport -and $Script:State.LastBulkOperationReport.OperationType) {
                $opType = $Script:State.LastBulkOperationReport.OperationType
            }

            Write-LogMessage "Retrying $($failedApps.Count) failed $opType operation(s)..." -Level Info
            $Script:State.GUI.RetryFailedBtn.Visibility = "Collapsed"
            Start-BulkOperation -Applications $failedApps -OperationType $opType
        })
    $Script:State.GUI.SettingsBtn.Add_Click({ Show-SettingsWindow })
    $Script:State.GUI.ToolsBtn.Add_Click({ Show-WinGetToolsWindow })
    $Script:State.GUI.CacheBtn.Add_Click({ Show-CacheDialog })

    $Script:State.GUI.UpdatesBtn.Add_Click({
            if ($Script:State.GUI.FilterCombo.SelectedItem.Content -eq "Updates Available") {
                $Script:State.GUI.FilterCombo.SelectedItem = $Script:State.GUI.FilterCombo.Items | Where-Object { $_.Content -eq "All Applications" } | Select-Object -First 1
            }
            else {
                $Script:State.GUI.FilterCombo.SelectedItem = $Script:State.GUI.FilterCombo.Items | Where-Object { $_.Content -eq "Updates Available" } | Select-Object -First 1
            }
        })

    # The tier-0 accent pill mirrors the Updates filter toggle (hero treatment).
    if ($Script:State.GUI.UpdatesPillBtn) {
        $Script:State.GUI.UpdatesPillBtn.Add_Click({
                if ($Script:State.GUI.FilterCombo.SelectedItem.Content -eq "Updates Available") {
                    $Script:State.GUI.FilterCombo.SelectedItem = $Script:State.GUI.FilterCombo.Items | Where-Object { $_.Content -eq "All Applications" } | Select-Object -First 1
                }
                else {
                    $Script:State.GUI.FilterCombo.SelectedItem = $Script:State.GUI.FilterCombo.Items | Where-Object { $_.Content -eq "Updates Available" } | Select-Object -First 1
                }
            })
    }

    $Script:State.GUI.UpgradeAllBtn.Add_Click({ Invoke-BulkUpgradeAll })

    $Script:State.GUI.ShortcutsBtn.Add_Click({ Show-KeyboardShortcutsDialog })

    # Register global keyboard shortcuts. These mirror the actions advertised in the
    # Keyboard Shortcuts dialog (Show-KeyboardShortcutsDialog) so the advertised shortcuts
    # actually work. Previously only F1 was wired, so Ctrl+N/O/S, F5 and Delete were "phantom"
    # shortcuts that did nothing.
    $Script:State.GUI.Window.Add_KeyDown({
        $ctrl = ($_.KeyboardDevice.Modifiers -band [System.Windows.Input.ModifierKeys]::Control) -ne 0

        if ($_.Key -eq "F1") {
            Show-KeyboardShortcutsDialog
            $_.Handled = $true
        }
        elseif ($_.Key -eq "F5") {
            [void](Start-ApplicationDatabaseBackgroundRefresh -ShowProgressIndicator -ResetUIOnComplete)
            $_.Handled = $true
        }
        elseif ($ctrl -and $_.Key -eq "N") {
            New-MyApplicationsList
            $_.Handled = $true
        }
        elseif ($ctrl -and $_.Key -eq "O") {
            Open-MyApplicationsListFromFile
            $_.Handled = $true
        }
        elseif ($ctrl -and $_.Key -eq "S") {
            # Mirror the Save List button, including its enabled-state guard
            # (Save is only meaningful when a document/list tab is active).
            if ($Script:State.GUI.SaveListBtn.IsEnabled) {
                Save-MyApplicationsList | Out-Null
            }
            $_.Handled = $true
        }
        elseif ($_.Key -eq "Delete") {
            # Remove checkbox-selected apps from the active list. Guard against (a) the user
            # editing text (let Delete behave normally there) and (b) non-list tabs, using the
            # Save button's enabled state as the "a list tab is active" signal.
            $focused = [System.Windows.Input.Keyboard]::FocusedElement
            $inEditableText = ($focused -is [System.Windows.Controls.TextBox])
            if (-not $inEditableText -and $Script:State.GUI.SaveListBtn.IsEnabled) {
                $selectedApps = @(Get-CheckboxSelectedApps -ViewType "Current")
                if ($selectedApps.Count -gt 0) {
                    Remove-FromMyList -Applications $selectedApps
                    $_.Handled = $true
                }
            }
        }
    })

}

<#
.SYNOPSIS
    Registers event handlers for the search box and search button.
.DESCRIPTION
    Sets up GotFocus, LostFocus, KeyDown handlers on the search box
    and a Click handler on the search button.
#>
function Register-SearchHandlers {
    [CmdletBinding()]
    param()

    $searchBox = $Script:State.GUI.SearchBox

    $searchBox.Add_GotFocus({
            $this.Tag = "has-focus"
        })

    $searchBox.Add_LostFocus({
            $this.Tag = $null
            if ([string]::IsNullOrEmpty($this.Text)) {
                $this.Text = ""
            }
        })

    $searchBox.Add_KeyDown({
            if ($_.Key -eq "Return") {
                Invoke-SearchCommand
                $_.Handled = $true
            }
        })

    $Script:State.GUI.SearchBtn.Add_Click({ Invoke-SearchCommand })

}
