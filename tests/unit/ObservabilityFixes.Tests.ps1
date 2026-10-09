Describe 'Observability duration and telemetry opt-out' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $script:savedOptOut = $env:WINGETAPP_TELEMETRY_OPTOUT
    }
    AfterAll {
        if ($null -eq $script:savedOptOut) { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }
        else { $env:WINGETAPP_TELEMETRY_OPTOUT = $script:savedOptOut }
    }

    Context 'Complete-OperationContext' {
        It 'measures elapsed time from a UTC start stamp, independent of the local UTC offset' {
            $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
            $Script:State.Observability.Initialized = $false
            $context = [PSCustomObject]@{
                OperationName = 'unit-test'
                CorrelationId = [guid]::NewGuid().ToString()
                StartedAtUtc  = [datetime]::UtcNow.AddMilliseconds(-400).ToString('o')
                Metadata      = @{}
            }
            $before = @($Script:State.OperationHistory).Count
            Complete-OperationContext -Context $context
            $history = @($Script:State.OperationHistory)
            $history.Count | Should -Be ($before + 1)
            $duration = $history[-1].DurationMs
            # Before the fix this was off by the UTC offset (e.g. 14,400,400 ms on UTC-4).
            $duration | Should -BeGreaterThan 300
            $duration | Should -BeLessThan 60000
        }

        It 'treats a start stamp without a zone designator as UTC as well' {
            $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
            $Script:State.Observability.Initialized = $false
            $context = [PSCustomObject]@{
                OperationName = 'unit-test-nozone'
                CorrelationId = [guid]::NewGuid().ToString()
                StartedAtUtc  = [datetime]::UtcNow.AddMilliseconds(-400).ToString('yyyy-MM-ddTHH:mm:ss.fffffff')
                Metadata      = @{}
            }
            Complete-OperationContext -Context $context
            $duration = @($Script:State.OperationHistory)[-1].DurationMs
            $duration | Should -BeGreaterThan 300
            $duration | Should -BeLessThan 60000
        }
    }

    Context 'WINGETAPP_TELEMETRY_OPTOUT=1' {
        BeforeEach {
            $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
            $Script:State.Observability.Initialized = $false
            $Script:State.Observability.EventLogPath = $null
            $Script:State.Observability.SummaryPath = $null
            Initialize-Observability
        }

        It 'emits events silently instead of warning about a null log path' {
            Write-ObservabilityEvent -EventType 'unit.test' -Level Info -Message 'hello' -WarningVariable emitWarnings -WarningAction SilentlyContinue
            @($emitWarnings).Count | Should -Be 0
        }

        It 'exports the KPI snapshot without touching the file system' {
            { Export-OperationalKpiSnapshot } | Should -Not -Throw
            $Script:State.Observability.SummaryPath | Should -BeNullOrEmpty
        }

        It 'still accepts metric updates' {
            { Add-ObservabilityMetric -MetricName 'CommandsExecuted' } | Should -Not -Throw
        }
    }
}
