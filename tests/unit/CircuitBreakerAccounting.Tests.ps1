Describe 'Invoke-WinGetCommand circuit breaker accounting' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }

    BeforeEach {
        Sync-CircuitBreakerState -CircuitBreaker @{
            Failures = 0; LastFailure = $null; IsOpen = $false; IsHalfOpen = $false
            Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 3; HalfOpenCalls = 0
        }
        Mock Get-WinGetExecutablePath { 'C:\fake\winget.exe' }
    }

    It 'does not count argument-validation rejections (user input) as service failures' {
        1..6 | ForEach-Object {
            $r = Invoke-WinGetCommand -Arguments @('search', 'a;b')
            $r.Success | Should -BeFalse
        }
        (Test-CircuitBreaker).State | Should -Be 'Closed'
    }

    It 'does not count a "no applications found" exit as a failure and surfaces winget''s own message' {
        Mock Start-WinGetProcess {
            @{ ExitCode = -1978335212; StandardOutput = 'No package found matching input criteria.'; StandardError = ''; Process = $null }
        }
        1..6 | ForEach-Object {
            $r = Invoke-WinGetCommand -Arguments @('search', 'zzzz')
            $r.Success | Should -BeFalse
            $r.ErrorMessage | Should -Match 'No package found matching input criteria'
        }
        (Test-CircuitBreaker).State | Should -Be 'Closed'
    }

    It 'does not count package-level exits (update not applicable, already installed, hash mismatch)' -ForEach @(
        @{ Code = -1978335189 }
        @{ Code = -1978335135 }
        @{ Code = -1978334963 }
        @{ Code = -1978335215 }
    ) {
        Mock Start-WinGetProcess { @{ ExitCode = $Code; StandardOutput = 'x'; StandardError = ''; Process = $null } }
        1..6 | ForEach-Object { $null = Invoke-WinGetCommand -Arguments @('install', '--id', 'Foo.Bar') }
        (Test-CircuitBreaker).State | Should -Be 'Closed'
    }

    It 'a benign non-zero exit proves winget is responsive and resets the failure streak' {
        Mock Start-WinGetProcess { @{ ExitCode = -1978335163; StandardOutput = ''; StandardError = 'source open failed'; Process = $null } }
        1..3 | ForEach-Object { $null = Invoke-WinGetCommand -Arguments @('search', 'x') }
        (Get-CircuitBreakerSnapshot).Failures | Should -Be 3
        Mock Start-WinGetProcess { @{ ExitCode = -1978335212; StandardOutput = 'No package found'; StandardError = ''; Process = $null } }
        $null = Invoke-WinGetCommand -Arguments @('search', 'x')
        (Get-CircuitBreakerSnapshot).Failures | Should -Be 0
    }

    It 'opens after repeated genuine service failures' -ForEach @(
        @{ Code = -1978335163; Err = 'source open failed' }
        @{ Code = -1978335123; Err = 'service unavailable' }
        @{ Code = -1978334969; Err = 'no network' }
        @{ Code = 1;           Err = 'WinGet command timed out after 5 seconds.' }
    ) {
        Mock Start-WinGetProcess { @{ ExitCode = $Code; StandardOutput = ''; StandardError = $Err; Process = $null } }
        1..5 | ForEach-Object { $null = Invoke-WinGetCommand -Arguments @('search', 'x') }
        (Test-CircuitBreaker).State | Should -Be 'Open'
    }

    It 'retries transient async failures and records the final breaker outcome' {
        $job = Start-Job { }
        try {
            Mock Start-WinGetAsyncJob { $job }
            $script:asyncReceiveCount = 0
            Mock Receive-WinGetAsyncJob {
                $script:asyncReceiveCount++
                if ($script:asyncReceiveCount -eq 1) {
                    @{ Success = $false; ExitCode = -1; Output = ''; ErrorMessage = 'network unavailable' }
                }
                else {
                    @{ Success = $true; ExitCode = 0; Output = 'ok'; ErrorMessage = '' }
                }
            }

            $result = Invoke-WinGetCommand -Arguments @('search', 'x') -Async -RetryCount 1 -RetryDelaySeconds 0

            $result.Success | Should -BeTrue
            $script:asyncReceiveCount | Should -Be 2
            (Test-CircuitBreaker).State | Should -Be 'Closed'
        }
        finally {
            Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
        }
    }

    It 'a call refused because the breaker is already open does not extend the cooldown' {
        $opened = ([datetime]::UtcNow).AddSeconds(-30)
        Sync-CircuitBreakerState -CircuitBreaker @{ Failures = 5; LastFailure = $opened; IsOpen = $true; IsHalfOpen = $false }
        $r = Invoke-WinGetCommand -Arguments @('search', 'x')
        $r.Success | Should -BeFalse
        $r.ErrorMessage | Should -Match 'Circuit breaker is OPEN'
        $snap = Get-CircuitBreakerSnapshot
        $snap.Failures | Should -Be 5
        $snap.LastFailure | Should -Be $opened
    }
}
