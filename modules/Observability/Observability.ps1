<#
.SYNOPSIS
    Initializes the observability subsystem for telemetry and session tracking.

.DESCRIPTION
    Sets up telemetry directories, generates a unique session ID, and configures
    correlation IDs for tracking operations across the application lifecycle.
    Respects the WINGETAPP_TELEMETRY_OPTOUT environment variable to opt out of telemetry.
#>
function Initialize-Observability {
    [CmdletBinding()]
    param()

if ($Script:State.Observability.Initialized) {
    return
}

if ($env:WINGETAPP_TELEMETRY_OPTOUT -eq '1') {
    $Script:State.Observability.Initialized = $true
    Write-Debug "Telemetry opted out via WINGETAPP_TELEMETRY_OPTOUT environment variable."
    return
}

try {
    $baseDirectory = Join-Path $env:APPDATA "PowerShellAppManager\telemetry"
    $sessionDirectory = Join-Path $baseDirectory "sessions"
    $summaryDirectory = Join-Path $baseDirectory "summaries"

    foreach ($directory in @($baseDirectory, $sessionDirectory, $summaryDirectory)) {
        if (-not (Test-Path $directory)) {
            $null = New-Item -Path $directory -ItemType Directory -Force
        }
    }

    $sessionId = [guid]::NewGuid().ToString()
    $sessionStart = [datetime]::UtcNow
    $eventLogPath = Join-Path $sessionDirectory "events-$($sessionStart.ToString('yyyyMMdd-HHmmss'))-$sessionId.jsonl"
    $summaryPath = Join-Path $summaryDirectory "summary-$($sessionStart.ToString('yyyyMMdd-HHmmss'))-$sessionId.json"

    $Script:State.Observability.Initialized = $true
    $Script:State.Observability.SessionId = $sessionId
    $Script:State.Observability.SessionStartUtc = $sessionStart.ToString('o')
    $Script:State.Observability.CorrelationId = $sessionId
    $Script:State.Observability.EventLogPath = $eventLogPath
    $Script:State.Observability.SummaryPath = $summaryPath
    $Script:State.Observability.LogDirectory = $sessionDirectory
    $Script:State.Observability.Metrics = @{
        LogInfoCount       = 0
        LogSuccessCount    = 0
        LogWarningCount    = 0
        LogErrorCount      = 0
        CommandsExecuted   = 0
        CommandFailures    = 0
        InstallsSucceeded  = 0
        InstallsFailed     = 0
        UninstallsSucceeded = 0
        UninstallsFailed   = 0
        PreflightEvaluated = 0
        PreflightBlocked   = 0
    }

    Invoke-ObservabilityLogRotation
    Write-ObservabilityEvent -EventType "session.start" -Level "Info" -Message "Observability initialized." -Data @{
        SessionId = $sessionId
        UICulture = $Script:State.UICulture
    }
}
catch {
    $Script:State.Observability.Initialized = $false
    Write-Information "Observability initialization failed: $($_.Exception.Message)" -InformationAction Continue
}

}

<#
.SYNOPSIS
    Performs log rotation for observability event files.

.DESCRIPTION
    Deletes old event log files beyond the configured maximum count (MaxLogFiles).
    Ensures only the most recent log files are retained to manage disk usage.
#>
function Invoke-ObservabilityLogRotation {
    [CmdletBinding()]
    param()

try {
    $directory = $Script:State.Observability.LogDirectory
    if (-not $directory -or -not (Test-Path $directory)) {
        return
    }

    $maxLogFiles = [int]$Script:State.Observability.MaxLogFiles
    if ($maxLogFiles -lt 5) {
        $maxLogFiles = 5
    }

    $eventFiles = Get-ChildItem -Path $directory -Filter "events-*.jsonl" -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
    if ($eventFiles.Count -gt $maxLogFiles) {
        $filesToDelete = $eventFiles | Select-Object -Skip $maxLogFiles
        foreach ($file in $filesToDelete) {
            Remove-Item -Path $file.FullName -Force -ErrorAction SilentlyContinue
        }
    }
}
catch {
    Write-Debug "Log rotation failed: $($_.Exception.Message)"
}

}

