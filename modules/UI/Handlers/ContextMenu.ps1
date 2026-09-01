<#
.SYNOPSIS
    Creates a context menu for application listView interactions.
.DESCRIPTION
    Builds a context menu with actions for adding/removing from lists,
    installing, updating, uninstalling, and viewing details.
.PARAMETER ListView
    The ListView control hosting the applications.
.PARAMETER ForMyListTab
    If true, shows remove-from-list options instead of add options.
#>
function New-ApplicationContextMenu {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Controls.ListView]$ListView,
        [Parameter(Mandatory)][bool]$ForMyListTab
    )

    try {
        $bulkTargetApps = @(Get-CheckboxSelectedApps -ViewType "Current")
        $focusedApp = $null
        if ($ListView.SelectedItem -and
            $ListView.SelectedItem.PSObject.Properties['PackageId'] -and
            -not [string]::IsNullOrWhiteSpace([string]$ListView.SelectedItem.PackageId)) {
            $focusedApp = $ListView.SelectedItem
        }

        if ($bulkTargetApps.Count -eq 0 -and -not $focusedApp) {
            return $null
        }

        $contextMenu = New-Object System.Windows.Controls.ContextMenu

        if ($bulkTargetApps.Count -eq 0) {
            $selectionHint = New-Object System.Windows.Controls.MenuItem -Property @{
                Header    = "Select one or more checkboxes to enable bulk actions"
                IsEnabled = $false
            }
            $contextMenu.Items.Add($selectionHint) | Out-Null
            $contextMenu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
        }

        $appsForAdd = @()
# Give priority to right-clicked item when there's a mismatch
        # This provides more intuitive behavior - right-click on item = act on that item
        if ($bulkTargetApps.Count -gt 0 -and $focusedApp -and
            -not ($bulkTargetApps | Where-Object { $_.PackageId -eq $focusedApp.PackageId })) {
            # Right-clicked item is not in checkbox selection - act on right-clicked item only
            $appsForAdd = @($focusedApp)
            $scopeNote = New-Object System.Windows.Controls.MenuItem -Property @{
                Header    = "Acting on '$($focusedApp.Name)' (not checked items)"
                IsEnabled = $false; FontStyle = "Italic"
            }
            $contextMenu.Items.Add($scopeNote) | Out-Null
            $contextMenu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
        }
        elseif ($bulkTargetApps.Count -gt 0) {
            $appsForAdd = $bulkTargetApps
        }
        elseif ($focusedApp) {
            $appsForAdd = @($focusedApp)
        }

        $headerSuffix = "selected applications"
        if ($appsForAdd.Count -eq 1) {
            $headerSuffix = "'$($appsForAdd[0].Name)'"
        }
        elseif ($appsForAdd.Count -gt 1) {
            $headerSuffix = "$($appsForAdd.Count) selected applications"
        }

        if ($ForMyListTab) {
            if ($appsForAdd.Count -gt 0) {
                $removeMenuItem = New-Object System.Windows.Controls.MenuItem -Property @{
                    Header     = "Remove $headerSuffix"
                    FontWeight = [AppConfiguration]::Weights.SemiBold
                    Tag        = $appsForAdd
                }
                $removeMenuItem.Add_Click({ Remove-FromMyList -Applications $this.Tag })
                $contextMenu.Items.Add($removeMenuItem) | Out-Null
                $contextMenu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
            }
        }
        else {
            if ($appsForAdd.Count -gt 0) {
                $addToListMenu = New-Object System.Windows.Controls.MenuItem -Property @{
                    Header     = "Add $headerSuffix to list"
                    FontWeight = [AppConfiguration]::Weights.SemiBold
                }

                $addNewListMenuItem = New-Object System.Windows.Controls.MenuItem -Property @{
                    Header = "New List"
                    Tag    = $appsForAdd
                }
                $addNewListMenuItem.Add_Click({ New-MyApplicationsList -InitialApps $this.Tag })
                $addToListMenu.Items.Add($addNewListMenuItem) | Out-Null

                $openLists = $Script:State.OpenDocuments | Where-Object { $_.DisplayName }
                if ($openLists.Count -gt 0) {
                    $addToListMenu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
                    foreach ($doc in $openLists) {
                        $addToListSubItem = New-Object System.Windows.Controls.MenuItem -Property @{
                            Header = "$($doc.DisplayName)"
                            Tag    = @{ Apps = $appsForAdd; Document = $doc }
                        }
                        $addToListSubItem.Add_Click({
                                Add-ToMyList -Applications $this.Tag.Apps -Document $this.Tag.Document
                            })
                        $addToListMenu.Items.Add($addToListSubItem) | Out-Null
                    }
                }

                $contextMenu.Items.Add($addToListMenu) | Out-Null
                $contextMenu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
            }
        }

        if ($bulkTargetApps.Count -gt 0) {
            $installMenuItem = New-Object System.Windows.Controls.MenuItem -Property @{
                Header = "Install/Update $headerSuffix"
                Tag    = $bulkTargetApps
            }
            $installMenuItem.Add_Click({ Start-BulkOperation -Applications $this.Tag -OperationType "Install" })
            $contextMenu.Items.Add($installMenuItem) | Out-Null

            $downloadMenuItem = New-Object System.Windows.Controls.MenuItem -Property @{
                Header = "Download & Cache $headerSuffix"
                Tag    = $bulkTargetApps
            }
            $downloadMenuItem.Add_Click({
                $apps = $this.Tag
                $count = 0
                foreach ($app in $apps) {
                    if (-not [string]::IsNullOrWhiteSpace($app.AvailableVersion)) {
                        $result = Save-PackageInstallerToCache -Application $app -NoWait
                        if ($result) { $count++ }
                    }
                    else {
                        Write-LogMessage "Cannot cache '$($app.Name)': no available version." -Level Warning
                    }
                }
                if ($count -gt 0) {
                    [System.Windows.MessageBox]::Show(
                        "Download queued for $count package(s). Check progress in the status bar. Use the Cache button to monitor.",
                        "Download Started",
                        "OK",
                        "Information"
                    )
                }
                else {
                    [System.Windows.MessageBox]::Show(
                        "No packages were queued for download. Ensure the package has an available version.",
                        "Download Failed",
                        "OK",
                        "Warning"
                    )
                }
            })
            $contextMenu.Items.Add($downloadMenuItem) | Out-Null

            $uninstallableApps = @($bulkTargetApps | Where-Object { $_.IsInstalled })
            if ($uninstallableApps.Count -gt 0) {
                $uninstallMenuItem = New-Object System.Windows.Controls.MenuItem -Property @{
                    Header = "Uninstall $headerSuffix"
                    Tag    = $uninstallableApps
                }
                $uninstallMenuItem.Add_Click({
                        $apps = $this.Tag
                        $appNames = ($apps | Select-Object -First 5).Name -join "`n"
                        if ($apps.Count -gt 5) { $appNames += "`n...and $($apps.Count - 5) more" }
                        $confirmResult = [System.Windows.MessageBox]::Show(
                            "Are you sure you want to uninstall the following application(s)?`n`n$appNames",
                            "Confirm Uninstall", "YesNo", "Warning"
                        )
                        if ($confirmResult -eq "Yes") {
                            Start-BulkOperation -Applications $apps -OperationType "Uninstall"
                        }
                    })
                $contextMenu.Items.Add($uninstallMenuItem) | Out-Null
            }
        }

        $detailsTarget = $null
        if ($bulkTargetApps.Count -eq 1) {
            $detailsTarget = $bulkTargetApps[0]
        }
        elseif ($bulkTargetApps.Count -eq 0 -and $focusedApp) {
            $detailsTarget = $focusedApp
        }

        if ($detailsTarget) {
            $needsSeparator = $false
            if ($contextMenu.Items.Count -gt 0) {
                $lastMenuItem = $contextMenu.Items[$contextMenu.Items.Count - 1]
                if ($lastMenuItem -isnot [System.Windows.Controls.Separator]) {
                    $needsSeparator = $true
                }
            }

            if ($needsSeparator) {
                $contextMenu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
            }
            $detailsMenuItem = New-Object System.Windows.Controls.MenuItem -Property @{
                Header = "Show Details"
                Tag    = $detailsTarget
            }
            $detailsMenuItem.Add_Click({ Show-EnhancedApplicationDetails -Application $this.Tag })
            $contextMenu.Items.Add($detailsMenuItem) | Out-Null

            if ($detailsTarget.IsInstalled) {
                $repairMenuItem = New-Object System.Windows.Controls.MenuItem -Property @{
                    Header = "Repair Application"
                    Tag    = $detailsTarget
                }
                $repairMenuItem.Add_Click({
                    $app = $this.Tag
                    $repairResult = Invoke-ApplicationRepair -Application $app
                    if ($repairResult.Success) {
                        [System.Windows.MessageBox]::Show(
                            "Repair completed successfully for '$($app.Name)'.",
                            "Repair",
                            "OK",
                            "Information"
                        )
                    }
                    else {
                        [System.Windows.MessageBox]::Show(
                            "Repair failed for '$($app.Name)':`n$($repairResult.ErrorMessage)",
                            "Repair Failed",
                            "OK",
                            "Error"
                        )
                    }
                })
                $contextMenu.Items.Add($repairMenuItem) | Out-Null
            }
        }

        if ($contextMenu.Items.Count -eq 0) {
            return $null
        }

        return $contextMenu
    }
    catch {
        Write-LogMessage "Error creating context menu: $($_.Exception.Message)" -Level Error
        # Notify user about context menu failure
        [System.Windows.MessageBox]::Show(
            "Unable to show context menu.`n`n$($_.Exception.Message)",
            "Error",
            "OK",
            "Warning"
        ) | Out-Null
        return $null
    }

}
