<#
.SYNOPSIS
    Shows the progress indicator in the status bar.
.DESCRIPTION
    Displays the progress bar, optional cancel button, and status message
    in the GUI status bar via the UI thread dispatcher.
.PARAMETER WithCancel
    If specified, shows a cancel button in the progress bar.
.PARAMETER Message
    The status message to display below the progress bar.
#>
function Show-Progress {
    [CmdletBinding()]
    param(
        [switch]$WithCancel,
        [string]$Message
    )

    if (-not $Script:State.GUI.ProgressBar -or -not $Script:State.GUI.ProgressBar.Dispatcher) { return }

    $invokeState = [PSCustomObject]@{
        ShowCancel    = [bool]$WithCancel
        StatusMessage = $Message
    }

    try {
        $callback = [Action[object]]{
            param($State)
            $Script:State.GUI.ProgressBar.Visibility = "Visible"
            $Script:State.GUI.ProgressBar.IsIndeterminate = $true
            $Script:State.GUI.ProgressBar.Value = 0

            if ($Script:State.GUI.CancelButton) {
                if ($State.ShowCancel) {
                    $Script:State.GUI.CancelButton.Visibility = "Visible"
                    $Script:State.GUI.CancelButton.Content = "Cancel"
                    $Script:State.GUI.CancelButton.IsEnabled = $true
                }
                else {
                    $Script:State.GUI.CancelButton.Visibility = "Collapsed"
                }
            }

            if (-not [string]::IsNullOrWhiteSpace($State.StatusMessage) -and $Script:State.GUI.StatusMessage) {
                $Script:State.GUI.StatusMessage.Text = $State.StatusMessage
            }

            if ($Script:State.GUI.OperationDetail) {
                $Script:State.GUI.OperationDetail.Visibility = "Visible"
                $Script:State.GUI.OperationDetail.Text = "Starting operation..."
            }

            Write-Debug "Progress indicator shown."
        }
        $Script:State.GUI.ProgressBar.Dispatcher.BeginInvoke($callback, @($invokeState)) | Out-Null
    }
    catch {
        Write-Debug "Progress bar dispatcher failed: $($_.Exception.Message)"
    }
}

<#
.SYNOPSIS
    Hides the progress indicator in the status bar.
.DESCRIPTION
    Collapses the progress bar and cancel button, resets the progress value
    to a determinate idle state, and clears any operation detail text.
#>
function Hide-Progress {
    [CmdletBinding()]
    param()

    if (-not $Script:State.GUI.ProgressBar -or -not $Script:State.GUI.ProgressBar.Dispatcher) { return }

    try {
        $Script:State.GUI.ProgressBar.Dispatcher.BeginInvoke([Action]{
            $Script:State.GUI.ProgressBar.Visibility = "Collapsed"
            $Script:State.GUI.ProgressBar.IsIndeterminate = $false
            $Script:State.GUI.ProgressBar.Value = 0

            if ($Script:State.GUI.CancelButton) {
                $Script:State.GUI.CancelButton.Visibility = "Collapsed"
            }

            if ($Script:State.GUI.OperationDetail) {
                $Script:State.GUI.OperationDetail.Text = ""
                $Script:State.GUI.OperationDetail.Visibility = "Collapsed"
            }

            Write-Debug "Progress indicator hidden."
        }) | Out-Null
    }
    catch {
        Write-Debug "Progress bar dispatcher failed: $($_.Exception.Message)"
    }
}

<#
.SYNOPSIS
    Gets the applications currently selected via checkboxes.
.DESCRIPTION
    Returns all applications that have their IsSelected checkbox property enabled.
    The source ListView is determined by the ViewType parameter.
.PARAMETER ViewType
    Specifies which view to get selections from: Current (active tab), Installed, or Search.
