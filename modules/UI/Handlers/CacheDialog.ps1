<#
.SYNOPSIS
    Opens the WinGet System Installer Cache dialog.
.DESCRIPTION
    Displays the installers winget has downloaded (%TEMP%\WinGet, see Get-WinGetInstallerCacheRoot).
    Installed packages live in $env:LOCALAPPDATA\Microsoft\WinGet\Packages and are never listed
    or deleted here. Use Show-OfflineInstallerCacheDialog in Infra/CacheManager.ps1 for the
    project offline installer cache.
#>
function Show-CacheDialog {
    [CmdletBinding()]
    param()

    try {
        $cacheWindow = New-Object System.Windows.Window -Property @{
            Title = "Installer Cache"
            Width = 550; Height = 450
            WindowStartupLocation = "CenterOwner"
            Owner = $Script:State.GUI.Window
            ShowInTaskbar = $true
        }
        Initialize-FluentDialogWindow -Window $cacheWindow -AccessibleName 'Installer cache'
        # Shared holder for the background job + poll timer. Assignments inside $startCacheRefresh
        # land in that scriptblock's own scope, leaving the outer locals $null, so Add_Closed (and
        # the re-entrancy guard) could never see them -- the timer was never stopped on close and
        # its orphaned tick crashed the whole app when it touched disposed controls (A-C3/A-I3).
        $cacheWindow.Tag = [PSCustomObject]@{ Job = $null; Timer = $null }

        $mainGrid = New-Object System.Windows.Controls.Grid -Property @{ Margin = "$([AppConfiguration]::Spacing.L)" }
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "*" })) | Out-Null
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null

        # Header
        $headerPanel = New-Object System.Windows.Controls.StackPanel
        $cacheDirLabel = New-Object System.Windows.Controls.TextBlock -Property @{
            Text = "Cache Location:"; FontWeight = [AppConfiguration]::Weights.SemiBold; Margin = "0,0,0,$([AppConfiguration]::Spacing.XS)"
        }
        $cacheDirValue = New-Object System.Windows.Controls.TextBox -Property @{
            Text = Get-WinGetInstallerCacheRoot
            IsReadOnly = $true; HorizontalAlignment = "Stretch"
        }
        $headerPanel.Children.Add($cacheDirLabel) | Out-Null
        $headerPanel.Children.Add($cacheDirValue) | Out-Null

        $sizePanel = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = "Horizontal"; Margin = "0,$([AppConfiguration]::Spacing.SM),0,0" }
        $sizeLabel = New-Object System.Windows.Controls.TextBlock -Property @{ Text = "Total Size:"; Margin = "0,0,$([AppConfiguration]::Spacing.XS),0" }
        $sizeValue = New-Object System.Windows.Controls.TextBlock -Property @{ Text = "Calculating..." }
        $sizePanel.Children.Add($sizeLabel) | Out-Null
        $sizePanel.Children.Add($sizeValue) | Out-Null
        $headerPanel.Children.Add($sizePanel) | Out-Null

        [System.Windows.Controls.Grid]::SetRow($headerPanel, 0)
        $mainGrid.Children.Add($headerPanel) | Out-Null

        # List
        $listBox = New-Object System.Windows.Controls.ListBox -Property @{
            MinHeight = 240; HorizontalAlignment = "Stretch"
        }
        [System.Windows.Controls.Grid]::SetRow($listBox, 1)
        $mainGrid.Children.Add($listBox) | Out-Null

        # Buttons
        $buttonPanel = New-Object System.Windows.Controls.StackPanel -Property @{
            Orientation = "Horizontal"; HorizontalAlignment = "Right"; Margin = "0,$([AppConfiguration]::Spacing.M),0,0"
        }
        [System.Windows.Controls.Grid]::SetRow($buttonPanel, 2)
        $mainGrid.Children.Add($buttonPanel) | Out-Null

        $refreshBtn = New-Object System.Windows.Controls.Button -Property @{ Content = "Refresh"; Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.S)"; Margin = "0,0,$([AppConfiguration]::Spacing.SM),0" }
        $clearBtn = New-Object System.Windows.Controls.Button -Property @{ Content = "Clear Cache"; Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.S)"; Margin = "0,0,$([AppConfiguration]::Spacing.SM),0" }
        $closeBtn = New-Object System.Windows.Controls.Button -Property @{ Content = "Close"; IsDefault = $true; IsCancel = $true; Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.S)" }
        if (Get-Command Set-FluentButtonStyle -ErrorAction SilentlyContinue) {
            Set-FluentButtonStyle -Button $clearBtn -Variant Warning
        }

        $startCacheRefresh = {
            if ($cacheWindow.Tag.Job -and $cacheWindow.Tag.Job.State -eq 'Running') {
                return
            }

            $listBox.Items.Clear()
            $listBox.Items.Add("Loading cached installers...") | Out-Null
            $sizeValue.Text = "Calculating..."
            $refreshBtn.IsEnabled = $false
            $clearBtn.IsEnabled = $false

            $cacheRefreshJob = Start-Job -ScriptBlock {
                param([string]$CacheDir)

                try {
                    if (-not (Test-Path -LiteralPath $CacheDir)) {
                        return [PSCustomObject]@{
                            Success = $true
                            SizeMB = 0
                            Installers = @()
                            ErrorMessage = $null
                        }
                    }

                    $allFiles = @(Get-ChildItem -LiteralPath $CacheDir -Recurse -File -Force -ErrorAction SilentlyContinue)
                    $totalBytes = ($allFiles | Measure-Object -Property Length -Sum).Sum
                    if ($null -eq $totalBytes) { $totalBytes = 0 }

                    $installerExtensions = @('.exe', '.msi', '.msix', '.appx', '.zip')
                    $installers = @(
                        $allFiles |
                            Where-Object { $installerExtensions -contains $_.Extension.ToLowerInvariant() } |
                            Sort-Object LastWriteTime -Descending |
                            Select-Object Name, FullName,
                                @{ Name = 'SizeMB'; Expression = { [Math]::Round($_.Length / 1MB, 2) } },
                                @{ Name = 'LastModified'; Expression = { $_.LastWriteTime } }
                    )

                    return [PSCustomObject]@{
                        Success = $true
                        SizeMB = [Math]::Round($totalBytes / 1MB, 2)
                        Installers = $installers
                        ErrorMessage = $null
                    }
                }
                catch {
                    return [PSCustomObject]@{
                        Success = $false
                        SizeMB = 0
                        Installers = @()
                        ErrorMessage = $_.Exception.Message
                    }
                }
            } -ArgumentList $cacheDirValue.Text
            $cacheWindow.Tag.Job = $cacheRefreshJob

            $cacheRefreshTimer = New-Object System.Windows.Threading.DispatcherTimer
            $cacheRefreshTimer.Interval = [TimeSpan]::FromMilliseconds(200)
            $cacheRefreshTimer.Tag = $cacheRefreshJob
            $cacheRefreshTimer.Add_Tick({
                $job = $this.Tag
                if ($job.State -notin @('Completed', 'Failed', 'Stopped')) {
                    return
                }

                $this.Stop()
                try {
                    $result = Receive-Job -Job $job -ErrorAction SilentlyContinue | Select-Object -First 1
                    $listBox.Items.Clear()

                    if (-not $result -or -not $result.Success) {
                        $sizeValue.Text = "Unavailable"
                        $message = if ($result -and $result.ErrorMessage) { $result.ErrorMessage } else { "Unable to load cache data" }
                        $listBox.Items.Add($message) | Out-Null
                        return
                    }

                    $sizeValue.Text = "$($result.SizeMB) MB"
                    $installers = @($result.Installers)
                    foreach ($inst in $installers) {
                        $modified = if ($inst.LastModified) { ([datetime]$inst.LastModified).ToString('yyyy-MM-dd') } else { "unknown date" }
                        $listBox.Items.Add("$($inst.Name) ($($inst.SizeMB) MB) - $modified") | Out-Null
                    }

                    if ($installers.Count -eq 0) {
                        $listBox.Items.Add("No cached installers found") | Out-Null
                    }
                }
                catch {
                    Write-Debug "Cache dialog refresh tick failed: $($_.Exception.Message)"
                }
                finally {
                    Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
                    $refreshBtn.IsEnabled = $true
                    $clearBtn.IsEnabled = $true
                }
            })
            $cacheWindow.Tag.Timer = $cacheRefreshTimer
            $cacheRefreshTimer.Start()
        }

        $refreshBtn.Add_Click({ & $startCacheRefresh })

        $clearBtn.Add_Click({
            $cacheDir = Get-WinGetInstallerCacheRoot
            $result = [System.Windows.MessageBox]::Show(
                $cacheWindow,
                "Delete the installers winget has downloaded?`n`nThis removes the contents of:`n$cacheDir`n`nInstalled applications are not affected.",
                "Confirm Cache Clear",
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Warning,
                [System.Windows.MessageBoxResult]::No
            )
            if ($result -eq [System.Windows.MessageBoxResult]::Yes) {
                $clearResult = Clear-InstallerCache -Force
                & $startCacheRefresh
                if ($clearResult) {
                    [System.Windows.MessageBox]::Show(
                        "Installer cache cleared successfully.",
                        "Cache Cleared",
                        "OK",
                        "Information"
                    )
                }
                else {
                    [System.Windows.MessageBox]::Show(
                        "Some downloaded installers could not be removed (an installation may still be using them). See the log for details.",
                        "Cache Not Fully Cleared",
                        "OK",
                        "Warning"
                    )
                }
            }
        })

        $closeBtn.Add_Click({ $cacheWindow.Close() })
        $buttonPanel.Children.Add($refreshBtn) | Out-Null
        $buttonPanel.Children.Add($clearBtn) | Out-Null
        $buttonPanel.Children.Add($closeBtn) | Out-Null

        $cacheWindow.Content = $mainGrid

        $cacheWindow.Add_Closed({
            $state = $cacheWindow.Tag
            if ($state.Timer) {
                try { $state.Timer.Stop() } catch { Write-Debug "Cache timer stop failed: $($_.Exception.Message)" }
                $state.Timer = $null
            }
            if ($state.Job) {
                if ($state.Job.State -eq 'Running') {
                    Stop-Job -Job $state.Job -ErrorAction SilentlyContinue
                }
                Remove-Job -Job $state.Job -Force -ErrorAction SilentlyContinue
                $state.Job = $null
            }
        })

        # Load initial data
        $cacheWindow.Add_Loaded({ & $startCacheRefresh })

        $null = $cacheWindow.ShowDialog()

    }
    catch {
        Write-LogMessage "Error showing cache dialog: $($_.Exception.Message)" -Level Error
        [System.Windows.MessageBox]::Show(
            "Unable to open Cache dialog.`n`n$($_.Exception.Message)",
            "Error", "OK", "Error"
        )
    }
}
