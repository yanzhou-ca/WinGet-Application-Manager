Describe 'Test-DeploymentPreflight' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }
    BeforeEach {
        $Script:State.DeploymentPolicy = $null
        Mock Test-IsElevatedSession { $true }
    }

    Context 'applications whose source is not known (lists saved without one, console JSON input)' {
        It 'evaluates an empty source against the default winget source instead of throwing' {
            $app = [ApplicationInfo]::new('Git', 'Git.Git')
            $app.Source = ''
            $result = Test-DeploymentPreflight -Applications @($app) -OperationType Install
            $result.Passed | Should -BeTrue
            @($result.SourceViolations).Count | Should -Be 0
        }

        It 'evaluates a null source the same way' {
            $app = [ApplicationInfo]::new('Git', 'Git.Git')   # Source stays $null
            { Test-DeploymentPreflight -Applications @($app) -OperationType Install } | Should -Not -Throw
        }

        It 'treats the literal "unknown" placeholder like an unspecified source' {
            $app = [ApplicationInfo]::new('Git', 'Git.Git')
            $app.Source = 'unknown'
            (Test-DeploymentPreflight -Applications @($app) -OperationType Install).Passed | Should -BeTrue
        }

        It 'still blocks an unspecified source when the policy does not allow the winget source' {
            $strict = Get-DefaultDeploymentPolicy
            $strict.AllowedSources = @('corp-internal')
            $Script:State.DeploymentPolicy = $strict
            $app = [ApplicationInfo]::new('Git', 'Git.Git')
            $result = Test-DeploymentPreflight -Applications @($app) -OperationType Install
            $result.Passed | Should -BeFalse
            @($result.SourceViolations) | Should -Contain 'Git.Git'
        }

        It 'Test-SourcePolicyMatch returns $false for an empty source instead of failing parameter binding' {
            { Test-SourcePolicyMatch -Source '' -AllowedSources @('winget') } | Should -Not -Throw
            Test-SourcePolicyMatch -Source '' -AllowedSources @('winget') | Should -BeFalse
        }
    }

    Context 'result shape' {
        It 'emits exactly one object (no leaked ArrayList.Add() indexes) when there are violations' {
            $app = [ApplicationInfo]::new('Evil', 'Evil.App')
            $app.Source = 'sketchy-feed'
            $out = @(Test-DeploymentPreflight -Applications @($app) -OperationType Install)
            $out.Count | Should -Be 1
            $out[0].Passed | Should -BeFalse
            @($out[0].SourceViolations) | Should -Contain 'Evil.App'
        }

        It 'reports blocklist and pinned-version violations without leaking indexes either' {
            $policy = Get-DefaultDeploymentPolicy
            $policy.PackageBlocklist = @('Blocked.*')
            $policy.RequirePinnedVersionForInstall = $true
            $Script:State.DeploymentPolicy = $policy
            $blocked = [ApplicationInfo]::new('Blocked', 'Blocked.App'); $blocked.Source = 'winget'
            $unpinned = [ApplicationInfo]::new('Unpinned', 'Some.App'); $unpinned.Source = 'winget'
            $out = @(Test-DeploymentPreflight -Applications @($blocked, $unpinned) -OperationType Install)
            $out.Count | Should -Be 1
            @($out[0].BlocklistViolations) | Should -Contain 'Blocked.App'
            @($out[0].PinnedVersionViolations) | Should -Contain 'Some.App'
        }

        It 'counts a single application passed without an array wrapper' {
            $app = [ApplicationInfo]::new('Git', 'Git.Git'); $app.Source = 'winget'
            (Test-DeploymentPreflight -Applications $app -OperationType Install).ApplicationCount | Should -Be 1
        }
    }
}
