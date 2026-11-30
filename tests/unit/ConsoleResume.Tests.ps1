# End-to-end resume behavior: a partial apply writes a checkpoint, and -ConsoleResume continues it
# even though the completed packages changed state. Checkpoint successes are reused per package,
# only while that package's live state still matches what was recorded before it ran.

Describe 'Console resume after a partial apply' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1','App/Database.ps1','Console/Mode.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData
        $script:realStartJob = Get-Command Start-Job -CommandType Cmdlet

        function script:New-UpdatableApp {
            param([string]$Name, [string]$PackageId)
            $app = [ApplicationInfo]::new($Name, $PackageId)
            $app.Source = 'winget'; $app.IsInstalled = $true; $app.CurrentVersion = '1.0'
            $app.HasUpdate = $true; $app.AvailableVersion = '2.0'
            return $app
        }

        function script:New-UpdatesOnlyTarget {
            param([ApplicationInfo[]]$Applications)
            return [PSCustomObject]@{
                Applications = $Applications; UnresolvedPackageIds = @(); Errors = @(); Warnings = @()
                SelectionHints = @('updates-only'); Ring = 'All'; RingPercent = 100; RingExcluded = @()
                Selectors = [PSCustomObject]@{ PackageIds = @(); SearchTerm = ''; JsonPath = ''; UpdatesOnly = $true }
            }
        }
    }
    AfterAll {
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }
    BeforeEach {
        $ConsoleParallelism = 1
        $Script:State.PinRegistry.Clear()
        Sync-CircuitBreakerState -CircuitBreaker @{
            Failures = 0; LastFailure = $null; IsOpen = $false; IsHalfOpen = $false
            Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 3; HalfOpenCalls = 0; HalfOpenSuccesses = 0
        }
        Mock Test-IsElevatedSession { $true }
        Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @(); Warnings = @(); RequiresElevation = $false; IsElevated = $true; SourceViolations = @(); AllowlistViolations = @(); PinnedVersionViolations = @() } }
        Mock Confirm-DeploymentPreflight { $true }
        Mock Update-ApplicationDatabase {}
        Mock Write-LogMessage {}
        Mock Get-CommandTimeoutSeconds { 5 }
    }

    It 'resumes an updates-only apply and runs only the package that had not finished' {
        $a = New-UpdatableApp 'A' 'A.App'
        $b = New-UpdatableApp 'B' 'B.App'
        $checkpointPath = Join-Path $script:tmp 'partial.json'

        # Run 1: A upgrades, B fails with a package-level error.
        $firstPlan = New-ConsoleDeploymentPlan -TargetSet (New-UpdatesOnlyTarget @($a, $b)) -OperationType Install
        Mock Invoke-WinGetCommand {
            param($Arguments)
            $id = $Arguments[[array]::IndexOf($Arguments, '--id') + 1]
            if ($id -eq 'A.App') { return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }
            return [PSCustomObject]@{ Success = $false; ExitCode = 1; Output = ''; ErrorMessage = 'installer failed' }
        }
        $first = Invoke-ConsoleApplyPlan -PlanBundle $firstPlan -CheckpointPath $checkpointPath
        $first.Success | Should -BeFalse
        Test-Path -LiteralPath $checkpointPath | Should -BeTrue

        # A is now current, so a fresh updates-only selection contains only B.
        $a.HasUpdate = $false; $a.CurrentVersion = '2.0'
        $secondPlan = New-ConsoleDeploymentPlan -TargetSet (New-UpdatesOnlyTarget @($b)) -OperationType Install
        $secondPlan.Plan.PlanId | Should -Be $firstPlan.Plan.PlanId

        $script:issued = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-WinGetCommand {
            param($Arguments)
            $script:issued.Add($Arguments[[array]::IndexOf($Arguments, '--id') + 1])
            [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
        }

        $second = Invoke-ConsoleApplyPlan -PlanBundle $secondPlan -CheckpointPath $checkpointPath -ResumeFromCheckpoint

        $second.Success | Should -BeTrue
        $second.ResumedFromCheckpoint | Should -BeTrue
        $second.AttemptedCount | Should -Be 1
        @($script:issued) | Should -Be @('B.App')
        Test-Path -LiteralPath $checkpointPath | Should -BeFalse
    }

    It 'skips a recorded success that winget still reports as needing the same update' {
        $a = New-UpdatableApp 'A' 'A.App'
        $b = New-UpdatableApp 'B' 'B.App'
        $checkpointPath = Join-Path $script:tmp 'loop.json'
        $plan = New-ConsoleDeploymentPlan -TargetSet (New-UpdatesOnlyTarget @($a, $b)) -OperationType Install
        Mock Invoke-WinGetCommand {
            param($Arguments)
            $id = $Arguments[[array]::IndexOf($Arguments, '--id') + 1]
            if ($id -eq 'A.App') { return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }
            return [PSCustomObject]@{ Success = $false; ExitCode = 1; Output = ''; ErrorMessage = 'installer failed' }
        }
        $null = Invoke-ConsoleApplyPlan -PlanBundle $plan -CheckpointPath $checkpointPath

        # Live state unchanged (A still reports 1.0 -> 2.0): resume must not upgrade A again.
        $script:issued = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-WinGetCommand {
            param($Arguments)
            $script:issued.Add($Arguments[[array]::IndexOf($Arguments, '--id') + 1])
            [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
        }
        $resumed = Invoke-ConsoleApplyPlan -PlanBundle (New-ConsoleDeploymentPlan -TargetSet (New-UpdatesOnlyTarget @($a, $b)) -OperationType Install) -CheckpointPath $checkpointPath -ResumeFromCheckpoint

        $resumed.Success | Should -BeTrue
        $resumed.SkippedFromCheckpointCount | Should -Be 1
        @($script:issued) | Should -Be @('B.App')
    }

    It 'encodes fingerprint fields unambiguously and without runtime-specific escaping' {
        # ConvertTo-Json escapes < > & ' only on Windows PowerShell; the canonical form must not.
        (ConvertTo-ConsoleCanonicalField -Name 'v' -Value '<2.0 & up') | Should -BeExactly 'v=9:<2.0 & up'
        (ConvertTo-ConsoleCanonicalField -Name 'ids' -Value @('a,b', 'c')) |
            Should -Not -Be (ConvertTo-ConsoleCanonicalField -Name 'ids' -Value @('a', 'b,c'))
        (ConvertTo-ConsoleCanonicalField -Name 'flag' -Value $true) | Should -BeExactly 'flag=4:true'
        (ConvertTo-ConsoleCanonicalField -Name 'none' -Value @()) | Should -BeExactly 'none='
    }

    It 'records each package''s pre-operation target fingerprint in parallel mode, using the trusted winget path' {
        $ConsoleParallelism = 2
        $a = New-UpdatableApp 'A' 'A.App'
        $b = New-UpdatableApp 'B' 'B.App'
        $expected = @{
            'A.App' = Get-ConsoleApplicationTargetFingerprint -OperationType Install -Application $a
            'B.App' = Get-ConsoleApplicationTargetFingerprint -OperationType Install -Application $b
        }
        $script:savedStates = [System.Collections.Generic.List[object]]::new()
        $script:launchedWith = [System.Collections.Generic.List[string]]::new()
        Mock Save-ConsoleCheckpointState { param($CheckpointState) $script:savedStates.Add(@($CheckpointState.Results)) }
        Mock Remove-ConsoleCheckpointState {}
        Mock Get-WinGetExecutablePath { 'C:\trusted\winget.exe' }
        Mock Start-Job {
            param($ScriptBlock, $ArgumentList)
            $script:launchedWith.Add([string]$ArgumentList[0])
            $result = @{ Name = $ArgumentList[3]; PackageId = $ArgumentList[4]; Success = $true; ExitCode = 0; DurationMs = 1; ErrorMessage = '' }
            return & $script:realStartJob -ScriptBlock { param($Result) $Result } -ArgumentList $result
        }

        $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ConsoleDeploymentPlan -TargetSet (New-UpdatesOnlyTarget @($a, $b)) -OperationType Install) -CheckpointPath (Join-Path $script:tmp 'parallel.json')

        $report.Success | Should -BeTrue
        @($script:launchedWith | Select-Object -Unique) | Should -Be @('C:\trusted\winget.exe')
        $final = @($script:savedStates[$script:savedStates.Count - 1])
        $final.Count | Should -Be 2
        foreach ($entry in $final) { $entry.TargetFingerprint | Should -Be $expected[$entry.PackageId] }
    }
}
