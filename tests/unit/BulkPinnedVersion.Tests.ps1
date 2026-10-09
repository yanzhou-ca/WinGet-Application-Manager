Describe 'Pinned versions reach the bulk-operation runspace' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','Infra/StateStore.ps1','App/Security.ps1','App/Services.ps1','UI/Handlers/BulkOperations.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach { $Script:State.PinRegistry.Clear() }

    Context 'Get-ApplicationOperationArguments' {
        It 'uses the version carried in the app''s PinnedVersion, ahead of DesiredVersion' {
            $bag = [PSCustomObject]@{ PackageId = 'Git.Git'; IsInstalled = $true; HasUpdate = $true; PinnedVersion = '1.2.3'; DesiredVersion = '9.9.9' }
            $args = Get-ApplicationOperationArguments -Application $bag -OperationType Install
            $versionIndex = [array]::IndexOf($args, '--version')
            $versionIndex | Should -BeGreaterOrEqual 0
            $args[$versionIndex + 1] | Should -Be '1.2.3'
        }

        It 'falls back to DesiredVersion when nothing is pinned' {
            $bag = [PSCustomObject]@{ PackageId = 'Git.Git'; IsInstalled = $false; HasUpdate = $false; PinnedVersion = ''; DesiredVersion = '9.9.9' }
            $args = Get-ApplicationOperationArguments -Application $bag -OperationType Install
            $args[[array]::IndexOf($args, '--version') + 1] | Should -Be '9.9.9'
        }

        It 'still consults the local pin registry for in-process callers (console mode)' {
            $Script:State.PinRegistry['Git.Git'] = '4.5.6'
            $bag = [PSCustomObject]@{ PackageId = 'Git.Git'; IsInstalled = $true; HasUpdate = $true; DesiredVersion = '' }
            $args = Get-ApplicationOperationArguments -Application $bag -OperationType Install
            $args[[array]::IndexOf($args, '--version') + 1] | Should -Be '4.5.6'
        }
    }

    Context 'ConvertTo-BulkOperationAppBag' {
        It 'captures the pinned version from the main runspace''s pin registry' {
            $Script:State.PinRegistry['Git.Git'] = '2.0.0'
            $app = [ApplicationInfo]::new('Git', 'Git.Git')
            $bag = ConvertTo-BulkOperationAppBag -Application $app
            $bag.PackageId | Should -Be 'Git.Git'
            $bag.PinnedVersion | Should -Be '2.0.0'
        }

        It 'leaves PinnedVersion empty for an unpinned package and keeps the other fields' {
            $app = [ApplicationInfo]::new('Git', 'Git.Git')
            $app.IsInstalled = $true; $app.HasUpdate = $true; $app.DesiredVersion = '1.0'; $app.Source = 'winget'
            $bag = ConvertTo-BulkOperationAppBag -Application $app
            $bag.PinnedVersion | Should -BeNullOrEmpty
            $bag.IsInstalled | Should -BeTrue
            $bag.HasUpdate | Should -BeTrue
            $bag.DesiredVersion | Should -Be '1.0'
            $bag.Source | Should -Be 'winget'
        }
    }
}
