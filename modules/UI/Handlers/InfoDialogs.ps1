<#
.SYNOPSIS
    Shows a post-operation "what changed" summary: per-application result grid + an export button.
.DESCRIPTION
    Reused after a GUI bulk install/update/uninstall. The -Report object must expose a .Results
    collection plus optional summary fields (OperationType/SuccessCount/FailureCount); it is handed
    straight to Export-Report -Kind Apply when the user exports. All UI work is marshalled to the UI thread.
#>
function New-OperationSummaryExportButton {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Report)

    $exportBtn = New-Object System.Windows.Controls.Button -Property @{ Content = "Export..."; Padding = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)"; Margin = "0,0,$([AppConfiguration]::Spacing.SM),0" }
    $exportBtn.Tag = [PSCustomObject]@{ Report = $Report }
    $exportBtn.Add_Click({
        $report = $this.Tag.Report
        $dlg = New-Object Microsoft.Win32.SaveFileDialog -Property @{
            Filter = "HTML (*.html)|*.html|CSV (*.csv)|*.csv|Markdown (*.md)|*.md|JSON (*.json)|*.json"
            DefaultExt = ".html"; FileName = "operation-report.html"
        }
        if ($dlg.ShowDialog()) {
            $fmt = switch ([System.IO.Path]::GetExtension($dlg.FileName).ToLowerInvariant()) {
                '.csv' { 'Csv' }
                '.md' { 'Markdown' }
                '.json' { 'Json' }
                default { 'Html' }
            }
            $written = Export-Report -Data $report -Kind Apply -Format $fmt -Path $dlg.FileName
            if ($written) {
                [System.Windows.MessageBox]::Show("Report saved to:`n$written", "Export", "OK", "Information")
            }
            else {
                [System.Windows.MessageBox]::Show("Export failed. See log for details.", "Export", "OK", "Warning")
            }
        }
    })
    return $exportBtn
}

function Show-OperationSummaryDialog {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Report)

    $build = {
        try {
            $summaryWin = New-Object System.Windows.Window -Property @{
                Title = "Operation Summary"
                Width = 660; Height = 470
                WindowStartupLocation = "CenterOwner"
                Owner = $Script:State.GUI.Window
                ShowInTaskbar = $false
            }
            if (Get-Command Initialize-FluentDialogWindow -ErrorAction SilentlyContinue) {
                Initialize-FluentDialogWindow -Window $summaryWin -AccessibleName 'Operation summary'
            }

            $grid = New-Object System.Windows.Controls.Grid -Property @{ Margin = "$([AppConfiguration]::Spacing.L)" }
            $grid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null
            $grid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "*" })) | Out-Null
            $grid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null

            $succ = if ($Report.PSObject.Properties['SuccessCount']) { $Report.SuccessCount } else { 0 }
            $fail = if ($Report.PSObject.Properties['FailureCount']) { $Report.FailureCount } else { 0 }
            $op = if ($Report.PSObject.Properties['OperationType']) { $Report.OperationType } else { 'Operation' }
            $header = New-Object System.Windows.Controls.TextBlock -Property @{
                Text = "$op complete - $succ succeeded, $fail failed"
                FontWeight = [AppConfiguration]::Weights.SemiBold; FontSize = [AppConfiguration]::Typography.Subtitle; Margin = "0,0,0,$([AppConfiguration]::Spacing.SM)"
            }
            [System.Windows.Controls.Grid]::SetRow($header, 0)
            $grid.Children.Add($header) | Out-Null

            $list = New-Object System.Windows.Controls.ListView
            $gv = New-Object System.Windows.Controls.GridView
            foreach ($c in @(@{ H = 'Name'; B = 'Name'; W = 180 }, @{ H = 'Package ID'; B = 'PackageId'; W = 200 }, @{ H = 'Success'; B = 'Success'; W = 70 }, @{ H = 'Error'; B = 'ErrorMessage'; W = 170 })) {
                $col = New-Object System.Windows.Controls.GridViewColumn -Property @{ Header = $c.H; Width = $c.W }
                $col.DisplayMemberBinding = New-Object System.Windows.Data.Binding $c.B
                $gv.Columns.Add($col) | Out-Null
            }
            $list.View = $gv
            $list.ItemsSource = @($Report.Results)
            [System.Windows.Controls.Grid]::SetRow($list, 1)
            $grid.Children.Add($list) | Out-Null

            $buttons = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = "Horizontal"; HorizontalAlignment = "Right"; Margin = "0,$([AppConfiguration]::Spacing.SM),0,0" }
            $exportBtn = New-OperationSummaryExportButton -Report $Report
            $closeBtn = New-Object System.Windows.Controls.Button -Property @{ Content = "Close"; IsCancel = $true; IsDefault = $true; Padding = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)" }
            $closeBtn.Add_Click({ $summaryWin.Close() })
            $buttons.Children.Add($exportBtn) | Out-Null
            $buttons.Children.Add($closeBtn) | Out-Null
            [System.Windows.Controls.Grid]::SetRow($buttons, 2)
            $grid.Children.Add($buttons) | Out-Null

            $summaryWin.Content = $grid
            $null = $summaryWin.ShowDialog()
        }
        catch {
            Write-LogMessage "Error showing operation summary dialog: $($_.Exception.Message)" -Level Error
        }
    }

    $ownerWin = $Script:State.GUI.Window
    if ($ownerWin -and $ownerWin.Dispatcher -and -not $ownerWin.Dispatcher.CheckAccess()) {
        $ownerWin.Dispatcher.Invoke($build)
    }
    else {
        & $build
    }
}

