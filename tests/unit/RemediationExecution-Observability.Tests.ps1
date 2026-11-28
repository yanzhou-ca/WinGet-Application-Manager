Describe 'RemediationExecution observability bounds and data safety' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $script:SavedAppData = $env:APPDATA
        $script:SavedLocalAppData = $env:LOCALAPPDATA
        $script:SavedTelemetryOptOut = $env:WINGETAPP_TELEMETRY_OPTOUT
        $script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-observability-remediation-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:TempRoot)
        $env:APPDATA = $script:TempRoot
        $env:LOCALAPPDATA = $script:TempRoot
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        if (-not ('RemediationExecutionSecretPayload' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
public class RemediationExecutionSecretPayload {
    public string Name { get; set; }
    public string Password { get; set; }
    public string ApiKey { get; set; }
    public string Pwd { get; set; }
    public string Cookie { get; set; }
    public string Authorization { get; set; }
    public object Nested { get; set; }
}
'@
        }
    }
    AfterAll {
        Close-Observability
        $env:APPDATA = $script:SavedAppData
        $env:LOCALAPPDATA = $script:SavedLocalAppData
        if ($null -eq $script:SavedTelemetryOptOut) { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }
        else { $env:WINGETAPP_TELEMETRY_OPTOUT = $script:SavedTelemetryOptOut }
        $Script:State.Observability.Initialized = $false
        $Script:State.Observability.EventLogPath = $null
        $Script:State.Observability.SummaryPath = $null
        $Script:State.LogFilePath = $null
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    BeforeEach {
        if ($Script:ObservabilityMutex) { $Script:ObservabilityMutex.Dispose(); $Script:ObservabilityMutex = $null }
        $script:FixtureRoot = Join-Path $script:TempRoot ([guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:FixtureRoot)
        $Script:State.Observability.Initialized = $true
        $Script:State.Observability.SessionId = 'remediation-session'
        $Script:State.Observability.CorrelationId = 'remediation-session'
        $Script:State.Observability.SessionStartUtc = [datetime]::UtcNow.ToString('o')
        $Script:State.Observability.EventLogPath = $null
        $Script:State.Observability.SummaryPath = $null
        $Script:State.Observability.LogDirectory = $null
        $Script:State.Observability.MaxLogFiles = 5
        $Script:State.Observability.MaxEventLogSizeBytes = 2048
        $Script:State.Observability.Metrics = @{
            LogInfoCount = 0; LogSuccessCount = 0; LogWarningCount = 0; LogErrorCount = 0
            CommandsExecuted = 0; CommandFailures = 0; InstallsSucceeded = 0; InstallsFailed = 0
            UninstallsSucceeded = 0; UninstallsFailed = 0; PreflightEvaluated = 0; PreflightBlocked = 0
        }
        $Script:State.LogFilePath = $null
        $Script:State._CommandCache = @{}
    }

    It 'bounds retained summary files by count and encoded bytes while preserving the active snapshot' {
        $summaryDirectory = Join-Path $script:FixtureRoot 'summaries'
        [void][System.IO.Directory]::CreateDirectory($summaryDirectory)
        for ($i = 0; $i -lt 6; $i++) {
            $path = Join-Path $summaryDirectory "summary-old-$i.json"
            [System.IO.File]::WriteAllText($path, $(if ($i -eq 5) { 'x' * 150 } else { '{}' }))
            (Get-Item -LiteralPath $path).LastWriteTime = [datetime]::UtcNow.AddMinutes(-20 + $i)
        }
        $Script:State.Observability.SummaryPath = Join-Path $summaryDirectory 'summary-active.json'
        $Script:State.Observability.MaxEventLogSizeBytes = 100

        Export-OperationalKpiSnapshot

        $files = @(Get-ChildItem -LiteralPath $summaryDirectory -Filter 'summary-*.json' -File)
        $files.Count | Should -Be 5
        foreach ($file in $files) { $file.Length | Should -BeLessOrEqual 100 }
        Test-Path -LiteralPath $Script:State.Observability.SummaryPath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $summaryDirectory 'summary-old-0.json') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $summaryDirectory 'summary-old-5.json') | Should -BeTrue
    }

    It 'rotates an active text log at the byte limit and bounds retained text files' {
        $logDirectory = Join-Path $script:FixtureRoot 'text'
        [void][System.IO.Directory]::CreateDirectory($logDirectory)
        for ($i = 0; $i -lt 5; $i++) {
            $path = Join-Path $logDirectory "winget-gui-manager-old-$i.log"
            [System.IO.File]::WriteAllText($path, $(if ($i -eq 4) { 'x' * 150 } else { 'old' }))
            (Get-Item -LiteralPath $path).LastWriteTime = [datetime]::UtcNow.AddMinutes(-20 + $i)
        }
        $activePath = Join-Path $logDirectory 'winget-gui-manager-999-20260101.log'
        [System.IO.File]::WriteAllText($activePath, ('x' * 80))
        $Script:State.LogFilePath = $activePath
        $Script:State.Observability.MaxEventLogSizeBytes = 100

        Write-LogMessage -Message 'safe entry' -Level Info -ShowInGUI:$false

        $files = @(Get-ChildItem -LiteralPath $logDirectory -Filter 'winget-gui-manager-*.log*' -File)
        $files.Count | Should -Be 5
        Test-Path -LiteralPath $activePath -PathType Leaf | Should -BeTrue
        Test-Path -LiteralPath "$activePath.1" -PathType Leaf | Should -BeTrue
        (Get-Item -LiteralPath $activePath).Length | Should -BeLessOrEqual 100
        foreach ($file in $files) { $file.Length | Should -BeLessOrEqual 100 }
        Test-Path -LiteralPath (Join-Path $logDirectory 'winget-gui-manager-old-0.log') | Should -BeFalse
    }

    It 'keeps a new 100-byte UTF-8 text entry within the limit on every host' {
        $logDirectory = Join-Path $script:FixtureRoot 'text-boundary'
        [void][System.IO.Directory]::CreateDirectory($logDirectory)
        $Script:State.LogFilePath = Join-Path $logDirectory 'winget-gui-manager-boundary.log'
        $Script:State.Observability.MaxEventLogSizeBytes = 100

        $unicodeMessage = -join (0..39 | ForEach-Object { [char]0x00E9 })
        Write-LogMessage -Message $unicodeMessage -Level Info -ShowInGUI:$false

        # 18 bytes of timestamp/level prefix + 80 UTF-8 bytes + CRLF = exactly 100.
        (Get-Item -LiteralPath $Script:State.LogFilePath).Length | Should -Be 100
    }

    It 'truncates an oversized event and an oversized rotated event to the byte limit' {
        $eventDirectory = Join-Path $script:FixtureRoot 'events-oversized'
        [void][System.IO.Directory]::CreateDirectory($eventDirectory)
        $oldActivePath = Join-Path $eventDirectory 'events-20260101-000000-active.jsonl'
        $unicodeMessage = -join (0..79 | ForEach-Object { [char]0x00E9 })
        [System.IO.File]::WriteAllText($oldActivePath, $unicodeMessage)
        $Script:State.Observability.LogDirectory = $eventDirectory
        $Script:State.Observability.EventLogPath = $oldActivePath
        $Script:State.Observability.MaxEventLogSizeBytes = 100

        $oversizedMessage = ('$([char]0x79D8)$([char]0x5BC6)' * 80)
        Write-ObservabilityEvent -EventType 'remediation.oversized' -Level Info -Message $oversizedMessage

        $Script:State.Observability.EventLogPath | Should -Not -Be $oldActivePath
        foreach ($file in @(Get-ChildItem -LiteralPath $eventDirectory -Filter 'events-*.jsonl' -File)) {
            $file.Length | Should -BeLessOrEqual 100
        }
    }

    It 'rotates the active event log before an append would exceed its byte limit' {
        $eventDirectory = Join-Path $script:FixtureRoot 'events'
        [void][System.IO.Directory]::CreateDirectory($eventDirectory)
        for ($i = 0; $i -lt 5; $i++) {
            $path = Join-Path $eventDirectory "events-old-$i.jsonl"
            [System.IO.File]::WriteAllText($path, '{}')
            (Get-Item -LiteralPath $path).LastWriteTime = [datetime]::UtcNow.AddMinutes(-20 + $i)
        }
        $oldActivePath = Join-Path $eventDirectory 'events-20260101-000000-active.jsonl'
        [System.IO.File]::WriteAllText($oldActivePath, ('x' * 2030))
        $oldActiveContent = [System.IO.File]::ReadAllText($oldActivePath)
        $Script:State.Observability.LogDirectory = $eventDirectory
        $Script:State.Observability.EventLogPath = $oldActivePath

        Write-ObservabilityEvent -EventType 'remediation.test' -Level Info -Message 'rotation probe'

        $Script:State.Observability.EventLogPath | Should -Not -Be $oldActivePath
        Test-Path -LiteralPath $Script:State.Observability.EventLogPath -PathType Leaf | Should -BeTrue
        [System.IO.File]::ReadAllText($oldActivePath) | Should -Be $oldActiveContent
        @(Get-ChildItem -LiteralPath $eventDirectory -Filter 'events-*.jsonl' -File).Count | Should -Be 5
        (Get-Item -LiteralPath $Script:State.Observability.EventLogPath).Length | Should -BeLessOrEqual 2048
        Get-Content -LiteralPath $Script:State.Observability.EventLogPath -Raw | Should -Match 'remediation.test'
    }

    It 'redacts secret properties on .NET class instances without emitting their raw values' {
        $eventDirectory = Join-Path $script:FixtureRoot 'safe-events'
        [void][System.IO.Directory]::CreateDirectory($eventDirectory)
        $Script:State.Observability.LogDirectory = $eventDirectory
        $Script:State.Observability.EventLogPath = Join-Path $eventDirectory 'events-safe.jsonl'
        $payload = [RemediationExecutionSecretPayload]::new()
        $payload.Name = 'visible-name'
        $payload.Password = 'class-password-secret'
        $payload.ApiKey = 'class-api-secret'
        $payload.Pwd = 'class-pwd-secret'
        $payload.Cookie = 'class-cookie-secret'
        $payload.Authorization = 'class-auth-secret'
        $payload.Nested = [PSCustomObject]@{ Token = 'nested-token-secret'; Safe = 'nested-visible' }

        $safe = ConvertTo-ObservabilitySafeData -Value @{ Payload = $payload }
        Write-ObservabilityEvent -EventType 'remediation.secret' -Level Info -Message 'X-Api-Key: text-api-secret' -Data @{ Payload = $payload }

        $safe.Payload.Name | Should -Be 'visible-name'
        $safe.Payload.Password | Should -Be '<redacted>'
        $safe.Payload.ApiKey | Should -Be '<redacted>'
        $safe.Payload.Pwd | Should -Be '<redacted>'
        $safe.Payload.Cookie | Should -Be '<redacted>'
        $safe.Payload.Authorization | Should -Be '<redacted>'
        $safe.Payload.Nested.Token | Should -Be '<redacted>'
        $safe.Payload.Nested.Safe | Should -Be 'nested-visible'
        $eventText = Get-Content -LiteralPath $Script:State.Observability.EventLogPath -Raw
        $eventText | Should -Not -Match 'class-password-secret|class-api-secret|class-pwd-secret|class-cookie-secret|class-auth-secret|nested-token-secret|text-api-secret'
        $eventText | Should -Match 'visible-name|nested-visible'
    }
}