function Switch-ObservabilityEventLogIfNeeded {
    [CmdletBinding()]
    param()

    try {
        if (-not $Script:State.Observability.Initialized) {
            return
        }

        $eventLogPath = $Script:State.Observability.EventLogPath
        if ([string]::IsNullOrWhiteSpace($eventLogPath) -or -not (Test-Path $eventLogPath)) {
            return
        }

        $maxBytes = 10MB
        if ($Script:State.Observability.ContainsKey('MaxEventLogSizeBytes')) {
            $configuredMaxBytes = [int64]$Script:State.Observability.MaxEventLogSizeBytes
            if ($configuredMaxBytes -gt 0) {
                $maxBytes = $configuredMaxBytes
            }
        }

        $currentLog = Get-Item -Path $eventLogPath -ErrorAction SilentlyContinue
        if (-not $currentLog -or $currentLog.Length -lt $maxBytes) {
            return
        }

        $directory = $Script:State.Observability.LogDirectory
        if ([string]::IsNullOrWhiteSpace($directory)) {
            return
        }

        $sessionId = $Script:State.Observability.SessionId
        $suffix = [guid]::NewGuid().ToString('N')
        $Script:State.Observability.EventLogPath = Join-Path $directory "events-$([datetime]::UtcNow.ToString('yyyyMMdd-HHmmss'))-$sessionId-$suffix.jsonl"
        Invoke-ObservabilityLogRotation
    }
    catch {
        Write-Debug "Event log size rotation failed: $($_.Exception.Message)"
    }
}

<#
.SYNOPSIS
    Retrieves the current correlation ID for the active session or operation.

.DESCRIPTION
    Returns the correlation ID from the current operation context if available,
    otherwise falls back to the session ID for top-level tracking.
#>
function Get-CurrentCorrelationId {
    [CmdletBinding()]
    param()

if (-not $Script:State.Observability.CorrelationId) {
    return $Script:State.Observability.SessionId
}

return $Script:State.Observability.CorrelationId

}

<#
.SYNOPSIS
    Starts a new operation context with a unique correlation ID.

.DESCRIPTION
    Creates an operation tracking context that captures timing and metadata
    for a named operation. Sets the correlation ID for the current operation
    and logs an operation.start event.

.PARAMETER OperationName
    The name identifying the operation being started.

.PARAMETER Metadata
    Optional hashtable of additional metadata to associate with the operation.
#>
function Start-OperationContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$OperationName,
        [hashtable]$Metadata = @{}
    )

if (-not $Script:State.Observability.Initialized) {
    Initialize-Observability
}

$correlationId = [guid]::NewGuid().ToString()
$context = [PSCustomObject]@{
    OperationName  = $OperationName
    CorrelationId  = $correlationId
    StartedAtUtc   = [datetime]::UtcNow.ToString('o')
    Metadata       = $Metadata
}

$Script:State.CurrentOperation = $context
$Script:State.Observability.CorrelationId = $correlationId

Write-ObservabilityEvent -EventType "operation.start" -Level "Info" -Message "Operation started: $OperationName" -Data @{
    OperationName = $OperationName
    Metadata      = $Metadata
}

return $context

}

<#
.SYNOPSIS
    Completes an operation context and records its completion.

.DESCRIPTION
    Calculates operation duration, logs an operation.complete event with the
    result status, and adds the operation to the history tracking list.

.PARAMETER Context
    The operation context object returned by Start-OperationContext.

.PARAMETER Success
    Indicates whether the operation completed successfully. Defaults to $true.

.PARAMETER Metadata
    Optional hashtable of additional metadata to record with the completion.
#>
function Complete-OperationContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Context,
        [bool]$Success = $true,
        [hashtable]$Metadata = @{}
    )

if (-not $Context) {
    return
}

$endedAt = [datetime]::UtcNow
# The stamp is an ISO-8601 UTC string ("...Z"). A plain [datetime]::Parse converts that to LOCAL
# time, so subtracting it from UtcNow was wrong by the whole UTC offset (14,400,000 ms on UTC-4).
# AdjustToUniversal keeps it UTC; AssumeUniversal covers a stamp that carries no zone designator.
$utcStyles = [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal
$startedAt = [datetime]::Parse([string]$Context.StartedAtUtc, [System.Globalization.CultureInfo]::InvariantCulture, $utcStyles)
$durationMs = [int][Math]::Max(0, ($endedAt - $startedAt).TotalMilliseconds)

Write-ObservabilityEvent -EventType "operation.complete" -Level $(if ($Success) { "Success" } else { "Error" }) -Message "Operation completed: $($Context.OperationName)" -Data @{
    OperationName = $Context.OperationName
    Success       = $Success
    DurationMs    = $durationMs
    Metadata      = $Metadata
}

$Script:State.OperationHistory.Add([PSCustomObject]@{
    OperationName = $Context.OperationName
    CorrelationId = $Context.CorrelationId
    StartedAtUtc  = $Context.StartedAtUtc
    EndedAtUtc    = $endedAt.ToString('o')
    DurationMs    = $durationMs
    Success       = $Success
}) | Out-Null

$Script:State.CurrentOperation = $null
$Script:State.Observability.CorrelationId = $Script:State.Observability.SessionId

}

