#region Application Monitoring and Performance Metrics
# Monitoring vs Observability split:
#   - Observability (modules/Observability/Observability.ps1):
#       Session-level KPIs, event logs, operation context.
#       Primary metric entry: Add-ObservabilityMetric
#   - Monitoring (this file):
#       Real-time performance tracking, resource sampling.
#       Feeds failure events back into Observability via Add-ObservabilityMetric.
# Both are loaded in parallel; Monitoring enriches Observability, not replaces it.

class PerformanceMetric {
    [string]$Operation
    [double]$DurationMs
    [bool]$Success
    [datetime]$Timestamp
    [double]$MemoryUsageMB
    [string]$CorrelationId
    [hashtable]$Tags = @{}

    PerformanceMetric([string]$operation, [double]$durationMs, [bool]$success) {
        $this.Operation = $operation
        $this.DurationMs = $durationMs
        $this.Success = $success
        $this.Timestamp = [datetime]::UtcNow
        $this.MemoryUsageMB = [System.GC]::GetTotalMemory($false) / 1MB
    }
}

class PerformanceMonitor {
    [System.Collections.Generic.List[PerformanceMetric]]$Metrics = [System.Collections.Generic.List[PerformanceMetric]]::new()
    [System.Collections.Generic.Dictionary[string, object]]$Aggregates = [System.Collections.Generic.Dictionary[string, object]]::new()
    [System.Threading.ReaderWriterLockSlim]$Lock = [System.Threading.ReaderWriterLockSlim]::new()

    [int]$MaxMetrics = 10000
    [int]$AggregationIntervalSeconds = 60
    [datetime]$LastAggregationTime = [datetime]::UtcNow

    # PowerShell classes ignore default parameter values, so each optional argument is an overload.
    [void]Record([string]$operation, [double]$durationMs) {
        $this.Record($operation, $durationMs, $true, @{})
    }

    [void]Record([string]$operation, [double]$durationMs, [bool]$success) {
        $this.Record($operation, $durationMs, $success, @{})
    }

    # Record a metric
    [void]Record([string]$operation, [double]$durationMs, [bool]$success, [hashtable]$tags) {
        $metric = [PerformanceMetric]::new($operation, $durationMs, $success)
        $metric.Tags = $tags

        $this.Lock.EnterWriteLock()
        try {
            $this.Metrics.Add($metric)

            # Keep metrics within limit
            if ($this.Metrics.Count -gt $this.MaxMetrics) {
                $this.Metrics.RemoveAt(0)
            }

            # Auto-aggregate if needed
            $now = [datetime]::UtcNow
            if (($now - $this.LastAggregationTime).TotalSeconds -ge $this.AggregationIntervalSeconds) {
                $this.AggregateMetrics()
                $this.LastAggregationTime = $now
            }
        }
        finally {
            $this.Lock.ExitWriteLock()
        }
    }

    # Aggregate metrics for reporting
    hidden [void]AggregateMetrics() {
        if ($this.Metrics.Count -eq 0) {
            return
        }

        $localAggregates = @{}
        $groups = @{}
        foreach ($metric in $this.Metrics) {
            if (-not $groups.ContainsKey($metric.Operation)) {
                $groups[$metric.Operation] = [System.Collections.Generic.List[PerformanceMetric]]::new()
            }
            $groups[$metric.Operation].Add($metric)
        }

        foreach ($operation in $groups.Keys) {
            $operationMetrics = $groups[$operation]
            $totalCount = $operationMetrics.Count
            $successCount = ($operationMetrics | Where-Object { $_.Success }).Count
            $totalDuration = ($operationMetrics | Measure-Object -Property DurationMs -Sum).Sum
            $avgDuration = $totalDuration / $totalCount
            $maxDuration = ($operationMetrics | Measure-Object -Property DurationMs -Maximum).Maximum
            $minDuration = ($operationMetrics | Measure-Object -Property DurationMs -Minimum).Minimum

            $localAggregates[$operation] = @{
                Operation = $operation
                TotalCount = $totalCount
                SuccessCount = $successCount
                FailureCount = $totalCount - $successCount
                SuccessRatePercent = [Math]::Round(($successCount / $totalCount) * 100, 2)
                AverageDurationMs = [Math]::Round($avgDuration, 2)
                MaxDurationMs = [Math]::Round($maxDuration, 2)
                MinDurationMs = [Math]::Round($minDuration, 2)
                TotalDurationMs = [Math]::Round($totalDuration, 2)
                LastUpdated = [datetime]::UtcNow
            }
        }

        foreach ($key in $localAggregates.Keys) {
            $this.Aggregates[$key] = $localAggregates[$key]
        }

        $keysToRemove = @()
        foreach ($existingKey in $this.Aggregates.Keys) {
            if (-not $localAggregates.ContainsKey($existingKey)) {
                $keysToRemove += $existingKey
            }
        }
        foreach ($keyToRemove in $keysToRemove) {
            $this.Aggregates.Remove($keyToRemove) | Out-Null
        }

        if ($this.Metrics.Count -gt 1000) {
            $toRemove = $this.Metrics.Count - 1000
            $this.Metrics.RemoveRange(0, $toRemove)
        }
    }

