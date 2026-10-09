Describe 'Elevated relaunch of the GUI' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/WinGet.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    Context 'Get-ElevationRelaunchArguments' {
        It 'forwards the options the user started the app with, not just -UIMode' {
            $bound = @{
                UIMode             = 'GUI'
                JsonFilePath       = 'C:\My Lists\work apps.json'
                ShowDiscoveredApps = [switch]$true
                DebugMode          = [switch]$true
            }
            $argString = Get-ElevationRelaunchArguments -ScriptPath 'C:\Tools\Win Get\winget-gui-manager.ps1' -BoundParameters $bound -UIMode 'GUI'

            $argString | Should -Match '-File "C:\\Tools\\Win Get\\winget-gui-manager\.ps1"'
            $argString | Should -Match '-UIMode GUI'
            $argString | Should -Match '-JsonFilePath "C:\\My Lists\\work apps\.json"'
            $argString | Should -Match '-ShowDiscoveredApps(\s|$)'
            $argString | Should -Match '-DebugMode(\s|$)'
        }

        It 'does not forward a switch that was not set, and does not repeat -UIMode' {
            $bound = @{ UIMode = 'GUI'; DebugMode = [switch]$false }
            $argString = Get-ElevationRelaunchArguments -ScriptPath 'C:\app.ps1' -BoundParameters $bound -UIMode 'GUI'
            $argString | Should -Not -Match 'DebugMode'
            ([regex]::Matches($argString, '-UIMode')).Count | Should -Be 1
        }

        It 'works without any bound parameters' {
            Get-ElevationRelaunchArguments -ScriptPath 'C:\app.ps1' -UIMode 'GUI' | Should -Match '^-NoProfile -ExecutionPolicy Bypass -File C:\\app\.ps1 -UIMode GUI$'
        }

        It 'quotes a value that contains a double quote so it cannot break out into extra arguments' {
            $bound = @{ JsonFilePath = 'C:\a"b.json' }
            $argString = Get-ElevationRelaunchArguments -ScriptPath 'C:\app.ps1' -BoundParameters $bound -UIMode 'GUI'
            $argString | Should -Match '-JsonFilePath "C:\\a\\"b\.json"'
        }
    }

    Context 'Get-ElevationHostExecutable' {
        It 'relaunches in the same PowerShell that is running now (pwsh stays pwsh, powershell stays powershell)' {
            $current = (Get-Process -Id $PID).Path
            Get-ElevationHostExecutable | Should -Be $current
        }
    }
}
