<#
.SYNOPSIS
    File extension for an entry of the export dialog's format list.
#>
function Get-ExportFormatExtension {
    [CmdletBinding()]
    [OutputType([System.String])]
    param([Parameter(Mandatory)][int]$FormatIndex)

    switch ($FormatIndex) {
        2 { return '.ps1' }
        3 { return '.bat' }
        4 { return '.csv' }
        5 { return '.html' }
        6 { return '.md' }
        7 { return '.spdx.json' }
        8 { return '.cdx.json' }
        default { return '.json' }
    }
}

<#
.SYNOPSIS
    Gives the export file name the extension of the selected format.
.DESCRIPTION
    The dialog used to keep "exported-apps.json" whatever format was chosen, so a script, batch file or
    SBOM was written into a ".json" file. Only a name that already ends in one of the dialog's own
    extensions is changed; a name the user typed with another extension is left alone.
#>
function Set-ExportPathExtension {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [AllowEmptyString()][string]$Path,
        [Parameter(Mandatory)][int]$FormatIndex
    )

    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }

    $known = '\.(spdx\.json|cdx\.json|json|ps1|bat|csv|html|md)$'
    $directory = [System.IO.Path]::GetDirectoryName($Path)
    $fileName = [System.IO.Path]::GetFileName($Path)
    if ($fileName -notmatch $known) { return $Path }

    $newName = ($fileName -replace $known, '') + (Get-ExportFormatExtension -FormatIndex $FormatIndex)
    if ([string]::IsNullOrEmpty($directory)) { return $newName }
    return (Join-Path $directory $newName)
}

<#
.SYNOPSIS
    Opens the Export Installed Applications dialog (GUI entry point).
.DESCRIPTION
    Primary GUI entry point for exporting installed applications in native
    WinGet, custom JSON, or PowerShell script formats. Use
    Show-SelectiveInstalledAppsExportDialog for checkbox-based selective export.