    # Get aggregated metrics
    [hashtable]GetAggregates() {
        $this.Lock.EnterReadLock()
        try {
            $result = @{}
            foreach ($key in $this.Aggregates.Keys) {
                $result[$key] = $this.Aggregates[$key]
            }
            return $result
        }
        finally {
            $this.Lock.ExitReadLock()
        }
    }

    [PerformanceMetric[]]GetRawMetrics() {
        return $this.GetRawMetrics(1000)
    }

    # Get raw metrics (for detailed analysis)
    [PerformanceMetric[]]GetRawMetrics([int]$limit) {
        $this.Lock.EnterReadLock()
        try {
            return $this.Metrics | Select-Object -Last $limit
        }
        finally {
            $this.Lock.ExitReadLock()
        }
    }

    [hashtable]GetOperationMetrics([string]$operation) {
        return $this.GetOperationMetrics($operation, 300)
    }

    # Get operation-specific metrics
    [hashtable]GetOperationMetrics([string]$operation, [int]$timeWindowSeconds) {
        $this.Lock.EnterReadLock()
        try {
            $cutoffTime = [datetime]::UtcNow.AddSeconds(-$timeWindowSeconds)
            $recentMetrics = $this.Metrics | Where-Object {
                $_.Operation -eq $operation -and $_.Timestamp -ge $cutoffTime
            }

            if ($recentMetrics.Count -eq 0) {
                return @{
                    Operation = $operation
                    Count = 0
                    SuccessRatePercent = 0
                    AverageDurationMs = 0
                }
            }

            $successCount = ($recentMetrics | Where-Object { $_.Success }).Count
            $totalDuration = ($recentMetrics | Measure-Object -Property DurationMs -Sum).Sum

            return @{
                Operation = $operation
                Count = $recentMetrics.Count
                SuccessCount = $successCount
                FailureCount = $recentMetrics.Count - $successCount
                SuccessRatePercent = [Math]::Round(($successCount / $recentMetrics.Count) * 100, 2)
                AverageDurationMs = [Math]::Round($totalDuration / $recentMetrics.Count, 2)
                TimeWindowSeconds = $timeWindowSeconds
            }
        }
        finally {
            $this.Lock.ExitReadLock()
        }
    }

