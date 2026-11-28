Describe 'Initialize-BulkOperationRunspace defines module commands (A-C2)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
        $script:root = Get-AppModuleRoot
        foreach ($m in @(
            'Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1',
            'Core/Config.ps1','Core/IncrementalState.ps1','Core/CacheOptimizer.ps1','Core/Monitoring.ps1',
            'Infra/Parser.ps1','Infra/WinGet.ps1','Infra/CacheManager.ps1','Infra/StateStore.ps1',
            'Infra/DependencyResolver.ps1','Infra/RepairEngine.ps1','App/Services.ps1','App/Database.ps1',
            'App/Security.ps1','Infra/Persistence.ps1','Infra/Reporting.ps1','UI/Resources.ps1',
            'UI/Presenters.ps1','UI/Components.ps1','UI/Handlers.ps1')) {
            . (Join-Path $script:root $m)
        }
        $Script:ModuleRootAbsolute = $script:root
    }

    It 'produces a runspace where Invoke-ApplicationOperation is defined and callable' {
        $app = [ApplicationInfo]::new('Git', 'Git.Git')
        $progress = [hashtable]::Synchronized(@{})
        $info = Initialize-BulkOperationRunspace -Applications @($app) -OperationType 'Install' -BulkProgress $progress
        try {
            $ps = [powershell]::Create()
            $ps.Runspace = $info.Runspace
            $defined = $ps.AddScript('[bool](Get-Command Invoke-ApplicationOperation -ErrorAction SilentlyContinue)').Invoke()
            $helperDefined = $ps.AddScript('[bool](Get-Command Invoke-BulkApplicationItem -ErrorAction SilentlyContinue)').Invoke()
            $repairDefined = $ps.AddScript('[bool](Get-Command Invoke-ApplicationRepair -ErrorAction SilentlyContinue)').Invoke()
            $ps.Dispose()
            $defined[0] | Should -Be $true
            $helperDefined[0] | Should -Be $true
            $repairDefined[0] | Should -Be $true
        }
        finally {
            if ($info) {
                try { $info.PowerShell.Dispose() } catch {}
                try { $info.Runspace.Close(); $info.Runspace.Dispose() } catch {}
            }
        }
    }
}
