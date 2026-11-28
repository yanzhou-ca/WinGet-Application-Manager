Describe 'Remediation UI lifecycle safety' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
        foreach ($m in @(
            'Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1',
            'Core/Config.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','Infra/RepairEngine.ps1',
            'App/Services.ps1','App/Database.ps1','App/Security.ps1','UI/Resources.ps1',
            'UI/Presenters.ps1','UI/Components.ps1','UI/Handlers.ps1'
        )) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $Script:ModuleRootAbsolute = Get-AppModuleRoot
        $script:realStartJob = Get-Command Start-Job -CommandType Cmdlet
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }
    BeforeEach {
        $Script:ActiveBulkOperation = $null
        $Script:SearchGeneration = 0
        $Script:ToolsRefreshGeneration = 0
        $Script:State.SearchResults = @{}
        Mock Write-LogMessage {}
        Mock Update-AllUIElements {}
        Mock Register-UiBackgroundJob {}
        Mock Unregister-UiBackgroundJob {}
    }

    It 'discards a search result when a newer refresh invalidates its generation' {
        $list = New-Object System.Windows.Controls.ListView
        $tab = New-Object System.Windows.Controls.TabItem
        $tab.Content = $list
        $tabs = New-Object System.Windows.Controls.TabControl
        $tabs.Items.Add($tab) | Out-Null
        $Script:State.GUI.MainTabControl = $tabs
        $Script:State.GUI.SearchResultsList = $list
        $Script:State.GUI.SearchBox = New-Object System.Windows.Controls.TextBox
        $Script:State.GUI.SearchBox.Text = 'Old'
        $Script:State.GUI.SearchBtn = New-Object System.Windows.Controls.Button
        $Script:State.GUI.StatusMessage = New-Object System.Windows.Controls.TextBlock
        $Script:State.GUI.ProgressBar = New-Object System.Windows.Controls.ProgressBar
        $Script:State.GUI.CancelButton = New-Object System.Windows.Controls.Button
        $Script:State.GUI.OperationDetail = New-Object System.Windows.Controls.TextBlock
        $job = & $script:realStartJob -ScriptBlock { 'done' }
        Wait-Job -Job $job -Timeout 5 | Out-Null
        Mock Start-Job { $job }
        Mock Receive-Job { [pscustomobject]@{ SearchResults = @([pscustomobject]@{ Name = 'Old'; PackageId = 'Old.Git'; Source = 'winget' }); CircuitBreaker = $null; Success = $true } }
        Mock Remove-Job {}

        Invoke-SearchCommand
        $Script:SearchGeneration++
        $Script:State.SearchResults = @{}
        $frame = New-Object System.Windows.Threading.DispatcherFrame
        $timeout = New-Object System.Windows.Threading.DispatcherTimer
        $timeout.Interval = [TimeSpan]::FromSeconds(2)
        $timeout.Add_Tick({ $this.Stop(); $frame.Continue = $false })
        $timeout.Start()
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
        $timeout.Stop()

        $Script:State.SearchResults.ContainsKey('Old.Git') | Should -BeFalse
    }

    It 'discards an older tools refresh when a newer generation has started' {
        $list = New-Object System.Windows.Controls.ListBox
        $button = New-Object System.Windows.Controls.Button
        $job = & $script:realStartJob -ScriptBlock { 'done' }
        Wait-Job -Job $job -Timeout 5 | Out-Null
        Mock Start-Job { $job }
        Mock Receive-Job { [pscustomobject]@{ Success = $true; Rows = @([pscustomobject]@{ Display = 'OLD' }); ErrorMessage = '' } }
        Mock Remove-Job {}

        Start-WinGetToolsListRefresh -Kind Sources -ListControl $list -TriggerButton $button
        $Script:ToolsRefreshGeneration++
        $frame = New-Object System.Windows.Threading.DispatcherFrame
        $timeout = New-Object System.Windows.Threading.DispatcherTimer
        $timeout.Interval = [TimeSpan]::FromSeconds(2)
        $timeout.Add_Tick({ $this.Stop(); $frame.Continue = $false })
        $timeout.Start()
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
        $timeout.Stop()

        @($list.Items) | Should -Not -Contain 'OLD'
    }

    It 'runs tools mutations in the background and invokes the success callback' {
        $button = New-Object System.Windows.Controls.Button
        $job = & $script:realStartJob -ScriptBlock { 'done' }
        Wait-Job -Job $job -Timeout 5 | Out-Null
        Mock Start-Job { $job }
        Mock Receive-Job { [pscustomobject]@{ Success = $true; ErrorMessage = '' } }
        Mock Remove-Job {}
        $script:toolsCallbackInvoked = $false

        Start-ToolsMutation -Command 'Add-WinGetSource' -Parameters @{ Name = 'corp'; Argument = 'https://example.invalid' } `
            -TriggerButton $button -SuccessMessage 'saved' -FailureMessage 'failed' `
            -OnSuccess { $script:toolsCallbackInvoked = $true } -ShowResult:$false
        $frame = New-Object System.Windows.Threading.DispatcherFrame
        $timeout = New-Object System.Windows.Threading.DispatcherTimer
        $timeout.Interval = [TimeSpan]::FromSeconds(2)
        $timeout.Add_Tick({ $this.Stop(); $frame.Continue = $false })
        $timeout.Start()
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
        $timeout.Stop()

        $script:toolsCallbackInvoked | Should -BeTrue
        $button.IsEnabled | Should -BeTrue
    }

    It 'guards bulk runspace initialization with an active-operation check' {
        $path = Join-Path (Get-AppModuleRoot) 'UI/Handlers/BulkOperations.ps1'
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        $function = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Start-BulkOperation' }, $true)
        $text = $function.Extent.Text
        $guardIndex = $text.IndexOf('$Script:ActiveBulkOperation', [System.StringComparison]::Ordinal)
        $initIndex = $text.IndexOf('Initialize-BulkOperationRunspace', [System.StringComparison]::Ordinal)

        $guardIndex | Should -BeGreaterOrEqual 0
        $guardIndex | Should -BeLessThan $initIndex
    }
}
