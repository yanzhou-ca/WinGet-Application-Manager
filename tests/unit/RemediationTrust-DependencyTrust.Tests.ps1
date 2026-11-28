Describe 'RemediationTrust dependency identity and selected versions' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1', 'Infra/WinGet.ps1', 'Infra/DependencyResolver.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    BeforeEach {
        $Script:State.PinRegistry.Clear()
        $script:dependencyLookups = [System.Collections.Generic.List[object]]::new()
    }

    Context 'ConvertFrom-WinGetDependencyOutput' {
        It 'extracts package-shaped lines under localized headings' {
            # Keep the source ASCII while exercising real German headings at runtime.
            $localizedDependencies = -join (0x41, 0x62, 0x68, 0xE4, 0x6E, 0x67, 0x69, 0x67, 0x6B, 0x65, 0x69, 0x74, 0x65, 0x6E, 0x3A | ForEach-Object { [char]$_ })
            $localizedPackageHeading = -join (0x50, 0x61, 0x6B, 0x65, 0x74, 0x61, 0x62, 0x68, 0xE4, 0x6E, 0x67, 0x69, 0x67, 0x6B, 0x65, 0x69, 0x74, 0x65, 0x6E | ForEach-Object { [char]$_ })
            $raw = @(
                $localizedDependencies,
                ('  - ' + $localizedPackageHeading + ':'),
                '      Contoso.Lib [>= 1.0]',
                '      Fabrikam.Tool',
                '  - Nicht installierbare Dinge:',
                '      Dies ist kein Paket',
                '  Installer-URL: https://example.invalid/Not.A.Package'
            ) -join "`r`n"

            @(ConvertFrom-WinGetDependencyOutput -Output $raw) | Should -Be @('Contoso.Lib', 'Fabrikam.Tool')
        }

        It 'deduplicates package identities case-insensitively while preserving the first spelling' {
            $raw = @(
                'Dependencies:',
                '  Contoso.Lib [>= 1.0]',
                '  contoso.lib [< 2.0]'
            ) -join "`n"

            @(ConvertFrom-WinGetDependencyOutput -Output $raw) | Should -Be @('Contoso.Lib')
        }

        It 'recognizes dependency headings in English, German, French, Japanese, Korean, and Chinese' {
            $headingCases = @(
                @{ Name = 'English'; Heading = 'Dependencies' }
                @{ Name = 'German'; Heading = (-join (0x41, 0x62, 0x68, 0xE4, 0x6E, 0x67, 0x69, 0x67, 0x6B, 0x65, 0x69, 0x74, 0x65, 0x6E | ForEach-Object { [char]$_ })) }
                @{ Name = 'French'; Heading = (-join (0x44, 0xE9, 0x70, 0x65, 0x6E, 0x64, 0x61, 0x6E, 0x63, 0x65, 0x73 | ForEach-Object { [char]$_ })) }
                @{ Name = 'Japanese'; Heading = (-join (0x4F9B, 0x5B58, 0x95A2, 0x4FC2 | ForEach-Object { [char]$_ })) }
                @{ Name = 'Korean'; Heading = (-join (0xC885, 0xC18D, 0xC131 | ForEach-Object { [char]$_ })) }
                @{ Name = 'Simplified Chinese'; Heading = (-join (0x4F9D, 0x8D56, 0x9879 | ForEach-Object { [char]$_ })) }
                @{ Name = 'Traditional Chinese'; Heading = (-join (0x76F8, 0x4F9D, 0x6027 | ForEach-Object { [char]$_ })) }
            )

            foreach ($case in $headingCases) {
                $raw = ($case.Heading + ":`n  - Contoso.Lib [>= 1.0]")
                @(ConvertFrom-WinGetDependencyOutput -Output $raw) | Should -Be @('Contoso.Lib') -Because "$($case.Name) dependency headings must be recognized"
            }
        }

        It 'ignores description comma lists, bare ids outside dependency sections, and feature or library values' {
            $raw = @(
                'Description: Foo.Bar, Baz.Qux',
                'Bare.Outside',
                'Windows Features:',
                '  Feature.Package',
                'Windows Libraries:',
                '  Library.Package',
                'Dependencies:',
                '  - Package Dependencies:',
                '      Real.Dependency [>= 1.0]',
                '  - Windows Features:',
                '      Nested.Feature.Package',
                '  - Windows Libraries:',
                '      Nested.Library.Package'
            ) -join "`n"

            @(ConvertFrom-WinGetDependencyOutput -Output $raw) | Should -Be @('Real.Dependency')
        }
    }

    Context 'New-DependencyGraph' {
        It 'merges case variants into one dependency node and one install-order edge' {
            $a = [ApplicationInfo]::new('A', 'A.App')
            $a.DesiredVersion = '1.0'
            $b = [ApplicationInfo]::new('B', 'B.App')
            $b.DesiredVersion = '2.0'
            Mock Get-PackageDependencies {
                param($PackageId, $Version)
                $script:dependencyLookups.Add([PSCustomObject]@{ PackageId = $PackageId; Version = $Version })
                $dependencies = if ($PackageId -eq 'A.App') { @('b.app') } else { @() }
                [PSCustomObject]@{ Success = $true; Dependencies = $dependencies }
            }

            $graph = New-DependencyGraph -Applications @($a, $b)
            $nodes = Get-DependencyGraphNodes -DependencyGraph $graph

            $nodes.Count | Should -Be 2
            $graph.ContainsKey('B.APP') | Should -BeTrue
            @($graph['A.App'].Dependencies).Count | Should -Be 1
            $graph['A.App'].Dependencies[0] | Should -Be 'B.App'
            @($graph['b.app'].Dependents).Count | Should -Be 1
            $topo = Get-TopologicalSort -DependencyGraph $graph
            $topo.Cycles.Count | Should -Be 0
            $topo.InstallOrder | Should -Be @('B.App', 'A.App')
            @($script:dependencyLookups | Where-Object { $_.PackageId -eq 'B.App' }).Count | Should -Be 1
        }

        It 'preserves a selected DesiredVersion when a dependency encounters that package first' {
            $b = [ApplicationInfo]::new('B', 'B.App')
            $b.DesiredVersion = '2.0.0'
            $a = [ApplicationInfo]::new('A', 'A.App')
            Mock Get-PackageDependencies {
                param($PackageId, $Version)
                $script:dependencyLookups.Add([PSCustomObject]@{ PackageId = $PackageId; Version = $Version })
                $dependencies = if ($PackageId -eq 'A.App') { @('b.app') } else { @() }
                [PSCustomObject]@{ Success = $true; Dependencies = $dependencies }
            }

            $graph = New-DependencyGraph -Applications @($b, $a)

            $graph['B.App'].Version | Should -Be '2.0.0'
            @($script:dependencyLookups | Where-Object { $_.PackageId -eq 'B.App' }).Count | Should -Be 1
            @($script:dependencyLookups | Where-Object { $_.PackageId -eq 'B.App' -and $_.Version -eq '2.0.0' }).Count | Should -Be 1
        }

        It 'preserves PinnedVersion ahead of DesiredVersion for a selected dependency' {
            $b = [ApplicationInfo]::new('B', 'B.App')
            $b.DesiredVersion = '9.9.9'
            $b | Add-Member -MemberType NoteProperty -Name PinnedVersion -Value '2.0.0'
            $a = [ApplicationInfo]::new('A', 'A.App')
            Mock Get-PackageDependencies {
                param($PackageId, $Version)
                $script:dependencyLookups.Add([PSCustomObject]@{ PackageId = $PackageId; Version = $Version })
                $dependencies = if ($PackageId -eq 'A.App') { @('B.App') } else { @() }
                [PSCustomObject]@{ Success = $true; Dependencies = $dependencies }
            }

            $graph = New-DependencyGraph -Applications @($b, $a)

            $graph['B.App'].Version | Should -Be '2.0.0'
            @($script:dependencyLookups | Where-Object { $_.PackageId -eq 'B.App' -and $_.Version -eq '2.0.0' }).Count | Should -Be 1
        }

        It 'uses a case-insensitive PinRegistry selection when no PinnedVersion property is carried' {
            $Script:State.PinRegistry['b.app'] = '3.0.0'
            $b = [ApplicationInfo]::new('B', 'B.App')
            $b.DesiredVersion = '9.9.9'
            $a = [ApplicationInfo]::new('A', 'A.App')
            Mock Get-PackageDependencies {
                param($PackageId, $Version)
                $script:dependencyLookups.Add([PSCustomObject]@{ PackageId = $PackageId; Version = $Version })
                $dependencies = if ($PackageId -eq 'A.App') { @('B.App') } else { @() }
                [PSCustomObject]@{ Success = $true; Dependencies = $dependencies }
            }

            $graph = New-DependencyGraph -Applications @($b, $a)

            $graph['B.App'].Version | Should -Be '3.0.0'
            @($script:dependencyLookups | Where-Object { $_.PackageId -eq 'B.App' -and $_.Version -eq '3.0.0' }).Count | Should -Be 1
        }

        It 'uses the registry pin ahead of conflicting carried and desired versions during dependency lookup' {
            $Script:State.PinRegistry['b.app'] = '3.0.0'
            $b = [ApplicationInfo]::new('B', 'B.App')
            $b.DesiredVersion = '9.9.9'
            $b | Add-Member -MemberType NoteProperty -Name PinnedVersion -Value '8.0.0'
            $a = [ApplicationInfo]::new('A', 'A.App')
            Mock Get-PackageDependencies {
                param($PackageId, $Version)
                $script:dependencyLookups.Add([PSCustomObject]@{ PackageId = $PackageId; Version = $Version })
                $dependencies = if ($PackageId -eq 'A.App') { @('B.App') } else { @() }
                [PSCustomObject]@{ Success = $true; Dependencies = $dependencies }
            }

            $graph = New-DependencyGraph -Applications @($b, $a)

            $graph['B.App'].Version | Should -Be '3.0.0'
            @($script:dependencyLookups | Where-Object { $_.PackageId -eq 'B.App' -and $_.Version -eq '3.0.0' }).Count | Should -Be 1
            @($script:dependencyLookups | Where-Object { $_.PackageId -eq 'B.App' -and $_.Version -ne '3.0.0' }).Count | Should -Be 0
        }

        It 'rejects conflicting selected versions for duplicate case-variant identities' {
            $first = [ApplicationInfo]::new('Contoso', 'Contoso.App')
            $first.DesiredVersion = '1.0.0'
            $second = [ApplicationInfo]::new('Contoso', 'contoso.app')
            $second.DesiredVersion = '2.0.0'
            Mock Get-PackageDependencies {
                [PSCustomObject]@{ Success = $true; Dependencies = @() }
            }

            { New-DependencyGraph -Applications @($first, $second) } | Should -Throw '*Conflicting selected versions*contoso.app*'
        }

        It 'collapses duplicate case-variant selections with the same version' {
            $first = [ApplicationInfo]::new('Contoso', 'Contoso.App')
            $first.DesiredVersion = '1.0.0'
            $second = [ApplicationInfo]::new('Contoso', 'contoso.app')
            $second.DesiredVersion = '1.0.0'
            Mock Get-PackageDependencies {
                param($PackageId, $Version)
                [PSCustomObject]@{ Success = $true; Dependencies = @() }
            }

            $graph = New-DependencyGraph -Applications @($first, $second) -MaxNodes 1

            (Get-DependencyGraphNodes -DependencyGraph $graph).Count | Should -Be 1
            $graph['Contoso.App'].Version | Should -Be '1.0.0'
            $graph['_packageCount'] | Should -Be 2
        }

        It 'counts case-insensitive unique nodes for MaxNodes and still rejects an actual overflow' {
            $a = [ApplicationInfo]::new('A', 'A.App')
            Mock Get-PackageDependencies {
                param($PackageId, $Version)
                $dependencies = if ($PackageId -eq 'A.App') { @('b.app', 'B.APP') } else { @() }
                [PSCustomObject]@{ Success = $true; Dependencies = $dependencies }
            }

            $graph = New-DependencyGraph -Applications @($a) -MaxNodes 2
            (Get-DependencyGraphNodes -DependencyGraph $graph).Count | Should -Be 2

            { New-DependencyGraph -Applications @($a) -MaxNodes 1 } | Should -Throw '*maximum node limit of 1*'
        }
    }
}
