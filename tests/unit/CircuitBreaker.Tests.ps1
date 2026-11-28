Describe 'Circuit breaker half-open state (I7)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach {
        (Get-CircuitBreakerProbeTickets).Clear()
        Sync-CircuitBreakerState -CircuitBreaker @{
            Failures = 0; LastFailure = $null; IsOpen = $false; IsHalfOpen = $false
            Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 3; HalfOpenCalls = 0; HalfOpenSuccesses = 0
        }
    }

    It 'requires HalfOpenMaxCalls successes to close after cooldown, not one' {
        1..5 | ForEach-Object { Register-CircuitBreakerFailure -Context 'test' }
        (Test-CircuitBreaker).State | Should -Be 'Open'

        Sync-CircuitBreakerState -CircuitBreaker @{ LastFailure = ([datetime]::UtcNow).AddSeconds(-120) }
        $firstProbe = Test-CircuitBreaker
        $firstProbe.State | Should -Be 'HalfOpen'
        $firstProbe.ProbeTicket | Should -Not -BeNullOrEmpty

        Register-CircuitBreakerSuccess -ProbeTicket $firstProbe.ProbeTicket
        (Get-CircuitBreakerSnapshot).IsOpen | Should -Be $true    # 1 success is not enough
        $secondProbe = Test-CircuitBreaker
        Register-CircuitBreakerSuccess -ProbeTicket $secondProbe.ProbeTicket
        (Get-CircuitBreakerSnapshot).IsOpen | Should -Be $true    # 2 still not enough
        $thirdProbe = Test-CircuitBreaker
        Register-CircuitBreakerSuccess -ProbeTicket $thirdProbe.ProbeTicket
        (Get-CircuitBreakerSnapshot).IsOpen | Should -Be $false   # closed after 3
    }

    It 'a failed probe during half-open re-opens the breaker' {
        1..5 | ForEach-Object { Register-CircuitBreakerFailure -Context 'test' }
        Sync-CircuitBreakerState -CircuitBreaker @{ LastFailure = ([datetime]::UtcNow).AddSeconds(-120) }
        $probe = Test-CircuitBreaker
        $probe.State | Should -Be 'HalfOpen'
        $probe.ProbeTicket | Should -Not -BeNullOrEmpty

        Register-CircuitBreakerFailure -Context 'probe' -ProbeTicket $probe.ProbeTicket
        (Test-CircuitBreaker).State | Should -Be 'Open'    # cooldown restarted, not half-open
    }

    It 'advances the UTC mutation timestamp for each local state mutation' {
        Sync-CircuitBreakerState -CircuitBreaker @{ Threshold = 1 }
        $initial = Get-CircuitBreakerSnapshot
        $initial.StateMutationUtcTicks | Should -BeOfType ([long])
        $initial.StateMutationUtcTicks | Should -BeGreaterThan 0

        Register-CircuitBreakerFailure -Context 'timestamp test'
        $afterFailure = Get-CircuitBreakerSnapshot
        $afterFailure.StateMutationUtcTicks | Should -BeGreaterThan $initial.StateMutationUtcTicks

        Sync-CircuitBreakerState -CircuitBreaker @{ LastFailure = ([datetime]::UtcNow).AddSeconds(-120) }
        $afterSync = Get-CircuitBreakerSnapshot
        $afterSync.StateMutationUtcTicks | Should -BeGreaterThan $afterFailure.StateMutationUtcTicks

        $probe = Test-CircuitBreaker
        $afterAdmission = Get-CircuitBreakerSnapshot
        $afterAdmission.StateMutationUtcTicks | Should -BeGreaterThan $afterSync.StateMutationUtcTicks

        Register-CircuitBreakerSuccess -ProbeTicket $probe.ProbeTicket
        $afterCompletion = Get-CircuitBreakerSnapshot
        $afterCompletion.StateMutationUtcTicks | Should -BeGreaterThan $afterAdmission.StateMutationUtcTicks
    }

    It 'ignores an older closed snapshot from an independent counter even with a much higher numeric version' {
        Sync-CircuitBreakerState -CircuitBreaker @{
            Failures = 5; LastFailure = [datetime]::UtcNow; IsOpen = $true; IsHalfOpen = $false; Threshold = 5
        }
        $live = Get-CircuitBreakerSnapshot
        $independentClosed = [PSCustomObject]@{
            Failures = 0; LastFailure = $null; IsOpen = $false; IsHalfOpen = $false
            Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 3; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            StateVersion = 1000000; HalfOpenGeneration = 0
            StateMutationUtcTicks = ([datetime]::UtcNow).AddMinutes(-1).Ticks
        }
        $independentClosed.StateVersion | Should -BeGreaterThan $live.StateVersion

        Sync-CircuitBreakerState -CircuitBreaker $independentClosed

        $snapshot = Get-CircuitBreakerSnapshot
        $snapshot.IsOpen | Should -Be $true
        $snapshot.Failures | Should -Be 5
        $snapshot.StateVersion | Should -Be $live.StateVersion
        $snapshot.StateMutationUtcTicks | Should -Be $live.StateMutationUtcTicks
    }

    It 'allows a genuinely newer closed snapshot to close an open breaker despite a lower numeric version' {
        Sync-CircuitBreakerState -CircuitBreaker @{
            Failures = 5; LastFailure = [datetime]::UtcNow; IsOpen = $true; IsHalfOpen = $false; Threshold = 5
        }
        $live = Get-CircuitBreakerSnapshot
        $newerClosed = Get-CircuitBreakerSnapshot
        $newerClosed.StateVersion = 0
        $newerClosed.StateMutationUtcTicks = $live.StateMutationUtcTicks + 1
        $newerClosed.Failures = 0
        $newerClosed.LastFailure = $null
        $newerClosed.IsOpen = $false

        Sync-CircuitBreakerState -CircuitBreaker $newerClosed

        $snapshot = Get-CircuitBreakerSnapshot
        $snapshot.IsOpen | Should -Be $false
        $snapshot.Failures | Should -Be 0
        $snapshot.StateMutationUtcTicks | Should -Be ($live.StateMutationUtcTicks + 1)
    }

    It 'conservatively merges a closed snapshot with <TimestampKind> instead of clearing OPEN' -ForEach @(
        @{ TimestampKind = 'equal-timestamp' }
        @{ TimestampKind = 'missing-timestamp' }
    ) {
        Sync-CircuitBreakerState -CircuitBreaker @{
            Failures = 5; LastFailure = [datetime]::UtcNow; IsOpen = $true; IsHalfOpen = $false; Threshold = 5
        }
        $live = Get-CircuitBreakerSnapshot
        $ambiguousClosed = Get-CircuitBreakerSnapshot
        $ambiguousClosed.StateVersion = $live.StateVersion + 1000000
        $ambiguousClosed.Failures = 7
        $ambiguousClosed.IsOpen = $false
        if ($TimestampKind -eq 'missing-timestamp') {
            $ambiguousClosed.Remove('StateMutationUtcTicks')
        }

        Sync-CircuitBreakerState -CircuitBreaker $ambiguousClosed

        $snapshot = Get-CircuitBreakerSnapshot
        $snapshot.IsOpen | Should -Be $true
        $snapshot.Failures | Should -Be 7
    }
}
