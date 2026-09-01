Describe 'Get-WinGetProgressPhase' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1',
                'Core/Config.ps1', 'Core/IncrementalState.ps1', 'Core/CacheOptimizer.ps1', 'Core/Monitoring.ps1',
                'Infra/Parser.ps1', 'Infra/WinGet.ps1', 'Infra/CacheManager.ps1', 'Infra/StateStore.ps1',
                'Infra/DependencyResolver.ps1', 'Infra/RepairEngine.ps1', 'App/Services.ps1', 'App/Database.ps1',
                'App/Security.ps1', 'Infra/Persistence.ps1', 'Infra/Reporting.ps1', 'UI/Resources.ps1',
                'UI/Presenters.ps1', 'UI/Components.ps1', 'UI/Handlers.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        function script:U([byte[]]$b) { [System.Text.Encoding]::UTF8.GetString($b) }
    }

    It 'has no non-ASCII bytes left anywhere in the Handlers tree' {
        # This assertion was written when Handlers.ps1 held all 3,700 lines. After the split
        # it would only guard a 49-line aggregator, so it must walk the sub-modules too --
        # otherwise it passes vacuously while the code it was meant to protect goes unchecked.
        $paths = @(Join-Path (Get-AppModuleRoot) 'UI\Handlers.ps1')
        $paths += (Get-ChildItem -LiteralPath (Join-Path (Get-AppModuleRoot) 'UI\Handlers') -Filter '*.ps1' -File).FullName
        @($paths).Count | Should -BeGreaterThan 10 -Because 'the aggregator plus ten sub-modules must all be covered'

        $offenders = @()
        foreach ($p in $paths) {
            if (@([System.IO.File]::ReadAllBytes($p) | Where-Object { $_ -gt 127 }).Count -gt 0) {
                $offenders += (Split-Path $p -Leaf)
            }
        }
        $offenders -join ', ' | Should -BeNullOrEmpty
    }

    It 'detects English phases' {
        (Get-WinGetProgressPhase -OutputLine 'Found Git [Git.Git]').Phase                  | Should -Be 'Found'
        (Get-WinGetProgressPhase -OutputLine 'Downloading installer').Phase                | Should -Be 'Downloading'
        (Get-WinGetProgressPhase -OutputLine 'Successfully verified installer hash').Phase | Should -Be 'Verified'
        (Get-WinGetProgressPhase -OutputLine 'Starting package install...').Phase          | Should -Be 'Installing'
        (Get-WinGetProgressPhase -OutputLine 'Successfully installed').Phase               | Should -Be 'Installed'
    }

    It 'detects Chinese phases (regression: these never matched before)' {
        (Get-WinGetProgressPhase -OutputLine (U(0xE5,0xB7,0xB2,0xE6,0x89,0xBE,0xE5,0x88,0xB0))).Phase | Should -Be 'Found'
        (Get-WinGetProgressPhase -OutputLine (U(0xE6,0xAD,0xA3,0xE5,0x9C,0xA8,0xE4,0xB8,0x8B,0xE8,0xBD,0xBD))).Phase | Should -Be 'Downloading'
        (Get-WinGetProgressPhase -OutputLine (U(0xE5,0xB7,0xB2,0xE9,0xAA,0x8C,0xE8,0xAF,0x81))).Phase | Should -Be 'Verified'
        (Get-WinGetProgressPhase -OutputLine (U(0xE5,0xBC,0x80,0xE5,0xA7,0x8B,0xE8,0xBD,0xAF,0xE4,0xBB,0xB6,0xE5,0xAE,0x89,0xE8,0xA3,0x85))).Phase | Should -Be 'Installing'
    }

    It 'reports byte progress as Downloading with a detail line' {
        $result = Get-WinGetProgressPhase -OutputLine '12.5 MB / 40.0 MB'
        $result.Phase  | Should -Be 'Downloading'
        $result.Detail | Should -Be 'Downloaded 12.5 MB / 40.0 MB'
    }

    It 'returns a null phase for unrelated output' {
        (Get-WinGetProgressPhase -OutputLine 'some unrelated text').Phase | Should -BeNullOrEmpty
    }

    It 'tolerates an empty line' {
        { Get-WinGetProgressPhase -OutputLine '' } | Should -Not -Throw
        (Get-WinGetProgressPhase -OutputLine '').Phase | Should -BeNullOrEmpty
    }
}