#>
function Show-ExportInstalledAppsDialog {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'exportJob', Justification = 'Window and timer closures read and clear this job state across UI callbacks.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'isExporting', Justification = 'Window and source-loading closures read this UI state across callbacks.')]
    [CmdletBinding()]
    param()

    try {
        $exportWindow = New-Object System.Windows.Window -Property @{
            Title = "Export Installed Applications"
            Width = 500; SizeToContent = [System.Windows.SizeToContent]::Height; MaxHeight = 640
            WindowStartupLocation = "CenterOwner"
            Owner = $Script:State.GUI.Window
            ShowInTaskbar = $true
        }
        Initialize-FluentDialogWindow -Window $exportWindow -AccessibleName 'Export installed applications'

        $mainGrid = New-Object System.Windows.Controls.Grid -Property @{ Margin = "$([AppConfiguration]::Spacing.L)" }
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "*" })) | Out-Null
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null

        $optionsPanel = New-Object System.Windows.Controls.StackPanel

        $formatPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "0,0,0,$([AppConfiguration]::Spacing.M)" }
        $formatLabel = New-Object System.Windows.Controls.TextBlock -Property @{ Text = "Export Format:"; FontWeight = [AppConfiguration]::Weights.SemiBold; Margin = "0,0,0,$([AppConfiguration]::Spacing.XS)" }
        $formatCombo = New-Object System.Windows.Controls.ComboBox -Property @{ HorizontalAlignment = "Stretch" }
        $formatCombo.Items.Add("Winget Native Format (JSON)") | Out-Null
        $formatCombo.Items.Add("Custom Application List Format (JSON)") | Out-Null
        $formatCombo.Items.Add("PowerShell Script (.ps1)") | Out-Null
        $formatCombo.Items.Add("Batch Script (.bat)") | Out-Null
        $formatCombo.Items.Add("Report - CSV (.csv)") | Out-Null
        $formatCombo.Items.Add("Report - HTML (.html)") | Out-Null
        $formatCombo.Items.Add("Report - Markdown (.md)") | Out-Null
        $formatCombo.Items.Add("SBOM - SPDX (.spdx.json)") | Out-Null
        $formatCombo.Items.Add("SBOM - CycloneDX (.cdx.json)") | Out-Null
        $formatCombo.SelectedIndex = 0
        $formatPanel.Children.Add($formatLabel) | Out-Null
        $formatPanel.Children.Add($formatCombo) | Out-Null
        $optionsPanel.Children.Add($formatPanel) | Out-Null

        $sourcePanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "0,0,0,$([AppConfiguration]::Spacing.M)" }
        $sourceLabel = New-Object System.Windows.Controls.TextBlock -Property @{ Text = "Source Filter (optional):"; FontWeight = [AppConfiguration]::Weights.SemiBold; Margin = "0,0,0,$([AppConfiguration]::Spacing.XS)" }
        $sourceCombo = New-Object System.Windows.Controls.ComboBox -Property @{ HorizontalAlignment = "Stretch" }
        $sourceCombo.Items.Add("All Sources") | Out-Null
        $sourceCombo.Items.Add("Loading sources...") | Out-Null
        $sourceCombo.SelectedIndex = 0
        $sourceCombo.IsEnabled = $false
        $sourcePanel.Children.Add($sourceLabel) | Out-Null
        $sourcePanel.Children.Add($sourceCombo) | Out-Null
        $optionsPanel.Children.Add($sourcePanel) | Out-Null

        $versionCheck = New-Object System.Windows.Controls.CheckBox -Property @{
            Content = "Include exact versions"; IsChecked = $true; Margin = "0,0,0,$([AppConfiguration]::Spacing.M)"
        }
        $optionsPanel.Children.Add($versionCheck) | Out-Null

        $pathPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "0,0,0,$([AppConfiguration]::Spacing.M)" }
        $pathPanel.Children.Add(
            (New-Object System.Windows.Controls.TextBlock -Property @{ Text = "Save As:"; FontWeight = [AppConfiguration]::Weights.SemiBold; Margin = "0,0,0,$([AppConfiguration]::Spacing.XS)" })
        ) | Out-Null
        $pathTextBox = New-Object System.Windows.Controls.TextBox -Property @{ HorizontalAlignment = "Stretch" }
        $pathTextBox.Text = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'exported-apps.json'
        $formatCombo.Add_SelectionChanged({
            $pathTextBox.Text = Set-ExportPathExtension -Path $pathTextBox.Text -FormatIndex $formatCombo.SelectedIndex
        })
        $browseBtn =New-Object System.Windows.Controls.Button -Property @{ Content = "Browse..."; Padding = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)"; Margin = "$([AppConfiguration]::Spacing.S),0,0,0"; MinWidth = 96 }
        $browseBtn.Add_Click({
            $dialog = New-Object Microsoft.Win32.SaveFileDialog -Property @{
                Filter = "JSON Files (*.json)|*.json|CSV Files (*.csv)|*.csv|HTML Files (*.html)|*.html|Markdown Files (*.md)|*.md|PowerShell Scripts (*.ps1)|*.ps1|Batch Files (*.bat)|*.bat"
                DefaultExt = ".json"
                FileName = "exported-apps.json"
            }
            if ($dialog.ShowDialog()) {
                $pathTextBox.Text = $dialog.FileName
            }
        })
        $pathRow = New-Object System.Windows.Controls.Grid
        $pathRow.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = "*" })) | Out-Null
        $pathRow.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = "Auto" })) | Out-Null
        [System.Windows.Controls.Grid]::SetColumn($pathTextBox, 0)
        [System.Windows.Controls.Grid]::SetColumn($browseBtn, 1)
        $pathRow.Children.Add($pathTextBox) | Out-Null
        $pathRow.Children.Add($browseBtn) | Out-Null
        $pathPanel.Children.Add($pathRow) | Out-Null
        $optionsPanel.Children.Add($pathPanel) | Out-Null

        $optionsScroll = New-Object System.Windows.Controls.ScrollViewer -Property @{
            VerticalScrollBarVisibility = "Auto"; HorizontalScrollBarVisibility = "Disabled"
            Padding = "0,0,$([AppConfiguration]::Spacing.XS),0"
        }
        $optionsScroll.Content = $optionsPanel
        [System.Windows.Controls.Grid]::SetRow($optionsScroll, 0)
        $mainGrid.Children.Add($optionsScroll) | Out-Null

        $footerPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "0,$([AppConfiguration]::Spacing.SM),0,0" }
        [System.Windows.Controls.Grid]::SetRow($footerPanel, 1)
        $mainGrid.Children.Add($footerPanel) | Out-Null

        $exportStatus = New-Object System.Windows.Controls.TextBlock -Property @{
            Text = ""
            Margin = "0,0,0,$([AppConfiguration]::Spacing.S)"
            TextWrapping = "Wrap"
        }
        $footerPanel.Children.Add($exportStatus) | Out-Null

        $buttonPanel = New-Object System.Windows.Controls.StackPanel -Property @{
            Orientation = "Horizontal"; HorizontalAlignment = "Right"
        }
        $footerPanel.Children.Add($buttonPanel) | Out-Null

        $exportBtn = New-Object System.Windows.Controls.Button -Property @{ Content = "Export"; IsDefault = $true; Padding = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)"; Margin = "0,0,$([AppConfiguration]::Spacing.SM),0" }
        $cancelBtn = New-Object System.Windows.Controls.Button -Property @{ Content = "Cancel"; IsCancel = $true; Padding = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)" }

        # Shared holder for the two background jobs + poll timers so Add_Closed can actually stop
        # them: assignments inside the Add_Click / Add_Loaded handlers land in those handlers' own
        # scopes, leaving outer locals $null, so timers were never stopped on close and their
        # orphaned ticks crashed the app when they touched disposed controls (A-C3/A-I3).
        $exportWindow.Tag = [PSCustomObject]@{ ExportJob = $null; ExportTimer = $null; SourceJob = $null; SourceTimer = $null }
        $isExporting = $false

        $exportBtn.Add_Click({
            if ($exportWindow.Tag.ExportJob -and $exportWindow.Tag.ExportJob.State -eq 'Running') {
                return
            }

            $filePath = $pathTextBox.Text
            if ([string]::IsNullOrWhiteSpace($filePath)) {
                [System.Windows.MessageBox]::Show("Please specify a file path.", "Validation", "OK", "Warning")
                return
            }
            try {
                $filePath = Test-SafePathPolicy -Path $filePath -AllowNonExisting
            }
            catch {
                [System.Windows.MessageBox]::Show(
                    "The export path is not allowed by the current security policy.`n`n$($_.Exception.Message)",
                    "Validation",
                    "OK",
                    "Warning"
                )
                return
            }

            $format = $formatCombo.SelectedIndex
            $sourceFilter = if ($sourceCombo.SelectedIndex -gt 0) { $sourceCombo.SelectedItem } else { $null }

            $isExporting = $true
            $exportStatus.Text = "Exporting installed applications..."
            $exportBtn.Content = "Exporting..."
            $exportBtn.IsEnabled = $false
            $cancelBtn.IsEnabled = $false
            $formatCombo.IsEnabled = $false
            $sourceCombo.IsEnabled = $false
            $versionCheck.IsEnabled = $false
            $pathTextBox.IsEnabled = $false
            $browseBtn.IsEnabled = $false

            $exportJob = Start-Job -ScriptBlock {
                param(
                    [string]$ModuleRoot,
                    [string]$FilePath,
                    [int]$Format,
                    [bool]$IncludeVersions,
                    [string]$SourceFilter
                )

                try {
                    $modulesToLoad = @(
                        "Core/Types.ps1",
                        "Core/State.ps1",
                        "Observability/Observability.ps1",
                        "Core/Utilities.ps1",
                        "Core/Config.ps1",
                        "App/Security.ps1",
                        "Infra/Parser.ps1",
                        "Infra/WinGet.ps1",
                        "App/Services.ps1",
                        "Infra/Persistence.ps1",
                        "Infra/Reporting.ps1"
                    )

                    foreach ($module in $modulesToLoad) {
                        $modulePath = Join-Path $ModuleRoot $module
                        if (Test-Path $modulePath) {
                            . $modulePath
                        }
                    }

                    [AppConfiguration]::Timeouts.WinGetList = 180
                    if (Get-Command Test-SafePathPolicy -ErrorAction SilentlyContinue) {
                        $FilePath = Test-SafePathPolicy -Path $FilePath -AllowNonExisting
                    }

                    if ($Format -eq 0) {
                        $success = Export-WinGetNativeFormat -FilePath $FilePath -IncludeVersions:$IncludeVersions -Source $SourceFilter
                        if (-not $success) {
                            throw "WinGet native export failed."
                        }
                    }
                    else {
                        # $null = discovery failed; @($null) would export one empty record as "success".
                        $discoveredApps = Get-InstalledApplication
                        if ($null -eq $discoveredApps) {
                            throw "Could not read the installed applications from winget."
                        }
                        $apps = @($discoveredApps)
                        if (-not [string]::IsNullOrWhiteSpace($SourceFilter)) {
                            $apps = @($apps | Where-Object { $_.Source -eq $SourceFilter })
                        }

                        if ($Format -eq 2 -or $Format -eq 3) {
                            $scriptApps = @($apps | ForEach-Object {
                                [PSCustomObject]@{
                                    Name = $_.Name
                                    PackageId = $_.PackageId
                                    DesiredVersion = if ($IncludeVersions) { $_.CurrentVersion } else { "" }
                                    Source = $_.Source
                                }
                            })
                            if ($Format -eq 2) {
                                $scriptContent = New-DeploymentScriptContent -Applications $scriptApps -ListName "Installed Apps Export"
                                Set-Content -LiteralPath $FilePath -Value $scriptContent -Encoding UTF8
                            }
                            else {
                                # BOM-less UTF-8 + chcp 65001 inside the file keep CJK app names intact.
                                $batchContent = New-DeploymentBatchContent -Applications $scriptApps -ListName "Installed Apps Export"
                                Write-TextFileNoBom -Path $FilePath -Content $batchContent
                            }
                        }
                        elseif ($Format -ge 4) {
                            $reportFormat = switch ($Format) { 4 { 'Csv' } 5 { 'Html' } 6 { 'Markdown' } 7 { 'Spdx' } 8 { 'CycloneDx' } }
                            $written = Export-Report -Data $apps -Kind Inventory -Format $reportFormat -Path $FilePath
                            if (-not $written) { throw "$reportFormat export failed." }
                        }
                        else {
                            $exportData = @{
                                ExportedAt = (Get-Date).ToString('o')
                                Applications = @($apps | ForEach-Object {
                                    @{
                                        Name = $_.Name
                                        PackageId = $_.PackageId
                                        Version = $_.CurrentVersion
                                        Source = $_.Source
                                    }
                                })
                            }
                            $exportData | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $FilePath -Encoding UTF8
                        }
                    }

                    return [PSCustomObject]@{
                        Success = $true
                        FilePath = $FilePath
                        ErrorMessage = $null
                    }
                }
                catch {
                    return [PSCustomObject]@{
                        Success = $false
                        FilePath = $FilePath
                        ErrorMessage = $_.Exception.Message
                    }
                }
            } -ArgumentList (Get-BackgroundModuleRootAbsolute), $filePath, $format, ([bool]$versionCheck.IsChecked), $sourceFilter
            $exportWindow.Tag.ExportJob = $exportJob

            $exportTimer = New-Object System.Windows.Threading.DispatcherTimer
            $exportTimer.Interval = [TimeSpan]::FromMilliseconds(200)
            $exportTimer.Tag = $exportJob
            $exportTimer.Add_Tick({
                $job = $this.Tag
                if ($job.State -notin @('Completed', 'Failed', 'Stopped')) {
                    return
                }

                $this.Stop()
                try {
                    $result = Receive-Job -Job $job -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($result -and $result.Success) {
                        $exportStatus.Text = "Export completed."
                        [System.Windows.MessageBox]::Show(
                            "Export completed successfully.`n`nFile saved to:`n$($result.FilePath)",
                            "Export Complete",
                            "OK",
                            "Information"
                        )
                        $exportWindow.Close()
                    }
                    else {
                        $message = if ($result -and $result.ErrorMessage) { $result.ErrorMessage } else { "The export job did not complete successfully." }
                        $exportStatus.Text = "Export failed."
                        [System.Windows.MessageBox]::Show(
                            "Export failed.`n`n$message",
                            "Export Error",
                            "OK",
                            "Error"
                        )
                    }
                }
                catch {
                    Write-Debug "Export tick failed: $($_.Exception.Message)"
                }
                finally {
                    Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
                    $exportWindow.Tag.ExportJob = $null
                    $isExporting = $false
                    $exportBtn.Content = "Export"
                    $exportBtn.IsEnabled = $true
                    $cancelBtn.IsEnabled = $true
                    $formatCombo.IsEnabled = $true
                    $sourceCombo.IsEnabled = $true
                    $versionCheck.IsEnabled = $true
                    $pathTextBox.IsEnabled = $true
                    $browseBtn.IsEnabled = $true
                }
            })
            $exportWindow.Tag.ExportTimer = $exportTimer
            $exportTimer.Start()
        })

        $cancelBtn.Add_Click({ $exportWindow.Close() })
        $buttonPanel.Children.Add($exportBtn) | Out-Null
        $buttonPanel.Children.Add($cancelBtn) | Out-Null

        $exportWindow.Content = $mainGrid

        $exportWindow.Add_Closed({
            $state = $exportWindow.Tag
            foreach ($t in @($state.SourceTimer, $state.ExportTimer)) {
                if ($t) { try { $t.Stop() } catch { Write-Debug "Export timer stop failed: $($_.Exception.Message)" } }
            }
            $state.SourceTimer = $null
            $state.ExportTimer = $null
            foreach ($j in @($state.SourceJob, $state.ExportJob)) {
                if ($j) {
                    if ($j.State -eq 'Running') { Stop-Job -Job $j -ErrorAction SilentlyContinue }
                    Remove-Job -Job $j -Force -ErrorAction SilentlyContinue
                }
            }
            $state.SourceJob = $null
            $state.ExportJob = $null
        })
        $exportWindow.Add_Loaded({
            if ($exportWindow.Tag.SourceJob -and $exportWindow.Tag.SourceJob.State -eq 'Running') {
                return
            }

            $sourceLoadJob = Start-Job -ScriptBlock {
                param([string]$ModuleRoot)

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

                    [AppConfiguration]::Timeouts.WinGetList = 15
                    return @(Get-WinGetSources | ForEach-Object { $_.Name } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
                }
                catch {
                    return @()
                }
            } -ArgumentList (Get-BackgroundModuleRootAbsolute)
            $exportWindow.Tag.SourceJob = $sourceLoadJob

            $sourceLoadTimer = New-Object System.Windows.Threading.DispatcherTimer
            $sourceLoadTimer.Interval = [TimeSpan]::FromMilliseconds(200)
            $sourceLoadTimer.Tag = $sourceLoadJob
            $sourceLoadTimer.Add_Tick({
                $job = $this.Tag
                if ($job.State -notin @('Completed', 'Failed', 'Stopped')) {
                    return
                }

                $this.Stop()
                try {
                    $sourceNames = @(Receive-Job -Job $job -ErrorAction SilentlyContinue)
                    $sourceCombo.Items.Clear()
                    $sourceCombo.Items.Add("All Sources") | Out-Null

                    foreach ($sourceName in ($sourceNames | Sort-Object -Unique)) {
                        $sourceCombo.Items.Add($sourceName) | Out-Null
                    }

                    $sourceCombo.SelectedIndex = 0
                    $sourceCombo.IsEnabled = -not $isExporting
                }
                catch {
                    Write-Debug "Source-load tick failed: $($_.Exception.Message)"
                }
                finally {
                    Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
                }
            })
            $exportWindow.Tag.SourceTimer = $sourceLoadTimer
            $sourceLoadTimer.Start()
        })

        $null = $exportWindow.ShowDialog()

    }
    catch {
        Write-LogMessage "Error showing export dialog: $($_.Exception.Message)" -Level Error
        [System.Windows.MessageBox]::Show(
            "Unable to open Export dialog.`n`n$($_.Exception.Message)",
            "Error", "OK", "Error"
        )
    }
}