#>
function Get-CheckboxSelectedApps {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param([ValidateSet("Current", "Installed", "Search")][string]$ViewType = "Current")

try {
    $listView = $null
    if ($ViewType -eq "Current") {
        $selectedTab = $Script:State.GUI.MainTabControl.SelectedItem
        if ($selectedTab) {
            if ($selectedTab.Tag -and $selectedTab.Tag.GetType().Name -eq 'UserListDocument') {
                $listView = $selectedTab.Tag.ListView
            } else {
                $listView = $selectedTab.Content
            }
        }
    } else {
        switch ($ViewType) {
            "Installed" { $listView = $Script:State.GUI.ApplicationsList }
            "Search"    { $listView = $Script:State.GUI.SearchResultsList }
        }
    }

    if ($listView -and $listView.ItemsSource) {
        return @($listView.ItemsSource | Where-Object { $_.IsSelected })
    }
    return @()
}
catch {
    Write-LogMessage "Error getting checkbox-selected apps: $($_.Exception.Message)" -Level Error
    return @()
}

}

<#
.SYNOPSIS
    Gets the Select All header checkbox from a ListView.
.DESCRIPTION
    Returns the CheckBox control in the first column header of a GridView-based
    ListView that implements the select all/deselect all functionality.
.PARAMETER ListView
    The ListView control to inspect.
#>
function Get-ListViewSelectAllHeaderCheckBox {
[CmdletBinding()]
param([System.Windows.Controls.ListView]$ListView)

if (-not $ListView -or -not $ListView.View) {
    return $null
}

$gridView = $ListView.View -as [System.Windows.Controls.GridView]
if (-not $gridView -or $gridView.Columns.Count -eq 0) {
    return $null
}

$header = $gridView.Columns[0].Header
if ($header -is [System.Windows.Controls.CheckBox]) {
    return $header
}

return $null

}

<#
.SYNOPSIS
    Synchronizes the Select All header checkbox state with list item selections.
.DESCRIPTION
    Updates the tri-state header checkbox (Checked, Unchecked, Indeterminate)
    based on how many items in the ListView are currently selected.
.PARAMETER ListView
    The ListView whose header checkbox state to update.
#>
function Update-ListViewSelectAllHeaderState {
[CmdletBinding()]
param([System.Windows.Controls.ListView]$ListView)

try {
    $headerCheckBox = Get-ListViewSelectAllHeaderCheckBox -ListView $ListView
    if (-not $headerCheckBox) {
        return
    }

    $items = @()
    if ($ListView -and $ListView.ItemsSource) {
        $items = @($ListView.ItemsSource)
    }

    if ($items.Count -eq 0) {
        $headerCheckBox.IsChecked = $false
        return
    }

    $selectedCount = @($items | Where-Object { $_.IsSelected }).Count
    if ($selectedCount -eq 0) {
        $headerCheckBox.IsChecked = $false
    }
    elseif ($selectedCount -eq $items.Count) {
        $headerCheckBox.IsChecked = $true
    }
    else {
        $headerCheckBox.IsChecked = $null
    }

    # Reflect the selection count in the accessible name so screen readers announce the
    # tri-state change; a bare IsChecked update is not surfaced as a name to assistive tech.
    [System.Windows.Automation.AutomationProperties]::SetName(
        $headerCheckBox, "Select all rows ($selectedCount of $($items.Count) selected)")
}
catch {
    Write-Debug "Unable to synchronize Select All header state: $($_.Exception.Message)"
}

}

<#
.SYNOPSIS
    Sets the checkbox selection state for all items in a ListView.
.DESCRIPTION
    Marks all applications in the ListView as selected or unselected and
    optionally refreshes the UI elements to reflect the new selection state.
.PARAMETER ListView
    The ListView whose checkbox states to modify.
.PARAMETER IsSelected
    The boolean state to set on all item checkboxes.
.PARAMETER SkipUiRefresh
    If specified, skips the UI element refresh after changing selections.
#>
function Set-ListViewCheckboxSelection {
[CmdletBinding()]
param(
[Parameter(Mandatory)][System.Windows.Controls.ListView]$ListView,
[Parameter(Mandatory)][bool]$IsSelected,
[switch]$SkipUiRefresh
)

try {
    if (-not $ListView -or -not $ListView.ItemsSource) {
        return
    }

    foreach ($item in $ListView.ItemsSource) {
        $item.IsSelected = $IsSelected
    }

    $ListView.Items.Refresh()
    Update-ListViewSelectAllHeaderState -ListView $ListView

    if (-not $SkipUiRefresh) {
        Update-UIElement -Element "Selection"
        Update-UIElement -Element "InstallButton"
    }
}
catch {
    Write-Debug "Failed to set list view checkbox state: $($_.Exception.Message)"
}

}

