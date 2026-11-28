Describe 'Remediation persistence deployment exports' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Persistence.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }

        $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-remediation-deploy-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:root)
        $script:fakeDir = Join-Path $script:root 'trusted-path'
        $script:fakeCwd = Join-Path $script:root 'untrusted-cwd'
        $script:tempRoot = Join-Path $script:root 'resolver temp with spaces'
        [void][System.IO.Directory]::CreateDirectory($script:fakeDir)
        [void][System.IO.Directory]::CreateDirectory($script:fakeCwd)
        [void][System.IO.Directory]::CreateDirectory($script:tempRoot)
        $script:savedPath = $env:PATH
        $script:savedTemp = $env:TEMP
        $script:savedLocalAppData = $env:LOCALAPPDATA
        $script:savedProgramFiles = $env:ProgramFiles
        $script:savedProgramW6432 = $env:ProgramW6432
        $script:savedCodes = $env:FAKE_WINGET_CODES
        $script:savedHang = $env:WGAM_TEST_HANG

        $source = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Threading;
public static class RemediationFakeWinget {
    public static int Main(string[] args) {
        string executable = Process.GetCurrentProcess().MainModule.FileName;
        string log = Environment.GetEnvironmentVariable("WGAM_TEST_EXE_LOG");
        if (!string.IsNullOrEmpty(log)) {
            lock (typeof(RemediationFakeWinget)) { File.AppendAllText(log, executable + Environment.NewLine); }
        }
        if (args.Length == 1 && args[0] == "--version") { Console.WriteLine("v1.0.0-fake"); return 0; }
        if (!string.Equals(Path.GetFileName(executable), "winget.exe", StringComparison.OrdinalIgnoreCase)) { return 0; }
        if (Environment.GetEnvironmentVariable("WGAM_TEST_HANG") == "1") {
            string parentPath = Environment.GetEnvironmentVariable("WGAM_TEST_PARENT_PID");
            if (!string.IsNullOrEmpty(parentPath)) { File.WriteAllText(parentPath, Process.GetCurrentProcess().Id.ToString()); }
            Process child = Process.Start(Environment.GetEnvironmentVariable("ComSpec"), "/c ping -n 30 127.0.0.1 >nul");
            string childPath = Environment.GetEnvironmentVariable("WGAM_TEST_CHILD_PID");
            if (!string.IsNullOrEmpty(childPath)) { File.WriteAllText(childPath, child.Id.ToString()); }
            Thread.Sleep(30000);
            return 0;
        }
        string id = null;
        for (int i = 0; i < args.Length - 1; i++) { if (args[i] == "--id") { id = args[i + 1]; } }
        string map = Environment.GetEnvironmentVariable("FAKE_WINGET_CODES") ?? "";
        foreach (string pair in map.Split(';')) {
            int eq = pair.IndexOf('=');
            if (eq > 0 && pair.Substring(0, eq) == id) { return int.Parse(pair.Substring(eq + 1)); }
        }
        return 0;
    }
}
'@
        $sourcePath = Join-Path $script:root 'RemediationFakeWinget.cs'
        [System.IO.File]::WriteAllText($sourcePath, $source)
        $script:trustedWinget = Join-Path $script:fakeDir 'winget.exe'
        $compilePath = Join-Path $script:root 'compile.ps1'
        $compile = "Add-Type -TypeDefinition ([System.IO.File]::ReadAllText('$($sourcePath.Replace("'", "''"))')) -OutputAssembly '$($script:trustedWinget.Replace("'", "''"))' -OutputType ConsoleApplication"
        [System.IO.File]::WriteAllText($compilePath, $compile)
        $compileOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $compilePath 2>&1
        if (-not (Test-Path -LiteralPath $script:trustedWinget -PathType Leaf)) {
            throw "Could not build the remediation fake winget: $($compileOutput -join [Environment]::NewLine)"
        }
        $script:cwdWinget = Join-Path $script:fakeCwd 'winget.exe'
        $script:cwdTaskkill = Join-Path $script:fakeCwd 'taskkill.exe'
        $script:cwdChcp = Join-Path $script:fakeCwd 'chcp.exe'
        $script:cwdNet = Join-Path $script:fakeCwd 'net.exe'
        Copy-Item -LiteralPath $script:trustedWinget -Destination $script:cwdWinget
        Copy-Item -LiteralPath $script:trustedWinget -Destination $script:cwdTaskkill
        Copy-Item -LiteralPath $script:trustedWinget -Destination $script:cwdChcp
        Copy-Item -LiteralPath $script:trustedWinget -Destination $script:cwdNet

        function New-RemediationDeploymentApp {
            $app = [ApplicationInfo]::new('Git', 'Git.Git')
            $app.Source = 'corp'
            $app.DesiredVersion = '1.2.3'
            return $app
        }

        function Start-RemediationGeneratedFile {
            param(
                [string]$FilePath,
                [string]$Executable,
                [string[]]$ArgumentList,
                [string]$WorkingDirectory
            )
            $outFile = "$FilePath.out.txt"
            $errFile = "$FilePath.err.txt"
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = $Executable
            $psi.Arguments = ConvertTo-WinGetArgumentString -Arguments $ArgumentList
            $psi.WorkingDirectory = $WorkingDirectory
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $process = [System.Diagnostics.Process]::Start($psi)
            $stdout = $process.StandardOutput.ReadToEndAsync()
            $stderr = $process.StandardError.ReadToEndAsync()
            try {
                if (-not $process.WaitForExit(15000)) {
                    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                    throw 'Generated script did not finish within 15 seconds.'
                }
                [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($stdout, $stderr), 5000)
                return [pscustomobject]@{
                    ExitCode = $process.ExitCode
                    Output = $stdout.Result
                    Error = $stderr.Result
                }
            }
            finally {
                $process.Dispose()
            }
        }

    function New-RemediationGeneratedFunctionScript {
        param([string]$Content)
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Content, [ref]$tokens, [ref]$errors)
        if ($errors.Count -gt 0) { throw "Generated script failed to parse: $($errors[0].Message)" }
        $definitions = $ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
        }, $true)
        return ($definitions | ForEach-Object { $_.Extent.Text }) -join "`r`n"
    }

    function New-RemediationTrustedAlias {
        $localRoot = Join-Path $script:root ('local-' + [guid]::NewGuid().ToString('N'))
        $aliasDir = Join-Path $localRoot 'Microsoft\WindowsApps'
        [void][System.IO.Directory]::CreateDirectory($aliasDir)
        $alias = Join-Path $aliasDir 'winget.exe'
        Copy-Item -LiteralPath $script:trustedWinget -Destination $alias
        $env:LOCALAPPDATA = $localRoot
        return $alias
    }

    function New-RemediationTrustedPackage {
        $packageRoot = Join-Path $env:ProgramFiles 'WindowsApps\Microsoft.DesktopAppInstaller_1.0.0.0_x64__8wekyb3d8bbwe'
        [void][System.IO.Directory]::CreateDirectory($packageRoot)
        $packageWinget = Join-Path $packageRoot 'winget.exe'
        Copy-Item -LiteralPath $script:trustedWinget -Destination $packageWinget
        return $packageWinget
    }

    function Assert-RemediationResolverTempFilesCleaned {
        $resolverFiles = @(Get-ChildItem -LiteralPath $script:tempRoot -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -in @('.b64', '.ps1') })
        $resolverFiles.Count | Should -Be 0 -Because 'temporary resolver files must be removed after every deployment attempt'
    }

    function Enable-RemediationFixtureSignature {
        param([string]$Content, [switch]$Elevated, [string]$MachineProgramFilesRoot)
        # The fixture executable is intentionally unsigned. Stub only the external PKI check;
        # path allow-listing, version probing, process execution and result handling remain real.
        $signatureStub = "function Get-AuthenticodeSignature{param(`$LiteralPath)@{Status='Valid'}}"
        $elevationValue = if ($Elevated) { '$true' } else { '$false' }
        $stub = $signatureStub + "`r`nfunction Test-DeploymentElevation{return $elevationValue}`r`n"
        if ($MachineProgramFilesRoot) {
            $escapedRoot = $MachineProgramFilesRoot.Replace("'", "''")
            $stub += "function Get-DeploymentMachineProgramFilesRoot{return '$escapedRoot'}`r`n"
        }
        if ($Content.TrimStart().StartsWith('@echo off')) {
            $pattern = '(?m)^set "WGAM_RESOLVER=(?:!WGAM_RESOLVER!)?([A-Za-z0-9+/=]+)"\r?$'
            $matches = [regex]::Matches($Content, $pattern)
            if ($matches.Count -eq 0) { throw 'Generated batch resolver payload was not found.' }
            $encodedParts = [System.Collections.Generic.List[string]]::new()
            foreach ($match in $matches) { $encodedParts.Add($match.Groups[1].Value) }
            $resolver = [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String(($encodedParts -join '')))
            $hasBom = $resolver.StartsWith([char]0xFEFF)
            $resolver = $resolver.TrimStart([char]0xFEFF)
            $bom = if ($hasBom) { ([char]0xFEFF).ToString() } else { '' }
            $injectAt = $resolver.IndexOf('$null=Resolve-DeploymentWinGet;')
            if ($injectAt -lt 0) { $injectAt = $resolver.Length }
            $resolver = $resolver.Substring(0, $injectAt) + $stub + "`r`n" + $resolver.Substring($injectAt)
            $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($bom + $resolver))
            $setupLines = [System.Collections.Generic.List[string]]::new()
            for ($offset = 0; $offset -lt $encoded.Length; $offset += 1024) {
                $chunk = $encoded.Substring($offset, [Math]::Min(1024, $encoded.Length - $offset))
                $prefix = if ($offset -eq 0) { 'set "WGAM_RESOLVER=' } else { 'set "WGAM_RESOLVER=!WGAM_RESOLVER!' }
                $setupLines.Add($prefix + $chunk + '"')
            }
            $first = $matches[0]
            $last = $matches[$matches.Count - 1]
            $start = $first.Index
            $length = $last.Index + $last.Length - $start
            return $Content.Remove($start, $length).Insert($start, ($setupLines -join "`r`n"))
        }
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($Content, [ref]$tokens, [ref]$errors)
        $insertAt = $Content.IndexOf('# Main Execution')
        if ($insertAt -lt 0) {
            if ($null -eq $ast.ParamBlock) { throw 'Generated PowerShell script has no param block.' }
            $insertAt = $ast.ParamBlock.Extent.EndOffset
        }
        return $Content.Substring(0, $insertAt) + $stub + "`r`n" + $Content.Substring($insertAt)
    }

    function Enable-RemediationAliasReplacement {
        param([string]$Content)
        if ($Content.TrimStart().StartsWith('@echo off')) {
            $needle = 'session >nul 2>&1'
            $replacement = 'copy /y "%WGAM_TEST_REPLACEMENT_WINGET%" "%WGAM_TEST_ALIAS%" >nul 2>&1' + "`r`n" + $needle
        }
        else {
            $needle = '$results = @{ Success = 0; Failed = 0; Skipped = 0 }'
            $replacement = '$null = [System.IO.File]::Copy($env:WGAM_TEST_REPLACEMENT_WINGET, $env:WGAM_TEST_ALIAS, $true)' + "`r`n" + $needle
        }
        if (-not $Content.Contains($needle)) { throw 'Could not place the post-resolution alias replacement.' }
        return $Content.Replace($needle, $replacement)
    }

    function Start-RemediationDeploymentArtifact {
        param(
            [Parameter(Mandatory)][string]$Format,
            [Parameter(Mandatory)][string]$HostExe,
            [switch]$TrustedSignature,
            [switch]$Elevated,
            [string]$AliasPath
        )
        $file = Join-Path $script:root ('deploy-' + [guid]::NewGuid().ToString('N') + ".$Format")
        $alias = if ($TrustedSignature) {
            if ($AliasPath) { $AliasPath } else { New-RemediationTrustedAlias }
        } else { $null }
        if ($Format -eq 'ps1') {
            $content = New-DeploymentScriptContent -Applications @(New-RemediationDeploymentApp) -ListName 'Remediation'
            if ($TrustedSignature) { $content = Enable-RemediationFixtureSignature -Content $content -Elevated:$Elevated -MachineProgramFilesRoot $env:ProgramFiles }
            if ($Elevated) { $content = Enable-RemediationAliasReplacement -Content $content }
            Write-TextFileNoBom -Path $file -Content $content
            $executable = (Get-Command $HostExe -CommandType Application | Select-Object -First 1).Source
            $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-NonInteractive','-File',$file,'-WinGetWaitTimeoutSeconds','2','-PerAppTimeoutSeconds','5')
        }
        else {
            $content = New-DeploymentBatchContent -Applications @(New-RemediationDeploymentApp) -ListName 'Remediation'
            if ($TrustedSignature) {
                $content = Enable-RemediationFixtureSignature -Content $content -Elevated:$Elevated -MachineProgramFilesRoot $env:ProgramFiles
            }
            if ($Elevated) { $content = Enable-RemediationAliasReplacement -Content $content }
            Write-TextFileNoBom -Path $file -Content $content
            $executable = $env:ComSpec
            $arguments = @('/c', $file)
        }
        if ($Elevated) {
            $env:WGAM_TEST_ALIAS = $alias
            $env:WGAM_TEST_REPLACEMENT_WINGET = $script:cwdWinget
        }
        $run = Start-RemediationGeneratedFile -FilePath $file -Executable $executable -ArgumentList $arguments -WorkingDirectory $script:fakeCwd
        return [pscustomobject]@{ Run = $run; AliasPath = $alias }
        }
    }

    BeforeEach {
        $env:PATH = "$($script:fakeDir);$($script:savedPath)"
        $env:TEMP = $script:tempRoot
        $env:LOCALAPPDATA = Join-Path $script:root ('empty-local-' + [guid]::NewGuid().ToString('N'))
        $env:ProgramFiles = Join-Path $script:root ('program-files-' + [guid]::NewGuid().ToString('N'))
        $env:ProgramW6432 = $env:ProgramFiles
        $env:FAKE_WINGET_CODES = ''
        $script:exeLog = Join-Path $script:root ('exe-' + [guid]::NewGuid().ToString('N') + '.log')
        $script:childPidPath = Join-Path $script:root ('child-' + [guid]::NewGuid().ToString('N') + '.pid')
        $script:parentPidPath = Join-Path $script:root ('parent-' + [guid]::NewGuid().ToString('N') + '.pid')
        $env:WGAM_TEST_EXE_LOG = $script:exeLog
        $env:WGAM_TEST_CHILD_PID = $script:childPidPath
        $env:WGAM_TEST_PARENT_PID = $script:parentPidPath
        Remove-Item Env:\WGAM_TEST_HANG -ErrorAction SilentlyContinue
    }

    AfterEach {
        $env:PATH = $script:savedPath
        $env:TEMP = $script:savedTemp
        $env:LOCALAPPDATA = $script:savedLocalAppData
        $env:ProgramFiles = $script:savedProgramFiles
        $env:ProgramW6432 = $script:savedProgramW6432
        if ($null -eq $script:savedCodes) { Remove-Item Env:\FAKE_WINGET_CODES -ErrorAction SilentlyContinue } else { $env:FAKE_WINGET_CODES = $script:savedCodes }
        Remove-Item Env:\WGAM_TEST_EXE_LOG, Env:\WGAM_TEST_CHILD_PID, Env:\WGAM_TEST_PARENT_PID, Env:\WGAM_TEST_HANG, Env:\WGAM_TEST_ALIAS, Env:\WGAM_TEST_REPLACEMENT_WINGET -ErrorAction SilentlyContinue
        if ($null -eq $script:savedHang) { Remove-Item Env:\WGAM_TEST_HANG -ErrorAction SilentlyContinue } else { $env:WGAM_TEST_HANG = $script:savedHang }
    }

    AfterAll {
        $env:PATH = $script:savedPath
        $env:TEMP = $script:savedTemp
        $env:LOCALAPPDATA = $script:savedLocalAppData
        $env:ProgramFiles = $script:savedProgramFiles
        $env:ProgramW6432 = $script:savedProgramW6432
        if ($script:root -and (Test-Path -LiteralPath $script:root)) {
            [System.IO.Directory]::Delete($script:root, $true)
        }
    }

    It 'includes validated Source and DesiredVersion in simple <Format> commands' -ForEach @(
        @{ Format = 'PowerShell' }
        @{ Format = 'Batch' }
    ) {
        $content = New-SimpleCommandsContent -Applications @(New-RemediationDeploymentApp) -Format $Format

        $content | Should -Match '--id=Git\.Git'
        $content | Should -Match '--version 1\.2\.3'
        $content | Should -Match '--source corp'
    }

    It 'rejects an unsafe <Field> in simple <Format> commands' -ForEach @(
        @{ Format = 'PowerShell'; Field = 'DesiredVersion'; Value = '1.2.3 --source evil' }
        @{ Format = 'PowerShell'; Field = 'Source'; Value = 'corp & calc' }
        @{ Format = 'Batch'; Field = 'DesiredVersion'; Value = '1.2.3 --source evil' }
        @{ Format = 'Batch'; Field = 'Source'; Value = 'corp & calc' }
    ) {
        $app = New-RemediationDeploymentApp
        $app.$Field = $Value
        { New-SimpleCommandsContent -Applications @($app) -Format $Format } | Should -Throw
    }

    It 'accepts maximum-length identifiers in simple <Format> commands' -ForEach @(
        @{ Format = 'PowerShell' }
        @{ Format = 'Batch' }
    ) {
        $app = New-RemediationDeploymentApp
        $app.PackageId = 'A.' * 128
        $app.DesiredVersion = '1.' * 64
        $app.Source = 's' * 128

        $content = New-SimpleCommandsContent -Applications @($app) -Format $Format

        $content | Should -Match ([regex]::Escape("--id=$($app.PackageId)"))
        $content | Should -Match ([regex]::Escape("--version $($app.DesiredVersion)"))
        $content | Should -Match ([regex]::Escape("--source $($app.Source)"))
        ($content -split '\r?\n' | Measure-Object -Property Length -Maximum).Maximum | Should -BeLessOrEqual 6000
    }

    It 'rejects a PackageId over 256 characters, including 9000 characters, in simple <Format> commands' -ForEach @(
        @{ Format = 'PowerShell' }
        @{ Format = 'Batch' }
    ) {
        foreach ($length in @(257, 9000)) {
            $app = New-RemediationDeploymentApp
            $app.PackageId = 'A.' * [Math]::Ceiling($length / 2)
            $app.PackageId = $app.PackageId.Substring(0, $length)

            { New-SimpleCommandsContent -Applications @($app) -Format $Format } | Should -Throw
        }
    }

    It 'rejects an overlong <Field>, including 9000 characters, in simple <Format> commands' -ForEach @(
        @{ Format = 'PowerShell'; Field = 'DesiredVersion'; Character = '1' }
        @{ Format = 'PowerShell'; Field = 'Source'; Character = 's' }
        @{ Format = 'Batch'; Field = 'DesiredVersion'; Character = '1' }
        @{ Format = 'Batch'; Field = 'Source'; Character = 's' }
    ) {
        foreach ($length in @(129, 9000)) {
            $app = New-RemediationDeploymentApp
            $app.$Field = $Character * $length

            { New-SimpleCommandsContent -Applications @($app) -Format $Format } | Should -Throw
        }
    }

    It 'rejects an unsigned arbitrary PATH winget in <Format> on <Name>' -ForEach @(
        @{ Name = 'Windows PowerShell 5.1'; HostExe = 'powershell.exe'; Format = 'ps1' }
        @{ Name = 'PowerShell 7'; HostExe = 'pwsh.exe'; Format = 'ps1' }
        @{ Name = 'Batch'; HostExe = 'powershell.exe'; Format = 'bat' }
    ) {
        if (-not (Get-Command $HostExe -CommandType Application -ErrorAction SilentlyContinue)) {
            Set-ItResult -Skipped -Because "$HostExe is not installed"
            return
        }
        $result = Start-RemediationDeploymentArtifact -Format $Format -HostExe $HostExe

        $result.Run.ExitCode | Should -Be 1
        $result.Run.Output | Should -Match 'not available|not found|trusted'
        Test-Path -LiteralPath $script:exeLog -PathType Leaf | Should -BeFalse
        Assert-RemediationResolverTempFilesCleaned
    }

    It 'uses the full trusted WindowsApps alias instead of arbitrary PATH in <Format> on <Name>' -ForEach @(
        @{ Name = 'Windows PowerShell 5.1'; HostExe = 'powershell.exe'; Format = 'ps1' }
        @{ Name = 'PowerShell 7'; HostExe = 'pwsh.exe'; Format = 'ps1' }
        @{ Name = 'Batch'; HostExe = 'powershell.exe'; Format = 'bat' }
    ) {
        if (-not (Get-Command $HostExe -CommandType Application -ErrorAction SilentlyContinue)) {
            Set-ItResult -Skipped -Because "$HostExe is not installed"
            return
        }
        $result = Start-RemediationDeploymentArtifact -Format $Format -HostExe $HostExe -TrustedSignature

        $result.Run.Error | Should -BeNullOrEmpty -Because "deployment stdout: $($result.Run.Output)"
        $result.Run.Output | Should -Match 'Success:\s+1\b'
        $result.Run.ExitCode | Should -Be 0
        $executables = @(Get-Content -LiteralPath $script:exeLog)
        $executables | Should -Not -Contain $script:trustedWinget
        $executables | Should -Not -Contain $script:cwdWinget
        $executables | Should -Contain $result.AliasPath
        @($executables | Where-Object { $_ -ne $result.AliasPath }).Count | Should -Be 0
        Assert-RemediationResolverTempFilesCleaned
    }

    It 'never executes a replaced per-user alias when elevated in <Format> on <Name>' -ForEach @(
        @{ Name = 'Windows PowerShell 5.1'; HostExe = 'powershell.exe'; Format = 'ps1' }
        @{ Name = 'PowerShell 7'; HostExe = 'pwsh.exe'; Format = 'ps1' }
        @{ Name = 'Batch'; HostExe = 'powershell.exe'; Format = 'bat' }
    ) {
        if (-not (Get-Command $HostExe -CommandType Application -ErrorAction SilentlyContinue)) {
            Set-ItResult -Skipped -Because "$HostExe is not installed"
            return
        }
        $alias = New-RemediationTrustedAlias
        $packageWinget = New-RemediationTrustedPackage

        $result = Start-RemediationDeploymentArtifact -Format $Format -HostExe $HostExe -TrustedSignature -Elevated -AliasPath $alias

        $result.Run.Error | Should -BeNullOrEmpty -Because "deployment stdout: $($result.Run.Output)"
        $result.Run.Output | Should -Match 'Success:\s+1\b'
        $result.Run.ExitCode | Should -Be 0
        $executables = @(Get-Content -LiteralPath $script:exeLog)
        $executables | Should -Not -Contain $alias
        $executables | Should -Not -Contain $script:trustedWinget
        $executables | Should -Not -Contain $script:cwdWinget
        @($executables | Where-Object { $_ -ne $packageWinget }).Count | Should -Be 0
        Assert-RemediationResolverTempFilesCleaned
    }

    It 'does not create temporary resolver artifacts during batch execution' {
        $stop = [System.Threading.ManualResetEventSlim]::new($false)
        $ready = [System.Threading.ManualResetEventSlim]::new($false)
        $holder = [powershell]::Create()
        [void]$holder.AddScript({
            param([string]$Root, [System.Threading.ManualResetEventSlim]$Stop, [System.Threading.ManualResetEventSlim]$Ready)
            $watcher = [System.IO.FileSystemWatcher]::new($Root)
            $watcher.Filter = 'wgam-resolver-*'
            $created = [System.Collections.Generic.List[string]]::new()
            try {
                $watcher.EnableRaisingEvents = $true
                $Ready.Set()
                while (-not $Stop.IsSet) {
                    $change = $watcher.WaitForChanged([System.IO.WatcherChangeTypes]::Created, 200)
                    if (-not $change.TimedOut) { $created.Add($change.FullPath) }
                }
                return $created.ToArray()
            }
            finally { $watcher.Dispose() }
        }).AddArgument($script:tempRoot).AddArgument($stop).AddArgument($ready)
        $pending = $holder.BeginInvoke()
        try {
            $ready.Wait(2000) | Should -BeTrue
            $result = Start-RemediationDeploymentArtifact -Format 'bat' -HostExe 'powershell.exe' -TrustedSignature
            $result.Run.ExitCode | Should -Be 0 -Because "stdout: $($result.Run.Output) stderr: $($result.Run.Error)"
        }
        finally {
            $stop.Set()
            $created = @($holder.EndInvoke($pending))
            $holder.Dispose()
            $stop.Dispose()
            $ready.Dispose()
        }

        $created.Count | Should -Be 0 -Because 'the resolver must be carried inline rather than staged in TEMP'
        Assert-RemediationResolverTempFilesCleaned
    }

    It 'does not execute chcp or net planted in the working directory' {
        if (-not (Get-Command powershell.exe -CommandType Application -ErrorAction SilentlyContinue)) {
            Set-ItResult -Skipped -Because 'powershell.exe is not installed'
            return
        }

        $result = Start-RemediationDeploymentArtifact -Format 'bat' -HostExe 'powershell.exe' -TrustedSignature

        $result.Run.ExitCode | Should -Be 0 -Because "stdout: $($result.Run.Output) stderr: $($result.Run.Error)"
        $executables = @(Get-Content -LiteralPath $script:exeLog)
        $executables | Should -Contain $result.AliasPath
        $executables | Should -Not -Contain $script:cwdChcp
        $executables | Should -Not -Contain $script:cwdNet
    }

    It 'truncates a 9000-character display name and keeps every batch line below 6000 characters' {
        $app = New-RemediationDeploymentApp
        $app.Name = 'A' * 9000

        $content = New-DeploymentBatchContent -Applications @($app) -ListName 'Remediation'

        $longestLine = ($content -split '\r?\n' | Measure-Object -Property Length -Maximum).Maximum
        $longestLine | Should -BeLessThan 6001
        $content | Should -Match 'A{100,}\.\.\.'
        $content.Contains('A' * 9000) | Should -BeFalse
    }

    It 'rejects an overlong <Field> in batch deployment export' -ForEach @(
        @{ Field = 'PackageId'; Value = 'A.' * 4500 }
        @{ Field = 'Source'; Value = 's' * 9000 }
        @{ Field = 'DesiredVersion'; Value = '1' * 9000 }
    ) {
        $app = New-RemediationDeploymentApp
        $app.$Field = $Value

        { New-DeploymentBatchContent -Applications @($app) -ListName 'Remediation' } | Should -Throw
    }

    It 'uses one inline UTF-16LE encoded resolver command below 6000 characters' {
        $content = New-DeploymentBatchContent -Applications @(New-RemediationDeploymentApp) -ListName 'Remediation'
        $resolverLines = @($content -split '\r?\n' | Where-Object { $_ -match 'for /f .* -EncodedCommand ' })

        $resolverLines.Count | Should -Be 1
        $resolverLines[0].Length | Should -BeLessThan 6000
    }

    It 'keeps every generated batch line below the cmd.exe command-length limit' {
        $content = New-DeploymentBatchContent -Applications @(New-RemediationDeploymentApp) -ListName 'Remediation'
        $longestLine = ($content -split '\r?\n' | Measure-Object -Property Length -Maximum).Maximum

        $longestLine | Should -BeLessThan 6001
    }

    It 'rejects a copied signed binary under a user-writable process-env root when elevated in <Format>' -ForEach @(
        @{ Format = 'ps1' }
        @{ Format = 'bat' }
    ) {
        $signedSource = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if ((Get-AuthenticodeSignature -LiteralPath $signedSource -ErrorAction SilentlyContinue).Status -ne 'Valid') {
            Set-ItResult -Skipped -Because 'a signed Windows PowerShell fixture is not available'
            return
        }
        $packageRoot = Join-Path $env:ProgramFiles 'WindowsApps\Microsoft.DesktopAppInstaller_1.0.0.0_x64__8wekyb3d8bbwe'
        [void][System.IO.Directory]::CreateDirectory($packageRoot)
        $fakeWinget = Join-Path $packageRoot 'winget.exe'
        Copy-Item -LiteralPath $signedSource -Destination $fakeWinget
        $resolverContent = if ($Format -eq 'bat') {
            Get-DeploymentBatchWinGetResolverScript
        } else {
            New-RemediationGeneratedFunctionScript -Content (New-DeploymentScriptContent -Applications @(New-RemediationDeploymentApp))
        }
        . ([scriptblock]::Create($resolverContent))
        function Test-DeploymentElevation { return $true }
        $emptyProgramFiles = Join-Path $script:root ('empty-program-files-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($emptyProgramFiles)
        function Get-DeploymentMachineProgramFilesRoot { return $emptyProgramFiles }

        Test-DeploymentWinGetCandidate -CandidatePath $fakeWinget -Elevated $true | Should -BeFalse
        $resolved = if ($Format -eq 'bat') { Resolve-DeploymentWinGet } else { Resolve-DeploymentWinGet -TimeoutSeconds 2 }

        $resolved | Should -BeNullOrEmpty
        $Script:WinGetPath | Should -BeNullOrEmpty
        Test-Path -LiteralPath $script:exeLog -PathType Leaf | Should -BeFalse
    }

    It 'rejects a lookalike Microsoft.DesktopAppInstaller package name in <Format>' -ForEach @(
        @{ Format = 'ps1' }
        @{ Format = 'bat' }
    ) {
        $packageRoot = Join-Path $env:ProgramFiles 'WindowsApps\Microsoft.DesktopAppInstaller_NotAVersion__8wekyb3d8bbwe'
        [void][System.IO.Directory]::CreateDirectory($packageRoot)
        $fakeWinget = Join-Path $packageRoot 'winget.exe'
        Copy-Item -LiteralPath $script:trustedWinget -Destination $fakeWinget
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'Valid' } }
        $resolverContent = if ($Format -eq 'bat') {
            Get-DeploymentBatchWinGetResolverScript
        } else {
            New-RemediationGeneratedFunctionScript -Content (New-DeploymentScriptContent -Applications @(New-RemediationDeploymentApp))
        }
        . ([scriptblock]::Create($resolverContent))
        function Test-DeploymentElevation { return $true }
        function Get-DeploymentMachineProgramFilesRoot { return $env:ProgramFiles }

        $resolved = if ($Format -eq 'bat') { Resolve-DeploymentWinGet } else { Resolve-DeploymentWinGet -TimeoutSeconds 2 }

        $resolved | Should -BeNullOrEmpty
        $Script:WinGetPath | Should -BeNullOrEmpty
        Test-Path -LiteralPath $script:exeLog -PathType Leaf | Should -BeFalse
    }

    It 'resolves a fake signed per-user WindowsApps alias without consulting arbitrary PATH' {
        $alias = New-RemediationTrustedAlias
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'Valid' } }
        . ([scriptblock]::Create((New-RemediationGeneratedFunctionScript -Content (New-DeploymentScriptContent -Applications @(New-RemediationDeploymentApp)))))
        function Test-DeploymentElevation { return $false }

        $version = Resolve-DeploymentWinGet -TimeoutSeconds 2

        $version | Should -Be 'v1.0.0-fake'
        $Script:WinGetPath | Should -Be $alias
        [System.IO.File]::ReadAllText($script:exeLog) | Should -Match ([regex]::Escape($alias))
    }

    It 'resolves only a Microsoft.DesktopAppInstaller package below Program Files WindowsApps' {
        $packageRoot = Join-Path $env:ProgramFiles 'WindowsApps\Microsoft.DesktopAppInstaller_1.0.0.0_x64__8wekyb3d8bbwe'
        [void][System.IO.Directory]::CreateDirectory($packageRoot)
        $packageWinget = Join-Path $packageRoot 'winget.exe'
        Copy-Item -LiteralPath $script:trustedWinget -Destination $packageWinget
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'Valid' } }
        . ([scriptblock]::Create((New-RemediationGeneratedFunctionScript -Content (New-DeploymentScriptContent -Applications @(New-RemediationDeploymentApp)))))
        function Get-DeploymentMachineProgramFilesRoot { return $env:ProgramFiles }

        $version = Resolve-DeploymentWinGet -TimeoutSeconds 2

        $version | Should -Be 'v1.0.0-fake'
        $Script:WinGetPath | Should -Be $packageWinget
    }

    It 'rejects the per-user alias when elevated even if no package candidate exists' {
        $null = New-RemediationTrustedAlias
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = 'Valid' } }
        . ([scriptblock]::Create((New-RemediationGeneratedFunctionScript -Content (New-DeploymentScriptContent -Applications @(New-RemediationDeploymentApp)))))
        function Test-DeploymentElevation { return $true }
        function Get-DeploymentMachineProgramFilesRoot { return $env:ProgramFiles }

        Resolve-DeploymentWinGet -TimeoutSeconds 2 | Should -BeNullOrEmpty

        $Script:WinGetPath | Should -BeNullOrEmpty
        Test-Path -LiteralPath $script:exeLog -PathType Leaf | Should -BeFalse
    }

    It 'rejects a trusted-location candidate whose Authenticode status is <Status>' -ForEach @(
        @{ Status = 'NotSigned' }
        @{ Status = 'HashMismatch' }
        @{ Status = 'NotTrusted' }
        @{ Status = 'UnknownError' }
    ) {
        $null = New-RemediationTrustedAlias
        Mock Get-AuthenticodeSignature { [pscustomobject]@{ Status = $Status } }
        . ([scriptblock]::Create((New-RemediationGeneratedFunctionScript -Content (New-DeploymentScriptContent -Applications @(New-RemediationDeploymentApp)))))
        function Test-DeploymentElevation { return $false }

        Resolve-DeploymentWinGet -TimeoutSeconds 2 | Should -BeNullOrEmpty
        $Script:WinGetPath | Should -BeNullOrEmpty
        Test-Path -LiteralPath $script:exeLog -PathType Leaf | Should -BeFalse
    }

    It 'uses System32 taskkill for timeout tree cleanup on <Name>' -ForEach @(
        @{ Name = 'Windows PowerShell 5.1'; HostExe = 'powershell.exe' }
        @{ Name = 'PowerShell 7'; HostExe = 'pwsh.exe' }
    ) {
        if (-not (Get-Command $HostExe -CommandType Application -ErrorAction SilentlyContinue)) {
            Set-ItResult -Skipped -Because "$HostExe is not installed"
            return
        }
        $env:WGAM_TEST_HANG = '1'
        $trustedAlias = New-RemediationTrustedAlias
        $file = Join-Path $script:root ('timeout-' + [guid]::NewGuid().ToString('N') + '.ps1')
        $content = New-DeploymentScriptContent -Applications @(New-RemediationDeploymentApp) -ListName 'Timeout'
        Write-TextFileNoBom -Path $file -Content (Enable-RemediationFixtureSignature -Content $content)
        $childId = $null
        $parentId = $null
        try {
            $run = Start-RemediationGeneratedFile -FilePath $file -Executable (Get-Command $HostExe -CommandType Application | Select-Object -First 1).Source -ArgumentList @(
                '-NoProfile','-ExecutionPolicy','Bypass','-NonInteractive','-File',$file,
                '-WinGetWaitTimeoutSeconds','2','-PerAppTimeoutSeconds','1'
            ) -WorkingDirectory $script:fakeCwd

            $run.Output | Should -Match 'Timed out after 1 seconds'
            $run.ExitCode | Should -Be 1
            Test-Path -LiteralPath $script:childPidPath -PathType Leaf | Should -BeTrue
            Test-Path -LiteralPath $script:parentPidPath -PathType Leaf | Should -BeTrue
            $childId = [int][System.IO.File]::ReadAllText($script:childPidPath)
            $parentId = [int][System.IO.File]::ReadAllText($script:parentPidPath)
            Get-Process -Id $childId -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
            Get-Process -Id $parentId -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
            $executables = @(Get-Content -LiteralPath $script:exeLog)
            $executables | Should -Contain $trustedAlias
            $executables | Should -Not -Contain $script:trustedWinget
            $executables | Should -Not -Contain $script:cwdWinget
            $executables | Should -Not -Contain $script:cwdTaskkill
        }
        finally {
            if ($childId) { Stop-Process -Id $childId -Force -ErrorAction SilentlyContinue }
            if ($parentId) { Stop-Process -Id $parentId -Force -ErrorAction SilentlyContinue }
        }
    }
}
