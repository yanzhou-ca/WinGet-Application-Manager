Describe 'RemediationExecution Utilities security and reliability' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1', 'App/Security.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $script:UtilitiesPath = Join-Path (Get-AppModuleRoot) 'Core/Utilities.ps1'
        $script:SavedTelemetryOptOut = $env:WINGETAPP_TELEMETRY_OPTOUT
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'

        function New-RemediationTempDirectory {
            $path = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-remediation-' + [guid]::NewGuid().ToString('N'))
            [void][System.IO.Directory]::CreateDirectory($path)
            return $path
        }

        function New-RemediationCompiledExe {
            param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Source)
            [void][System.IO.Directory]::CreateDirectory($Directory)
            $sourcePath = Join-Path $Directory "$Name.cs"
            $exePath = Join-Path $Directory "$Name.exe"
            $compilePath = Join-Path $Directory "compile-$Name.ps1"
            [System.IO.File]::WriteAllText($sourcePath, $Source)
            [System.IO.File]::WriteAllText($compilePath, "Add-Type -TypeDefinition ([System.IO.File]::ReadAllText('$sourcePath')) -OutputAssembly '$exePath' -OutputType ConsoleApplication")
            & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $compilePath 2>&1 | Out-Null
            if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) { throw "Could not compile $Name.exe" }
            return $exePath
        }

        function New-RemediationFakeTaskKill {
            param([Parameter(Mandatory)][string]$Directory)
            $source = @'
using System;
using System.Diagnostics;
using System.IO;
public static class RemediationFakeTaskKill {
    public static int Main(string[] args) {
        File.WriteAllText(Environment.GetEnvironmentVariable("FAKE_TASKKILL_MARKER"), "executed");
        int pid = 0;
        for (int i = 0; i < args.Length - 1; i++) {
            if (args[i].Equals("/PID", StringComparison.OrdinalIgnoreCase)) { pid = int.Parse(args[i + 1]); }
        }
        if (pid > 0) {
            using (Process process = Process.GetProcessById(pid)) { process.Kill(); }
        }
        return 0;
    }
}
'@
            return New-RemediationCompiledExe -Directory $Directory -Name 'taskkill' -Source $source
        }

        function New-RemediationPipeRoot {
            param([Parameter(Mandatory)][string]$Directory)
            $source = @'
using System;
using System.Diagnostics;
using System.IO;
public static class RemediationPipeRoot {
    public static int Main(string[] args) {
        ProcessStartInfo info = new ProcessStartInfo("powershell.exe", "-NoLogo -NoProfile -Command \"Start-Sleep -Seconds 30\"");
        info.UseShellExecute = false;
        info.CreateNoWindow = true;
        using (Process child = Process.Start(info)) {
            File.WriteAllText(args[0], child.Id.ToString());
            Console.WriteLine("partial stdout");
            Console.Error.WriteLine("partial stderr");
        }
        return 0;
    }
}
'@
            return New-RemediationCompiledExe -Directory $Directory -Name 'pipe-root' -Source $source
        }

        function Stop-RemediationRecordedProcess {
            param([string]$PidFilePath)
            if (Test-Path -LiteralPath $PidFilePath -PathType Leaf) {
                $childId = 0
                if ([int]::TryParse([System.IO.File]::ReadAllText($PidFilePath), [ref]$childId)) {
                    Stop-Process -Id $childId -Force -ErrorAction SilentlyContinue
                }
            }
        }

        function Invoke-RemediationHalfOpenAdmissions {
            param($Breaker, $SyncRoot, [int]$RunspaceCount = 8, [int]$CallsPerRunspace = 10)
            $gate = [System.Threading.ManualResetEventSlim]::new($false)
            $shells = [System.Collections.Generic.List[object]]::new()
            $runspaces = [System.Collections.Generic.List[object]]::new()
            $asyncResults = [System.Collections.Generic.List[object]]::new()
            try {
                for ($i = 0; $i -lt $RunspaceCount; $i++) {
                    $initial = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
                    $runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($initial)
                    $runspace.Open()
                    $shell = [System.Management.Automation.PowerShell]::Create()
                    $shell.Runspace = $runspace
                    [void]$shell.AddScript({
                        param($SharedBreaker, $SharedLock, $ModulePath, $StartGate, $CallCount)
                        . $ModulePath
                        $Script:CircuitBreaker = $SharedBreaker
                        $Script:CircuitBreakerSyncRoot = $SharedLock
                        $StartGate.Wait()
                        $admitted = 0
                        for ($i = 0; $i -lt $CallCount; $i++) {
                            if ((Test-CircuitBreaker).CanExecute) { $admitted++ }
                        }
                        $admitted
                    }).AddArgument($Breaker).AddArgument($SyncRoot).AddArgument($script:UtilitiesPath).AddArgument($gate).AddArgument($CallsPerRunspace)
                    $runspaces.Add($runspace)
                    $shells.Add($shell)
                    $asyncResults.Add($shell.BeginInvoke())
                }
                $gate.Set()
                $admitted = 0
                foreach ($shell in $shells) {
                    $output = @($shell.EndInvoke($asyncResults[$shells.IndexOf($shell)]))
                    if ($shell.HadErrors) { throw ($shell.Streams.Error | Out-String) }
                    $admitted += [int]$output[-1]
                }
                return $admitted
            }
            finally {
                $gate.Dispose()
                foreach ($shell in $shells) { $shell.Dispose() }
                foreach ($runspace in $runspaces) { $runspace.Dispose() }
            }
        }
    }
    AfterAll {
        if ($null -eq $script:SavedTelemetryOptOut) { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }
        else { $env:WINGETAPP_TELEMETRY_OPTOUT = $script:SavedTelemetryOptOut }
    }

    Context 'Elevated WinGet executable trust' {
        BeforeEach {
            $script:PathRoot = New-RemediationTempDirectory
            $script:SavedPath = $env:PATH
            $script:SavedLocalAppData = $env:LOCALAPPDATA
            $script:SavedProgramFiles = $env:ProgramFiles
            $script:EarlierPath = Join-Path $script:PathRoot 'earlier-path'
            $script:LocalAppData = Join-Path $script:PathRoot 'local'
            $script:ProgramFiles = Join-Path $script:PathRoot 'program-files'
            [void][System.IO.Directory]::CreateDirectory($script:EarlierPath)
            [void][System.IO.Directory]::CreateDirectory($script:LocalAppData)
            [void][System.IO.Directory]::CreateDirectory($script:ProgramFiles)
            $script:EarlierWinget = Join-Path $script:EarlierPath 'winget.exe'
            [System.IO.File]::WriteAllText($script:EarlierWinget, 'fake')
            $env:PATH = $script:EarlierPath + ';' + $script:SavedPath
            $env:LOCALAPPDATA = $script:LocalAppData
            $env:ProgramFiles = $script:ProgramFiles
            Mock Test-IsElevatedSession { $true }
            Mock Get-AuthenticodeSignature { [PSCustomObject]@{ Status = 'Valid' } }
        }
        AfterEach {
            $env:PATH = $script:SavedPath
            $env:LOCALAPPDATA = $script:SavedLocalAppData
            $env:ProgramFiles = $script:SavedProgramFiles
            Remove-Item -LiteralPath $script:PathRoot -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'rejects an arbitrary writable PATH executable when elevated' {
            $resolved = Get-WinGetExecutablePath
            $resolved | Should -BeNullOrEmpty
        }

        It 'prefers the known per-user alias over an earlier PATH executable and machine package' {
            $alias = Join-Path $script:LocalAppData 'Microsoft\WindowsApps\winget.exe'
            $package = Join-Path $script:ProgramFiles 'WindowsApps\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\winget.exe'
            [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $alias))
            [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $package))
            [System.IO.File]::WriteAllText($alias, 'alias')
            [System.IO.File]::WriteAllText($package, 'package')

            $resolved = Get-WinGetExecutablePath

            $resolved | Should -Be ([System.IO.Path]::GetFullPath($alias))
        }

        It 'rejects an invalid trusted signature and resolves the valid DesktopAppInstaller package' {
            $alias = Join-Path $script:LocalAppData 'Microsoft\WindowsApps\winget.exe'
            $package = Join-Path $script:ProgramFiles 'WindowsApps\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\winget.exe'
            [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $alias))
            [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $package))
            [System.IO.File]::WriteAllText($alias, 'alias')
            [System.IO.File]::WriteAllText($package, 'package')
            Mock Get-AuthenticodeSignature {
                if ($LiteralPath -eq $alias) { [PSCustomObject]@{ Status = 'HashMismatch' } }
                else { [PSCustomObject]@{ Status = 'Valid' } }
            }

            $resolved = Get-WinGetExecutablePath

            $resolved | Should -Be ([System.IO.Path]::GetFullPath($package))
        }

        It 'retains the PATH fallback without elevation and returns a full path' {
            Mock Test-IsElevatedSession { $false }

            $resolved = Get-WinGetExecutablePath

            $resolved | Should -Be ([System.IO.Path]::GetFullPath($script:EarlierWinget))
        }

        It 'fails closed instead of using a fake PATH executable when the elevation check throws' {
            Mock Test-IsElevatedSession { throw 'elevation check failed' }

            $resolved = Get-WinGetExecutablePath

            $resolved | Should -BeNullOrEmpty
        }

        It 'still resolves a trusted WindowsApps alias when the elevation check throws' {
            Mock Test-IsElevatedSession { throw 'elevation check failed' }
            $alias = Join-Path $script:LocalAppData 'Microsoft\WindowsApps\winget.exe'
            [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $alias))
            [System.IO.File]::WriteAllText($alias, 'alias')

            $resolved = Get-WinGetExecutablePath

            $resolved | Should -Be ([System.IO.Path]::GetFullPath($alias))
        }

        It 'fails closed when the elevation check writes a non-terminating error and returns false' {
            Mock Test-IsElevatedSession {
                Write-Error 'elevation check failed' -ErrorAction SilentlyContinue
                return $false
            }

            $resolved = Get-WinGetExecutablePath

            $resolved | Should -BeNullOrEmpty
        }
    }

    Context 'System taskkill and output completeness' {
        BeforeEach {
            $script:ProcessRoot = New-RemediationTempDirectory
            $script:SavedPath = $env:PATH
            $script:SavedMarker = $env:FAKE_TASKKILL_MARKER
            $script:Marker = Join-Path $script:ProcessRoot 'fake-taskkill-ran'
            $script:FakeTaskKill = New-RemediationFakeTaskKill -Directory $script:ProcessRoot
            $env:FAKE_TASKKILL_MARKER = $script:Marker
            $env:PATH = $script:ProcessRoot + ';' + $script:SavedPath
        }
        AfterEach {
            $env:PATH = $script:SavedPath
            if ($null -eq $script:SavedMarker) { Remove-Item Env:\FAKE_TASKKILL_MARKER -ErrorAction SilentlyContinue }
            else { $env:FAKE_TASKKILL_MARKER = $script:SavedMarker }
            Remove-Item -LiteralPath $script:ProcessRoot -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'does not execute a fake taskkill earlier in PATH' {
            $process = Start-Process -FilePath 'powershell.exe' -ArgumentList '-NoLogo', '-NoProfile', '-Command', 'Start-Sleep -Seconds 30' -PassThru -WindowStyle Hidden
            try {
                Stop-ProcessTree -Process $process
                $process.WaitForExit(5000) | Should -BeTrue
                Test-Path -LiteralPath $script:Marker | Should -BeFalse
            }
            finally {
                if (-not $process.HasExited) { $process.Kill() }
                $process.Dispose()
            }
        }

        It 'uses system taskkill for async timeouts instead of a fake earlier in PATH' {
            $pidFile = Join-Path $script:ProcessRoot 'timeout.pid'
            $command = "Set-Content -LiteralPath '$pidFile' `$PID; Start-Sleep -Seconds 30"
            $job = $null
            try {
                $job = Start-WinGetAsyncJob -WingetPath 'powershell.exe' -ArgumentString ('-NoLogo -NoProfile -Command "{0}"' -f $command) -TimeoutSeconds 1
                $result = Receive-WinGetAsyncJob -Job $job -TimeoutSeconds 5
                $result.Success | Should -BeFalse
                Test-Path -LiteralPath $script:Marker | Should -BeFalse
            }
            finally {
                Stop-RemediationRecordedProcess -PidFilePath $pidFile
                if ($job) { Remove-Job -Job $job -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'fails synchronous execution when a descendant keeps stdout and stderr pipes open' {
            $pidFile = Join-Path $script:ProcessRoot 'sync-child.pid'
            $pipeRoot = New-RemediationPipeRoot -Directory $script:ProcessRoot
            try {
                $result = Invoke-WinGetCommandSync -WingetPath $pipeRoot -Arguments ('"{0}"' -f $pidFile) -TimeoutSeconds 2 -SkipCircuitBreaker

                $result.Success | Should -BeFalse
                $result.Output | Should -Match 'partial stdout'
                $result.Error | Should -Match 'partial stderr'
                $result.Error | Should -Match 'output incomplete'
            }
            finally { Stop-RemediationRecordedProcess -PidFilePath $pidFile }
        }

        It 'fails asynchronous execution when a descendant keeps stdout and stderr pipes open' {
            $pidFile = Join-Path $script:ProcessRoot 'async-child.pid'
            $pipeRoot = New-RemediationPipeRoot -Directory $script:ProcessRoot
            $job = $null
            try {
                $job = Start-WinGetAsyncJob -WingetPath $pipeRoot -Arguments ('"{0}"' -f $pidFile) -TimeoutSeconds 2
                $result = Receive-WinGetAsyncJob -Job $job -TimeoutSeconds 8

                $result.Success | Should -BeFalse
                $result.Output | Should -Match 'partial stdout'
                $result.ErrorMessage | Should -Match 'partial stderr'
                $result.ErrorMessage | Should -Match 'output incomplete'
            }
            finally {
                Stop-RemediationRecordedProcess -PidFilePath $pidFile
                if ($job) { Remove-Job -Job $job -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Context 'Circuit breaker admission and retry' {
        BeforeEach {
            (Get-CircuitBreakerProbeTickets).Clear()
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 0; LastFailure = $null; IsOpen = $false; IsHalfOpen = $false
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 3; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
            Mock Get-WinGetExecutablePath { 'C:\fake\winget.exe' }
            Mock Write-LogMessage {}
        }
        AfterEach {
            (Get-CircuitBreakerProbeTickets).Clear()
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 0; LastFailure = $null; IsOpen = $false; IsHalfOpen = $false
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 3; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
        }

        It 'synchronizes half-open in-flight admissions across runspaces and rejects excess probes' {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = ([datetime]::UtcNow).AddSeconds(-120); IsOpen = $true; IsHalfOpen = $true
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 2; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }

            $admitted = Invoke-RemediationHalfOpenAdmissions -Breaker $Script:CircuitBreaker -SyncRoot $Script:CircuitBreakerSyncRoot

            $admitted | Should -Be 2
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 2
        }

        It 'releases a half-open slot after success so another probe can enter' {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = ([datetime]::UtcNow).AddSeconds(-120); IsOpen = $true; IsHalfOpen = $true
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 2; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
            $firstProbe = Test-CircuitBreaker
            $secondProbe = Test-CircuitBreaker
            $firstProbe.CanExecute | Should -BeTrue
            $secondProbe.CanExecute | Should -BeTrue
            $firstProbe.ProbeTicket | Should -Not -BeNullOrEmpty
            $secondProbe.ProbeTicket | Should -Not -BeNullOrEmpty
            $firstProbe.ProbeTicket | Should -Not -Be $secondProbe.ProbeTicket
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 2

            Register-CircuitBreakerSuccess -ProbeTicket $firstProbe.ProbeTicket

            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 1
            (Get-CircuitBreakerSnapshot).HalfOpenSuccesses | Should -Be 1
            (Test-CircuitBreaker).CanExecute | Should -BeTrue
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 2
        }

        It 'releases a half-open slot and restarts the cooldown after failure' {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = ([datetime]::UtcNow).AddSeconds(-120); IsOpen = $true; IsHalfOpen = $true
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 2; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
            $probe = Test-CircuitBreaker
            $probe.CanExecute | Should -BeTrue
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 1

            Register-CircuitBreakerFailure -Context 'probe failed' -ProbeTicket $probe.ProbeTicket

            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 0
            (Get-CircuitBreakerSnapshot).IsHalfOpen | Should -BeFalse
            (Test-CircuitBreaker).State | Should -Be 'Open'
        }

        It 'ignores a completion without the admitted probe ticket' {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = ([datetime]::UtcNow).AddSeconds(-120); IsOpen = $true; IsHalfOpen = $true
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 1; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
            $probe = Test-CircuitBreaker

            Register-CircuitBreakerSuccess -ProbeTicket ([guid]::NewGuid().ToString('N'))

            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 1
            (Get-CircuitBreakerSnapshot).HalfOpenSuccesses | Should -Be 0
            (Test-CircuitBreaker).CanExecute | Should -BeFalse
        }

        It 'does not let a late closed-state completion consume a later probe slot' {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = ([datetime]::UtcNow).AddSeconds(-120); IsOpen = $true; IsHalfOpen = $true
                Threshold = 1; TimeoutSeconds = 60; HalfOpenMaxCalls = 1; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
            $lateProbe = Test-CircuitBreaker
            Register-CircuitBreakerSuccess -ProbeTicket $lateProbe.ProbeTicket
            (Get-CircuitBreakerSnapshot).IsOpen | Should -BeFalse

            Register-CircuitBreakerFailure -Context 'new outage'
            Sync-CircuitBreakerState -CircuitBreaker @{ LastFailure = ([datetime]::UtcNow).AddSeconds(-120) }
            $currentProbe = Test-CircuitBreaker
            $currentProbe.CanExecute | Should -BeTrue

            Register-CircuitBreakerSuccess -ProbeTicket $lateProbe.ProbeTicket

            (Get-CircuitBreakerSnapshot).IsHalfOpen | Should -BeTrue
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 1
            (Get-CircuitBreakerSnapshot).HalfOpenSuccesses | Should -Be 0
            (Test-CircuitBreaker).CanExecute | Should -BeFalse
        }

        It 'ignores a delayed snapshot without replacing newer state or a reserved probe ticket' {
            Sync-CircuitBreakerState -CircuitBreaker @{ Threshold = 1; TimeoutSeconds = 60; HalfOpenMaxCalls = 1 }
            $delayedSnapshot = Get-CircuitBreakerSnapshot
            $delayedSnapshot.StateVersion | Should -BeOfType ([long])
            $delayedSnapshot.StateMutationUtcTicks | Should -BeOfType ([long])

            Register-CircuitBreakerFailure -Context 'new outage'
            Sync-CircuitBreakerState -CircuitBreaker @{ LastFailure = ([datetime]::UtcNow).AddSeconds(-120) }
            $probe = Test-CircuitBreaker
            $newer = Get-CircuitBreakerSnapshot
            $newer.StateVersion | Should -BeGreaterThan $delayedSnapshot.StateVersion
            $newer.StateMutationUtcTicks | Should -BeGreaterThan $delayedSnapshot.StateMutationUtcTicks

            Sync-CircuitBreakerState -CircuitBreaker $delayedSnapshot

            $snapshot = Get-CircuitBreakerSnapshot
            $snapshot.StateVersion | Should -Be $newer.StateVersion
            $snapshot.StateMutationUtcTicks | Should -Be $newer.StateMutationUtcTicks
            $snapshot.IsOpen | Should -BeTrue
            $snapshot.IsHalfOpen | Should -BeTrue
            $snapshot.HalfOpenCalls | Should -Be 1
            $probe.ProbeTicket | Should -Not -BeNullOrEmpty
        }

        It 'preserves generation 1 and its reserved ticket for a <SnapshotKind> snapshot advertising generation 101' -ForEach @(
            @{ SnapshotKind = 'newer' }
            @{ SnapshotKind = 'equal-timestamp' }
            @{ SnapshotKind = 'missing-timestamp' }
        ) {
            $Script:CircuitBreaker.HalfOpenGeneration = 1
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = ([datetime]::UtcNow).AddSeconds(-120); IsOpen = $true; IsHalfOpen = $true
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 2; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
            $probe = Test-CircuitBreaker
            $probe.CanExecute | Should -BeTrue
            $live = Get-CircuitBreakerSnapshot
            $live.HalfOpenGeneration | Should -Be 1
            $tickets = Get-CircuitBreakerProbeTickets
            $tickets.Count | Should -Be 1
            $tickets[$probe.ProbeTicket] | Should -Be 1
            $incomingSnapshot = Get-CircuitBreakerSnapshot
            $incomingSnapshot.StateVersion++
            $incomingSnapshot.Failures = 9
            $incomingSnapshot.IsOpen = $false
            $incomingSnapshot.IsHalfOpen = $false
            $incomingSnapshot.HalfOpenCalls = 0
            $incomingSnapshot.HalfOpenGeneration = 101
            if ($SnapshotKind -eq 'newer') {
                $incomingSnapshot.StateMutationUtcTicks = $live.StateMutationUtcTicks + 1
            }
            elseif ($SnapshotKind -eq 'missing-timestamp') {
                $incomingSnapshot.Remove('StateMutationUtcTicks')
            }

            Sync-CircuitBreakerState -CircuitBreaker $incomingSnapshot

            $snapshot = Get-CircuitBreakerSnapshot
            $snapshot.Failures | Should -Be 9
            $snapshot.IsOpen | Should -BeTrue
            $snapshot.IsHalfOpen | Should -BeTrue
            $snapshot.HalfOpenCalls | Should -Be 1
            $snapshot.HalfOpenGeneration | Should -Be 1
            $tickets = Get-CircuitBreakerProbeTickets
            $tickets.Count | Should -Be 1
            $tickets[$probe.ProbeTicket] | Should -Be 1

            Register-CircuitBreakerSuccess -ProbeTicket $probe.ProbeTicket

            $snapshot = Get-CircuitBreakerSnapshot
            $snapshot.HalfOpenCalls | Should -Be 0
            $snapshot.HalfOpenSuccesses | Should -Be 1
            $snapshot.HalfOpenGeneration | Should -Be 1
            (Get-CircuitBreakerProbeTickets).Contains($probe.ProbeTicket) | Should -BeFalse
            $laterProbe = Test-CircuitBreaker
            $laterProbe.CanExecute | Should -BeTrue
            $laterProbe.State | Should -Be 'HalfOpen'
            $laterProbe.ProbeTicket | Should -Not -Be $probe.ProbeTicket
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 1
        }

        It 'rejects half-open NoWait admission without leaking the only probe slot' {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = ([datetime]::UtcNow).AddSeconds(-120); IsOpen = $true; IsHalfOpen = $true
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 1; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
            Mock Start-WinGetAsyncJob { [pscustomobject]@{ Id = 999 } }

            $result = Invoke-WinGetCommand -Arguments @('search', 'x') -NoWait

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'Circuit breaker is OPEN'
            (Get-CircuitBreakerSnapshot).HalfOpenCalls | Should -Be 0
            Should -Invoke Start-WinGetAsyncJob -Times 0 -Exactly
        }

        It 'rechecks the breaker before a synchronous retry and does not extend an opened cooldown' {
            Sync-CircuitBreakerState -CircuitBreaker @{ Threshold = 1; TimeoutSeconds = 60 }
            Mock Start-WinGetProcess { @{ ExitCode = -1; StandardOutput = ''; StandardError = 'network unavailable'; Process = $null } }

            $result = Invoke-WinGetCommand -Arguments @('search', 'x') -RetryCount 2 -RetryDelaySeconds 0

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'Circuit breaker is OPEN'
            Should -Invoke Start-WinGetProcess -Times 1 -Exactly
            (Get-CircuitBreakerSnapshot).Failures | Should -Be 1
        }

        It 'rechecks the breaker before an asynchronous retry and does not extend an opened cooldown' {
            Sync-CircuitBreakerState -CircuitBreaker @{ Threshold = 1; TimeoutSeconds = 60 }
            $script:DummyAsyncJob = Start-Job { }
            Mock Start-WinGetAsyncJob { $script:DummyAsyncJob }
            Mock Receive-WinGetAsyncJob { @{ Success = $false; ExitCode = -1; Output = ''; ErrorMessage = 'network unavailable' } }
            try {
                $result = Invoke-WinGetCommand -Arguments @('search', 'x') -Async -RetryCount 2 -RetryDelaySeconds 0

                $result.Success | Should -BeFalse
                $result.ErrorMessage | Should -Match 'Circuit breaker is OPEN'
                Should -Invoke Start-WinGetAsyncJob -Times 1 -Exactly
                Should -Invoke Receive-WinGetAsyncJob -Times 1 -Exactly
                (Get-CircuitBreakerSnapshot).Failures | Should -Be 1
            }
            finally { Remove-Job -Job $script:DummyAsyncJob -Force -ErrorAction SilentlyContinue }
        }

        It 'reopens after a <Mode> half-open probe with <Failure> even when exit code is zero' -ForEach @(
            @{ Mode = 'synchronous'; Failure = 'OutputComplete=false'; OutputComplete = $false; TimedOut = $false }
            @{ Mode = 'synchronous'; Failure = 'TimedOut=true'; OutputComplete = $true; TimedOut = $true }
            @{ Mode = 'asynchronous'; Failure = 'OutputComplete=false'; OutputComplete = $false; TimedOut = $false }
            @{ Mode = 'asynchronous'; Failure = 'TimedOut=true'; OutputComplete = $true; TimedOut = $true }
        ) {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = ([datetime]::UtcNow).AddSeconds(-120); IsOpen = $true; IsHalfOpen = $true
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 1; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
            Mock Start-WinGetProcess {
                @{
                    ExitCode = 0; StandardOutput = 'partial output'; StandardError = 'capture failed'; Process = $null
                    OutputComplete = $OutputComplete; TimedOut = $TimedOut
                }
            }
            Mock Start-WinGetAsyncJob {
                Start-Job -ScriptBlock {
                    param($Complete, $TimedOut)
                    @{
                        FullOutput = 'partial output'; ErrorOutput = 'capture failed'; ErrorMessage = 'capture failed'
                        ExitCode = 0; OutputComplete = $Complete; TimedOut = $TimedOut
                    }
                } -ArgumentList $OutputComplete, $TimedOut
            }

            if ($Mode -eq 'asynchronous') {
                $result = Invoke-WinGetCommand -Arguments @('search', 'x') -Async
            }
            else {
                $result = Invoke-WinGetCommand -Arguments @('search', 'x')
            }

            $result.Success | Should -BeFalse
            $snapshot = Get-CircuitBreakerSnapshot
            $snapshot.IsOpen | Should -BeTrue
            $snapshot.IsHalfOpen | Should -BeFalse
            $snapshot.HalfOpenCalls | Should -Be 0
            $snapshot.Failures | Should -Be 6
        }

        It 'rejects an async payload marked successful when <Failure> proves capture failure' -ForEach @(
            @{ Failure = 'OutputComplete=false'; OutputComplete = $false; TimedOut = $false }
            @{ Failure = 'TimedOut=true'; OutputComplete = $true; TimedOut = $true }
        ) {
            Sync-CircuitBreakerState -CircuitBreaker @{
                Failures = 5; LastFailure = ([datetime]::UtcNow).AddSeconds(-120); IsOpen = $true; IsHalfOpen = $true
                Threshold = 5; TimeoutSeconds = 60; HalfOpenMaxCalls = 1; HalfOpenCalls = 0; HalfOpenSuccesses = 0
            }
            $script:DummyAsyncJob = Start-Job { }
            Mock Start-WinGetAsyncJob { $script:DummyAsyncJob }
            Mock Receive-WinGetAsyncJob {
                @{
                    Success = $true; ExitCode = 0; Output = 'partial output'; ErrorMessage = ''
                    OutputComplete = $OutputComplete; TimedOut = $TimedOut
                }
            }
            try {
                $result = Invoke-WinGetCommand -Arguments @('search', 'x') -Async

                $result.Success | Should -BeFalse
                (Get-CircuitBreakerSnapshot).IsOpen | Should -BeTrue
                (Get-CircuitBreakerSnapshot).IsHalfOpen | Should -BeFalse
            }
            finally { Remove-Job -Job $script:DummyAsyncJob -Force -ErrorAction SilentlyContinue }
        }
    }

    Context 'Secret redaction' {
        BeforeEach {
            $script:SavedCommandCache = $Script:State._CommandCache
            $script:SavedObservabilityInitialized = $Script:State.Observability.Initialized
            $script:SavedEventLogPath = $Script:State.Observability.EventLogPath
            $script:SavedLogFilePath = $Script:State.LogFilePath
            $Script:State._CommandCache = @{}
            $Script:State.Observability.Initialized = $true
            $Script:State.Observability.EventLogPath = $null
            $Script:State.LogFilePath = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-redaction-' + [guid]::NewGuid().ToString('N') + '.log')
        }
        AfterEach {
            if ($Script:State.LogFilePath -and (Test-Path -LiteralPath $Script:State.LogFilePath)) {
                Remove-Item -LiteralPath $Script:State.LogFilePath -Force -ErrorAction SilentlyContinue
            }
            $Script:State._CommandCache = $script:SavedCommandCache
            $Script:State.Observability.Initialized = $script:SavedObservabilityInitialized
            $Script:State.Observability.EventLogPath = $script:SavedEventLogPath
            $Script:State.LogFilePath = $script:SavedLogFilePath
        }

        It 'redacts <Name> in both text redaction paths' -ForEach @(
            @{ Name = 'X-Api-Key'; Text = 'X-Api-Key: header-secret'; Expected = 'X-Api-Key: <redacted>' }
            @{ Name = 'pwd'; Text = 'pwd=password-secret'; Expected = 'pwd=<redacted>' }
            @{ Name = 'Cookie'; Text = 'Cookie: session=cookie-secret; theme=dark'; Expected = 'Cookie: <redacted>' }
            @{ Name = 'non-Bearer Authorization'; Text = 'Authorization: Negotiate auth-secret'; Expected = 'Authorization: <redacted>' }
            @{ Name = 'Bearer Authorization'; Text = 'Authorization: Bearer auth-secret'; Expected = 'Authorization: Bearer <redacted>' }
            @{ Name = 'client_secret with comma suffix'; Text = 'client_secret=client-value,next=visible'; Expected = 'client_secret=<redacted>' }
            @{ Name = 'db_password with ampersand suffix'; Text = 'db_password=db-value&user=visible'; Expected = 'db_password=<redacted>' }
            @{ Name = 'refresh_token with comma suffix'; Text = 'refresh_token: refresh-value,next=visible'; Expected = 'refresh_token: <redacted>' }
            @{ Name = 'prefixed client_secret'; Text = 'oauth_client_secret=prefixed-value&x=1'; Expected = 'oauth_client_secret=<redacted>' }
            @{ Name = 'dotted db_password'; Text = 'service.db_password=prefixed-value'; Expected = 'service.db_password=<redacted>' }
            @{ Name = 'prefixed X-Api-Key'; Text = 'service_x_api_key: header-value, next=visible'; Expected = 'service_x_api_key: <redacted> next=visible' }
            @{ Name = 'pwd with ampersand suffix'; Text = 'pwd=password-secret&next=visible'; Expected = 'pwd=<redacted>' }
            @{ Name = 'Cookie with comma suffix'; Text = 'Cookie: session=cookie-secret,theme=dark'; Expected = 'Cookie: <redacted>' }
            @{ Name = 'Bearer with comma suffix'; Text = 'Authorization: Bearer auth-secret,next=visible'; Expected = 'Authorization: Bearer <redacted>' }
            @{ Name = 'quoted secret with suffix'; Text = 'client_secret="secret value",next=visible'; Expected = 'client_secret=<redacted>' }
        ) {
            (Protect-SecretText -Text $Text) | Should -Be $Expected
            (Protect-ObservabilityText -Text $Text) | Should -Be $Expected
        }

        It 'does not write newly covered secret forms to the text log' {
            $message = "X-Api-Key: header-secret`npwd=password-secret`nCookie: session=cookie-secret`nAuthorization: Negotiate auth-secret"

            Write-LogMessage -Message $message -Level Info -ShowInGUI:$false

            $content = Get-Content -LiteralPath $Script:State.LogFilePath -Raw
            $content | Should -Not -Match 'header-secret|password-secret|cookie-secret|auth-secret'
            $content | Should -Match '<redacted>'
        }
    }
}
