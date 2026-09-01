function Start-WinGetToolsListRefresh {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Sources', 'Pins', 'Configurations')]
        [string]$Kind,

        [Parameter(Mandatory)]
        [System.Windows.Controls.ItemsControl]$ListControl,

        [System.Windows.Controls.Button]$TriggerButton
    )

    if ($TriggerButton) {
        $TriggerButton.IsEnabled = $false
    }

    $ListControl.Items.Clear()
    $ListControl.Items.Add("Loading $Kind...") | Out-Null

    $job = Start-Job -ScriptBlock {
        param(
            [string]$ModuleRoot,
            [string]$Kind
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
                "App/Security.ps1",
                "App/Services.ps1"
            )

            foreach ($module in $modulesToLoad) {
                $modulePath = Join-Path $ModuleRoot $module
                if (Test-Path $modulePath) {
                    . $modulePath
                }
            }

            [AppConfiguration]::Timeouts.WinGetList = 20

            $rows = switch ($Kind) {
                'Sources' {
                    @(Get-WinGetSources | ForEach-Object {
                        [PSCustomObject]@{
                            Display = "$($_.Name) | $($_.Argument) | Explicit: $($_.Explicit)"
                            Name = $_.Name
                        }
                    })
                }
                'Pins' {
                    @(Get-WinGetPins | ForEach-Object {
                        $parts = @($_.PSObject.Properties | ForEach-Object { "$($_.Name): $($_.Value)" })
                        [PSCustomObject]@{
                            Display = ($parts -join ' | ')
                        }
                    })
                }
                'Configurations' {
                    @(Get-WinGetConfigurationList | ForEach-Object {
                        $parts = @($_.PSObject.Properties | ForEach-Object { "$($_.Name): $($_.Value)" })
                        [PSCustomObject]@{
                            Display = ($parts -join ' | ')
                        }
                    })
                }
            }

            return [PSCustomObject]@{
                Success = $true
                Rows = @($rows)
                ErrorMessage = ''
            }
        }
        catch {
            return [PSCustomObject]@{
                Success = $false
                Rows = @()
                ErrorMessage = $_.Exception.Message
            }
        }
    } -ArgumentList (Get-BackgroundModuleRootAbsolute), $Kind

    $context = [PSCustomObject]@{
        Job = $job
        Timer = $null
        Kind = $Kind
        ListControl = $ListControl
        TriggerButton = $TriggerButton
    }

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(200)
    $timer.Tag = $context
    $context.Timer = $timer
    $timer.Add_Tick({
        $ctx = $this.Tag
        if ($ctx.Job.State -notin @('Completed', 'Failed', 'Stopped')) {
            return
        }

        $this.Stop()
        try {
            $result = Receive-Job -Job $ctx.Job -ErrorAction SilentlyContinue | Select-Object -First 1
            $ctx.ListControl.Items.Clear()

            if ($result -and $result.Success) {
                $rows = @($result.Rows)
                foreach ($row in $rows) {
                    if ($row.Display) {
                        $ctx.ListControl.Items.Add($row.Display) | Out-Null
                    }
                }
                if ($rows.Count -eq 0) {
                    $ctx.ListControl.Items.Add("No $($ctx.Kind.ToLowerInvariant()) found.") | Out-Null
                }
            }
            else {
                $message = if ($result -and $result.ErrorMessage) { $result.ErrorMessage } else { "Unable to load $($ctx.Kind)." }
                $ctx.ListControl.Items.Add("Unable to load $($ctx.Kind): $message") | Out-Null
            }
        }
        finally {
            Remove-Job -Job $ctx.Job -Force -ErrorAction SilentlyContinue
            $ctx.Job = $null
            if ($ctx.TriggerButton) {
                $ctx.TriggerButton.IsEnabled = $true
            }
        }
    })
    $timer.Start()

    return $context
}

<#
.SYNOPSIS
    Opens the WinGet tools window.
.DESCRIPTION
    Provides GUI access to source management, native pins, WinGet settings,
    and configuration lifecycle actions without expanding the main toolbar.
