Describe 'Dependency parsing and batching with real winget shapes' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','Infra/DependencyResolver.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }

    Context 'ConvertFrom-WinGetDependencyOutput' {
        It 'extracts bare package ids from the real `winget show` layout (winget 1.29, Microsoft.WindowsTerminal)' {
            # Captured from the real tool: nested heading + id with a version constraint.
            $raw = @(
                'Found Windows Terminal [Microsoft.WindowsTerminal]',
                'Version: 1.25.2733.0',
                'Installer:',
                '  Installer Type: msix',
                '  Installer Url: https://github.com/microsoft/terminal/releases/download/v1.25.2733.0/Microsoft.WindowsTerminal_1.25.2733.0_8wekyb3d8bbwe.msixbundle',
                '  Offline Distribution Supported: true',
                '  Dependencies:',
                '    - Package Dependencies:',
                '        Microsoft.UI.Xaml.2.8 [>= 8.2306.22001.0]'
            ) -join "`r`n"
            $deps = @(ConvertFrom-WinGetDependencyOutput -Output $raw)
            $deps | Should -Be @('Microsoft.UI.Xaml.2.8')
        }

        It 'ignores Windows feature / library / external dependency sections (not winget packages)' {
            $raw = @(
                'Installer:',
                '  Dependencies:',
                '    - Windows Features:',
                '        Microsoft-Windows-Subsystem-Linux',
                '    - Windows Libraries:',
                '        Some.Native.Library',
                '    - Package Dependencies:',
                '        Foo.Bar [>= 1.0]',
                '        Baz.Qux',
                '    - External Dependencies:',
                '        Some external thing',
                '  Installer Url: https://example.invalid/x.exe'
            ) -join "`n"
            @(ConvertFrom-WinGetDependencyOutput -Output $raw) | Should -Be @('Foo.Bar', 'Baz.Qux')
        }

        It 'stops at the next key that has the same indentation as the Dependencies heading' {
            $raw = @(
                '  Dependencies:',
                '    - Package Dependencies:',
                '        Foo.Bar',
                '  Installer Url: https://example.invalid/Not.A.Dependency',
                '  Release Date: 2026-01-01'
            ) -join "`n"
            @(ConvertFrom-WinGetDependencyOutput -Output $raw) | Should -Be @('Foo.Bar')
        }

        It 'still understands the older inline form' {
            @(ConvertFrom-WinGetDependencyOutput -Output "Dependencies: Foo.Bar, Baz.Qux") | Should -Be @('Foo.Bar', 'Baz.Qux')
        }

        It 'never returns text that is not a package id' {
            $raw = "Installer:`n  Dependencies:`n    - Package Dependencies:`n        not an id at all`n        Valid.Id"
            @(ConvertFrom-WinGetDependencyOutput -Output $raw) | Should -Be @('Valid.Id')
        }

        It 'returns nothing when there is no Dependencies block' {
            @(ConvertFrom-WinGetDependencyOutput -Output "Version: 1.0`nPublisher: X").Count | Should -Be 0
            @(ConvertFrom-WinGetDependencyOutput -Output '').Count | Should -Be 0
        }
    }

    Context 'New-DependencyGraph fail-closed limits' {
        It 'enforces MaxNodes for transitive dependencies' {
            Mock Get-PackageDependencies { [PSCustomObject]@{ Success = $true; Dependencies = @('B.App', 'C.App') } }
            $app = [ApplicationInfo]::new('A', 'A.App')

            { New-DependencyGraph -Applications @($app) -MaxNodes 1 } | Should -Throw
        }

        It 'does not treat a failed dependency lookup as a leaf' {
            Mock Get-PackageDependencies { [PSCustomObject]@{ Success = $false; Dependencies = @() } }
            $app = [ApplicationInfo]::new('A', 'A.App')

            { New-DependencyGraph -Applications @($app) } | Should -Throw
        }
    }

    Context 'Get-ParallelBatches' {
        It 'orders a selected chain correctly when the middle of the chain hangs off an UNSELECTED dependency' {
            # X -> Y -> Z. Only X and Y are selected; Z is a transitive dependency that is not installed by us.
            Mock Get-PackageDependencies {
                switch ($PackageId) {
                    'X.App' { return [pscustomobject]@{ Success = $true; Dependencies = @('Y.App') } }
                    'Y.App' { return [pscustomobject]@{ Success = $true; Dependencies = @('Z.App') } }
                    default { return [pscustomobject]@{ Success = $true; Dependencies = @() } }
                }
            }
            $x = [ApplicationInfo]::new('X', 'X.App')
            $y = [ApplicationInfo]::new('Y', 'Y.App')

            # The old fallback force-added an arbitrary remaining key, so the result depended on hash order.
            1..12 | ForEach-Object {
                $batches = @(Get-ParallelBatches -Applications @($x, $y) -IncludeDependencies)
                $yBatch = ($batches | Where-Object { $_.PackageIds -contains 'Y.App' }).Batch
                $xBatch = ($batches | Where-Object { $_.PackageIds -contains 'X.App' }).Batch
                $xBatch | Should -BeGreaterThan $yBatch
            }
        }

        It 'still makes progress on a genuine cycle instead of looping forever' {
            Mock Get-PackageDependencies {
                switch ($PackageId) {
                    'A.App' { return [pscustomobject]@{ Success = $true; Dependencies = @('B.App') } }
                    'B.App' { return [pscustomobject]@{ Success = $true; Dependencies = @('A.App') } }
                    default { return [pscustomobject]@{ Success = $true; Dependencies = @() } }
                }
            }
            Mock Write-LogMessage {}
            $a = [ApplicationInfo]::new('A', 'A.App')
            $b = [ApplicationInfo]::new('B', 'B.App')
            $batches = @(Get-ParallelBatches -Applications @($a, $b) -IncludeDependencies)
            @($batches | ForEach-Object { $_.PackageIds }) | Should -HaveCount 2
        }
    }
}
