Describe 'Get-ParallelBatches ordering (C3)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','Infra/DependencyResolver.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'puts a dependency in an earlier batch than its dependent even when the dependency ID sorts first' {
        # Beta.App depends on Alpha.App; Alpha sorts alphabetically before Beta.
        Mock Get-PackageDependencies {
            if ($PackageId -eq 'Beta.App') { return [pscustomobject]@{ Success = $true; Dependencies = @('Alpha.App') } }
            return [pscustomobject]@{ Success = $true; Dependencies = @() }
        }

        $alpha = [ApplicationInfo]::new('Alpha', 'Alpha.App')
        $beta  = [ApplicationInfo]::new('Beta', 'Beta.App')

        $batches = Get-ParallelBatches -Applications @($alpha, $beta) -IncludeDependencies

        $alphaBatch = ($batches | Where-Object { $_.PackageIds -contains 'Alpha.App' }).Batch
        $betaBatch  = ($batches | Where-Object { $_.PackageIds -contains 'Beta.App'  }).Batch
        $betaBatch | Should -BeGreaterThan $alphaBatch
    }
}