#>
function Show-WinGetToolsWindow {
    [CmdletBinding()]
    param()

    try {
        $toolsWindow = New-Object System.Windows.Window -Property @{
            Title = "WinGet Tools"
            Width = 900
            Height = 650
            MinWidth = 780
            MinHeight = 540
            WindowStartupLocation = "CenterOwner"
            Owner = $Script:State.GUI.Window
            ShowInTaskbar = $false
        }
        Initialize-FluentDialogWindow -Window $toolsWindow -AccessibleName 'WinGet tools'

        $refreshContexts = [System.Collections.ArrayList]::new()
        $trackRefresh = {
            param($Context)
            if ($Context) {
                $refreshContexts.Add($Context) | Out-Null
            }
        }

        $newButton = {
            param([string]$Text, [string]$Tooltip)
            return (New-Object System.Windows.Controls.Button -Property @{
                Content = $Text
                ToolTip = $Tooltip
                Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.S)"
                Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"
                MinHeight = 34
            })
        }

        $wrapScroll = {
            param([System.Windows.Controls.Panel]$Panel)
            $sv = New-Object System.Windows.Controls.ScrollViewer -Property @{
                VerticalScrollBarVisibility = "Auto"; HorizontalScrollBarVisibility = "Disabled"
                Padding = "$([AppConfiguration]::Spacing.XS)"
            }
            $sv.Content = $Panel
            return $sv
        }

        $showResult = {
            param(
                [bool]$Success,
                [string]$Title,
                [string]$SuccessMessage,
                [string]$ErrorMessage
            )

            if ($Success) {
                Write-LogMessage $SuccessMessage -Level Success
                [System.Windows.MessageBox]::Show($toolsWindow, $SuccessMessage, $Title, "OK", "Information") | Out-Null
            }
            else {
                $message = if ([string]::IsNullOrWhiteSpace($ErrorMessage)) { "The operation failed." } else { $ErrorMessage }
                Write-LogMessage "$Title failed: $message" -Level Error
                [System.Windows.MessageBox]::Show($toolsWindow, $message, $Title, "OK", "Error") | Out-Null
            }
        }

        $mainGrid = New-Object System.Windows.Controls.Grid
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "*" })) | Out-Null
        $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" })) | Out-Null

        $tabControl = New-Object System.Windows.Controls.TabControl -Property @{ Margin = "$([AppConfiguration]::Spacing.SM)" }
        [System.Windows.Controls.Grid]::SetRow($tabControl, 0)
        $mainGrid.Children.Add($tabControl) | Out-Null

        $sourceTab = New-Object System.Windows.Controls.TabItem -Property @{ Header = "Sources" }
        $sourcePanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "$([AppConfiguration]::Spacing.SM)" }
        $sourceList = New-Object System.Windows.Controls.ListBox -Property @{ MinHeight = 170; HorizontalAlignment = "Stretch"; Margin = "0,0,0,$([AppConfiguration]::Spacing.SM)" }
        $sourcePanel.Children.Add($sourceList) | Out-Null

        $sourceForm = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "0,0,0,$([AppConfiguration]::Spacing.SM)" }
        $sourceNameBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 180; MaxWidth = 260; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Source name" }
        $sourceArgBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 320; HorizontalAlignment = "Stretch"; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Source URL or UNC" }
        $sourceTypeCombo = New-Object System.Windows.Controls.ComboBox -Property @{ MinWidth = 210; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Source type" }
        @("", "Microsoft.PreIndexed.Package", "Microsoft.Rest") | ForEach-Object { $sourceTypeCombo.Items.Add($_) | Out-Null }
        $sourceTypeCombo.SelectedIndex = 0
        $sourceTrustCombo = New-Object System.Windows.Controls.ComboBox -Property @{ MinWidth = 120; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Trust level" }
        @("", "none", "trusted") | ForEach-Object { $sourceTrustCombo.Items.Add($_) | Out-Null }
        $sourceTrustCombo.SelectedIndex = 0
        $sourceHeaderBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 260; HorizontalAlignment = "Stretch"; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Optional REST source header" }
        $sourceExplicitCheck = New-Object System.Windows.Controls.CheckBox -Property @{ Content = "Explicit"; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Require commands to target this source directly" }

        foreach ($control in @($sourceNameBox, $sourceArgBox, $sourceTypeCombo, $sourceTrustCombo, $sourceHeaderBox, $sourceExplicitCheck)) {
            $sourceForm.Children.Add($control) | Out-Null
        }
        $sourcePanel.Children.Add($sourceForm) | Out-Null

        $sourceButtons = New-Object System.Windows.Controls.WrapPanel -Property @{ Orientation = "Horizontal" }
        $sourceRefreshBtn = & $newButton "Refresh" "Reload configured sources"
        $sourceAddBtn = & $newButton "Add" "Add a source"
        $sourceEditBtn = & $newButton "Edit" "Edit explicit/header options for a source"
        $sourceUpdateBtn = & $newButton "Update" "Update all sources or the named source"
        $sourceExportBtn = & $newButton "Export" "Export source configuration JSON"
        $sourceRemoveBtn = & $newButton "Remove" "Remove the named source"
        $sourceResetBtn = & $newButton "Reset" "Reset WinGet sources"

        $sourceRefreshBtn.Add_Click({
            & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn)
        })
        $sourceAddBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($sourceNameBox.Text) -or [string]::IsNullOrWhiteSpace($sourceArgBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Source name and argument are required.", "Source", "OK", "Warning") | Out-Null
                return
            }

            $params = @{ Name = $sourceNameBox.Text; Argument = $sourceArgBox.Text }
            if (-not [string]::IsNullOrWhiteSpace([string]$sourceTypeCombo.SelectedItem)) { $params['Type'] = [string]$sourceTypeCombo.SelectedItem }
            if (-not [string]::IsNullOrWhiteSpace([string]$sourceTrustCombo.SelectedItem)) { $params['TrustLevel'] = [string]$sourceTrustCombo.SelectedItem }
            if (-not [string]::IsNullOrWhiteSpace($sourceHeaderBox.Text)) { $params['Header'] = $sourceHeaderBox.Text }
            if ($sourceExplicitCheck.IsChecked -eq $true) { $params['Explicit'] = $true }

            $success = Add-WinGetSource @params
            & $showResult $success "Source" "Source saved." ""
            if ($success) { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn) }
        })
        $sourceEditBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($sourceNameBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Source name is required.", "Source", "OK", "Warning") | Out-Null
                return
            }

            $success = Edit-WinGetSource -Name $sourceNameBox.Text -Explicit ([bool]($sourceExplicitCheck.IsChecked -eq $true)) -Header $sourceHeaderBox.Text
            & $showResult $success "Source" "Source updated." ""
            if ($success) { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn) }
        })
        $sourceUpdateBtn.Add_Click({
            $success = Update-WinGetSource -Name $sourceNameBox.Text
            & $showResult $success "Source" "Source update completed." ""
        })
        $sourceExportBtn.Add_Click({
            $saveDialog = New-Object Microsoft.Win32.SaveFileDialog -Property @{
                Filter = "JSON files (*.json)|*.json|All files (*.*)|*.*"
                FileName = "winget-source.json"
                Title = "Export source configuration"
            }
            if ($saveDialog.ShowDialog()) {
                $result = Export-WinGetSource -Name $sourceNameBox.Text
                if ($result.Success -and $result.Output) {
                    Set-Content -Path $saveDialog.FileName -Value $result.Output -Encoding UTF8
                }
                & $showResult ([bool]$result.Success) "Source Export" "Source export written to $($saveDialog.FileName)." $result.ErrorMessage
            }
        })
        $sourceRemoveBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($sourceNameBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Source name is required.", "Source", "OK", "Warning") | Out-Null
                return
            }

            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Remove source '$($sourceNameBox.Text)'?", "Remove Source", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $success = Remove-WinGetSource -Name $sourceNameBox.Text
            & $showResult $success "Source" "Source removed." ""
            if ($success) { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn) }
        })
        $sourceResetBtn.Add_Click({
            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Reset WinGet sources to the defaults? This removes non-default sources.", "Reset WinGet sources", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $success = Reset-WinGetSource -Name $sourceNameBox.Text -Force
            & $showResult $success "Source" "Sources reset." ""
            if ($success) { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn) }
        })

        foreach ($button in @($sourceRefreshBtn, $sourceAddBtn, $sourceEditBtn, $sourceUpdateBtn, $sourceExportBtn, $sourceRemoveBtn, $sourceResetBtn)) {
            $sourceButtons.Children.Add($button) | Out-Null
        }
        $sourcePanel.Children.Add($sourceButtons) | Out-Null
        $sourceTab.Content = & $wrapScroll $sourcePanel
        $tabControl.Items.Add($sourceTab) | Out-Null

        $pinTab = New-Object System.Windows.Controls.TabItem -Property @{ Header = "Pins" }
        $pinPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "$([AppConfiguration]::Spacing.SM)" }
        $pinList = New-Object System.Windows.Controls.ListBox -Property @{ MinHeight = 190; HorizontalAlignment = "Stretch"; Margin = "0,0,0,$([AppConfiguration]::Spacing.SM)" }
        $pinPanel.Children.Add($pinList) | Out-Null

        $pinPackageBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 260; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Package ID" }
        $pinVersionBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 160; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Version or wildcard range for gating pins" }
        $pinSourceBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 140; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Optional source" }
        $pinBlockingCheck = New-Object System.Windows.Controls.CheckBox -Property @{ Content = "Blocking"; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)" }
        $pinInstalledCheck = New-Object System.Windows.Controls.CheckBox -Property @{ Content = "Installed"; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)" }
        foreach ($control in @($pinPackageBox, $pinVersionBox, $pinSourceBox, $pinBlockingCheck, $pinInstalledCheck)) {
            $pinPanel.Children.Add($control) | Out-Null
        }

        $pinButtons = New-Object System.Windows.Controls.WrapPanel -Property @{ Orientation = "Horizontal" }
        $pinRefreshBtn = & $newButton "Refresh" "Reload native WinGet pins"
        $pinAddBtn = & $newButton "Add" "Add a native WinGet pin"
        $pinRemoveBtn = & $newButton "Remove" "Remove a native WinGet pin"
        $pinResetBtn = & $newButton "Reset" "Reset all native WinGet pins"

        $pinRefreshBtn.Add_Click({
            & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Pins' -ListControl $pinList -TriggerButton $pinRefreshBtn)
        })
        $pinAddBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($pinPackageBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Package ID is required.", "Pin", "OK", "Warning") | Out-Null
                return
            }
            if ($pinBlockingCheck.IsChecked -eq $true -and -not [string]::IsNullOrWhiteSpace($pinVersionBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Blocking pins cannot also specify a gating version.", "Pin", "OK", "Warning") | Out-Null
                return
            }

            $success = Add-WinGetPin -PackageId $pinPackageBox.Text -Version $pinVersionBox.Text -Source $pinSourceBox.Text -Blocking:($pinBlockingCheck.IsChecked -eq $true) -Installed:($pinInstalledCheck.IsChecked -eq $true)
            & $showResult $success "Pin" "Native WinGet pin added." ""
            if ($success) { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Pins' -ListControl $pinList -TriggerButton $pinRefreshBtn) }
        })
        $pinRemoveBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($pinPackageBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Package ID is required.", "Pin", "OK", "Warning") | Out-Null
                return
            }

            $success = Remove-WinGetPin -PackageId $pinPackageBox.Text -Source $pinSourceBox.Text -Installed:($pinInstalledCheck.IsChecked -eq $true)
            & $showResult $success "Pin" "Native WinGet pin removed." ""
            if ($success) { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Pins' -ListControl $pinList -TriggerButton $pinRefreshBtn) }
        })
        $pinResetBtn.Add_Click({
            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Reset all native WinGet pins?", "Reset Pins", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $success = Reset-WinGetPins -Source $pinSourceBox.Text -Force
            & $showResult $success "Pin" "Native WinGet pins reset." ""
            if ($success) { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Pins' -ListControl $pinList -TriggerButton $pinRefreshBtn) }
        })
        foreach ($button in @($pinRefreshBtn, $pinAddBtn, $pinRemoveBtn, $pinResetBtn)) {
            $pinButtons.Children.Add($button) | Out-Null
        }
        $pinPanel.Children.Add($pinButtons) | Out-Null
        $pinTab.Content = & $wrapScroll $pinPanel
        $tabControl.Items.Add($pinTab) | Out-Null

        $settingsTab = New-Object System.Windows.Controls.TabItem -Property @{ Header = "Settings" }
        $settingsPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "$([AppConfiguration]::Spacing.SM)" }
        $settingsActions = New-Object System.Windows.Controls.WrapPanel -Property @{ Orientation = "Horizontal"; Margin = "0,0,0,$([AppConfiguration]::Spacing.SM)" }
        $openSettingsBtn = & $newButton "Open User Settings" "Open the WinGet user settings JSON"
        $exportSettingsBtn = & $newButton "Export Settings" "Export WinGet settings JSON"
        $settingsActions.Children.Add($openSettingsBtn) | Out-Null
        $settingsActions.Children.Add($exportSettingsBtn) | Out-Null
        $settingsPanel.Children.Add($settingsActions) | Out-Null

        $adminNameBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 260; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Administrator setting name" }
        $adminStateCombo = New-Object System.Windows.Controls.ComboBox -Property @{ MinWidth = 120; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)" }
        @("Enable", "Disable") | ForEach-Object { $adminStateCombo.Items.Add($_) | Out-Null }
        $adminStateCombo.SelectedIndex = 0
        $adminSetBtn = & $newButton "Set Admin Setting" "Requires an elevated administrator session"
        $adminResetBtn = & $newButton "Reset Admin Setting" "Requires an elevated administrator session"
        foreach ($control in @($adminNameBox, $adminStateCombo, $adminSetBtn, $adminResetBtn)) {
            $settingsPanel.Children.Add($control) | Out-Null
        }

        $openSettingsBtn.Add_Click({
            $result = Open-WinGetUserSettings
            & $showResult ([bool]$result.Success) "Settings" "WinGet settings opened." $result.ErrorMessage
        })
        $exportSettingsBtn.Add_Click({
            $saveDialog = New-Object Microsoft.Win32.SaveFileDialog -Property @{
                Filter = "JSON files (*.json)|*.json|All files (*.*)|*.*"
                FileName = "winget-settings.json"
                Title = "Export WinGet settings"
            }
            if ($saveDialog.ShowDialog()) {
                $result = Export-WinGetSettings
                if ($result.Success -and $result.Output) {
                    Set-Content -Path $saveDialog.FileName -Value $result.Output -Encoding UTF8
                }
                & $showResult ([bool]$result.Success) "Settings Export" "Settings export written to $($saveDialog.FileName)." $result.ErrorMessage
            }
        })
        $adminSetBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($adminNameBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Administrator setting name is required.", "Settings", "OK", "Warning") | Out-Null
                return
            }
            if ([string]$adminStateCombo.SelectedItem -eq "Disable") {
                $result = Set-WinGetAdminSetting -Name $adminNameBox.Text -Disable
            }
            else {
                $result = Set-WinGetAdminSetting -Name $adminNameBox.Text -Enable
            }
            & $showResult ([bool]$result.Success) "Settings" "Administrator setting updated." $result.ErrorMessage
        })
        $adminResetBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($adminNameBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Administrator setting name is required.", "Settings", "OK", "Warning") | Out-Null
                return
            }
            $result = Reset-WinGetAdminSetting -Name $adminNameBox.Text
            & $showResult ([bool]$result.Success) "Settings" "Administrator setting reset." $result.ErrorMessage
        })
        $settingsTab.Content = & $wrapScroll $settingsPanel
        $tabControl.Items.Add($settingsTab) | Out-Null

        $configTab = New-Object System.Windows.Controls.TabItem -Property @{ Header = "Configuration" }
        $configPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Margin = "$([AppConfiguration]::Spacing.SM)" }
        $configPathBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 420; HorizontalAlignment = "Stretch"; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Configuration file path" }
        $configBrowseBtn = & $newButton "Browse" "Select a WinGet configuration file"
        $configPathPanel = New-Object System.Windows.Controls.WrapPanel -Property @{ Orientation = "Horizontal" }
        $configPathPanel.Children.Add($configPathBox) | Out-Null
        $configPathPanel.Children.Add($configBrowseBtn) | Out-Null
        $configPanel.Children.Add($configPathPanel) | Out-Null

        $configButtons = New-Object System.Windows.Controls.WrapPanel -Property @{ Orientation = "Horizontal" }
        $configShowBtn = & $newButton "Show" "Show configuration details"
        $configValidateBtn = & $newButton "Validate" "Validate the configuration file"
        $configTestBtn = & $newButton "Test" "Test system state against the configuration"
        $configApplyBtn = & $newButton "Apply" "Apply the configuration file"
        foreach ($button in @($configShowBtn, $configValidateBtn, $configTestBtn, $configApplyBtn)) {
            $configButtons.Children.Add($button) | Out-Null
        }
        $configPanel.Children.Add($configButtons) | Out-Null

        $configHistoryList = New-Object System.Windows.Controls.ListBox -Property @{ MinHeight = 130; HorizontalAlignment = "Stretch"; Margin = "0,$([AppConfiguration]::Spacing.S),0,$([AppConfiguration]::Spacing.S)" }
        $configPanel.Children.Add($configHistoryList) | Out-Null
        $historyBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 260; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Configuration history identifier" }
        $historyRefreshBtn = & $newButton "Refresh History" "Reload configuration history"
        $historyApplyBtn = & $newButton "Apply History" "Apply a selected history item"
        $historyRow = New-Object System.Windows.Controls.WrapPanel -Property @{ Orientation = "Horizontal"; Margin = "0,0,0,$([AppConfiguration]::Spacing.S)" }
        foreach ($control in @($historyBox, $historyRefreshBtn, $historyApplyBtn)) {
            $historyRow.Children.Add($control) | Out-Null
        }
        $configPanel.Children.Add($historyRow) | Out-Null

        $exportPathBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 420; HorizontalAlignment = "Stretch"; Margin = "0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Configuration export output path" }
        $exportPackageBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 240; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Optional package ID for export" }
        $exportModuleBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 180; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Module for resource export" }
        $exportResourceBox = New-Object System.Windows.Controls.TextBox -Property @{ MinWidth = 180; Margin = "0,0,$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S)"; ToolTip = "Resource for resource export" }
        $exportAllBtn = & $newButton "Export All" "Export all package configuration resources"
        $exportPackageBtn = & $newButton "Export Package" "Export one WinGetPackage resource"
        $exportResourceBtn = & $newButton "Export Resource" "Export one DSC resource"
        $exportInputRow = New-Object System.Windows.Controls.WrapPanel -Property @{ Orientation = "Horizontal"; Margin = "0,0,0,$([AppConfiguration]::Spacing.S)" }
        foreach ($control in @($exportPathBox, $exportPackageBox, $exportModuleBox, $exportResourceBox)) {
            $exportInputRow.Children.Add($control) | Out-Null
        }
        $configPanel.Children.Add($exportInputRow) | Out-Null
        $exportBtnRow = New-Object System.Windows.Controls.WrapPanel -Property @{ Orientation = "Horizontal"; Margin = "0,0,0,$([AppConfiguration]::Spacing.S)" }
        foreach ($control in @($exportAllBtn, $exportPackageBtn, $exportResourceBtn)) {
            $exportBtnRow.Children.Add($control) | Out-Null
        }
        $configPanel.Children.Add($exportBtnRow) | Out-Null

        $configBrowseBtn.Add_Click({
            $dialog = New-Object Microsoft.Win32.OpenFileDialog -Property @{
                Filter = "WinGet configuration (*.yaml;*.yml;*.winget)|*.yaml;*.yml;*.winget|All files (*.*)|*.*"
                Title = "Open WinGet configuration"
            }
            if ($dialog.ShowDialog()) { $configPathBox.Text = $dialog.FileName }
        })
        $configShowBtn.Add_Click({
            $config = Get-WinGetConfiguration -FilePath $configPathBox.Text
            $success = $null -ne $config
            $message = if ($success) { "Configuration status: $($config.ValidationStatus)`n$($config.Description)" } else { "Unable to show configuration." }
            [System.Windows.MessageBox]::Show($toolsWindow, $message, "Configuration", "OK", $(if ($success) { "Information" } else { "Error" })) | Out-Null
        })
        $configValidateBtn.Add_Click({
            $success = Test-WinGetConfiguration -FilePath $configPathBox.Text
            & $showResult $success "Configuration" "Configuration validation passed." "Configuration validation failed."
        })
        $configTestBtn.Add_Click({
            $success = Test-WinGetConfigurationState -FilePath $configPathBox.Text
            & $showResult $success "Configuration" "Configuration test passed." "Configuration test failed."
        })
        $configApplyBtn.Add_Click({
            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Review and trust this configuration file before applying it.`n`nApply now?", "Apply Configuration", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $success = Invoke-WinGetConfiguration -FilePath $configPathBox.Text
            & $showResult $success "Configuration" "Configuration applied." "Configuration apply failed."
        })
        $historyRefreshBtn.Add_Click({
            & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Configurations' -ListControl $configHistoryList -TriggerButton $historyRefreshBtn)
        })
        $historyApplyBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($historyBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "History identifier is required.", "Configuration", "OK", "Warning") | Out-Null
                return
            }
            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Apply configuration history '$($historyBox.Text)'?", "Apply Configuration History", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $success = Invoke-WinGetConfigurationHistory -HistoryIdentifier $historyBox.Text
            & $showResult $success "Configuration" "Configuration history applied." "Configuration history apply failed."
        })
        $exportAllBtn.Add_Click({
            $success = Export-WinGetConfiguration -OutputPath $exportPathBox.Text -All
            & $showResult $success "Configuration Export" "Configuration export completed." "Configuration export failed."
        })
        $exportPackageBtn.Add_Click({
            $success = Export-WinGetConfiguration -OutputPath $exportPathBox.Text -PackageId $exportPackageBox.Text
            & $showResult $success "Configuration Export" "Package configuration exported." "Package configuration export failed."
        })
        $exportResourceBtn.Add_Click({
            $success = Export-WinGetConfiguration -OutputPath $exportPathBox.Text -Module $exportModuleBox.Text -Resource $exportResourceBox.Text
            & $showResult $success "Configuration Export" "Resource configuration exported." "Resource configuration export failed."
        })

        $configTab.Content = & $wrapScroll $configPanel
        $tabControl.Items.Add($configTab) | Out-Null

        $buttonPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = "Horizontal"; HorizontalAlignment = "Right"; Margin = "$([AppConfiguration]::Spacing.SM)" }
        [System.Windows.Controls.Grid]::SetRow($buttonPanel, 1)
        $closeButton = New-Object System.Windows.Controls.Button -Property @{ Content = "Close"; IsDefault = $true; IsCancel = $true; Padding = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.S)"; MinWidth = 96 }
        $closeButton.Add_Click({ $toolsWindow.Close() })
        $buttonPanel.Children.Add($closeButton) | Out-Null
        $mainGrid.Children.Add($buttonPanel) | Out-Null

        $toolsWindow.Add_Closed({
            foreach ($ctx in @($refreshContexts)) {
                if ($ctx.Timer) { $ctx.Timer.Stop() }
                if ($ctx.Job) { Remove-Job -Job $ctx.Job -Force -ErrorAction SilentlyContinue }
            }
        })

        $toolsWindow.Content = $mainGrid
        & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn)
        & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Pins' -ListControl $pinList -TriggerButton $pinRefreshBtn)
        & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Configurations' -ListControl $configHistoryList -TriggerButton $historyRefreshBtn)
        $null = $toolsWindow.ShowDialog()
    }
    catch {
        Write-LogMessage "Error showing WinGet tools window: $($_.Exception.Message)" -Level Error
        [System.Windows.MessageBox]::Show(
            "Unable to open WinGet Tools.`n`n$($_.Exception.Message)",
            "Error", "OK", "Error"
        ) | Out-Null
    }
}