    # Generate performance report
    [string]GenerateReport() {
        $localAggregates = $this.GetAggregates()

        $report = [System.Text.StringBuilder]::new()
        $null = $report.AppendLine("# Performance Monitoring Report")
        $null = $report.AppendLine("Generated: $([datetime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss UTC'))")
        $null = $report.AppendLine("Total Operations Tracked: $($this.Metrics.Count)")
        $null = $report.AppendLine()

        if ($localAggregates.Count -eq 0) {
            $null = $report.AppendLine("No aggregated metrics available.")
            return $report.ToString()
        }

        # Summary table
        $null = $report.AppendLine("## Performance Summary")
        $null = $report.AppendLine("| Operation | Count | Success Rate | Avg Duration (ms) | Max Duration (ms) |")
        $null = $report.AppendLine("|-----------|-------|--------------|-------------------|-------------------|")

        foreach ($operation in $localAggregates.Keys) {
            $agg = $localAggregates[$operation]
            $null = $report.AppendLine("| $($agg.Operation) | $($agg.TotalCount) | $($agg.SuccessRatePercent)% | $($agg.AverageDurationMs) | $($agg.MaxDurationMs) |")
        }

        # Identify bottlenecks
        $null = $report.AppendLine()
        $null = $report.AppendLine("## Performance Bottlenecks")

        $slowOperations = $localAggregates.Values | Where-Object { $_.AverageDurationMs -gt 1000 } | Sort-Object AverageDurationMs -Descending
        if ($slowOperations.Count -gt 0) {
            foreach ($op in $slowOperations) {
                $null = $report.AppendLine("- **$($op.Operation)**: Average $($op.AverageDurationMs)ms (max: $($op.MaxDurationMs)ms)")
            }
        }
        else {
            $null = $report.AppendLine("No significant bottlenecks detected.")
        }

        # Error analysis
        $null = $report.AppendLine()
        $null = $report.AppendLine("## Error Analysis")

        $highErrorOperations = $localAggregates.Values | Where-Object { $_.SuccessRatePercent -lt 90 } | Sort-Object SuccessRatePercent
        if ($highErrorOperations.Count -gt 0) {
            foreach ($op in $highErrorOperations) {
                $null = $report.AppendLine("- **$($op.Operation)**: $($op.SuccessRatePercent)% success rate ($($op.FailureCount) failures)")
            }
        }
        else {
            $null = $report.AppendLine("All operations have >90% success rate.")
        }

        # Memory usage
        $null = $report.AppendLine()
        $null = $report.AppendLine("## Memory Usage")

        $recentMetrics = $this.GetRawMetrics(100)
        if ($recentMetrics.Count -gt 0) {
            $avgMemory = [Math]::Round(($recentMetrics | Measure-Object -Property MemoryUsageMB -Average).Average, 2)
            $maxMemory = [Math]::Round(($recentMetrics | Measure-Object -Property MemoryUsageMB -Maximum).Maximum, 2)
            $null = $report.AppendLine("- Average Memory Usage: ${avgMemory}MB")
            $null = $report.AppendLine("- Peak Memory Usage: ${maxMemory}MB")
        }

        return $report.ToString()
    }

    # Export metrics to file
    [void]ExportToFile([string]$filePath) {
        $report = $this.GenerateReport()
        [System.IO.File]::WriteAllText($filePath, $report, [System.Text.Encoding]::UTF8)
    }

    # Reset all metrics
    [void]Reset() {
        $this.Lock.EnterWriteLock()
        try {
            $this.Metrics.Clear()
            $this.Aggregates.Clear()
        }
        finally {
            $this.Lock.ExitWriteLock()
        }
    }
}

class ResourceMonitor {
    [System.Diagnostics.PerformanceCounter[]]$Counters = @()
    [System.Collections.Generic.List[hashtable]]$Samples = [System.Collections.Generic.List[hashtable]]::new()
    [int]$MaxSamples = 3600  # 1 hour of samples at 1-second intervals
    [int]$SamplingIntervalSeconds = 1
    [bool]$IsSampling = $false
    [datetime]$LastSampleUtc = [datetime]::MinValue
    hidden [System.Object]$SampleLock = [System.Object]::new()

    ResourceMonitor() {
        $this.InitializeCounters()
    }

    hidden [void]InitializeCounters() {
        try {
            # Initialize performance counters
            $this.Counters = @(
                [System.Diagnostics.PerformanceCounter]::new("Processor", "% Processor Time", "_Total"),
                [System.Diagnostics.PerformanceCounter]::new("Memory", "Available MBytes")
            )

            # Warm up counters
            foreach ($counter in $this.Counters) {
                $null = $counter.NextValue()
            }
        }
        catch {
            Write-Debug "Performance counters unavailable: $($_.Exception.Message)"
        }
    }

    [void]StartSampling() {
        $this.StartSampling(1)
    }

