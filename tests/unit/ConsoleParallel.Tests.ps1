Describe 'Console parallel apply reliability' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1','App/Database.ps1','Console/Mode.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData
        $script:realStartJob = Get-Command Start-Job -CommandType Cmdlet

        function script:New-ParallelPlan {
            param([ApplicationInfo[]]$Applications)
            $plan = [PSCustomObject]@{
                OperationType = 'Install'
                PlanId = 'parallel-plan'
                RequestedCount = $Applications.Count
                EligibleCount = $Applications.Count
                UnresolvedPackageIds = @()
                Preflight = [PSCustomObject]@{ Passed = $true; Errors = @(); Warnings = @() }
            }
            return [PSCustomObject]@{ Plan = $plan; EligibleApplications = $Applications }
        }
    }
    AfterAll {
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }
    BeforeEach {
        $ConsoleParallelism = 2
        Sync-CircuitBreakerState -CircuitBreaker @{
            Failures = 0; LastFailure = $null; IsOpen = $false; IsHalfOpen = $false
            Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 3; HalfOpenCalls = 0
        }
        Mock Test-IsElevatedSession { $true }
        Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @(); Warnings = @(); RequiresElevation = $false; IsElevated = $true; SourceViolations = @(); AllowlistViolations = @(); PinnedVersionViolations = @() } }
        Mock Confirm-DeploymentPreflight { $true }
        Mock Save-ConsoleCheckpointState {}
        Mock Remove-ConsoleCheckpointState {}
        Mock Update-ApplicationDatabase {}
        # Parallel apply resolves winget through the trusted resolver; jobs are mocked, never launched.
        Mock Get-WinGetExecutablePath { 'C:\fake\winget.exe' }
        Mock Write-LogMessage {}
    }

    It 'retries transient parallel failures and records the final breaker outcome' {
        $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
        $b = [ApplicationInfo]::new('B', 'B.App'); $b.Source = 'winget'
        $script:parallelResults = @(
            @{ Name = 'A'; PackageId = 'A.App'; Success = $false; ExitCode = -1; DurationMs = 1; ErrorMessage = 'network unavailable' },
            @{ Name = 'B'; PackageId = 'B.App'; Success = $true; ExitCode = 0; DurationMs = 1; ErrorMessage = '' },
            @{ Name = 'A'; PackageId = 'A.App'; Success = $true; ExitCode = 0; DurationMs = 1; ErrorMessage = '' }
        )
        $script:parallelJobCalls = 0
        Mock Start-Job {
            param($ScriptBlock, $ArgumentList)
            $result = $script:parallelResults[$script:parallelJobCalls]
            $script:parallelJobCalls++
            return & $script:realStartJob -ScriptBlock { param($Result) $Result } -ArgumentList $result
        }

        $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ParallelPlan -Applications @($a, $b)) -CheckpointPath (Join-Path $script:tmp 'parallel.json')

        $report.Success | Should -BeTrue
        $report.FailureCount | Should -Be 0
        $report.AttemptedCount | Should -Be 2
        $script:parallelJobCalls | Should -Be 3
        (Get-CircuitBreakerSnapshot).Failures | Should -Be 0
    }

    It 'bounds the wait for a stuck parallel job and reports failure' {
        $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
        Mock Get-CommandTimeoutSeconds { 1 }
        Mock Start-Job {
            return & $script:realStartJob -ScriptBlock { Start-Sleep -Seconds 8; @{ Name = 'A'; PackageId = 'A.App'; Success = $true; ExitCode = 0; DurationMs = 8000; ErrorMessage = '' } }
        }

        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ParallelPlan -Applications @($a)) -CheckpointPath (Join-Path $script:tmp 'stuck.json')
        $stopwatch.Stop()

        $stopwatch.Elapsed.TotalSeconds | Should -BeLessThan 7
        $report.Success | Should -BeFalse
        $report.FailureCount | Should -Be 1
        $report.Results[0].ErrorMessage | Should -Match 'Timed out|timed out'
    }
}