<#
.SYNOPSIS
    Clears all checkbox selections across all ListViews.
.DESCRIPTION
    Iterates through all open ListViews (Applications, Search Results, and document tabs)
    and deselects all checked items.
#>
function Clear-AllSelections {
[CmdletBinding()]
param()

try {
    Write-Debug "Clearing all checkbox selections."
    $allListViews = @(
        $Script:State.GUI.ApplicationsList,
        $Script:State.GUI.SearchResultsList
    ) + ($Script:State.OpenDocuments | ForEach-Object { $_.ListView })

    foreach ($listView in $allListViews) {
        if ($listView -and $listView.ItemsSource) {
            try {
                Set-ListViewCheckboxSelection -ListView $listView -IsSelected $false -SkipUiRefresh
            }
            catch { Write-Debug "Error clearing selections in a list view: $($_.Exception.Message)" }
        }
    }
    Update-UIElement -Element "Selection"
}
catch {
    Write-LogMessage "Error clearing all selections: $($_.Exception.Message)" -Level Error
}

}

<#
.SYNOPSIS
    Updates a specific UI element to reflect current application state.
.DESCRIPTION
    Refreshes various GUI components including ListViews, status bar counts,
    selection labels, and install button state based on the current application data.
.PARAMETER Element
    The element to update: All, ListView, StatusBar, Selection, or InstallButton.
.PARAMETER ListView
    Optional specific ListView to update (used with ListView element).
.PARAMETER Apps
    Optional array of applications to display (used with ListView element).