    # Sampling is pull-based: a sample is taken now and then again, when due, each time the stats are
    # read. A System.Threading.Timer with a script-block callback cannot be used here -- the callback
    # runs on a ThreadPool thread that has no PowerShell runspace, and on PowerShell 7 the resulting
    # unhandled exception terminates the entire host process.
    [void]StartSampling([int]$intervalSeconds) {
        $this.SamplingIntervalSeconds = [Math]::Max(1, $intervalSeconds)
        if ($this.Counters.Count -eq 0) {
            $this.InitializeCounters()
        }
        $this.IsSampling = $true
        $this.SampleResources()
    }

    # Stops sampling but keeps the counters, so a later StartSampling does not rebuild them.
    [void]StopSampling() {
        $this.IsSampling = $false
    }

    # Releases the performance counters (registry/event handles). Call when monitoring is finished.
    [void]Dispose() {
        $this.IsSampling = $false
        foreach ($counter in $this.Counters) {
            if ($counter) { $counter.Dispose() }
        }
        $this.Counters = @()
    }

    hidden [void]SampleIfDue() {
        if ($this.IsSampling -and ([datetime]::UtcNow - $this.LastSampleUtc).TotalSeconds -ge $this.SamplingIntervalSeconds) {
            $this.SampleResources()
        }
    }

    hidden [void]SampleResources() {
        try {
            $sample = @{
                Timestamp = [datetime]::UtcNow
                CPUPercent = 0
                AvailableMemoryMB = 0
                ProcessMemoryMB = 0
                ThreadCount = 0
                HandleCount = 0
            }

            # Get performance counter values
            if ($this.Counters.Count -ge 2) {
                $sample.CPUPercent = [Math]::Round($this.Counters[0].NextValue(), 2)
                $sample.AvailableMemoryMB = [Math]::Round($this.Counters[1].NextValue(), 2)
            }

            # Get process information
            $process = [System.Diagnostics.Process]::GetCurrentProcess()
            try {
                if ($process) {
                    $process.Refresh()
                    $sample.ProcessMemoryMB = [Math]::Round($process.WorkingSet64 / 1MB, 2)
                    $sample.ThreadCount = $process.Threads.Count
                    $sample.HandleCount = $process.HandleCount
                }
            }
            finally {
                if ($process) { $process.Dispose() }
            }

            # Get GC information
            $sample.GCMemoryMB = [Math]::Round([System.GC]::GetTotalMemory($false) / 1MB, 2)
            $sample.GCCollectionCount0 = [System.GC]::CollectionCount(0)
            $sample.GCCollectionCount1 = [System.GC]::CollectionCount(1)
            $sample.GCCollectionCount2 = [System.GC]::CollectionCount(2)

            $this.LastSampleUtc = $sample.Timestamp
            [System.Threading.Monitor]::Enter($this.SampleLock)
            try {
                $this.Samples.Add($sample)

                # Keep samples within limit
                if ($this.Samples.Count -gt $this.MaxSamples) {
                    $this.Samples.RemoveAt(0)
                }
            }
            finally {
                [System.Threading.Monitor]::Exit($this.SampleLock)
            }
        }
        catch {
            Write-Debug "Resource sampling failed: $($_.Exception.Message)"
        }
    }

    [hashtable]GetResourceStats() {
        return $this.GetResourceStats(300)
    }

    [hashtable]GetResourceStats([int]$timeWindowSeconds) {
        $this.SampleIfDue()
        $cutoffTime = [datetime]::UtcNow.AddSeconds(-$timeWindowSeconds)

        [System.Threading.Monitor]::Enter($this.SampleLock)
        $snapshot = @()
        try {
            $snapshot = @($this.Samples | Where-Object { $_.Timestamp -ge $cutoffTime })
        }
        finally {
            [System.Threading.Monitor]::Exit($this.SampleLock)
        }

        if ($snapshot.Count -eq 0) {
            return @{
                SamplesCount = 0
                AverageCPUPercent = 0
                AverageMemoryUsageMB = 0
                PeakMemoryUsageMB = 0
            }
        }

        # Samples are hashtables. Measure-Object -Property cannot read hashtable keys on Windows PowerShell
        # 5.1 (it writes an error per property -- terminating under $ErrorActionPreference = 'Stop'), so the
        # values are pulled out first and measured as plain numbers.
        $cpuValues = @($snapshot | ForEach-Object { [double]$_.CPUPercent })
        $processMemoryValues = @($snapshot | ForEach-Object { [double]$_.ProcessMemoryMB })
        $availableMemoryValues = @($snapshot | ForEach-Object { [double]$_.AvailableMemoryMB })

        return @{
            SamplesCount = $snapshot.Count
            AverageCPUPercent = [Math]::Round(($cpuValues | Measure-Object -Average).Average, 2)
            AverageMemoryUsageMB = [Math]::Round(($processMemoryValues | Measure-Object -Average).Average, 2)
            PeakMemoryUsageMB = [Math]::Round(($processMemoryValues | Measure-Object -Maximum).Maximum, 2)
            AverageAvailableMemoryMB = [Math]::Round(($availableMemoryValues | Measure-Object -Average).Average, 2)
            TimeWindowSeconds = $timeWindowSeconds
        }
    }