<#
.SYNOPSIS
    Writes an observability event to the session event log.

.DESCRIPTION
    Records a structured event with timestamp, session/correlation IDs, event type,
    severity level, message, and optional data payload to the JSONL event log file.

.PARAMETER EventType
    The type identifier for the event (e.g., "operation.start", "session.end").

.PARAMETER Level
    The severity level of the event. Valid values are Info, Success, Warning, Error.

.PARAMETER Message
    The human-readable message describing the event.

.PARAMETER Data
    Optional hashtable of additional data to include with the event.
#>
function Protect-ObservabilityText {
    [CmdletBinding()]
    [OutputType([System.String])]
    param([AllowNull()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) {
        return $Text
    }

    $redacted = $Text
    $redacted = $redacted -replace '(?i)(Authorization\s*:\s*(?:Bearer|Basic)\s+)[^\s;]+', '$1<redacted>'
    $redacted = $redacted -replace '(?i)((?:token|password|secret|apikey|api_key|access_token)\s*[=:]\s*)[^\s;]+', '$1<redacted>'
    $redacted = $redacted -replace '(?i)(https?://)([^:/\s]+):([^@\s]+)@', '$1$2:<redacted>@'
    # Replace the operator's profile path so script paths / usernames captured in stack
    # traces or file paths do not leak the account name into the observability log.
    if (-not [string]::IsNullOrEmpty($env:USERPROFILE)) {
        $redacted = $redacted -replace [regex]::Escape($env:USERPROFILE), '<USERPROFILE>'
    }
    return $redacted
}

function ConvertTo-ObservabilitySafeData {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable], [System.Object[]])]
    param([AllowNull()]$Value)

    if ($null -eq $Value) {
        return $null
    }
    if ($Value -is [string]) {
        return Protect-ObservabilityText -Text $Value
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $copy = @{}
        foreach ($key in $Value.Keys) {
            $copy[$key] = ConvertTo-ObservabilitySafeData -Value $Value[$key]
        }
        return $copy
    }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
        return @($Value | ForEach-Object { ConvertTo-ObservabilitySafeData -Value $_ })
    }
    return $Value
}

function Write-ObservabilityEvent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$EventType,
        [Parameter(Mandatory)][ValidateSet("Info", "Success", "Warning", "Error")][string]$Level,
        [Parameter(Mandatory)][string]$Message,
        [hashtable]$Data = @{}
    )

if (-not $Script:State.Observability.Initialized) {
    return
}

# Opted-out sessions are "initialized" (so nothing re-initializes them) but have no log file.
if ([string]::IsNullOrWhiteSpace($Script:State.Observability.EventLogPath)) {
    return
}

try {
    Switch-ObservabilityEventLogIfNeeded
    $eventRecord = [PSCustomObject]@{
        SchemaVersion  = 1
        TimestampUtc   = [datetime]::UtcNow.ToString('o')
        SessionId      = $Script:State.Observability.SessionId
        CorrelationId  = Get-CurrentCorrelationId
        ProcessId      = $PID
        UserHash       = [System.BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash([System.Text.Encoding]::UTF8.GetBytes([Environment]::UserName))).Replace('-','').Substring(0,16)
        MachineName    = $env:COMPUTERNAME
        EventType      = $EventType
        Level          = $Level
        Message        = Protect-ObservabilityText -Text $Message
        Data           = ConvertTo-ObservabilitySafeData -Value $Data
    }

    $eventJson = $eventRecord | ConvertTo-Json -Depth 8 -Compress
    if (-not $Script:ObservabilityMutex) {
        $Script:ObservabilityMutex = [System.Threading.Mutex]::new($false, "Local\WinGetAppManager_$PID`_Observability")
    }
    $mutex = $Script:ObservabilityMutex
    $mutexAcquired = $false
    try {
        $mutexAcquired = $mutex.WaitOne(1000)
        if ($mutexAcquired) {
            Add-Content -LiteralPath $Script:State.Observability.EventLogPath -Value $eventJson -Encoding UTF8 -ErrorAction Stop
        }
        else {
            Write-Debug "Observability mutex timed out; event dropped to avoid corrupting the log."
        }
    }
    finally {
        if ($mutexAcquired) { $mutex.ReleaseMutex() }
    }
}
catch {
    Write-Warning "Failed to emit observability event: $($_.Exception.Message)"
}

}