#>
function Update-UIElement {
[CmdletBinding()]
param(
[Parameter(Mandatory)]
[ValidateSet("All", "ListView", "StatusBar", "Selection", "InstallButton")]
[string]$Element,
[System.Windows.Controls.ListView]$ListView,
[array]$Apps
)

if (-not $Script:State.GUI.Window) { return }

try {
    switch ($Element) {
        "All" {
            Update-UIElement -Element "ListView" -ListView $Script:State.GUI.ApplicationsList -Apps (Get-FilteredApplications)

            foreach ($doc in $Script:State.OpenDocuments) {
                if ($doc -and $doc.ListView) {
                    $sortedApps = @($doc.Applications.Values | Sort-Object Name)
                    Update-UIElement -Element "ListView" -ListView $doc.ListView -Apps $sortedApps
                }
            }

            if ($Script:State.GUI.SearchResultsList) {
                $searchResults = @($Script:State.SearchResults.Values | Sort-Object Name)
                Update-UIElement -Element "ListView" -ListView $Script:State.GUI.SearchResultsList -Apps $searchResults
            }

            Update-UIElement -Element "StatusBar"
            Update-UIElement -Element "Selection"
            Update-UIElement -Element "InstallButton"
        }

        "ListView" {
            if ($ListView -and $null -ne $Apps) {
                $updateAction = {
                    $ListView.ItemsSource = $Apps

                    if ($Apps.Count -gt 0) {
                        $collectionView = [System.Windows.Data.CollectionViewSource]::GetDefaultView($Apps)
                        $sortState = $null
                        if ($ListView) {
                            $sortKey = Get-ListViewSortStateKey -ListView $ListView
                            $sortState = $Script:State.ViewSortState[$sortKey]
                        }

                        if ($collectionView -and $sortState -and $sortState.LastSortedBy) {
                            $collectionView.SortDescriptions.Clear()
                            $collectionView.SortDescriptions.Add(
                                [System.ComponentModel.SortDescription]::new(
                                    $sortState.LastSortedBy,
                                    $sortState.LastDirection
                                )
                            ) | Out-Null
                            $collectionView.Refresh()
                        }

                        # Clear stale empty-state message when data is available
                        if ($Script:State.GUI.StatusMessage) {
                            $Script:State.GUI.StatusMessage.Text = ""
                        }
                    }
                }

                if ($ListView.Dispatcher.CheckAccess()) {
                    & $updateAction
                }
                else {
                    $ListView.Dispatcher.Invoke($updateAction, [System.Windows.Threading.DispatcherPriority]::Normal)
                }

                if ($Apps.Count -eq 0) {
                    $isActiveTab = $false
                    if ($Script:State.GUI.MainTabControl -and $Script:State.GUI.MainTabControl.SelectedItem) {
                        $selectedTab = $Script:State.GUI.MainTabControl.SelectedItem
                        if ($selectedTab.Content -eq $ListView) {
                            $isActiveTab = $true
                        }
                        elseif ($selectedTab.Content -is [System.Windows.Controls.Border] -or $selectedTab.Content -is [System.Windows.Controls.Panel]) {
                            $isActiveTab = $true
                        }
                    }
                    if ($ListView -eq $Script:State.GUI.ApplicationsList) {
                        $isActiveTab = $true
                    }

                    if ($isActiveTab) {
                        $filterStr = [string]$Script:State.CurrentFilter
                        if ($filterStr -match '^@{') {
                            $filterStr = 'All Applications'
                        }
                        if ($Script:State.GUI.StatusMessage) {
                            $effectiveColors = [AppConfiguration]::GetEffectiveColors()
                            if (-not $Script:State.GUI.BrushConverter) {
                                $Script:State.GUI.BrushConverter = [System.Windows.Media.BrushConverter]::new()
                            }
                            $Script:State.GUI.StatusMessage.Foreground = $Script:State.GUI.BrushConverter.ConvertFromString($effectiveColors.TextSecondary)
                            switch ($filterStr) {
                                "Updates Available" {
                                    $Script:State.GUI.StatusMessage.Text = "No applications have updates available. All installed apps are up to date."
                                }
                                "My List" {
                                    $Script:State.GUI.StatusMessage.Text = "No lists are open. Use 'New List' or 'Open List' to start managing applications."
                                }
                                "Installed" {
                                    $Script:State.GUI.StatusMessage.Text = "No installed applications found. Try refreshing the database."
                                }
                                "WinGet Catalog" {
                                    $Script:State.GUI.StatusMessage.Text = "No WinGet catalog applications available."
                                }
                                "Microsoft Store" {
                                    $Script:State.GUI.StatusMessage.Text = "No Microsoft Store applications available."
                                }
                                default {
                                    $Script:State.GUI.StatusMessage.Text = "No applications match the current filter: $filterStr"
                                }
                            }
                        }
                    }
                }

                Update-ListViewSelectAllHeaderState -ListView $ListView
                Write-Debug "ListView updated with $($Apps.Count) items."
            }
        }

        "StatusBar" {
            if ($Script:State.GUI.StatusBar) {
                $installedItems = @()
                if ($Script:State.GUI.ApplicationsList -and $Script:State.GUI.ApplicationsList.ItemsSource) {
                    $installedItems = @($Script:State.GUI.ApplicationsList.ItemsSource)
                }
                $isWaitingForInitialRefresh = $Script:State.RefreshInProgress -and $installedItems.Count -eq 0

                if ($isWaitingForInitialRefresh) {
                    if ($Script:State.GUI.StatusBarBaseRun) {
                        $Script:State.GUI.StatusBarBaseRun.Text = ""
                        $Script:State.GUI.StatusBarUpdatesRun.Text = ""
                    } else {
                        $Script:State.GUI.StatusBar.Text = ""
                    }

                    if ($Script:State.GUI.UpdatesCountRun) {
                        $Script:State.GUI.UpdatesCountRun.Text = ""
                    }
                    if ($Script:State.GUI.UpdatesPillBtn) {
                        $Script:State.GUI.UpdatesPillBtn.Visibility = 'Collapsed'
                    }

                    return
                }

                $counts = $Script:State.CachedStats
                if (-not $counts -or -not $counts.ContainsKey('Total')) {
                    $counts = @{ Total = 0; MyList = 0; Installed = 0; Updates = 0 }
                }

                $statusText = "Total: $($counts.Total) | My Lists: $($counts.MyList) | Installed: $($counts.Installed)"

                if ($Script:State.GUI.StatusBarBaseRun) {
                    # Inline-based path: BaseRun = static counts, UpdatesRun = orange highlight when > 0
                    $Script:State.GUI.StatusBarBaseRun.Text = $statusText
                    if ($counts.Updates -gt 0) {
                        $Script:State.GUI.StatusBarUpdatesRun.Text       = " | Updates: $($counts.Updates)"
                        $Script:State.GUI.StatusBarUpdatesRun.Foreground = $Script:State.GUI.StatusBarWarningBrush
                    } else {
                        $Script:State.GUI.StatusBarUpdatesRun.Text       = ""
                    }
                } else {
                    # Fallback: plain text for environments where Runs weren't created
                    if ($counts.Updates -gt 0) { $statusText += " | Updates: $($counts.Updates)" }
                    $Script:State.GUI.StatusBar.Text = $statusText
                }

                if ($Script:State.GUI.UpdatesBtn) {
                    $Script:State.GUI.UpdatesCountRun.Text = ""
                    $isHighlighted = $counts.Updates -gt 0 -or $Script:State.CurrentFilter -eq "Updates Available"
                    if ($counts.Updates -gt 0) { $Script:State.GUI.UpdatesCountRun.Text = " ($($counts.Updates))" }
                    # Keep the button a calm Secondary (white) surface; carry the "attention" cue on the
                    # count run only (orange + semi-bold) so the toolbar has no warning-colored focal block.
                    if (-not $Script:State.GUI.BrushConverter) {
                        $Script:State.GUI.BrushConverter = [System.Windows.Media.BrushConverter]::new()
                    }
                    $updColors = [AppConfiguration]::GetEffectiveColors()
                    if ($isHighlighted) {
                        $Script:State.GUI.UpdatesCountRun.Foreground = $Script:State.GUI.BrushConverter.ConvertFromString($updColors.WarningText)
                        $Script:State.GUI.UpdatesCountRun.FontWeight = [System.Windows.FontWeights]::SemiBold
                    }
                    else {
                        $Script:State.GUI.UpdatesCountRun.Foreground = $Script:State.GUI.BrushConverter.ConvertFromString($updColors.TextSecondary)
                        $Script:State.GUI.UpdatesCountRun.FontWeight = [System.Windows.FontWeights]::Normal
                    }
                    try {
                        $Script:State.GUI.UpdatesBtn.Style = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.SecondaryButton)
                    } catch {
                        Write-Debug "Failed to apply Updates button style: $($_.Exception.Message)"
                    }
                }

                # Tier-0 accent pill: visible only while updates exist; carries the live count.
                if ($Script:State.GUI.UpdatesPillBtn) {
                    if ($counts.Updates -gt 0) {
                        $Script:State.GUI.UpdatesPillText.Text = "$($counts.Updates) updates"
                        $Script:State.GUI.UpdatesPillBtn.Visibility = 'Visible'
                    }
                    else {
                        $Script:State.GUI.UpdatesPillBtn.Visibility = 'Collapsed'
                    }
                }

                # MyListStatusLabel was removed from the compact action bar -- it no longer exists in the
                # visual tree. Keep document tab headers as the sole live status surface.

                # Keep document tab headers in sync: show item count and unsaved-changes marker
                foreach ($tabDoc in $Script:State.OpenDocuments) {
                    if ($tabDoc -and $tabDoc.HeaderTextBlock) {
                        $modMarker = if ($tabDoc.IsModified) { "*" } else { "" }
                        $itemCount = if ($tabDoc.Applications) { $tabDoc.Applications.Count } else { 0 }
                        $safeName = if ([string]::IsNullOrWhiteSpace($tabDoc.DisplayName)) { "Untitled" } else { $tabDoc.DisplayName }
                        $tabDoc.HeaderTextBlock.Text = "$safeName$modMarker ($itemCount)"
                    }
                }
                # Enable Save/Export only when a document tab is the active tab
                if ($Script:State.GUI.MainTabControl -and $Script:State.GUI.SaveListBtn) {
                    $selTab = $Script:State.GUI.MainTabControl.SelectedItem
                    $isDocTab = $selTab -and $selTab.Tag -and ($selTab.Tag -is [UserListDocument])
                    $Script:State.GUI.SaveListBtn.IsEnabled = $isDocTab
                    if ($Script:State.GUI.ExportScriptBtn) { $Script:State.GUI.ExportScriptBtn.IsEnabled = $isDocTab }
                }

                if ($Script:State.GUI.OnboardingBanner) {
                    $Script:State.GUI.OnboardingBanner.Visibility = if (@($Script:State.OpenDocuments).Count -gt 0) { "Collapsed" } else { "Visible" }
                }
            }
        }

        "Selection" {
            if ($Script:State.GUI.SelectionLabel) {
                $selectedCount = (Get-CheckboxSelectedApps).Count
                $effectiveColors = [AppConfiguration]::GetEffectiveColors()

                $Script:State.GUI.SelectionLabel.Text = Get-LocalizedFormattedText -Key "SelectionStatusFormat" -Arguments @($selectedCount) -Fallback "Selected: {0}"
                # Reuse cached BrushConverter to avoid repeated allocations
                if (-not $Script:State.GUI.BrushConverter) {
                    $Script:State.GUI.BrushConverter = [System.Windows.Media.BrushConverter]::new()
                }
                $brushConverter = $Script:State.GUI.BrushConverter
                if ($selectedCount -gt 0) {
                    $Script:State.GUI.SelectionLabel.Foreground = $brushConverter.ConvertFromString($effectiveColors.InfoText)
                    $Script:State.GUI.SelectionLabel.FontWeight = [AppConfiguration]::Weights.SemiBold
                } else {
                    $Script:State.GUI.SelectionLabel.Foreground = $brushConverter.ConvertFromString($effectiveColors.TextSecondary)
                    $Script:State.GUI.SelectionLabel.FontWeight = [AppConfiguration]::Weights.Regular
                }
            }
        }

        "InstallButton" {
            if ($Script:State.GUI.InstallSelectedBtn) {
                $selectedApps = Get-CheckboxSelectedApps -ViewType "Current"
                $appsToAction = @($selectedApps | Where-Object { -not $_.IsInstalled -or $_.HasUpdate })

                $canInstall = $appsToAction.Count -gt 0
                $Script:State.GUI.InstallSelectedBtn.IsEnabled = $canInstall

                if ($canInstall) {
                    $Script:State.GUI.InstallSelectedBtn.Visibility = 'Visible'
                    $label = Get-LocalizedText -Key "InstallSelectedButton" -Fallback "Install / Update"
                    $Script:State.GUI.InstallSelectedBtn.Content = "$label ($($appsToAction.Count))"
                    $Script:State.GUI.InstallSelectedBtn.ToolTip = "Install or update $($appsToAction.Count) checked application(s)."
                } else {
                    # Keep the primary action visible but disabled so the toolbar geometry
                    # never shifts (redesign phase 2).
                    $Script:State.GUI.InstallSelectedBtn.Visibility = 'Visible'
                    $Script:State.GUI.InstallSelectedBtn.Content = Get-LocalizedText -Key "InstallSelectedButton" -Fallback "Install / Update"
                    if ($selectedApps.Count -gt 0) {
                        $Script:State.GUI.InstallSelectedBtn.ToolTip = "Checked applications are already installed and up-to-date."
                    } else {
                        $hint = Get-LocalizedText -Key "SelectionHint" -Fallback "Use checkboxes for bulk actions."
                        $Script:State.GUI.InstallSelectedBtn.ToolTip = "Check the boxes next to applications to install or update them. $hint"
                    }
                }
            }
        }
    }
}
catch {
    Write-Debug "Error updating UI element '$Element': $($_.Exception.Message)"
}

}

<#
.SYNOPSIS
    Updates all UI elements to reflect the current application state.
.DESCRIPTION
    Triggers a full refresh of all UI components including ListViews, status bar,
    selection state, and the install button.
#>
function Update-AllUIElements {
    [CmdletBinding()]
    param()

if (-not $Script:State.GUI.Window) { return }

try {
    Write-Debug "Starting UI update."
    Update-UIElement -Element "All"
    Write-Debug "UI update completed."
}
catch { Write-LogMessage "Error during UI update: $($_.Exception.Message)" -Level Error }

}

#endregion 11 UI State and Progress Management
