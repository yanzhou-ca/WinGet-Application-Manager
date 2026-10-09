Describe 'Search results returned from a background job' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Services.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'

        # Exactly what the Search tab does: the search runs in Start-Job, so every row that comes back
        # has crossed a serialization boundary and is a "Deserialized.ApplicationInfo" property bag.
        $typesPath = Join-Path (Get-AppModuleRoot) 'Core/Types.ps1'
        $job = Start-Job -ArgumentList $typesPath -ScriptBlock {
            param($TypesPath)
            . $TypesPath
            $a = [ApplicationInfo]::new('Git', 'Git.Git')
            $a.Source = 'winget'; $a.AvailableVersion = '2.55.0'; $a.Category = 'Development'
            $b = [ApplicationInfo]::new('Notepad++', 'Notepad++.Notepad++')
            $b.IsInstalled = $true; $b.CurrentVersion = '8.9'; $b.HasUpdate = $true; $b.AvailableVersion = '9.0'
            , @($a, $b)
        }
        $null = Wait-Job $job -Timeout 120
        $script:deserialized = @(Receive-Job $job | ForEach-Object { $_ })
        Remove-Job $job -Force
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }

    It 'arrive as property bags that cannot bind to [ApplicationInfo] parameters (the bug)' {
        $script:deserialized.Count | Should -Be 2
        $script:deserialized[0] | Should -Not -BeOfType ([ApplicationInfo])
        { Get-EligibleApplicationsForOperation -Applications @($script:deserialized[0]) -OperationType Install } | Should -Throw
    }

    It 'are converted back to live ApplicationInfo objects with every field intact' {
        $live = @($script:deserialized | ForEach-Object { ConvertTo-LiveApplicationInfo -InputObject $_ })
        $live.Count | Should -Be 2
        $live[0] | Should -BeOfType ([ApplicationInfo])
        $live[0].PackageId | Should -Be 'Git.Git'
        $live[0].Source | Should -Be 'winget'
        $live[0].AvailableVersion | Should -Be '2.55.0'
        $live[0].Category | Should -Be 'Development'
        $live[0].StateLabel | Should -Be 'Available'
        $live[1].IsInstalled | Should -BeTrue
        $live[1].HasUpdate | Should -BeTrue
        $live[1].CurrentVersion | Should -Be '8.9'
        $live[1].StateLabel | Should -Be 'Update Available'
        { $live[0].Clone() } | Should -Not -Throw
    }

    It 'feeds the install/uninstall plumbing without a binding error after conversion' {
        $live = @($script:deserialized | ForEach-Object { ConvertTo-LiveApplicationInfo -InputObject $_ })
        $eligible = @(Get-EligibleApplicationsForOperation -Applications $live -OperationType Install)
        $eligible.Count | Should -Be 2
        @(Get-EligibleApplicationsForOperation -Applications $live -OperationType Uninstall).Count | Should -Be 1
    }

    It 'returns live objects unchanged, null for null, and null for rows without a package id' {
        $app = [ApplicationInfo]::new('Git', 'Git.Git')
        [object]::ReferenceEquals((ConvertTo-LiveApplicationInfo -InputObject $app), $app) | Should -BeTrue
        ConvertTo-LiveApplicationInfo -InputObject $null | Should -BeNullOrEmpty
        ConvertTo-LiveApplicationInfo -InputObject ([PSCustomObject]@{ Name = 'No id' }) | Should -BeNullOrEmpty
        ConvertTo-LiveApplicationInfo -InputObject ([PSCustomObject]@{ Name = 'Blank'; PackageId = '  ' }) | Should -BeNullOrEmpty
    }
}
