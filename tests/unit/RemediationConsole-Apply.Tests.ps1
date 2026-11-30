Describe 'RemediationConsole apply admission and checkpoint trust' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        $script:moduleRoot = Get-AppModuleRoot
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1','App/Database.ps1','Console/Mode.ps1')) {
            . (Join-Path $script:moduleRoot $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData
        $script:fakeWinget = New-FakeWingetExe -Directory (Join-Path $script:tmp 'fake-winget')
        $script:savedPath = $env:PATH
        $env:PATH = (Join-Path $script:tmp 'fake-winget') + ';' + $env:PATH
        $script:hostExe = (Get-Process -Id $PID).Path
        $script:realStartJob = Get-Command Start-Job -CommandType Cmdlet
        $script:realWaitJob = Get-Command Wait-Job -CommandType Cmdlet
        $script:realReceiveJob = Get-Command Receive-Job -CommandType Cmdlet
        $script:childApplySource = @'
param(
    [string]$ModuleRoot,
    [string]$CheckpointPath,
    [string]$MarkerPath,
    [string]$ReadyPath,
    [string]$ReleasePath,
    [string]$ErrorPath,
    [switch]$WaitForRelease
)
$env:WINGETAPP_TELEMETRY_OPTOUT = '1'
foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1','App/Database.ps1','Console/Mode.ps1')) {
    . (Join-Path $ModuleRoot $m)
}
$ConsoleParallelism = 1
function Test-IsElevatedSession { return $true }
function Test-DeploymentPreflight {
    param($Applications, $OperationType)
    return [PSCustomObject]@{
        OperationType = $OperationType; ApplicationCount = @($Applications).Count; Passed = $true
        RequiresElevation = $false; IsElevated = $true; Errors = @(); Warnings = @()
        SourceViolations = @(); AllowlistViolations = @(); PinnedVersionViolations = @()
    }
}
function Confirm-DeploymentPreflight { param($PreflightResult, [switch]$NonInteractive, [switch]$ForceWarnings) return $true }
function Update-ApplicationDatabase {}
function Write-LogMessage {}
function Start-OperationContext { return $null }
function Add-ObservabilityMetric {}
function Get-CommandTimeoutSeconds { param($TimeoutKey, $FallbackSeconds) return 30 }
function Invoke-WinGetCommand {
    param([string[]]$Arguments, $TimeoutSeconds, $RetryCount, $RetryDelaySeconds)
    $id = $Arguments[[Array]::IndexOf($Arguments, '--id') + 1]
    [System.IO.File]::AppendAllText($MarkerPath, "$id`n")
    [System.IO.File]::WriteAllText($ReadyPath, 'ready')
    if ($WaitForRelease) {
        $deadline = [datetime]::UtcNow.AddSeconds(20)
        while (-not (Test-Path -LiteralPath $ReleasePath) -and [datetime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 50
        }
    }
    return @{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
}
try {
    $app = [ApplicationInfo]::new('A', 'A.App')
    $app.Source = 'winget'
    $plan = [PSCustomObject]@{
        OperationType = 'Install'; PlanId = 'process-plan'; RequestedCount = 1; EligibleCount = 1
        UnresolvedPackageIds = @(); SelectionHints = @('package-ids'); Ring = 'All'; RingPercent = 100
        RingExcluded = @(); Preflight = [PSCustomObject]@{ Passed = $true; Errors = @(); Warnings = @() }
    }
    $bundle = [PSCustomObject]@{ Plan = $plan; EligibleApplications = @($app) }
    $report = Invoke-ConsoleApplyPlan -PlanBundle $bundle -CheckpointPath $CheckpointPath -ResumeFromCheckpoint
    if ($report.Success) { exit 0 }
    exit 2
}
catch {
    [System.IO.File]::WriteAllText($ErrorPath, $_.Exception.Message)
    exit 3
}
'@
        $script:mutexOwnerSource = @'
param([string]$MutexName, [string]$ReadyPath)
$mutex = [System.Threading.Mutex]::new($false, $MutexName)
[void]$mutex.WaitOne(0)
[System.IO.File]::WriteAllText($ReadyPath, 'owned')
while ($true) { Start-Sleep -Milliseconds 100 }
'@

        function script:New-ApplyPlan {
            param([ApplicationInfo[]]$Applications)
            $plan = [PSCustomObject]@{
                OperationType = 'Install'; PlanId = 'trusted-plan'; RequestedCount = $Applications.Count
                EligibleCount = $Applications.Count; UnresolvedPackageIds = @(); SelectionHints = @('package-ids')
                Ring = 'Pilot'; RingPercent = 20; RingExcluded = @('Excluded.App')
                Preflight = [PSCustomObject]@{ Passed = $true; Errors = @(); Warnings = @() }
            }
            return [PSCustomObject]@{ Plan = $plan; EligibleApplications = $Applications }
        }

        function script:New-ValidCheckpoint {
            param([string]$PlanId = 'trusted-plan', [string]$OperationType = 'Install', [ApplicationInfo]$Application)
            $state = New-ConsoleCheckpointState -OperationType $OperationType -PlanId $PlanId
            $entry = [PSCustomObject]@{
                Name = 'A'; PackageId = 'A.App'; Success = $true; ExitCode = 0; DurationMs = 1
                ErrorMessage = ''; UpdatedAtUtc = [datetime]::UtcNow.ToString('o')
            }
            # A success is reusable only for the package state recorded before the operation.
            if ($Application) {
                $entry | Add-Member -NotePropertyName TargetFingerprint -NotePropertyValue (
                    Get-ConsoleApplicationTargetFingerprint -OperationType $OperationType -Application $Application)
            }
            $state.Results = @($entry)
            return $state
        }

        function script:ConvertTo-QuotedArgument {
            param([string]$Value)
            return '"' + $Value.Replace('"', '\"') + '"'
        }

        function script:Start-ChildProcess {
            param([string]$Source, [hashtable]$Parameters)
            $scriptPath = Join-Path $script:tmp ("child-" + [guid]::NewGuid().ToString('N') + '.ps1')
            [System.IO.File]::WriteAllText($scriptPath, $Source)
            $argumentParts = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (ConvertTo-QuotedArgument $scriptPath))
            foreach ($key in @('ModuleRoot','CheckpointPath','MarkerPath','ReadyPath','ReleasePath','ErrorPath','MutexName')) {
                if ($Parameters.ContainsKey($key)) {
                    $argumentParts += '-' + $key
                    $argumentParts += ConvertTo-QuotedArgument ([string]$Parameters[$key])
                }
            }
            if ($Parameters.ContainsKey('WaitForRelease') -and $Parameters.WaitForRelease) {
                $argumentParts += '-WaitForRelease'
            }
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = $script:hostExe
            $psi.Arguments = $argumentParts -join ' '
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $process = [System.Diagnostics.Process]::new()
            $process.StartInfo = $psi
            [void]$process.Start()
            $script:childProcesses.Add($process) | Out-Null
            return $process
        }

        function script:Wait-ForFile {
            param([string]$Path, [int]$TimeoutMilliseconds = 10000)
            $deadline = [datetime]::UtcNow.AddMilliseconds($TimeoutMilliseconds)
            while (-not (Test-Path -LiteralPath $Path) -and [datetime]::UtcNow -lt $deadline) {
                Start-Sleep -Milliseconds 50
            }
            return (Test-Path -LiteralPath $Path)
        }
    }
    AfterAll {
        $env:PATH = $script:savedPath
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }
    BeforeEach {
        $script:childProcesses = [System.Collections.Generic.List[System.Diagnostics.Process]]::new()
        $script:parallelTestJobs = [System.Collections.Generic.List[object]]::new()
        $Script:State.PinRegistry.Clear()
        $ConsoleParallelism = 2
        Sync-CircuitBreakerState -CircuitBreaker @{
            Failures = 0; LastFailure = $null; IsOpen = $false; IsHalfOpen = $false
            Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 3; HalfOpenCalls = 0; HalfOpenSuccesses = 0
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
        Mock Get-CommandTimeoutSeconds { 5 }
    }
    AfterEach {
        foreach ($job in $script:parallelTestJobs) {
            if (-not $job) { continue }
            if (Get-Job -Id $job.Id -ErrorAction SilentlyContinue) {
                Stop-Job -Id $job.Id -ErrorAction SilentlyContinue
                & $script:realWaitJob -Id $job.Id -Timeout 5 | Out-Null
                Remove-Job -Id $job.Id -Force -ErrorAction SilentlyContinue
            }
        }
        $tickets = Get-CircuitBreakerProbeTickets
        foreach ($ticket in @($tickets.Keys)) {
            if ($tickets.Contains($ticket)) { [void](Resolve-CircuitBreakerProbeTicket -ProbeTicket $ticket) }
        }
        foreach ($process in $script:childProcesses) {
            try { if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit(2000) } } catch { }
            $process.Dispose()
        }
    }

    Context 'parallel circuit-breaker admission' {
        It 'starts no parallel package job while the breaker is open' {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = [datetime]::UtcNow; IsOpen = $true; IsHalfOpen = $false
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 3; HalfOpenCalls = 0
            }
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            $b = [ApplicationInfo]::new('B', 'B.App'); $b.Source = 'winget'
            Mock Start-Job { throw 'A package job must not start while the breaker is open.' }

            $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a, $b)) -CheckpointPath (Join-Path $script:tmp 'open.json')

            $report.Success | Should -BeFalse
            $report.AttemptedCount | Should -Be 0
            $report.FailureCount | Should -Be 2
            Should -Invoke Start-Job -Times 0 -Exactly
        }

        It 'carries a half-open ticket through the child and releases it on successful completion' {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = [datetime]::UtcNow.AddMinutes(-2); IsOpen = $true; IsHalfOpen = $false
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 1; HalfOpenCalls = 0
            }
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            $script:childTicket = ''
            Mock Start-Job {
                param($ScriptBlock, $ArgumentList)
                $script:childTicket = [string]$ArgumentList[5]
                $result = @{ Name = 'A'; PackageId = 'A.App'; Success = $true; ExitCode = 0; DurationMs = 1; ErrorMessage = ''; ProbeTicket = $script:childTicket }
                return & $script:realStartJob -ScriptBlock { param($Result) $Result } -ArgumentList $result
            }

            $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a)) -CheckpointPath (Join-Path $script:tmp 'probe.json')
            $snapshot = Get-CircuitBreakerSnapshot

            $report.Success | Should -BeTrue
            $script:childTicket | Should -Not -BeNullOrEmpty
            $snapshot.IsOpen | Should -BeFalse
            $snapshot.IsHalfOpen | Should -BeFalse
            (Get-CircuitBreakerProbeTickets).Count | Should -Be 0
        }

        It 'returns a half-open ticket when the parallel job cannot be launched' {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = [datetime]::UtcNow.AddMinutes(-2); IsOpen = $true; IsHalfOpen = $false
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 1; HalfOpenCalls = 0
            }
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            Mock Start-Job { throw 'job launch failed' }

            { Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a)) -CheckpointPath (Join-Path $script:tmp 'launch-failure.json') } | Should -Throw '*job launch failed*'

            (Get-CircuitBreakerProbeTickets).Count | Should -Be 0
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 0
        }

        It 'does not let a stale child completion close a breaker reopened by another probe' {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = [datetime]::UtcNow.AddMinutes(-2); IsOpen = $true; IsHalfOpen = $false
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 2; HalfOpenCalls = 0
            }
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            $b = [ApplicationInfo]::new('B', 'B.App'); $b.Source = 'winget'
            $script:probeResults = @(
                @{ Name = 'A'; PackageId = 'A.App'; Success = $false; ExitCode = -1978335123; DurationMs = 1; ErrorMessage = 'source invalid' },
                @{ Name = 'B'; PackageId = 'B.App'; Success = $true; ExitCode = 0; DurationMs = 1; ErrorMessage = '' }
            )
            $script:probeCalls = 0
            Mock Start-Job {
                param($ScriptBlock, $ArgumentList)
                $result = $script:probeResults[$script:probeCalls]
                $script:probeCalls++
                $result | Add-Member -NotePropertyName ProbeTicket -NotePropertyValue ([string]$ArgumentList[5])
                return & $script:realStartJob -ScriptBlock { param($Result) $Result } -ArgumentList $result
            }

            $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a, $b)) -CheckpointPath (Join-Path $script:tmp 'stale-probe.json')
            $snapshot = Get-CircuitBreakerSnapshot

            $report.Success | Should -BeFalse
            $snapshot.IsOpen | Should -BeTrue
            $snapshot.IsHalfOpen | Should -BeFalse
            (Get-CircuitBreakerProbeTickets).Count | Should -Be 0
        }
    }

    Context 'parallel cleanup on exceptions' {
        BeforeEach {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = [datetime]::UtcNow.AddMinutes(-2); IsOpen = $true; IsHalfOpen = $false
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 2; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
        }

        It 'stops a live first job and resolves both tickets when the second job launch fails' {
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            $b = [ApplicationInfo]::new('B', 'B.App'); $b.Source = 'winget'
            $script:launchCount = 0
            $script:launchedTickets = [System.Collections.Generic.List[string]]::new()
            Mock Start-Job {
                param($ScriptBlock, $ArgumentList)
                $script:launchedTickets.Add([string]$ArgumentList[5])
                $script:launchCount++
                if ($script:launchCount -eq 2) { throw 'second job launch failed' }
                $job = & $script:realStartJob -ScriptBlock { while ($true) { Start-Sleep -Milliseconds 100 } }
                $script:parallelTestJobs.Add($job) | Out-Null
                return $job
            }

            { Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a, $b)) -CheckpointPath (Join-Path $script:tmp 'second-launch.json') } | Should -Throw '*second job launch failed*'

            $script:launchedTickets.Count | Should -Be 2
            $remainingJobs = @($script:parallelTestJobs | Where-Object { Get-Job -Id $_.Id -ErrorAction SilentlyContinue }).Count
            $remainingTickets = (Get-CircuitBreakerProbeTickets).Count
            @($remainingJobs, $remainingTickets) | Should -Be @(0, 0)
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 0
        }

        It 'stops and awaits every live job when Wait-Job throws' {
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            $b = [ApplicationInfo]::new('B', 'B.App'); $b.Source = 'winget'
            $script:injectWaitFailure = $true
            Mock Start-Job {
                $job = & $script:realStartJob -ScriptBlock { while ($true) { Start-Sleep -Milliseconds 100 } }
                $script:parallelTestJobs.Add($job) | Out-Null
                return $job
            }
            Mock Wait-Job {
                param($Id, $Timeout)
                if ($script:injectWaitFailure) {
                    $script:injectWaitFailure = $false
                    throw 'wait failed'
                }
                & $script:realWaitJob -Id $Id -Timeout $Timeout
            }

            { Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a, $b)) -CheckpointPath (Join-Path $script:tmp 'wait-failure.json') } | Should -Throw '*wait failed*'

            $remainingJobs = @($script:parallelTestJobs | Where-Object { Get-Job -Id $_.Id -ErrorAction SilentlyContinue }).Count
            $remainingTickets = (Get-CircuitBreakerProbeTickets).Count
            @($remainingJobs, $remainingTickets) | Should -Be @(0, 0)
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 0
        }

        It 'cleans all jobs and tickets when Receive-Job throws' {
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            $b = [ApplicationInfo]::new('B', 'B.App'); $b.Source = 'winget'
            $script:jobLaunchCount = 0
            $script:injectReceiveFailure = $true
            Mock Start-Job {
                param($ArgumentList)
                $script:jobLaunchCount++
                if ($script:jobLaunchCount -eq 1) {
                    $result = @{ Name = 'A'; PackageId = 'A.App'; Success = $true; ExitCode = 0; DurationMs = 1; ErrorMessage = ''; ProbeTicket = [string]$ArgumentList[5] }
                    $job = & $script:realStartJob -ScriptBlock { param($Result) $Result } -ArgumentList $result
                } else {
                    $job = & $script:realStartJob -ScriptBlock { while ($true) { Start-Sleep -Milliseconds 100 } }
                }
                $script:parallelTestJobs.Add($job) | Out-Null
                return $job
            }
            Mock Receive-Job {
                param($Id)
                if ($script:injectReceiveFailure) {
                    $script:injectReceiveFailure = $false
                    throw 'receive failed'
                }
                & $script:realReceiveJob -Id $Id
            }

            { Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a, $b)) -CheckpointPath (Join-Path $script:tmp 'receive-failure.json') } | Should -Throw '*receive failed*'

            $remainingJobs = @($script:parallelTestJobs | Where-Object { Get-Job -Id $_.Id -ErrorAction SilentlyContinue }).Count
            $remainingTickets = (Get-CircuitBreakerProbeTickets).Count
            @($remainingJobs, $remainingTickets) | Should -Be @(0, 0)
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 0
        }

        It 'cleans a still-running sibling when saving a completed result throws' {
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            $b = [ApplicationInfo]::new('B', 'B.App'); $b.Source = 'winget'
            $script:jobLaunchCount = 0
            Mock Start-Job {
                param($ArgumentList)
                $script:jobLaunchCount++
                if ($script:jobLaunchCount -eq 1) {
                    $result = @{ Name = 'A'; PackageId = 'A.App'; Success = $true; ExitCode = 0; DurationMs = 1; ErrorMessage = ''; ProbeTicket = [string]$ArgumentList[5] }
                    $job = & $script:realStartJob -ScriptBlock { param($Result) $Result } -ArgumentList $result
                } else {
                    $job = & $script:realStartJob -ScriptBlock { while ($true) { Start-Sleep -Milliseconds 100 } }
                }
                $script:parallelTestJobs.Add($job) | Out-Null
                return $job
            }
            Mock Save-ConsoleCheckpointState {
                param($CheckpointState, $CheckpointPath)
                if (@($CheckpointState.Results).Count -gt 0) { throw 'checkpoint save failed' }
            }

            { Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a, $b)) -CheckpointPath (Join-Path $script:tmp 'save-failure.json') } | Should -Throw '*checkpoint save failed*'

            $remainingJobs = @($script:parallelTestJobs | Where-Object { Get-Job -Id $_.Id -ErrorAction SilentlyContinue }).Count
            $remainingTickets = (Get-CircuitBreakerProbeTickets).Count
            @($remainingJobs, $remainingTickets) | Should -Be @(0, 0)
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 0
        }
    }

    Context 'resume validation' {
        BeforeEach { $ConsoleParallelism = 1 }

        It 'fails closed for <Case> instead of executing package work' -ForEach @(
            @{ Case = 'a missing checkpoint' },
            @{ Case = 'corrupt JSON' },
            @{ Case = 'a missing schema version' },
            @{ Case = 'an unsupported schema version' },
            @{ Case = 'a mismatched operation' },
            @{ Case = 'a mismatched plan' },
            @{ Case = 'a non-array Results value' },
            @{ Case = 'an invalid package ID' },
            @{ Case = 'a non-boolean success status' },
            @{ Case = 'an unknown explicit status' },
            @{ Case = 'a timestamp six minutes in the future' },
            @{ Case = 'a timestamp eight days old' },
            @{ Case = 'a malformed target fingerprint' }
        ) {
            $checkpointPath = Join-Path $script:tmp ('invalid-' + [guid]::NewGuid().ToString('N') + '.json')
            $state = New-ValidCheckpoint
            switch ($Case) {
                'a missing checkpoint' { }
                'corrupt JSON' { [System.IO.File]::WriteAllText($checkpointPath, '{not-json') }
                'a missing schema version' { $state.PSObject.Properties.Remove('SchemaVersion') }
                'an unsupported schema version' { $state.SchemaVersion = '99.0' }
                'a mismatched operation' { $state.OperationType = 'Uninstall' }
                'a mismatched plan' { $state.PlanId = 'other-plan' }
                'a non-array Results value' { $state.Results = @{ PackageId = 'A.App'; Success = $true } }
                'an invalid package ID' { $state.Results[0].PackageId = '--inject' }
                'a non-boolean success status' { $state.Results[0].Success = 'true' }
                'an unknown explicit status' { $state.Results[0] | Add-Member -NotePropertyName Status -NotePropertyValue 'Surprise' }
                'a timestamp six minutes in the future' { $state.UpdatedAtUtc = [datetime]::UtcNow.AddMinutes(6).ToString('o') }
                'a timestamp eight days old' { $state.UpdatedAtUtc = [datetime]::UtcNow.AddDays(-8).ToString('o') }
                'a malformed target fingerprint' { $state.Results[0] | Add-Member -NotePropertyName TargetFingerprint -NotePropertyValue 'not-a-hash' }
            }
            if ($Case -ne 'a missing checkpoint' -and $Case -ne 'corrupt JSON') {
                [System.IO.File]::WriteAllText($checkpointPath, ($state | ConvertTo-Json -Depth 8))
            }
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            Mock Invoke-WinGetCommand { throw 'Invalid resume must not execute package work.' }

            { Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a)) -CheckpointPath $checkpointPath -ResumeFromCheckpoint } | Should -Throw
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'rejects a top-level array instead of accepting its first object as a checkpoint' {
            $checkpointPath = Join-Path $script:tmp 'array-root.json'
            $payload = ConvertTo-Json -InputObject @((New-ValidCheckpoint)) -Depth 8
            [System.IO.File]::WriteAllText($checkpointPath, $payload)
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            Mock Invoke-WinGetCommand { throw 'Invalid resume must not execute package work.' }

            { Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a)) -CheckpointPath $checkpointPath -ResumeFromCheckpoint } | Should -Throw '*object*'
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'accepts a fresh valid success and skips the completed package' {
            $checkpointPath = Join-Path $script:tmp 'valid-resume.json'
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            [System.IO.File]::WriteAllText($checkpointPath, ((New-ValidCheckpoint -Application $a) | ConvertTo-Json -Depth 8))
            Mock Invoke-WinGetCommand { throw 'A fresh success must skip package work.' }

            $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a)) -CheckpointPath $checkpointPath -ResumeFromCheckpoint

            $report.Success | Should -BeTrue
            $report.SkippedFromCheckpointCount | Should -Be 1
            $report.AttemptedCount | Should -Be 0
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'does not skip work for a stale Success entry' {
            $checkpointPath = Join-Path $script:tmp 'stale-entry.json'
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            $state = New-ValidCheckpoint -Application $a
            $state.Results[0].UpdatedAtUtc = [datetime]::UtcNow.AddDays(-8).ToString('o')
            [System.IO.File]::WriteAllText($checkpointPath, ($state | ConvertTo-Json -Depth 8))
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a)) -CheckpointPath $checkpointPath -ResumeFromCheckpoint

            $report.Success | Should -BeTrue
            $report.SkippedFromCheckpointCount | Should -Be 0
            $report.AttemptedCount | Should -Be 1
            Should -Invoke Invoke-WinGetCommand -Times 1 -Exactly
        }

        It 'does not skip a success recorded without a target fingerprint' {
            $checkpointPath = Join-Path $script:tmp 'no-fingerprint.json'
            [System.IO.File]::WriteAllText($checkpointPath, ((New-ValidCheckpoint) | ConvertTo-Json -Depth 8))
            $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a)) -CheckpointPath $checkpointPath -ResumeFromCheckpoint

            $report.SkippedFromCheckpointCount | Should -Be 0
            $report.AttemptedCount | Should -Be 1
        }
    }

    Context 'plan identity and per-package checkpoint validity' {
        BeforeEach { $ConsoleParallelism = 1 }

        It 'keeps the plan ID when live package state <Property> changes' -ForEach @(
            @{ Property = 'IsInstalled'; ChangedValue = $false },
            @{ Property = 'CurrentVersion'; ChangedValue = '1.1' },
            @{ Property = 'HasUpdate'; ChangedValue = $false },
            @{ Property = 'AvailableVersion'; ChangedValue = '2.1' }
        ) {
            $app = [ApplicationInfo]::new('A', 'A.App'); $app.Source = 'winget'
            $app.IsInstalled = $true; $app.CurrentVersion = '1.0'; $app.HasUpdate = $true; $app.AvailableVersion = '2.0'
            $target = [PSCustomObject]@{
                Applications = @($app); UnresolvedPackageIds = @(); SelectionHints = @('package-ids')
                Ring = 'All'; RingPercent = 100; RingExcluded = @()
                Selectors = [PSCustomObject]@{ PackageIds = @('a.app'); SearchTerm = ''; JsonPath = ''; UpdatesOnly = $false }
            }
            $before = Get-ConsolePlanFingerprint -OperationType Install -TargetSet $target
            $app.$Property = $ChangedValue
            $after = Get-ConsolePlanFingerprint -OperationType Install -TargetSet $target

            # Installing a package changes exactly this state, so it must not change plan identity.
            $after | Should -Be $before
        }

        It 'keeps the plan ID when a completed package leaves an updates-only target set' {
            $a = [ApplicationInfo]::new('A', 'A.App'); $b = [ApplicationInfo]::new('B', 'B.App')
            $selectors = [PSCustomObject]@{ PackageIds = @(); SearchTerm = ''; JsonPath = ''; UpdatesOnly = $true }
            $both = [PSCustomObject]@{ Applications = @($a, $b); UnresolvedPackageIds = @(); SelectionHints = @('updates-only'); Ring = 'All'; RingPercent = 100; RingExcluded = @(); Selectors = $selectors }
            $onlyB = [PSCustomObject]@{ Applications = @($b); UnresolvedPackageIds = @(); SelectionHints = @('updates-only'); Ring = 'All'; RingPercent = 100; RingExcluded = @(); Selectors = $selectors }

            (Get-ConsolePlanFingerprint -OperationType Install -TargetSet $onlyB) | Should -Be (Get-ConsolePlanFingerprint -OperationType Install -TargetSet $both)
        }

        It 'changes the plan ID when the request changes (<Change>)' -ForEach @(
            @{ Change = 'operation' }, @{ Change = 'ring' }, @{ Change = 'package IDs' },
            @{ Change = 'search term' }, @{ Change = 'JSON list' }, @{ Change = 'updates-only' }
        ) {
            $app = [ApplicationInfo]::new('A', 'A.App')
            $newTarget = {
                param($Selectors, $Ring = 'All', $Percent = 100)
                [PSCustomObject]@{ Applications = @($app); UnresolvedPackageIds = @(); SelectionHints = @('package-ids'); Ring = $Ring; RingPercent = $Percent; RingExcluded = @(); Selectors = $Selectors }
            }
            $baseSelectors = [PSCustomObject]@{ PackageIds = @('a.app'); SearchTerm = ''; JsonPath = ''; UpdatesOnly = $false }
            $base = Get-ConsolePlanFingerprint -OperationType Install -TargetSet (& $newTarget $baseSelectors)
            $changedSelectors = [PSCustomObject]@{ PackageIds = @('a.app'); SearchTerm = ''; JsonPath = ''; UpdatesOnly = $false }
            $operation = 'Install'; $ring = 'All'; $percent = 100
            switch ($Change) {
                'operation' { $operation = 'Uninstall' }
                'ring' { $ring = 'Pilot'; $percent = 20 }
                'package IDs' { $changedSelectors.PackageIds = @('a.app', 'b.app') }
                'search term' { $changedSelectors.SearchTerm = 'editor' }
                'JSON list' { $changedSelectors.JsonPath = 'c:\lists\team.json' }
                'updates-only' { $changedSelectors.UpdatesOnly = $true }
            }

            $changed = Get-ConsolePlanFingerprint -OperationType $operation -TargetSet (& $newTarget $changedSelectors $ring $percent)

            $changed | Should -Not -Be $base
        }

        It 'changes the package target fingerprint when <Property> changes' -ForEach @(
            @{ Property = 'IsInstalled'; ChangedValue = $false },
            @{ Property = 'CurrentVersion'; ChangedValue = '1.1' },
            @{ Property = 'HasUpdate'; ChangedValue = $false },
            @{ Property = 'AvailableVersion'; ChangedValue = '2.1' },
            @{ Property = 'DesiredVersion'; ChangedValue = '1.5' },
            @{ Property = 'Source'; ChangedValue = 'corp' }
        ) {
            $app = [ApplicationInfo]::new('A', 'A.App'); $app.Source = 'winget'
            $app.IsInstalled = $true; $app.CurrentVersion = '1.0'; $app.HasUpdate = $true; $app.AvailableVersion = '2.0'
            $before = Get-ConsoleApplicationTargetFingerprint -OperationType Install -Application $app
            $app.$Property = $ChangedValue

            (Get-ConsoleApplicationTargetFingerprint -OperationType Install -Application $app) | Should -Not -Be $before
        }

        It 'changes the package target fingerprint when a registry pin is added' {
            $app = [ApplicationInfo]::new('A', 'A.App'); $app.Source = 'winget'
            $before = Get-ConsoleApplicationTargetFingerprint -OperationType Install -Application $app
            $Script:State.PinRegistry['a.app'] = '1.5'

            (Get-ConsoleApplicationTargetFingerprint -OperationType Install -Application $app) | Should -Not -Be $before
        }

        It 'skips a package whose checkpoint success still matches its live state' {
            # winget can keep reporting an update after a successful upgrade; resume must not loop.
            $app = [ApplicationInfo]::new('A', 'A.App'); $app.Source = 'winget'
            $app.IsInstalled = $true; $app.CurrentVersion = '1.0'; $app.HasUpdate = $true; $app.AvailableVersion = '2.0'
            $checkpointPath = Join-Path $script:tmp 'still-matching.json'
            [System.IO.File]::WriteAllText($checkpointPath, ((New-ValidCheckpoint -Application $app) | ConvertTo-Json -Depth 8))
            Mock Invoke-WinGetCommand { throw 'A matching checkpoint success must be skipped.' }

            $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($app)) -CheckpointPath $checkpointPath -ResumeFromCheckpoint

            $report.Success | Should -BeTrue
            $report.SkippedFromCheckpointCount | Should -Be 1
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'does not reuse a checkpoint success after an external <Change>' -ForEach @(
            @{ Change = 'uninstall'; OperationType = 'Uninstall'; ExpectRun = $false },
            @{ Change = 'update applied'; OperationType = 'Install'; ExpectRun = $false },
            @{ Change = 'newer update'; OperationType = 'Install'; ExpectRun = $true },
            @{ Change = 'pin'; OperationType = 'Install'; ExpectRun = $true }
        ) {
            $app = [ApplicationInfo]::new('A', 'A.App'); $app.Source = 'winget'
            $app.IsInstalled = $true; $app.CurrentVersion = '1.0'; $app.HasUpdate = $true; $app.AvailableVersion = '2.0'
            $target = [PSCustomObject]@{
                Applications = @($app); UnresolvedPackageIds = @(); Errors = @(); Warnings = @(); SelectionHints = @('package-ids')
                Ring = 'All'; RingPercent = 100; RingExcluded = @()
                Selectors = [PSCustomObject]@{ PackageIds = @('a.app'); SearchTerm = ''; JsonPath = ''; UpdatesOnly = $false }
            }
            $originalPlan = New-ConsoleDeploymentPlan -TargetSet $target -OperationType $OperationType
            $checkpointPath = Join-Path $script:tmp "state-$($Change -replace ' ', '-').json"
            [System.IO.File]::WriteAllText($checkpointPath, ((New-ValidCheckpoint -PlanId $originalPlan.Plan.PlanId -OperationType $OperationType -Application $app) | ConvertTo-Json -Depth 8))

            switch ($Change) {
                'uninstall' { $app.IsInstalled = $false }
                'update applied' { $app.HasUpdate = $false; $app.CurrentVersion = '2.0'; $app.AvailableVersion = '2.0' }
                'newer update' { $app.AvailableVersion = '3.0' }
                'pin' { $Script:State.PinRegistry['a.app'] = '1.5' }
            }
            $changedPlan = New-ConsoleDeploymentPlan -TargetSet $target -OperationType $OperationType
            $script:issued = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $script:issued.Add(@($Arguments))
                [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            $changedPlan.Plan.PlanId | Should -Be $originalPlan.Plan.PlanId
            $report = Invoke-ConsoleApplyPlan -PlanBundle $changedPlan -CheckpointPath $checkpointPath -ResumeFromCheckpoint

            $report.SkippedFromCheckpointCount | Should -Be 0
            $report.Success | Should -BeTrue
            if ($ExpectRun) {
                $script:issued.Count | Should -Be 1
                if ($Change -eq 'pin') {
                    $args0 = $script:issued[0]
                    $args0[[array]::IndexOf($args0, '--version') + 1] | Should -Be '1.5'
                }
            }
            else {
                $script:issued.Count | Should -Be 0
                $report.NothingToDo | Should -BeTrue
            }
        }
    }


    Context 'cross-process apply serialization' {
        It 'rejects a second resume at a barrier while the first apply is executing' {
            $checkpointPath = Join-Path $script:tmp 'barrier [resume].json'
            [System.IO.File]::WriteAllText($checkpointPath, ((New-ConsoleCheckpointState -OperationType Install -PlanId process-plan) | ConvertTo-Json -Depth 8))
            $marker = Join-Path $script:tmp 'barrier-marker.txt'
            $ready1 = Join-Path $script:tmp 'barrier-ready-1.txt'
            $ready2 = Join-Path $script:tmp 'barrier-ready-2.txt'
            $release = Join-Path $script:tmp 'barrier-release.txt'
            $error1 = Join-Path $script:tmp 'barrier-error-1.txt'
            $error2 = Join-Path $script:tmp 'barrier-error-2.txt'
            $parameters = @{
                ModuleRoot = $script:moduleRoot; CheckpointPath = $checkpointPath; MarkerPath = $marker
                ReadyPath = $ready1; ReleasePath = $release; ErrorPath = $error1; WaitForRelease = $true
            }
            $first = Start-ChildProcess -Source $script:childApplySource -Parameters $parameters
            try {
                Wait-ForFile -Path $ready1 | Should -BeTrue
                $parameters.ReadyPath = $ready2
                $parameters.ErrorPath = $error2
                $parameters.WaitForRelease = $false
                $second = Start-ChildProcess -Source $script:childApplySource -Parameters $parameters
                $second.WaitForExit(10000) | Should -BeTrue
                [System.IO.File]::WriteAllText($release, 'go')
                $first.WaitForExit(10000) | Should -BeTrue

                $first.ExitCode | Should -Be 0
                $second.ExitCode | Should -Be 3
                @([System.IO.File]::ReadAllLines($marker)).Count | Should -Be 1
                [System.IO.File]::ReadAllText($error2) | Should -Match 'mutex|already|checkpoint'
            }
            finally {
                if (-not (Test-Path -LiteralPath $release)) { [System.IO.File]::WriteAllText($release, 'cleanup') }
            }
        }

        It 'acquires an abandoned mutex and still serializes the following applies' {
            $checkpointPath = Join-Path $script:tmp 'abandoned.json'
            [System.IO.File]::WriteAllText($checkpointPath, ((New-ConsoleCheckpointState -OperationType Install -PlanId process-plan) | ConvertTo-Json -Depth 8))
            $canonical = [System.IO.Path]::GetFullPath($checkpointPath).ToUpperInvariant()
            $sha = [System.Security.Cryptography.SHA256]::Create()
            try { $hash = ([System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($canonical)))).Replace('-', '') }
            finally { $sha.Dispose() }
            $ownerReady = Join-Path $script:tmp 'owner-ready.txt'
            $owner = Start-ChildProcess -Source $script:mutexOwnerSource -Parameters @{ MutexName = "Local\WinGetAppManager_ConsoleApply_$hash"; ReadyPath = $ownerReady }
            try {
                Wait-ForFile -Path $ownerReady | Should -BeTrue
                $owner.Kill()
                $owner.WaitForExit(5000) | Should -BeTrue

                $marker = Join-Path $script:tmp 'abandoned-marker.txt'
                $ready1 = Join-Path $script:tmp 'abandoned-ready-1.txt'
                $ready2 = Join-Path $script:tmp 'abandoned-ready-2.txt'
                $release = Join-Path $script:tmp 'abandoned-release.txt'
                $error1 = Join-Path $script:tmp 'abandoned-error-1.txt'
                $error2 = Join-Path $script:tmp 'abandoned-error-2.txt'
                $parameters = @{
                    ModuleRoot = $script:moduleRoot; CheckpointPath = $checkpointPath; MarkerPath = $marker
                    ReadyPath = $ready1; ReleasePath = $release; ErrorPath = $error1; WaitForRelease = $true
                }
                $first = Start-ChildProcess -Source $script:childApplySource -Parameters $parameters
                Wait-ForFile -Path $ready1 | Should -BeTrue
                $parameters.ReadyPath = $ready2
                $parameters.ErrorPath = $error2
                $parameters.WaitForRelease = $false
                $second = Start-ChildProcess -Source $script:childApplySource -Parameters $parameters
                $second.WaitForExit(10000) | Should -BeTrue
                [System.IO.File]::WriteAllText($release, 'go')
                $first.WaitForExit(10000) | Should -BeTrue

                $first.ExitCode | Should -Be 0
                $second.ExitCode | Should -Be 3
                @([System.IO.File]::ReadAllLines($marker)).Count | Should -Be 1
            }
            finally {
                $release = Join-Path $script:tmp 'abandoned-release.txt'
                if (-not (Test-Path -LiteralPath $release)) { [System.IO.File]::WriteAllText($release, 'cleanup') }
            }
        }
    }

    It 'includes ring metadata in the apply report' {
        $ConsoleParallelism = 1
        $a = [ApplicationInfo]::new('A', 'A.App'); $a.Source = 'winget'
        Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

        $report = Invoke-ConsoleApplyPlan -PlanBundle (New-ApplyPlan -Applications @($a)) -CheckpointPath (Join-Path $script:tmp 'ring-report.json')

        $report.Ring | Should -Be 'Pilot'
        $report.RingPercent | Should -Be 20
        $report.RingExcluded | Should -Be @('Excluded.App')
        $report.SelectionHints | Should -Be @('package-ids')
    }
}
