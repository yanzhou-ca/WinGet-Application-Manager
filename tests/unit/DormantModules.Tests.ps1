Describe 'Cache, monitoring and incremental-state classes (loaded at every start)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Core/CacheOptimizer.ps1','Core/Monitoring.ps1','Core/IncrementalState.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData
    }
    AfterAll {
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }

    Context 'CacheManager' {
        It 'accepts the short forms of Set / Preload / GetCache (class methods ignore declared defaults)' {
            $cache = [CacheManager]::new()
            { $cache.Set('k', 'v') } | Should -Not -Throw
            $cache.Get('k') | Should -Be 'v'
            { $cache.Preload(@{ a = 1; b = 2 }) } | Should -Not -Throw
            $cache.ContainsKey('b') | Should -BeTrue
            [CacheFactory]::GetCache() | Should -Not -BeNullOrEmpty
            [object]::ReferenceEquals([CacheFactory]::GetCache('same'), [CacheFactory]::GetCache('same')) | Should -BeTrue
        }

        It 'evicts the cold, idle entry before the entry that is being used all the time' {
            $cache = [CacheManager]::new()
            $cache.MaxCacheEntries = 2
            $cache.CleanupThresholdPercent = 50      # target: at most one entry survives a cleanup
            $cache.Set('hot', 'h', 600)
            1..50 | ForEach-Object { [void]$cache.Get('hot') }
            $cache.Set('cold', 'c', 600)
            $cache.Cache['cold'].LastAccessTime = [datetime]::UtcNow.AddSeconds(-10)

            $cache.Set('new', 'n', 600)              # forces PerformCleanup

            $cache.ContainsKey('hot') | Should -BeTrue
            $cache.ContainsKey('cold') | Should -BeFalse
            $cache.ContainsKey('new') | Should -BeTrue
        }
    }

    Context 'PerformanceMonitor' {
        It 'accepts the short forms of Record / GetRawMetrics / GetOperationMetrics' {
            $monitor = [PerformanceMonitor]::new()
            { $monitor.Record('op', 12.5) } | Should -Not -Throw
            { $monitor.Record('op', 3.0, $false) } | Should -Not -Throw
            @($monitor.GetRawMetrics()).Count | Should -Be 2
            $monitor.GetOperationMetrics('op').Count | Should -Be 2
        }

        It 'counts a failed operation in the observability metrics (the parameter is -Delta, not -Increment)' {
            $Script:State.Observability.Initialized = $false
            Initialize-Observability
            $Script:State.Observability.Metrics.Remove('OperationFailures')
            Add-PerformanceMetric -Operation 'unit-test' -DurationMs 5 -Success $false
            $Script:State.Observability.Metrics['OperationFailures'] | Should -Be 1
        }

        It 'Measure-Performance rethrows the caller''s own exception, not a logging error' {
            { Measure-Performance -ScriptBlock { throw 'the real failure' } -OperationName 'unit-test' } | Should -Throw '*the real failure*'
        }
    }

    Context 'ResourceMonitor' {
        It 'samples on demand without a background timer, and keeps its counters while running' {
            $monitor = [ResourceMonitor]::new()
            try {
                { $monitor.StartSampling() } | Should -Not -Throw
                $monitor.GetResourceStats().SamplesCount | Should -BeGreaterOrEqual 1
                { $monitor.StopSampling() } | Should -Not -Throw
            }
            finally { $monitor.Dispose() }
        }

        It 'averages hashtable samples on every runtime, including when errors are terminating' {
            # Samples are hashtables; Measure-Object -Property cannot read hashtable keys on Windows PowerShell 5.1,
            # which wrote an error (a terminating one under $ErrorActionPreference = 'Stop', e.g. validate-repo.ps1).
            $monitor = [ResourceMonitor]::new()
            try {
                $monitor.Samples.Add(@{ Timestamp = [datetime]::UtcNow; CPUPercent = 10.0; ProcessMemoryMB = 100.0; AvailableMemoryMB = 2000.0 })
                $monitor.Samples.Add(@{ Timestamp = [datetime]::UtcNow; CPUPercent = 30.0; ProcessMemoryMB = 300.0; AvailableMemoryMB = 4000.0 })
                $previous = $ErrorActionPreference
                $ErrorActionPreference = 'Stop'
                try { $stats = $monitor.GetResourceStats() } finally { $ErrorActionPreference = $previous }
                $stats.SamplesCount | Should -Be 2
                $stats.AverageCPUPercent | Should -Be 20
                $stats.AverageMemoryUsageMB | Should -Be 200
                $stats.PeakMemoryUsageMB | Should -Be 300
                $stats.AverageAvailableMemoryMB | Should -Be 3000
            }
            finally { $monitor.Dispose() }
        }

        It 'does not take the host process down (a script-block timer callback has no runspace on a pool thread)' {
            $monitoringPath = Join-Path (Get-AppModuleRoot) 'Core/Monitoring.ps1'
            $exe = (Get-Process -Id $PID).Path
            $child = @"
. '$monitoringPath'
Start-ResourceMonitoring -SamplingIntervalSeconds 1
Start-Sleep -Milliseconds 2500
`$stats = Get-ResourceStats -TimeWindowSeconds 60
Stop-ResourceMonitoring
Write-Output ('alive samples=' + `$stats.SamplesCount)
"@
            $scriptFile = Join-Path $script:tmp 'monitor-child.ps1'
            [System.IO.File]::WriteAllText($scriptFile, $child)
            $output = & $exe -NoProfile -ExecutionPolicy Bypass -File $scriptFile 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 0
            $output | Should -Match 'alive samples=\d+'
            [int]([regex]::Match($output, 'samples=(\d+)').Groups[1].Value) | Should -BeGreaterOrEqual 2
        }
    }

    Context 'IncrementalStateManager and ApplicationState metrics' {
        It 'accepts the short forms of StartAutoSave / Cleanup' {
            $manager = [IncrementalStateManager]::new([PSCustomObject]@{ SessionId = 'unit'; DataVersion = 1 })
            try {
                { $manager.StartAutoSave() } | Should -Not -Throw
                { $manager.Cleanup() } | Should -Not -Throw
            }
            finally { $manager.StopAutoSave() }
        }

        It 'Cleanup removes only expired incremental-state files' {
            $manager = [IncrementalStateManager]::new([PSCustomObject]@{ SessionId = 'cleanup'; DataVersion = 1 })
            $owned = @($manager.BaseSnapshotPath, $manager.ChangeLogPath)
            $unrelated = Join-Path (Split-Path $manager.BaseSnapshotPath -Parent) 'unrelated.json'
            foreach ($path in @($owned + $unrelated)) {
                Set-Content -LiteralPath $path -Value '{}'
                (Get-Item -LiteralPath $path).LastWriteTimeUtc = [datetime]::UtcNow.AddDays(-30)
            }

            $manager.Cleanup(7)

            Test-Path -LiteralPath $unrelated | Should -BeTrue
            foreach ($path in $owned) { Test-Path -LiteralPath $path | Should -BeFalse }
        }

        It 'AutoStart retains one manager and returns it through PassThru' {
            $state = [ApplicationState]::new()
            $first = Save-StateIncrementally -State $state -AutoStart -PassThru
            $second = Save-StateIncrementally -State $state -AutoStart -PassThru
            try {
                $first | Should -Not -BeNullOrEmpty
                [object]::ReferenceEquals($first, $second) | Should -BeTrue
            }
            finally { $Script:IncrementalStateManager.StopAutoSave() }
        }

        It 'ApplicationState.RecordMetric works without the optional success argument' {
            $state = [ApplicationState]::new()
            { $state.RecordMetric('unit-test', 4.2) } | Should -Not -Throw
            { $state.RecordMetric('unit-test', 4.2, $false) } | Should -Not -Throw
        }
    }
}
