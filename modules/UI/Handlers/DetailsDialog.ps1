<#
.SYNOPSIS
    Shows detailed information for an application.
.DESCRIPTION
    Opens a modal window displaying comprehensive application details
    including version info, publisher, dependencies, and provides
    install/update/download actions.
.PARAMETER Application
    The ApplicationInfo object to display details for.
#>
function Show-EnhancedApplicationDetails {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'downloadJob', Justification = 'Window and timer closures read and clear this job state across UI callbacks.')]
    [CmdletBinding()]
    param([Parameter(Mandatory)][ApplicationInfo]$Application)

    try {
        $detailsWindow = New-Object System.Windows.Window -Property @{
            Title = "Details: $($Application.Name)"
            Width = 550; Height = 550
            WindowStartupLocation = "CenterOwner"
            Owner = $Script:State.GUI.Window
            ShowInTaskbar = $false
        }
        Initialize-FluentDialogWindow -Window $detailsWindow -AccessibleName "Details for $($Application.Name)"

        $mainGrid = New-Object System.Windows.Controls.Grid -Property @{ Margin = "$([AppConfiguration]::Spacing.M)" }
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "*" })) | Out-Null
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null

        $scrollViewer = New-Object System.Windows.Controls.ScrollViewer
        [System.Windows.Controls.Grid]::SetRow($scrollViewer, 0)
        $mainGrid.Children.Add($scrollViewer) | Out-Null

        $detailsPanel = New-Object System.Windows.Controls.StackPanel

        $AddDetail = {
            param($Label, $Value, [switch]$NoTrim)
            if ([string]::IsNullOrWhiteSpace($Value) -and -not $NoTrim) { return }
            $panel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "0,$([AppConfiguration]::Spacing.XS)" }
            $labelBlock = New-Object System.Windows.Controls.TextBlock -Property @{
                Text = "${Label}:"; FontWeight = [AppConfiguration]::Weights.SemiBold
            }
            $valueBox = New-Object System.Windows.Controls.TextBox -Property @{
                Text = $Value; IsReadOnly = $true; BorderThickness = "0"
                Background = [System.Windows.Media.Brushes]::Transparent
                TextWrapping = "Wrap"; AcceptsReturn = $true
            }
            $panel.Children.Add($labelBlock) | Out-Null
            $panel.Children.Add($valueBox) | Out-Null
            $detailsPanel.Children.Add($panel) | Out-Null
        }

        & $AddDetail "Name" $Application.Name
        & $AddDetail "Package ID" $Application.PackageId
        & $AddDetail "Publisher" $Application.Publisher
        & $AddDetail "Category" $Application.Category

        & $AddDetail "Current Version" $(if ($Application.IsInstalled) { $Application.CurrentVersion } else { "Not installed" })
        & $AddDetail "Available Version" $Application.AvailableVersion

        & $AddDetail "Status" $(if ($Application.HasUpdate) { "Update Available" } elseif ($Application.IsInstalled) { "Installed" } else { "Not Installed" })

        $loadingBlock = New-Object System.Windows.Controls.TextBlock -Property @{
            Text = "Loading package details..."
            Margin = "0,$([AppConfiguration]::Spacing.SM),0,0"
            FontStyle = "Italic"
            TextWrapping = "Wrap"
        }
        $detailsPanel.Children.Add($loadingBlock) | Out-Null

        $AddLoadedDetails = {
            param($LoadedDetails)

            if (-not $LoadedDetails) { return }

            & $AddDetail "Version" $LoadedDetails.Version
            $availableVersions = @($LoadedDetails.AvailableVersions | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            & $AddDetail "Available Versions" ($availableVersions -join ", ") -NoTrim
            & $AddDetail "Source" $LoadedDetails.Source
            & $AddDetail "Description" $LoadedDetails.Description -NoTrim
            & $AddDetail "Homepage" $LoadedDetails.Homepage
            & $AddDetail "License" $LoadedDetails.License
            & $AddDetail "Installer Type" $LoadedDetails.InstallerType

            $releaseDateText = $null
            if ($LoadedDetails.ReleaseDate) {
                try {
                    $releaseDateText = ([datetime]$LoadedDetails.ReleaseDate).ToString('yyyy-MM-dd')
                }
                catch {
                    $releaseDateText = [string]$LoadedDetails.ReleaseDate
                }
            }
            & $AddDetail "Release Date" $releaseDateText

            if (-not [string]::IsNullOrWhiteSpace($LoadedDetails.InstallerSha256)) {
                $shaPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "0,$([AppConfiguration]::Spacing.XS)" }
                $shaLabel = New-Object System.Windows.Controls.TextBlock -Property @{
                    Text = "Installer SHA256:"; FontWeight = [AppConfiguration]::Weights.SemiBold
                }
                $shaTextBox = New-Object System.Windows.Controls.TextBox -Property @{
                    Text = $LoadedDetails.InstallerSha256; IsReadOnly = $true; BorderThickness = "0"
                    Background = [System.Windows.Media.Brushes]::Transparent; FontFamily = "Consolas"; FontSize = [AppConfiguration]::Typography.SmallCaption
                    TextWrapping = "Wrap"
                }
                $shaPanel.Children.Add($shaLabel) | Out-Null
                $shaPanel.Children.Add($shaTextBox) | Out-Null
                $detailsPanel.Children.Add($shaPanel) | Out-Null
            }

            $dependencies = @($LoadedDetails.Dependencies | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            if ($dependencies.Count -gt 0) {
                & $AddDetail "Dependencies" ($dependencies -join ", ") -NoTrim
            }

            if ($availableVersions.Count -gt 0) {
                $versionBtn = New-Object System.Windows.Controls.Button -Property @{
                    Content = "View Version History"; Margin = "0,$([AppConfiguration]::Spacing.SM),0,0"; Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.XS)"
                }
                if (Get-Command Set-FluentButtonStyle -ErrorAction SilentlyContinue) {
                    Set-FluentButtonStyle -Button $versionBtn -Variant Secondary
                }
                $versionBtn.Add_Click({
                    $historyWindow = New-Object System.Windows.Window -Property @{
                        Title = "Version History: $($Application.Name)"
                        Width = 400; Height = 350
                        WindowStartupLocation = "CenterOwner"
                        Owner = $detailsWindow
                    }
                    Initialize-FluentDialogWindow -Window $historyWindow -AccessibleName "Version history for $($Application.Name)"
                    $historyPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "$([AppConfiguration]::Spacing.M)" }
                    $historyList = New-Object System.Windows.Controls.ListBox -Property @{ Height = 250 }
                    foreach ($ver in $availableVersions) {
                        $historyList.Items.Add($ver) | Out-Null
                    }
                    $closeBtn = New-Object System.Windows.Controls.Button -Property @{
                        Content = "Close"; IsDefault = $true; IsCancel = $true
                        HorizontalAlignment = "Right"; Margin = "0,$([AppConfiguration]::Spacing.SM),0,0"; Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.XS)"
                    }
                    $closeBtn.Add_Click({ $historyWindow.Close() })
                    $historyPanel.Children.Add($historyList) | Out-Null
                    $historyPanel.Children.Add($closeBtn) | Out-Null
                    $historyWindow.Content = $historyPanel
                    $null = $historyWindow.ShowDialog()
                })
                $detailsPanel.Children.Add($versionBtn) | Out-Null
            }
        }

        $scrollViewer.Content = $detailsPanel

        # Shared holder for the detail-load and download jobs + poll timers so Add_Closed can stop
        # them (assignments in the inner handlers otherwise leave these outer locals $null, and the
        # orphaned ticks crash the app when they touch disposed controls after close: A-C3/A-I3).
        $detailsWindow.Tag = [PSCustomObject]@{ DetailJob = $null; DetailTimer = $null; DownloadJob = $null; DownloadTimer = $null; CopyTimer = $null }
        $detailsWindow.Add_Closed({
            $state = $detailsWindow.Tag
            foreach ($t in @($state.DetailTimer, $state.DownloadTimer, $state.CopyTimer)) {
                if ($t) { try { $t.Stop() } catch { Write-Debug "Details timer stop failed: $($_.Exception.Message)" } }
            }
            $state.DetailTimer = $null
            $state.DownloadTimer = $null
            $state.CopyTimer = $null
            foreach ($j in @($state.DetailJob, $state.DownloadJob)) {
                if ($j) {
                    if ($j.State -eq 'Running') { Stop-Job -Job $j -ErrorAction SilentlyContinue }
                    Remove-Job -Job $j -Force -ErrorAction SilentlyContinue
                }
            }
            $state.DetailJob = $null
            $state.DownloadJob = $null
        })
        $detailsWindow.Add_Loaded({
            if ($detailsWindow.Tag.DetailJob -and $detailsWindow.Tag.DetailJob.State -eq 'Running') {
                return
            }

            $detailLoadJob = Start-Job -ScriptBlock {
                param(
                    [string]$ModuleRoot,
                    [string]$PackageId,
                    [string]$Source
                )

                try {
                    $modulesToLoad = @(
                        "Core/Types.ps1",
                        "Core/State.ps1",
                        "Observability/Observability.ps1",
                        "Core/Utilities.ps1",
                        "Core/Config.ps1",
                        "Infra/Parser.ps1",
                        "Infra/WinGet.ps1",
                        "App/Services.ps1"
                    )

                    foreach ($module in $modulesToLoad) {
                        $modulePath = Join-Path $ModuleRoot $module
                        if (Test-Path $modulePath) {
                            . $modulePath
                        }
                    }

                    [AppConfiguration]::Timeouts.WinGetList = 30
                    $loadedDetails = Get-ApplicationDetails -PackageId $PackageId -Source $Source
                    return [PSCustomObject]@{
                        Success = ($null -ne $loadedDetails)
                        Details = $loadedDetails
                        ErrorMessage = $null
                    }
                }
                catch {
                    return [PSCustomObject]@{
                        Success = $false
                        Details = $null
                        ErrorMessage = $_.Exception.Message
                    }
                }
            } -ArgumentList (Get-BackgroundModuleRootAbsolute), $Application.PackageId, $Application.Source
            $detailsWindow.Tag.DetailJob = $detailLoadJob

            $detailLoadTimer = New-Object System.Windows.Threading.DispatcherTimer
            $detailLoadTimer.Interval = [TimeSpan]::FromMilliseconds(200)
            $detailLoadTimer.Tag = $detailLoadJob
            $detailLoadTimer.Add_Tick({
                $job = $this.Tag
                if ($job.State -notin @('Completed', 'Failed', 'Stopped')) {
                    return
                }

                $this.Stop()
                try {
                    $result = Receive-Job -Job $job -ErrorAction SilentlyContinue | Select-Object -First 1
                    $detailsPanel.Children.Remove($loadingBlock) | Out-Null

                    if ($result -and $result.Success -and $result.Details) {
                        & $AddLoadedDetails $result.Details
                    }
                    else {
                        $message = if ($result -and $result.ErrorMessage) { $result.ErrorMessage } else { "Detailed WinGet metadata is not available for this package." }
                        & $AddDetail "Details" $message -NoTrim
                    }
                }
                catch {
                    Write-Debug "Details load tick failed: $($_.Exception.Message)"
                }
                finally {
                    Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
                }
            })
            $detailsWindow.Tag.DetailTimer = $detailLoadTimer
            $detailLoadTimer.Start()
        })

        # Buttons
        $footerPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "0,$([AppConfiguration]::Spacing.M),0,0" }
        [System.Windows.Controls.Grid]::SetRow($footerPanel, 1)
        $mainGrid.Children.Add($footerPanel) | Out-Null

        $downloadStatusBlock = New-Object System.Windows.Controls.TextBlock -Property @{
            Text = ""
            Margin = "0,0,0,$([AppConfiguration]::Spacing.S)"
            TextWrapping = "Wrap"
        }
        $footerPanel.Children.Add($downloadStatusBlock) | Out-Null

        $buttonPanel = New-Object System.Windows.Controls.StackPanel -Property @{
            Orientation = "Horizontal"; HorizontalAlignment = "Right"
        }
        $footerPanel.Children.Add($buttonPanel) | Out-Null

        $actionLabel = if ($Application.HasUpdate) { "Update" } elseif (-not $Application.IsInstalled) { "Install" } else { "Reinstall" }
        $installBtn = New-Object System.Windows.Controls.Button -Property @{
            Content = $actionLabel; Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.S)"; Margin = "0,0,$([AppConfiguration]::Spacing.S),0"
            IsEnabled = (-not $Application.IsInstalled -or $Application.HasUpdate)
        }
        $downloadBtn = New-Object System.Windows.Controls.Button -Property @{
            Content = "Download"; Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.S)"; Margin = "0,0,$([AppConfiguration]::Spacing.S),0"
            ToolTip = "Download installer for offline use"
        }
        $copyIdBtn = New-Object System.Windows.Controls.Button -Property @{
            Content = "Copy ID"; Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.S)"; Margin = "0,0,$([AppConfiguration]::Spacing.S),0"
        }
        $okButton = New-Object System.Windows.Controls.Button -Property @{
            Content = "Close"; IsDefault = $true; IsCancel = $true; Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.S)"
        }

        $installBtn.Add_Click({
            Start-BulkOperation -Applications @($Application) -OperationType "Install"
            $detailsWindow.Close()
        })
        $downloadBtn.Add_Click({
            if ($detailsWindow.Tag.DownloadJob -and $detailsWindow.Tag.DownloadJob.State -eq 'Running') {
                return
            }

            $downloadStatusBlock.Text = "Downloading installer..."
            $downloadBtn.Content = "Downloading..."
            $downloadBtn.IsEnabled = $false
            $installBtn.IsEnabled = $false

            $applicationSnapshot = [PSCustomObject]@{
                Name = $Application.Name
                PackageId = $Application.PackageId
                Category = $Application.Category
                Priority = $Application.Priority
                CurrentVersion = $Application.CurrentVersion
                AvailableVersion = $Application.AvailableVersion
                DesiredVersion = $Application.DesiredVersion
                HasUpdate = $Application.HasUpdate
                IsInstalled = $Application.IsInstalled
                IsInMyList = $Application.IsInMyList
                Publisher = $Application.Publisher
                Source = $Application.Source
            }

            $downloadJob = Start-Job -ScriptBlock {
                param(
                    [string]$ModuleRoot,
                    [psobject]$ApplicationSnapshot
                )

                try {
                    $modulesToLoad = @(
                        "Core/Types.ps1",
                        "Core/State.ps1",
                        "Observability/Observability.ps1",
                        "Core/Utilities.ps1",
                        "Core/Config.ps1",
                        "Infra/Parser.ps1",
                        "Infra/WinGet.ps1",
                        "App/Services.ps1"
                    )

                    foreach ($module in $modulesToLoad) {
                        $modulePath = Join-Path $ModuleRoot $module
                        if (Test-Path $modulePath) {
                            . $modulePath
                        }
                    }

                    $downloadApp = [ApplicationInfo]::new($ApplicationSnapshot.Name, $ApplicationSnapshot.PackageId)
                    $downloadApp.Category = $ApplicationSnapshot.Category
                    $downloadApp.Priority = $ApplicationSnapshot.Priority
                    $downloadApp.CurrentVersion = $ApplicationSnapshot.CurrentVersion
                    $downloadApp.AvailableVersion = $ApplicationSnapshot.AvailableVersion
                    $downloadApp.DesiredVersion = $ApplicationSnapshot.DesiredVersion
                    $downloadApp.HasUpdate = [bool]$ApplicationSnapshot.HasUpdate
                    $downloadApp.IsInstalled = [bool]$ApplicationSnapshot.IsInstalled
                    $downloadApp.IsInMyList = [bool]$ApplicationSnapshot.IsInMyList
                    $downloadApp.Publisher = $ApplicationSnapshot.Publisher
                    $downloadApp.Source = $ApplicationSnapshot.Source
                    $downloadApp.UpdateComputedProperties()

                    $result = Save-ApplicationInstaller -Application $downloadApp
                    return [PSCustomObject]@{
                        Success = [bool]$result.Success
                        Destination = $result.Destination
                        ErrorMessage = $result.ErrorMessage
                    }
                }
                catch {
                    return [PSCustomObject]@{
                        Success = $false
                        Destination = $null
                        ErrorMessage = $_.Exception.Message
                    }
                }
            } -ArgumentList (Get-BackgroundModuleRootAbsolute), $applicationSnapshot
            $detailsWindow.Tag.DownloadJob = $downloadJob

            $downloadTimer = New-Object System.Windows.Threading.DispatcherTimer
            $downloadTimer.Interval = [TimeSpan]::FromMilliseconds(200)
            $downloadTimer.Tag = $downloadJob
            $downloadTimer.Add_Tick({
                $job = $this.Tag
                if ($job.State -notin @('Completed', 'Failed', 'Stopped')) {
                    return
                }

                $this.Stop()
                try {
                    $result = Receive-Job -Job $job -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($result -and $result.Success) {
                        $downloadStatusBlock.Text = "Download completed."
                        [System.Windows.MessageBox]::Show(
                            "Download completed.`n`nSaved to:`n$($result.Destination)",
                            "Download Complete", "OK", "Information"
                        )
                    } else {
                        $message = if ($result -and $result.ErrorMessage) { $result.ErrorMessage } else { "The download job did not complete successfully." }
                        $downloadStatusBlock.Text = "Download failed."
                        [System.Windows.MessageBox]::Show(
                            "Download failed: $message",
                            "Download Error", "OK", "Error"
                        )
                    }
                }
                catch {
                    Write-Debug "Download tick failed: $($_.Exception.Message)"
                }
                finally {
                    Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
                    $detailsWindow.Tag.DownloadJob = $null
                    $downloadBtn.Content = "Download"
                    $downloadBtn.IsEnabled = $true
                    $installBtn.IsEnabled = (-not $Application.IsInstalled -or $Application.HasUpdate)
                }
            })
            $detailsWindow.Tag.DownloadTimer = $downloadTimer
            $downloadTimer.Start()
        })
        $copyIdBtn.Add_Click({
            [System.Windows.Clipboard]::SetText($Application.PackageId)
            $this.Content = "Copied!"
            $this.IsEnabled = $false
            $copyBtn = $this
            $reEnableTimer = New-Object System.Windows.Threading.DispatcherTimer
            $reEnableTimer.Interval = [TimeSpan]::FromSeconds(2)
            $reEnableTimer.Add_Tick({
                $copyBtn.Content = "Copy ID"
                $copyBtn.IsEnabled = $true
                $reEnableTimer.Stop()
            })
            $detailsWindow.Tag.CopyTimer = $reEnableTimer
            $reEnableTimer.Start()
        })
        $okButton.Add_Click({ $detailsWindow.Close() })

        $buttonPanel.Children.Add($installBtn) | Out-Null
        $buttonPanel.Children.Add($downloadBtn) | Out-Null
        $buttonPanel.Children.Add($copyIdBtn) | Out-Null
        $buttonPanel.Children.Add($okButton) | Out-Null

        $detailsWindow.Content = $mainGrid
        $null = $detailsWindow.ShowDialog()

    }
    catch {
        Write-LogMessage "Error showing enhanced application details: $($_.Exception.Message)" -Level Error
        [System.Windows.MessageBox]::Show(
            "Unable to show application details.`n`n$($_.Exception.Message)",
            "Error", "OK", "Error"
        )
    }
}
