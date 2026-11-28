Describe 'UI callback and targeting safety' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
        foreach ($m in @(
            'Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1',
            'Core/Config.ps1','Core/IncrementalState.ps1','Core/CacheOptimizer.ps1','Core/Monitoring.ps1',
            'Infra/Parser.ps1','Infra/WinGet.ps1','Infra/CacheManager.ps1','Infra/StateStore.ps1',
            'Infra/DependencyResolver.ps1','Infra/RepairEngine.ps1','App/Services.ps1','App/Database.ps1',
            'App/Security.ps1','Infra/Persistence.ps1','Infra/Reporting.ps1','UI/Resources.ps1',
            'UI/Presenters.ps1','UI/Components.ps1','UI/Handlers.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $Script:ModuleRootAbsolute = Get-AppModuleRoot
        $script:realStartJob = Get-Command Start-Job -CommandType Cmdlet
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'

        function script:New-UiApp {
            param([string]$Id)
            $app = [ApplicationInfo]::new($Id, $Id)
            $app.Source = 'winget'
            $app.IsInstalled = $true
            $app.AvailableVersion = '1.0'
            return $app
        }
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }

    It 'uses the right-clicked application for every context-menu action when checkboxes disagree' {
        $checked = New-UiApp 'Checked.App'
        $focused = New-UiApp 'Focused.App'
        $list = New-Object System.Windows.Controls.ListView
        $list.Items.Add($checked) | Out-Null
        $list.Items.Add($focused) | Out-Null
        $list.SelectedItem = $focused
        Mock Get-CheckboxSelectedApps { @($checked) }

        $menu = New-ApplicationContextMenu -ListView $list -ForMyListTab $false
        $install = @($menu.Items | Where-Object { $_.Header -like 'Install/Update*' })[0]
        $details = @($menu.Items | Where-Object { $_.Header -eq 'Show Details' })[0]

        $install.Header | Should -Match 'Focused\.App'
        $install.Tag[0].PackageId | Should -Be 'Focused.App'
        $details.Tag.PackageId | Should -Be 'Focused.App'
    }

    It 'preserves progress cancel and message state through the dispatcher callback' {
        $Script:State.GUI.ProgressBar = New-Object System.Windows.Controls.ProgressBar
        $Script:State.GUI.CancelButton = New-Object System.Windows.Controls.Button
        $Script:State.GUI.StatusMessage = New-Object System.Windows.Controls.TextBlock
        $Script:State.GUI.OperationDetail = New-Object System.Windows.Controls.TextBlock

        Show-Progress -WithCancel -Message 'Applying updates'
        [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke({}, [System.Windows.Threading.DispatcherPriority]::Background)

        $Script:State.GUI.ProgressBar.Visibility | Should -Be 'Visible'
        $Script:State.GUI.CancelButton.Visibility | Should -Be 'Visible'
        $Script:State.GUI.StatusMessage.Text | Should -Be 'Applying updates'
    }

    It 'converts a thrown per-item bulk operation into a failed result instead of aborting the runspace' {
        $app = [PSCustomObject]@{ Name = 'Bad'; PackageId = 'Bad.App'; Source = 'winget'; IsInstalled = $false; HasUpdate = $false }
        Mock Invoke-ApplicationOperation { throw 'Simulated installer failure' }

        $result = Invoke-BulkApplicationItem -Application $app -OperationType Install -ProgressState @{}

        $result.Success | Should -BeFalse
        $result.PackageId | Should -Be 'Bad.App'
        $result.ErrorMessage | Should -Match 'Simulated installer failure'
    }

    It 'stores the operation summary report on the export button for late callback use' {
        $report = [PSCustomObject]@{ OperationType = 'Install'; SuccessCount = 1; FailureCount = 0; Results = @() }

        $button = New-OperationSummaryExportButton -Report $report

        [object]::ReferenceEquals($button.Tag.Report, $report) | Should -BeTrue
    }

    It 'keeps the originating search term in timer state for the completion header' {
        $searchList = New-Object System.Windows.Controls.ListView
        $tab = New-Object System.Windows.Controls.TabItem
        $tab.Content = $searchList
        $tabs = New-Object System.Windows.Controls.TabControl
        $tabs.Items.Add($tab) | Out-Null
        $Script:State.GUI.MainTabControl = $tabs
        $Script:State.GUI.SearchResultsList = $searchList
        $Script:State.GUI.SearchBox = New-Object System.Windows.Controls.TextBox
        $Script:State.GUI.SearchBox.Text = 'Git'
        $Script:State.GUI.SearchBtn = New-Object System.Windows.Controls.Button
        $Script:State.GUI.StatusMessage = New-Object System.Windows.Controls.TextBlock
        $Script:State.GUI.ProgressBar = New-Object System.Windows.Controls.ProgressBar
        $Script:State.GUI.CancelButton = New-Object System.Windows.Controls.Button
        $Script:State.GUI.OperationDetail = New-Object System.Windows.Controls.TextBlock
        $Script:State.LastSearchTerm = $null
        Mock Register-UiBackgroundJob {}
        Mock Unregister-UiBackgroundJob {}
        Mock Update-AllUIElements {}
        Mock Write-LogMessage {}
        Mock Start-Job {
            $payload = [PSCustomObject]@{ SearchResults = @(); CircuitBreaker = $null; Success = $true }
            return & $script:realStartJob -ScriptBlock { param($Value) $Value } -ArgumentList $payload
        }

        Invoke-SearchCommand
        $frame = New-Object System.Windows.Threading.DispatcherFrame
        $timeout = New-Object System.Windows.Threading.DispatcherTimer
        $timeout.Interval = [TimeSpan]::FromSeconds(3)
        $timeout.Add_Tick({ $this.Stop(); $frame.Continue = $false })
        $timeout.Start()
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
        $timeout.Stop()

        $tab.Header | Should -Match 'Git'
    }
}