<#
.SYNOPSIS
    Increments a named metric counter in the observability metrics store.

.DESCRIPTION
    Updates a metric by the specified delta amount, creating the metric if it
    does not already exist. Metrics track operational statistics like install
    counts, command executions, and preflight evaluations.

.PARAMETER MetricName
    The name of the metric to increment.

.PARAMETER Delta
    The amount to add to the metric. Defaults to 1.
#>
function Add-ObservabilityMetric {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$MetricName,
        [int]$Delta = 1
    )

if (-not $Script:State.Observability.Initialized) {
    return
}

if (-not $Script:State.Observability.Metrics.ContainsKey($MetricName)) {
    $Script:State.Observability.Metrics[$MetricName] = 0
}

$Script:State.Observability.Metrics[$MetricName] = [int]$Script:State.Observability.Metrics[$MetricName] + $Delta

}

<#
.SYNOPSIS
    Captures a snapshot of all operational KPIs at the current point in time.

.DESCRIPTION
    Collects metrics including install/uninstall counts, success rates, mean operation
    duration, mean time to recover from failures, and policy compliance rate.
    Returns a PSCustomObject with the current operational statistics.
#>
function Get-OperationalKpiSnapshot {
    [CmdletBinding()]
    param()

if (-not $Script:State.Observability.Initialized) {
    return [PSCustomObject]@{}
}

$metrics = $Script:State.Observability.Metrics
$totalOps = [Math]::Max($metrics.InstallsSucceeded + $metrics.InstallsFailed + $metrics.UninstallsSucceeded + $metrics.UninstallsFailed, 1)
$successOps = $metrics.InstallsSucceeded + $metrics.UninstallsSucceeded

$operationHistory = @($Script:State.OperationHistory)
$meanDurationMs = 0
if ($operationHistory.Count -gt 0) {
    $meanDurationMs = [Math]::Round((($operationHistory | Measure-Object -Property DurationMs -Average).Average), 2)
}

$failedOperations = @($operationHistory | Where-Object { -not $_.Success })
$mttrMs = 0
if ($failedOperations.Count -gt 0) {
    $mttrMs = [Math]::Round((($failedOperations | Measure-Object -Property DurationMs -Average).Average), 2)
}

$policyEvaluated = [Math]::Max([int]$metrics.PreflightEvaluated, 1)
$policyCompliantRuns = [int]$metrics.PreflightEvaluated - [int]$metrics.PreflightBlocked
$policyComplianceRate = [Math]::Round(($policyCompliantRuns / $policyEvaluated) * 100, 2)

return [PSCustomObject]@{
    SessionId               = $Script:State.Observability.SessionId
    SessionStartUtc         = $Script:State.Observability.SessionStartUtc
    SnapshotAtUtc           = [datetime]::UtcNow.ToString('o')
    CommandsExecuted        = $metrics.CommandsExecuted
    CommandFailures         = $metrics.CommandFailures
    InstallsSucceeded       = $metrics.InstallsSucceeded
    InstallsFailed          = $metrics.InstallsFailed
    UninstallsSucceeded     = $metrics.UninstallsSucceeded
    UninstallsFailed        = $metrics.UninstallsFailed
    DeploymentSuccessRate   = [Math]::Round(($successOps / $totalOps) * 100, 2)
    MeanOperationDurationMs = $meanDurationMs
    MeanTimeToRecoverMs     = $mttrMs
    PolicyComplianceRate    = $policyComplianceRate
    TotalOperationCount     = $Script:State.OperationHistory.Count
}

}

<#
.SYNOPSIS
    Exports the current operational KPI snapshot to a JSON summary file.

.DESCRIPTION
    Retrieves a KPI snapshot and writes it to the configured summary directory
    as a JSON file for persistent storage and later analysis.
#>
function Export-OperationalKpiSnapshot {
    [CmdletBinding()]
    param()

if (-not $Script:State.Observability.Initialized -or [string]::IsNullOrWhiteSpace($Script:State.Observability.SummaryPath)) {
    return
}

try {
    $snapshot = Get-OperationalKpiSnapshot
    $json = $snapshot | ConvertTo-Json -Depth 6
    Write-Utf8NoBomFile -Path $Script:State.Observability.SummaryPath -Content $json
}
catch {
    Write-Debug "Failed to export KPI snapshot: $($_.Exception.Message)"
}

}

#endregion 14 Observability and Telemetry
