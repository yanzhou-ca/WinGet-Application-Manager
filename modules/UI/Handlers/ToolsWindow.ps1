function Get-SourceEditParameters {
    [CmdletBinding()]
    param([string]$Name, [string]$Header, [bool]$ExplicitChecked, [object[]]$Sources)

    $parameters = @{ Name = $Name }
    if (-not [string]::IsNullOrWhiteSpace($Header)) { $parameters['Header'] = $Header }
    $source = @($Sources | Where-Object { $_.Name -eq $Name } | Select-Object -First 1)[0]
    if ($source) {
        if ($ExplicitChecked -ne [bool]$source.Explicit) { $parameters['Explicit'] = $ExplicitChecked }
    }
    elseif ($ExplicitChecked) {
        $parameters['Explicit'] = $true
    }
    return $parameters
}

function Write-ToolsExportFile {
    [CmdletBinding()]
    param([string]$Path, [AllowEmptyString()][string]$Content)

    try {
        $resolved = Test-SafePathPolicy -Path $Path -AllowNonExisting
        Write-Utf8NoBomFile -Path $resolved -Content $Content
        return $true
    }
    catch {
        Write-LogMessage "Tools export failed: $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Start-ToolsMutation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet(
            'Add-WinGetSource','Edit-WinGetSource','Update-WinGetSource','Remove-WinGetSource','Reset-WinGetSource','Export-WinGetSource',
            'Add-WinGetPin','Remove-WinGetPin','Reset-WinGetPins',
            'Set-WinGetAdminSetting','Reset-WinGetAdminSetting','Export-WinGetSettings',
            'Get-WinGetConfiguration','Test-WinGetConfiguration','Test-WinGetConfigurationState','Invoke-WinGetConfiguration',
            'Invoke-WinGetConfigurationHistory','Export-WinGetConfiguration','Invoke-ApplicationRepair','Clear-InstallerCache'
        )][string]$Command,
        [Parameter(Mandatory)][hashtable]$Parameters,
        [System.Windows.Controls.Button]$TriggerButton,
        [Parameter(Mandatory)][string]$SuccessMessage,
        [Parameter(Mandatory)][string]$FailureMessage,
        [scriptblock]$OnSuccess,
        # Success dialog, on by default: it is the only feedback for an operation that runs in a
        # background job. Callers whose OnSuccess shows its own dialog pass -ShowResult:$false.
        # Failures are always shown.
        [bool]$ShowResult = $true
    )

    if ($TriggerButton) { $TriggerButton.IsEnabled = $false }
    try {
        $moduleRoot = Get-BackgroundModuleRootAbsolute
        $job = Start-Job -ScriptBlock {
            param($ModuleRoot, $CommandName, $CommandParameters, $PinRegistry)
            try {
                foreach ($module in @(
                    'Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1',
                    'Core/Config.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','Infra/RepairEngine.ps1','App/Security.ps1','App/Services.ps1'
                )) {
                    . (Join-Path $ModuleRoot $module)
                }
                # The job is a fresh process: re-load the deployment policy and pins so policy
                # checks (configure, repair) run against the same rules as the main window.
                Initialize-BackgroundJobDeploymentContext -PinRegistry $PinRegistry
                $raw = & $CommandName @CommandParameters
                if ($raw -is [bool]) {
                    return [pscustomobject]@{ Success = $raw; ErrorMessage = ''; Output = '' }
                }
                if ($raw -and $raw.PSObject.Properties['Success']) {
                    return [pscustomobject]@{ Success = [bool]$raw.Success; ErrorMessage = [string]$raw.ErrorMessage; Output = [string]$raw.Output }
                }
                return [pscustomobject]@{ Success = [bool]$raw; ErrorMessage = ''; Output = ''; Data = $raw }
            }
            catch {
                return [pscustomobject]@{ Success = $false; ErrorMessage = $_.Exception.Message }
            }
        } -ArgumentList $moduleRoot, $Command, $Parameters, (Get-PinRegistrySnapshot)
        Register-UiBackgroundJob -Job $job -Name "Tools.$Command" | Out-Null

        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(200)
        $timer.Tag = [pscustomobject]@{
            Job = $job
            TriggerButton = $TriggerButton
            SuccessMessage = $SuccessMessage
            FailureMessage = $FailureMessage
            OnSuccess = $OnSuccess
            ShowResult = [bool]$ShowResult
        }
        $timer.Add_Tick({
            $context = $this.Tag
            if ($context.Job.State -notin @('Completed','Failed','Stopped')) { return }
            $this.Stop()
            try {
                $result = Receive-Job -Job $context.Job -ErrorAction SilentlyContinue | Select-Object -First 1
                $callbackSucceeded = $true
                if ($result -and $result.Success -and $context.OnSuccess) {
                    $callbackResult = & $context.OnSuccess $result
                    if ($null -ne $callbackResult) { $callbackSucceeded = [bool]$callbackResult }
                }
                if ($result -and $result.Success -and $callbackSucceeded) {
                    if ($context.ShowResult) { [System.Windows.MessageBox]::Show($context.SuccessMessage, "WinGet Tools", "OK", "Information") | Out-Null }
                }
                else {
                    $message = if ($result -and $result.ErrorMessage) { $result.ErrorMessage } else { $context.FailureMessage }
                    # A failure is always surfaced (log panel + dialog): the job's own log is not
                    # visible, and ShowResult only suppresses the generic success dialog.
                    Write-LogMessage "$($context.FailureMessage) $message" -Level Error
                    [System.Windows.MessageBox]::Show($message, "WinGet Tools", "OK", "Error") | Out-Null
                }
            }
            catch {
                Write-LogMessage "Tools operation failed: $($_.Exception.Message)" -Level Error
            }
            finally {
                Unregister-UiBackgroundJob -Job $context.Job
                Remove-Job -Job $context.Job -Force -ErrorAction SilentlyContinue
                if ($context.TriggerButton) { $context.TriggerButton.IsEnabled = $true }
            }
        })
        $timer.Start()
        return [pscustomobject]@{ Job = $job; Timer = $timer }
    }
    catch {
        if ($TriggerButton) { $TriggerButton.IsEnabled = $true }
        Write-LogMessage "Unable to start tools operation: $($_.Exception.Message)" -Level Error
        return $null
    }
}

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

    $Script:ToolsRefreshGeneration++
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
                            Argument = $_.Argument
                            Explicit = [bool]$_.Explicit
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
        Generation = $Script:ToolsRefreshGeneration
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
        if ($ctx.Generation -ne $Script:ToolsRefreshGeneration) {
            Remove-Job -Job $ctx.Job -Force -ErrorAction SilentlyContinue
            $ctx.Job = $null
            if ($ctx.TriggerButton) { $ctx.TriggerButton.IsEnabled = $true }
            return
        }
        try {
            $result = Receive-Job -Job $ctx.Job -ErrorAction SilentlyContinue | Select-Object -First 1
            $ctx.ListControl.Items.Clear()

            if ($result -and $result.Success) {
                $rows = @($result.Rows)
                $ctx.ListControl.Tag = $rows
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
        $sourceNameBox.Add_TextChanged({
            $selectedSource = @($sourceList.Tag | Where-Object { $_.Name -eq $sourceNameBox.Text.Trim() } | Select-Object -First 1)[0]
            if ($selectedSource) {
                $sourceExplicitCheck.IsChecked = [bool]$selectedSource.Explicit
                $sourceArgBox.Text = [string]$selectedSource.Argument
            }
        })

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

            Start-ToolsMutation -Command 'Add-WinGetSource' -Parameters $params -TriggerButton $sourceAddBtn `
                -SuccessMessage 'Source saved.' -FailureMessage 'Source add failed.' `
                -OnSuccess { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn) }
        })
        $sourceEditBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($sourceNameBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Source name is required.", "Source", "OK", "Warning") | Out-Null
                return
            }

            $editParameters = Get-SourceEditParameters -Name $sourceNameBox.Text -Header $sourceHeaderBox.Text -ExplicitChecked ([bool]($sourceExplicitCheck.IsChecked -eq $true)) -Sources @($sourceList.Tag)
            Start-ToolsMutation -Command 'Edit-WinGetSource' -Parameters $editParameters -TriggerButton $sourceEditBtn `
                -SuccessMessage 'Source updated.' -FailureMessage 'Source update failed.' `
                -OnSuccess { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn) }
        })
        $sourceUpdateBtn.Add_Click({
            Start-ToolsMutation -Command 'Update-WinGetSource' -Parameters @{ Name = $sourceNameBox.Text } -TriggerButton $sourceUpdateBtn `
                -SuccessMessage 'Source update completed.' -FailureMessage 'Source update failed.' `
                -OnSuccess { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn) }
        })
        $sourceExportBtn.Add_Click({
            $saveDialog = New-Object Microsoft.Win32.SaveFileDialog -Property @{
                Filter = "JSON files (*.json)|*.json|All files (*.*)|*.*"
                FileName = "winget-source.json"
                Title = "Export source configuration"
            }
            if ($saveDialog.ShowDialog()) {
                Start-ToolsMutation -Command 'Export-WinGetSource' -Parameters @{ Name = $sourceNameBox.Text } -TriggerButton $sourceExportBtn `
                    -SuccessMessage "Source export written to $($saveDialog.FileName)." -FailureMessage 'Source export failed.' `
                    -OnSuccess { param($operation) Write-ToolsExportFile -Path $saveDialog.FileName -Content $operation.Output }
            }
        })
        $sourceRemoveBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($sourceNameBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Source name is required.", "Source", "OK", "Warning") | Out-Null
                return
            }

            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Remove source '$($sourceNameBox.Text)'?", "Remove Source", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            Start-ToolsMutation -Command 'Remove-WinGetSource' -Parameters @{ Name = $sourceNameBox.Text } -TriggerButton $sourceRemoveBtn `
                -SuccessMessage 'Source removed.' -FailureMessage 'Source remove failed.' `
                -OnSuccess { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn) }
        })
        $sourceResetBtn.Add_Click({
            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Reset WinGet sources to the defaults? This removes non-default sources.", "Reset WinGet sources", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            Start-ToolsMutation -Command 'Reset-WinGetSource' -Parameters @{ Name = $sourceNameBox.Text; Force = $true } -TriggerButton $sourceResetBtn `
                -SuccessMessage 'Sources reset.' -FailureMessage 'Source reset failed.' `
                -OnSuccess { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Sources' -ListControl $sourceList -TriggerButton $sourceRefreshBtn) }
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

            Start-ToolsMutation -Command 'Add-WinGetPin' -Parameters @{
                PackageId = $pinPackageBox.Text; Version = $pinVersionBox.Text; Source = $pinSourceBox.Text
                Blocking = ($pinBlockingCheck.IsChecked -eq $true); Installed = ($pinInstalledCheck.IsChecked -eq $true)
            } -TriggerButton $pinAddBtn -SuccessMessage 'Native WinGet pin added.' -FailureMessage 'Pin add failed.' `
                -OnSuccess { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Pins' -ListControl $pinList -TriggerButton $pinRefreshBtn) }
        })
        $pinRemoveBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($pinPackageBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Package ID is required.", "Pin", "OK", "Warning") | Out-Null
                return
            }

            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Remove the native WinGet pin for '$($pinPackageBox.Text)'?", "Remove Pin", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            Start-ToolsMutation -Command 'Remove-WinGetPin' -Parameters @{
                PackageId = $pinPackageBox.Text; Source = $pinSourceBox.Text; Installed = ($pinInstalledCheck.IsChecked -eq $true)
            } -TriggerButton $pinRemoveBtn -SuccessMessage 'Native WinGet pin removed.' -FailureMessage 'Pin remove failed.' `
                -OnSuccess { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Pins' -ListControl $pinList -TriggerButton $pinRefreshBtn) }
        })
        $pinResetBtn.Add_Click({
            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Reset all native WinGet pins?", "Reset Pins", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            Start-ToolsMutation -Command 'Reset-WinGetPins' -Parameters @{ Source = $pinSourceBox.Text; Force = $true } -TriggerButton $pinResetBtn `
                -SuccessMessage 'Native WinGet pins reset.' -FailureMessage 'Pin reset failed.' `
                -OnSuccess { & $trackRefresh (Start-WinGetToolsListRefresh -Kind 'Pins' -ListControl $pinList -TriggerButton $pinRefreshBtn) }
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
                Start-ToolsMutation -Command 'Export-WinGetSettings' -Parameters @{} -TriggerButton $exportSettingsBtn `
                    -SuccessMessage "Settings export written to $($saveDialog.FileName)." -FailureMessage 'Settings export failed.' `
                    -OnSuccess { param($operation) Write-ToolsExportFile -Path $saveDialog.FileName -Content $operation.Output }
            }
        })
        $adminSetBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($adminNameBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Administrator setting name is required.", "Settings", "OK", "Warning") | Out-Null
                return
            }
            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Change administrator setting '$($adminNameBox.Text)' to '$([string]$adminStateCombo.SelectedItem)'?", "Set Admin Setting", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            $adminParameters = @{ Name = $adminNameBox.Text }
            if ([string]$adminStateCombo.SelectedItem -eq "Disable") { $adminParameters['Disable'] = $true }
            else { $adminParameters['Enable'] = $true }
            Start-ToolsMutation -Command 'Set-WinGetAdminSetting' -Parameters $adminParameters -TriggerButton $adminSetBtn `
                -SuccessMessage 'Administrator setting updated.' -FailureMessage 'Administrator setting update failed.'
        })
        $adminResetBtn.Add_Click({
            if ([string]::IsNullOrWhiteSpace($adminNameBox.Text)) {
                [System.Windows.MessageBox]::Show($toolsWindow, "Administrator setting name is required.", "Settings", "OK", "Warning") | Out-Null
                return
            }
            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Reset administrator setting '$($adminNameBox.Text)'?", "Reset Admin Setting", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            Start-ToolsMutation -Command 'Reset-WinGetAdminSetting' -Parameters @{ Name = $adminNameBox.Text } -TriggerButton $adminResetBtn `
                -SuccessMessage 'Administrator setting reset.' -FailureMessage 'Administrator setting reset failed.'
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
            Start-ToolsMutation -Command 'Get-WinGetConfiguration' -Parameters @{ FilePath = $configPathBox.Text } -TriggerButton $configShowBtn `
                -SuccessMessage 'Configuration loaded.' -FailureMessage 'Unable to show configuration.' -ShowResult:$false `
                -OnSuccess { param($operation) [System.Windows.MessageBox]::Show($toolsWindow, "Configuration status: $($operation.Data.ValidationStatus)`n$($operation.Data.Description)", "Configuration", "OK", "Information") | Out-Null }
        })
        $configValidateBtn.Add_Click({
            Start-ToolsMutation -Command 'Test-WinGetConfiguration' -Parameters @{ FilePath = $configPathBox.Text } -TriggerButton $configValidateBtn `
                -SuccessMessage 'Configuration validation passed.' -FailureMessage 'Configuration validation failed.'
        })
        $configTestBtn.Add_Click({
            Start-ToolsMutation -Command 'Test-WinGetConfigurationState' -Parameters @{ FilePath = $configPathBox.Text } -TriggerButton $configTestBtn `
                -SuccessMessage 'Configuration test passed.' -FailureMessage 'Configuration test failed.'
        })
        $configApplyBtn.Add_Click({
            $confirm = [System.Windows.MessageBox]::Show($toolsWindow, "Review and trust this configuration file before applying it.`n`nApply now?", "Apply Configuration", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning, [System.Windows.MessageBoxResult]::No)
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
            Start-ToolsMutation -Command 'Invoke-WinGetConfiguration' -Parameters @{ FilePath = $configPathBox.Text } -TriggerButton $configApplyBtn `
                -SuccessMessage 'Configuration applied.' -FailureMessage 'Configuration apply failed.'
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
            Start-ToolsMutation -Command 'Invoke-WinGetConfigurationHistory' -Parameters @{ HistoryIdentifier = $historyBox.Text } -TriggerButton $historyApplyBtn `
                -SuccessMessage 'Configuration history applied.' -FailureMessage 'Configuration history apply failed.'
        })
        $exportAllBtn.Add_Click({
            Start-ToolsMutation -Command 'Export-WinGetConfiguration' -Parameters @{ OutputPath = $exportPathBox.Text; All = $true } -TriggerButton $exportAllBtn `
                -SuccessMessage 'Configuration export completed.' -FailureMessage 'Configuration export failed.'
        })
        $exportPackageBtn.Add_Click({
            Start-ToolsMutation -Command 'Export-WinGetConfiguration' -Parameters @{ OutputPath = $exportPathBox.Text; PackageId = $exportPackageBox.Text } -TriggerButton $exportPackageBtn `
                -SuccessMessage 'Package configuration exported.' -FailureMessage 'Package configuration export failed.'
        })
        $exportResourceBtn.Add_Click({
            Start-ToolsMutation -Command 'Export-WinGetConfiguration' -Parameters @{ OutputPath = $exportPathBox.Text; Module = $exportModuleBox.Text; Resource = $exportResourceBox.Text } -TriggerButton $exportResourceBtn `
                -SuccessMessage 'Resource configuration exported.' -FailureMessage 'Resource configuration export failed.'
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
                if ($ctx.Job) {
                    Stop-Job -Job $ctx.Job -ErrorAction SilentlyContinue
                    Remove-Job -Job $ctx.Job -Force -ErrorAction SilentlyContinue
                }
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
