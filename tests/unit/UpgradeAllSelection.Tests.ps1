Describe 'Get-UpgradeTargetApps (A-C4)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Database.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'maps an updates hashtable to the matching ApplicationInfo objects' {
        $git = [ApplicationInfo]::new('Git', 'Git.Git')
        $all = @{ 'Git.Git' = $git }
        $updates = @{ 'Git.Git' = '2.55'; 'Missing.Pkg' = '1.0' }   # Missing.Pkg not in AllApplications
        $result = @(Get-UpgradeTargetApps -Updates $updates -AllApplications $all)
        $result.Count | Should -Be 1
        $result[0].PackageId | Should -Be 'Git.Git'
    }

    It 'returns nothing for an empty updates set' {
        (@(Get-UpgradeTargetApps -Updates @{} -AllApplications @{})).Count | Should -Be 0
    }
}