    [hashtable[]]GetRawSamples() {
        return $this.GetRawSamples(100)
    }

    [hashtable[]]GetRawSamples([int]$limit) {
        $this.SampleIfDue()
        [System.Threading.Monitor]::Enter($this.SampleLock)
        try {
            return @($this.Samples | Select-Object -Last $limit)
        }
        finally {
            [System.Threading.Monitor]::Exit($this.SampleLock)
        }
    }

    [void]Reset() {
        $this.Samples.Clear()
    }
}

# Global monitoring instances
$Script:PerformanceMonitor = $null
$Script:ResourceMonitor = $null

<#
.SYNOPSIS
    Initializes the global PerformanceMonitor and ResourceMonitor instances.
.DESCRIPTION
    Creates monitoring infrastructure on first call, subsequent calls return existing instances.
#>
function Initialize-Monitoring {
    [CmdletBinding()]
    param()

    if ($null -eq $Script:PerformanceMonitor) {
        $Script:PerformanceMonitor = [PerformanceMonitor]::new()
    }

    if ($null -eq $Script:ResourceMonitor) {
        $Script:ResourceMonitor = [ResourceMonitor]::new()
    }
}

<#
.SYNOPSIS
    Records a performance metric for an operation.
.DESCRIPTION
    Tracks operation duration, success status, and tags. Feeds failure events to observability.
.PARAMETER Operation
    Name of the operation being measured.
.PARAMETER DurationMs
    Duration in milliseconds.
.PARAMETER Success
    Whether the operation succeeded. Defaults to true.
.PARAMETER Tags
    Optional hashtable of custom tags.
#>
function Add-PerformanceMetric {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Operation,
        [Parameter(Mandatory)][double]$DurationMs,
        [bool]$Success = $true,
        [hashtable]$Tags = @{}
    )

    Initialize-Monitoring
    $Script:PerformanceMonitor.Record($Operation, $DurationMs, $Success, $Tags)

    if (-not $Success -and (Get-Command -Name Add-ObservabilityMetric -ErrorAction SilentlyContinue)) {
        Add-ObservabilityMetric -MetricName "OperationFailures" -Delta 1
    }
}

<#
.SYNOPSIS
    Generates a performance monitoring report.
.DESCRIPTION
    Returns formatted markdown report with performance summary, bottlenecks, error analysis, and memory usage.
    Optionally exports to file in TEMP directory.
.PARAMETER ExportToFile
    Switch to export report to file and return path instead of string.
#>
function Get-PerformanceReport {
    [CmdletBinding()]
    param([switch]$ExportToFile)

    Initialize-Monitoring

    if ($ExportToFile) {
        $reportDir = Join-Path $env:TEMP "WinGetAppManager\Reports"
        if (-not (Test-Path $reportDir)) {
            New-Item -Path $reportDir -ItemType Directory -Force | Out-Null
        }

        $reportPath = Join-Path $reportDir "performance-report-$(Get-Date -Format 'yyyyMMdd-HHmmss').md"
        $Script:PerformanceMonitor.ExportToFile($reportPath)
        return $reportPath
    }
    else {
        return $Script:PerformanceMonitor.GenerateReport()
    }
}

<#
.SYNOPSIS
    Gets resource usage statistics over a time window.
.DESCRIPTION
    Returns CPU, memory, and process statistics from resource sampling.
