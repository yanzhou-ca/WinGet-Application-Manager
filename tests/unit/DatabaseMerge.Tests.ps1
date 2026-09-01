Describe 'Merge-ApplicationDatabaseResults (I3/I4)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Database.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach {
        $Script:State.ClearApplications()
        $Script:State.OpenDocuments.Clear()
    }

    It 'preserves installed apps when discovery failed (I3)' {
        $git = [ApplicationInfo]::new('Git', 'Git.Git'); $git.IsInstalled = $true; $git.CurrentVersion = '2.5'
        $Script:State.AddApplication($git)
        Merge-ApplicationDatabaseResults -DiscoveredApps @() -UpdateCandidates @{} -DiscoverySucceeded:$false
        $kept = $Script:State.GetApplication('Git.Git')
        $kept | Should -Not -BeNullOrEmpty
        $kept.IsInstalled | Should -Be $true
    }

    It 'clears installed apps on a genuine empty discovery (DiscoverySucceeded true)' {
        $git = [ApplicationInfo]::new('Git', 'Git.Git'); $git.IsInstalled = $true
        $Script:State.AddApplication($git)
        Merge-ApplicationDatabaseResults -DiscoveredApps @() -UpdateCandidates @{} -DiscoverySucceeded:$true
        $Script:State.GetApplication('Git.Git') | Should -BeNullOrEmpty
    }

    It 'does not mark a list app installed when the matched DB entry is not installed (I4)' {
        $doc1 = [PSCustomObject]@{ Applications = @{ 'Foo.Bar' = [ApplicationInfo]::new('Foo', 'Foo.Bar') } }
        $doc2 = [PSCustomObject]@{ Applications = @{ 'Foo.Bar' = [ApplicationInfo]::new('Foo', 'Foo.Bar') } }
        $Script:State.OpenDocuments.Add($doc1)
        $Script:State.OpenDocuments.Add($doc2)
        Merge-ApplicationDatabaseResults -DiscoveredApps @() -UpdateCandidates @{} -DiscoverySucceeded:$true
        $doc1.Applications['Foo.Bar'].IsInstalled | Should -Be $false
        $doc2.Applications['Foo.Bar'].IsInstalled | Should -Be $false
    }
}