<#
.SYNOPSIS
    Displays the keyboard shortcuts help dialog.
.DESCRIPTION
    Opens a modal window showing all available keyboard shortcuts
    organized by category: Navigation, Application, List Operations, and Dialogs.
#>
function Show-KeyboardShortcutsDialog {
    [CmdletBinding()]
    param()

    try {
        $shortcutsWindow = New-Object System.Windows.Window -Property @{
            Title = "Keyboard Shortcuts"
            Width = 450; Height = 500
            WindowStartupLocation = "CenterOwner"
            Owner = $Script:State.GUI.Window
            ShowInTaskbar = $false
        }
        Initialize-FluentDialogWindow -Window $shortcutsWindow -AccessibleName 'Keyboard shortcuts'
        $effectiveColors = [AppConfiguration]::GetEffectiveColors()
        $brushConverter = [System.Windows.Media.BrushConverter]::new()

        $mainGrid = New-Object System.Windows.Controls.Grid -Property @{ Margin = "$([AppConfiguration]::Spacing.M)" }
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "*" })) | Out-Null
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null

        $scrollViewer = New-Object System.Windows.Controls.ScrollViewer -Property @{
            VerticalScrollBarVisibility = "Auto"
        }

        $shortcutsPanel = New-Object System.Windows.Controls.StackPanel

        $AddSection = {
            param($Title, $Shortcuts)
            $section = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "0,$([AppConfiguration]::Spacing.SM),0,0" }
            $header = New-Object System.Windows.Controls.TextBlock -Property @{
                Text = $Title; FontWeight = [AppConfiguration]::Weights.SemiBold; FontSize = [AppConfiguration]::Typography.BodyStrong; Margin = "0,0,0,$([AppConfiguration]::Spacing.S)"
            }
            $section.Children.Add($header) | Out-Null

            foreach ($shortcut in $Shortcuts) {
                $row = New-Object System.Windows.Controls.Grid -Property @{ Margin = "0,$([AppConfiguration]::Spacing.XS)" }
                $row.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = "150" })) | Out-Null
                $row.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = "*" })) | Out-Null

                $keyBlock = New-Object System.Windows.Controls.TextBlock -Property @{
                    Text = $shortcut.Key; FontFamily = "Consolas"; Background = $brushConverter.ConvertFromString($effectiveColors.Surface); Padding = "$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.XS)"
                }
                $descBlock = New-Object System.Windows.Controls.TextBlock -Property @{
                    Text = $shortcut.Description; Margin = "$([AppConfiguration]::Spacing.SM),0,0,0"
                }
                [System.Windows.Controls.Grid]::SetColumn($keyBlock, 0)
                [System.Windows.Controls.Grid]::SetColumn($descBlock, 1)
                $row.Children.Add($keyBlock) | Out-Null
                $row.Children.Add($descBlock) | Out-Null
                $section.Children.Add($row) | Out-Null
            }

            $shortcutsPanel.Children.Add($section) | Out-Null
        }

        # Navigation shortcuts (only implemented ones listed)
        & $AddSection "Navigation" @(
            @{ Key = "Tab"; Description = "Move between controls" },
            @{ Key = "Shift+Tab"; Description = "Move backwards between controls" },
            @{ Key = "Ctrl+Tab"; Description = "Switch between tabs" },
            @{ Key = "Arrow Keys"; Description = "Navigate within lists" },
            @{ Key = "F1"; Description = "Show this help dialog" },
            @{ Key = "Enter"; Description = "Execute search (when search box focused)" }
        )

        # Application shortcuts (only implemented ones listed)
        & $AddSection "Application" @(
            @{ Key = "Ctrl+N"; Description = "New Application List" },
            @{ Key = "Ctrl+O"; Description = "Open Application List" },
            @{ Key = "Ctrl+S"; Description = "Save Current List" },
            @{ Key = "F5"; Description = "Refresh application database" }
        )

        # List operations (only implemented ones listed)
        & $AddSection "List Operations" @(
            @{ Key = "Shift+F10"; Description = "Show Context Menu" },
            @{ Key = "Delete"; Description = "Remove Selected from List" }
        )

        # Dialog shortcuts (only implemented ones listed). Enter/Escape are handled by the
        # IsDefault/IsCancel buttons. Ctrl+C "Copy Selected Item ID" was advertised but never
        # wired (no global Ctrl+C handler exists), so it is not listed here as a phantom shortcut.
        & $AddSection "Dialogs" @(
            @{ Key = "Enter"; Description = "Confirm / OK" },
            @{ Key = "Escape"; Description = "Cancel / Close" }
        )

        [System.Windows.Controls.Grid]::SetRow($scrollViewer, 0)
        $scrollViewer.Content = $shortcutsPanel
        $mainGrid.Children.Add($scrollViewer) | Out-Null

        $okButton = New-Object System.Windows.Controls.Button -Property @{
            Content = "Close"; IsDefault = $true; IsCancel = $true
            HorizontalAlignment = "Right"; Margin = "0,$([AppConfiguration]::Spacing.M),0,0"; Padding = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)"
        }
        $okButton.Add_Click({ $shortcutsWindow.Close() })
        [System.Windows.Controls.Grid]::SetRow($okButton, 1)
        $mainGrid.Children.Add($okButton) | Out-Null

        $shortcutsWindow.Content = $mainGrid
        $null = $shortcutsWindow.ShowDialog()

    }
    catch {
        Write-LogMessage "Error showing keyboard shortcuts dialog: $($_.Exception.Message)" -Level Error
    }
}