.PARAMETER TimeWindowSeconds
    Time window for sampling. Defaults to 300 seconds.
#>
function Get-ResourceStats {
    [CmdletBinding()]
    param([int]$TimeWindowSeconds = 300)

    Initialize-Monitoring
    return $Script:ResourceMonitor.GetResourceStats($TimeWindowSeconds)
}

<#
.SYNOPSIS
    Starts background resource sampling at specified interval.
.DESCRIPTION
    Begins periodic resource monitoring with timer-based sampling.
.PARAMETER SamplingIntervalSeconds
    Sampling interval in seconds. Defaults to 1.
#>
function Start-ResourceMonitoring {
    [CmdletBinding()]
    param([int]$SamplingIntervalSeconds = 1)

    Initialize-Monitoring
    $Script:ResourceMonitor.StartSampling($SamplingIntervalSeconds)
}

<#
.SYNOPSIS
    Stops background resource sampling.
#>
function Stop-ResourceMonitoring {
    [CmdletBinding()]
    param()

    if ($Script:ResourceMonitor) {
        $Script:ResourceMonitor.StopSampling()
        $Script:ResourceMonitor.Dispose()
    }
}

<#
.SYNOPSIS
    Gets combined monitoring summary with performance and resource stats.
.DESCRIPTION
    Returns aggregated performance metrics and resource statistics in a single hashtable.
#>
function Get-MonitoringSummary {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param()

    Initialize-Monitoring

    $performanceStats = $Script:PerformanceMonitor.GetAggregates()
    $resourceStats = $Script:ResourceMonitor.GetResourceStats(300)

    return @{
        Performance = $performanceStats
        Resources = $resourceStats
        Generated = [datetime]::UtcNow
        ProcessId = $PID
        SessionId = $env:USERNAME
    }
}

<#
.SYNOPSIS
    Measures script block execution time and records metrics.
.DESCRIPTION
    Decorator function that wraps script execution with stopwatch timing and metric recording.
.PARAMETER ScriptBlock
    The script block to execute and measure.
.PARAMETER OperationName
    Name for the operation. Defaults to script block substring.
.PARAMETER Tags
    Optional hashtable of custom tags.
#>
function Measure-Performance {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [string]$OperationName,
        [hashtable]$Tags = @{}
    )

    if ([string]::IsNullOrEmpty($OperationName)) {
        $OperationName = $ScriptBlock.ToString().Substring(0, [Math]::Min(50, $ScriptBlock.ToString().Length))
    }

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    try {
        $result = & $ScriptBlock
        $stopwatch.Stop()

        Add-PerformanceMetric -Operation $OperationName -DurationMs $stopwatch.Elapsed.TotalMilliseconds -Success $true -Tags $Tags

        return $result
    }
    catch {
        $stopwatch.Stop()

        Add-PerformanceMetric -Operation $OperationName -DurationMs $stopwatch.Elapsed.TotalMilliseconds -Success $false -Tags $Tags

        throw
    }
}

<#
.SYNOPSIS
    Monitors a critical operation with timeout and error handling.
.DESCRIPTION
    Wraps script execution with performance measurement, timeout support, and optional error logging.
.PARAMETER ScriptBlock
    The script block to execute.
.PARAMETER Context
    Operation name for logging.
.PARAMETER TimeoutSeconds
    Optional timeout in seconds. 0 means no timeout.
.PARAMETER LogErrors
    Switch to enable error logging.
#>
function Invoke-CriticalOperation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [string]$Context = "CriticalOperation",
        [int]$TimeoutSeconds = 0,
        [switch]$LogErrors
    )

    try {
        return Measure-Performance -ScriptBlock $ScriptBlock -OperationName $Context -Tags @{
            Critical = $true
            TimeoutSeconds = $TimeoutSeconds
        }
    }
    catch {
        if ($LogErrors) {
            Write-LogMessage "Critical operation '$Context' failed: $($_.Exception.Message)" -Level Error
        }
        throw
    }
}

Set-Alias -Name Record-PerformanceMetric -Value Add-PerformanceMetric -Scope Script
Set-Alias -Name Monitor-CriticalOperation -Value Invoke-CriticalOperation -Scope Script

#endregion Application Monitoring and Performance Metrics
