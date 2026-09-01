Describe 'Circuit breaker half-open state (I7)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach {
        Sync-CircuitBreakerState -CircuitBreaker @{
            Failures = 0; LastFailure = $null; IsOpen = $false; IsHalfOpen = $false
            Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 3; HalfOpenCalls = 0
        }
    }

    It 'requires HalfOpenMaxCalls successes to close after cooldown, not one' {
        1..5 | ForEach-Object { Register-CircuitBreakerFailure -Context 'test' }
        (Test-CircuitBreaker).State | Should -Be 'Open'

        Sync-CircuitBreakerState -CircuitBreaker @{ LastFailure = ([datetime]::UtcNow).AddSeconds(-120) }
        (Test-CircuitBreaker).State | Should -Be 'HalfOpen'

        Register-CircuitBreakerSuccess
        (Get-CircuitBreakerSnapshot).IsOpen | Should -Be $true    # 1 success is not enough
        Register-CircuitBreakerSuccess
        (Get-CircuitBreakerSnapshot).IsOpen | Should -Be $true    # 2 still not enough
        Register-CircuitBreakerSuccess
        (Get-CircuitBreakerSnapshot).IsOpen | Should -Be $false   # closed after 3
    }

    It 'a failed probe during half-open re-opens the breaker' {
        1..5 | ForEach-Object { Register-CircuitBreakerFailure -Context 'test' }
        Sync-CircuitBreakerState -CircuitBreaker @{ LastFailure = ([datetime]::UtcNow).AddSeconds(-120) }
        (Test-CircuitBreaker).State | Should -Be 'HalfOpen'

        Register-CircuitBreakerFailure -Context 'probe'
        (Test-CircuitBreaker).State | Should -Be 'Open'    # cooldown restarted, not half-open
    }
}
