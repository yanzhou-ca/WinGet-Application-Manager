Describe 'Exported deployment scripts' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Persistence.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }

        $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-gen-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:root)
        $script:fakeDir = Join-Path $script:root 'unsigned-path-fake'
        $script:fakeWinget = New-FakeWingetExe -Directory $script:fakeDir
        $script:emptyLocalAppData = Join-Path $script:root 'empty-local'
        $script:emptyProgramFiles = Join-Path $script:root 'empty-program-files'
        [void][System.IO.Directory]::CreateDirectory($script:emptyLocalAppData)
        [void][System.IO.Directory]::CreateDirectory($script:emptyProgramFiles)
        $script:savedPath = $env:PATH
        $script:savedLocalAppData = $env:LOCALAPPDATA
        $script:savedHangPid = $env:WGAM_TEST_HANG_PID

        $source = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Threading;
public static class GeneratedScriptsHangingWinget {
    public static int Main(string[] args) {
        foreach (string arg in args) {
            if (arg == "--version") {
                string pidPath = Environment.GetEnvironmentVariable("WGAM_TEST_HANG_PID");
                if (!string.IsNullOrEmpty(pidPath)) { File.WriteAllText(pidPath, Process.GetCurrentProcess().Id.ToString()); }
                Thread.Sleep(30000);
                Console.WriteLine("v1.0.0-hanging");
                return 0;
            }
        }
        return 0;
    }
}
'@
        $sourcePath = Join-Path $script:root 'GeneratedScriptsHangingWinget.cs'
        [System.IO.File]::WriteAllText($sourcePath, $source)
        $script:hangingWinget = Join-Path $script:root 'hanging-winget.exe'
        $compilePath = Join-Path $script:root 'compile-hanging.ps1'
        $compile = "Add-Type -TypeDefinition ([System.IO.File]::ReadAllText('$($sourcePath.Replace("'", "''"))')) -OutputAssembly '$($script:hangingWinget.Replace("'", "''"))' -OutputType ConsoleApplication"
        [System.IO.File]::WriteAllText($compilePath, $compile)
        $compileOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $compilePath 2>&1
        if (-not (Test-Path -LiteralPath $script:hangingWinget -PathType Leaf)) {
            throw "Could not build the hanging version fixture: $($compileOutput -join [Environment]::NewLine)"
        }

        # One app per interesting winget result. Exit codes: winget returnCodes.md.
        $script:exitCases = @(
            [pscustomobject]@{ Name = 'Alpha'; PackageId = 'Alpha.One'; ExitCode = 0; Expected = 'Success' }
            [pscustomobject]@{ Name = 'Beta'; PackageId = 'Beta.Two'; ExitCode = -1978335135; Expected = 'Skipped' }
            [pscustomobject]@{ Name = 'Gamma'; PackageId = 'Gamma.Three'; ExitCode = -1978335207; Expected = 'Failed' }
            [pscustomobject]@{ Name = 'Delta'; PackageId = 'Delta.Four'; ExitCode = 1; Expected = 'Failed' }
            [pscustomobject]@{ Name = 'Epsilon'; PackageId = 'Eps.Five'; ExitCode = -1978335189; Expected = 'Skipped' }
            [pscustomobject]@{ Name = 'Notepad++'; PackageId = 'Notepad++.Notepad++'; ExitCode = 0; Expected = 'Success' }
        )
        $script:apps = @($script:exitCases | ForEach-Object { [ApplicationInfo]::new($_.Name, $_.PackageId) })
        $script:generatedPowerShell = New-DeploymentScriptContent -Applications $script:apps -ListName 'Fake List'
        $script:generatedBatch = New-DeploymentBatchContent -Applications $script:apps -ListName 'Fake List'

        function Get-GeneratedPowerShellFunctionScript {
            param([string]$Content, [string[]]$Names)
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($Content, [ref]$tokens, [ref]$errors)
            if ($errors.Count -gt 0) { throw "Generated script failed to parse: $($errors[0].Message)" }
            $definitions = @($ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
            }, $true) | Where-Object { $Names -contains $_.Name })
            if ($definitions.Count -ne $Names.Count) {
                throw 'A required generated PowerShell function was not found.'
            }
            return ($definitions | ForEach-Object { $_.Extent.Text }) -join "`r`n"
        }

        function Get-GeneratedPowerShellMappingSwitch {
            $tokens = $null
            $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($script:generatedPowerShell, [ref]$tokens, [ref]$errors)
            if ($errors.Count -gt 0) { throw "Generated script failed to parse: $($errors[0].Message)" }
            $mapping = $ast.FindAll({
                param($node)
                $node -is [System.Management.Automation.Language.SwitchStatementAst] -and $node.Extent.Text -match '-1978335135'
            }, $true) | Select-Object -First 1
            if (-not $mapping) { throw 'Generated PowerShell exit-code mapping was not found.' }
            return $mapping.Extent.Text
        }
        $script:generatedPowerShellMappingSwitch = Get-GeneratedPowerShellMappingSwitch

        function Get-GeneratedBatchResolver {
            $matches = [regex]::Matches($script:generatedBatch, '(?m)^set "WGAM_RESOLVER=(?:!WGAM_RESOLVER!)?([A-Za-z0-9+/=]+)"\r?$')
            if ($matches.Count -eq 0) { throw 'Generated batch resolver payload was not found.' }
            $encoded = [System.Collections.Generic.List[string]]::new()
            foreach ($match in $matches) { $encoded.Add($match.Groups[1].Value) }
            $resolver = [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String(($encoded -join ''))).TrimStart([char]0xFEFF)
            $entryPoint = $resolver.IndexOf('$null=Resolve-DeploymentWinGet;')
            if ($entryPoint -lt 0) { throw 'Generated batch resolver entry point was not found.' }
            return $resolver.Substring(0, $entryPoint)
        }
        $script:generatedBatchResolver = Get-GeneratedBatchResolver

        function Invoke-GeneratedPowerShellMapping {
            param([Parameter(Mandatory)]$Case)
            $process = [pscustomobject]@{ ExitCode = $Case.ExitCode }
            $results = @{ Success = 0; Failed = 0; Skipped = 0 }
            $failedApps = @()
            $app = [pscustomobject]@{ Name = $Case.Name; PackageId = $Case.PackageId }
            function Write-DeployLog {}
            . ([scriptblock]::Create($script:generatedPowerShellMappingSwitch))
            $outcome = if ($results.Success -eq 1) { 'Success' } elseif ($results.Skipped -eq 1) { 'Skipped' } else { 'Failed' }
            return [pscustomobject]@{
                Outcome = $outcome
                PackageId = $Case.PackageId
                FailedPackageIds = @($failedApps | ForEach-Object { $_.PackageId })
            }
        }

        function New-GeneratedBatchMappingHarness {
            param([Parameter(Mandatory)][object[]]$Cases)
            $start = $script:generatedBatch.IndexOf(":handle_result`r`n")
            $end = $script:generatedBatch.IndexOf("`r`n:log`r`n", $start)
            if ($start -lt 0 -or $end -lt $start) { throw 'Generated batch result handler was not found.' }
            $handler = $script:generatedBatch.Substring($start, $end - $start)
            $calls = foreach ($case in $Cases) {
                "call :handle_result `"$($case.Name)`" `"$($case.PackageId)`" $($case.ExitCode)"
            }
            $lines = @(
                '@echo off'
                'setlocal enabledelayedexpansion'
                'set "_success=0"'
                'set "_skipped=0"'
                'set "_failed=0"'
                'set "_failedlist="'
                'goto :run'
                ':log'
                'echo %~1'
                'goto :eof'
                $handler
                ':run'
            )
            $lines += $calls
            $lines += @('echo RESULT:!_success!,!_skipped!,!_failed!,!_failedlist!', 'endlocal & exit /b 0')
            return ($lines -join "`r`n")
        }

        function Invoke-GeneratedBatchExtract {
            param([Parameter(Mandatory)][string]$Content)
            $file = Join-Path $script:root ('extract-' + [guid]::NewGuid().ToString('N') + '.bat')
            Write-TextFileNoBom -Path $file -Content $Content
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = $env:ComSpec
            $psi.Arguments = '/c "' + $file + '"'
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $process = [System.Diagnostics.Process]::Start($psi)
            $stdout = $process.StandardOutput.ReadToEndAsync()
            $stderr = $process.StandardError.ReadToEndAsync()
            try {
                if (-not $process.WaitForExit(10000)) {
                    Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                    throw 'Extracted generated batch logic did not finish within 10 seconds.'
                }
                [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($stdout, $stderr), 2000)
                return [pscustomobject]@{ ExitCode = $process.ExitCode; Output = $stdout.Result; Error = $stderr.Result }
            }
            finally { $process.Dispose() }
        }

        function Test-GeneratedResolverRejectsPathFake {
            param([ValidateSet('ps1','bat')][string]$Format)
            $oldPath = $env:PATH
            $oldLocalAppData = $env:LOCALAPPDATA
            try {
                $env:PATH = "$($script:fakeDir);$oldPath"
                $env:LOCALAPPDATA = $script:emptyLocalAppData
                $Script:WinGetPath = $null
                $resolver = if ($Format -eq 'ps1') {
                    Get-GeneratedPowerShellFunctionScript -Content $script:generatedPowerShell -Names @(
                        'Get-DeploymentMachineProgramFilesRoot','Test-DeploymentElevation','Test-DeploymentWinGetCandidate',
                        'Get-DeploymentWinGetVersionWithTimeout','Resolve-DeploymentWinGet'
                    )
                } else {
                    $script:generatedBatchResolver
                }
                . ([scriptblock]::Create($resolver))
                function Get-DeploymentMachineProgramFilesRoot { return $script:emptyProgramFiles }
                function Test-DeploymentElevation { return $false }

                $resolved = if ($Format -eq 'ps1') { Resolve-DeploymentWinGet -TimeoutSeconds 1 } else { Resolve-DeploymentWinGet }
                return [pscustomobject]@{
                    Resolved = $resolved
                    SelectedPath = $Script:WinGetPath
                    PathCommand = (Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
                }
            }
            finally {
                $env:PATH = $oldPath
                $env:LOCALAPPDATA = $oldLocalAppData
            }
        }
    }

    AfterAll {
        $env:PATH = $script:savedPath
        $env:LOCALAPPDATA = $script:savedLocalAppData
        if ($null -eq $script:savedHangPid) { Remove-Item Env:\WGAM_TEST_HANG_PID -ErrorAction SilentlyContinue } else { $env:WGAM_TEST_HANG_PID = $script:savedHangPid }
        if ($script:root -and (Test-Path -LiteralPath $script:root)) { [System.IO.Directory]::Delete($script:root, $true) }
    }

    Context 'package ids with a plus sign (Notepad++.Notepad++)' {
        It 'are accepted by every exporter' {
            $plus = @([ApplicationInfo]::new('Notepad++', 'Notepad++.Notepad++'))
            { New-DeploymentScriptContent -Applications $plus -ListName 'x' } | Should -Not -Throw
            { New-DeploymentBatchContent -Applications $plus -ListName 'x' } | Should -Not -Throw
            { New-SimpleCommandsContent -Applications $plus -Format 'PowerShell' } | Should -Not -Throw
            { New-SimpleCommandsContent -Applications $plus -Format 'Batch' } | Should -Not -Throw
        }

        It 'still reject ids that could break out of the generated script' -ForEach @(
            @{ Id = 'Git.Git & del' }
            @{ Id = 'Git.Git;calc' }
            @{ Id = 'Git.Git"x' }
        ) {
            $bad = @([ApplicationInfo]::new('Bad', $Id))
            { New-DeploymentScriptContent -Applications $bad -ListName 'x' } | Should -Throw
            { New-DeploymentBatchContent -Applications $bad -ListName 'x' } | Should -Throw
            { New-SimpleCommandsContent -Applications $bad -Format 'PowerShell' } | Should -Throw
            { New-SimpleCommandsContent -Applications $bad -Format 'Batch' } | Should -Throw
        }
    }

    Context 'simple batch commands' {
        It 'runs every command even when one fails (no && chaining) and keeps each command on its own line' {
            $two = @([ApplicationInfo]::new('Git', 'Git.Git'), [ApplicationInfo]::new('7-Zip', '7zip.7zip'))
            $content = New-SimpleCommandsContent -Applications $two -Format 'Batch'
            $content | Should -Not -Match '&&'
            @($content -split "`r?`n" | Where-Object { $_ -match '^winget install' }).Count | Should -Be 2
        }

        It 'ignores a 9000-character display name and keeps maximal install lines at or below 6000 characters' {
            $app = [ApplicationInfo]::new('A' * 9000, 'A.' * 128)
            $app.DesiredVersion = '1.' * 64
            $app.Source = 's' * 128

            $content = New-SimpleCommandsContent -Applications @($app) -Format 'Batch'
            $lines = @($content -split '\r?\n')

            ($lines | Measure-Object -Property Length -Maximum).Maximum | Should -BeLessOrEqual 6000
            @($lines | Where-Object { $_ -match '^winget install' }).Count | Should -Be 1
            $content.Contains('A' * 9000) | Should -BeFalse
        }
    }

    Context 'trusted WinGet resolver contract' {
        It 'rejects an unsigned arbitrary PATH winget through the generated <Format> resolver' -ForEach @(
            @{ Format = 'ps1' }
            @{ Format = 'bat' }
        ) {
            $result = Test-GeneratedResolverRejectsPathFake -Format $Format

            $result.PathCommand | Should -Be $script:fakeWinget
            $result.Resolved | Should -BeNullOrEmpty
            $result.SelectedPath | Should -BeNullOrEmpty
        }
    }

    Context 'generated PowerShell exit-code mapping' {
        It 'maps the real winget exit codes to two successes, two skips and two named failures' {
            $mapped = @($script:exitCases | ForEach-Object { Invoke-GeneratedPowerShellMapping -Case $_ })

            @($mapped | Where-Object Outcome -eq 'Success').Count | Should -Be 2
            @($mapped | Where-Object Outcome -eq 'Skipped').Count | Should -Be 2
            @($mapped | Where-Object Outcome -eq 'Failed').Count | Should -Be 2
            ($mapped | Where-Object Outcome -eq 'Failed').PackageId -join ',' | Should -Be 'Gamma.Three,Delta.Four'
        }

        It 'treats INSTALL_ALREADY_INSTALLED as skipped' {
            $case = [pscustomobject]@{ Name = 'Zeta'; PackageId = 'Zeta.Six'; ExitCode = -1978334963 }

            (Invoke-GeneratedPowerShellMapping -Case $case).Outcome | Should -Be 'Skipped'
        }
    }

    Context 'generated batch exit-code mapping' {
        It 'maps the real winget exit codes to two successes, two skips and two named failures' {
            $run = Invoke-GeneratedBatchExtract -Content (New-GeneratedBatchMappingHarness -Cases $script:exitCases)

            $run.ExitCode | Should -Be 0
            $run.Error | Should -BeNullOrEmpty
            $run.Output | Should -Match 'RESULT:2,2,2, Gamma\.Three Delta\.Four'
        }

        It 'treats INSTALL_ALREADY_INSTALLED as skipped' {
            $case = [pscustomobject]@{ Name = 'Zeta'; PackageId = 'Zeta.Six'; ExitCode = -1978334963 }
            $run = Invoke-GeneratedBatchExtract -Content (New-GeneratedBatchMappingHarness -Cases @($case))

            $run.ExitCode | Should -Be 0
            $run.Output | Should -Match 'RESULT:0,1,0,'
        }
    }

    Context 'generated PowerShell timeout cleanup' {
        It 'kills a harmless child when Stop-DeploymentProcessTree is called in-process' {
            $functions = Get-GeneratedPowerShellFunctionScript -Content $script:generatedPowerShell -Names @('Stop-DeploymentProcessTree')
            . ([scriptblock]::Create($functions))
            function Write-DeployLog {}
            $child = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 30') -PassThru -WindowStyle Hidden
            try {
                $child.HasExited | Should -BeFalse

                Stop-DeploymentProcessTree -Process $child

                $child.WaitForExit(5000) | Should -BeTrue
                $child.HasExited | Should -BeTrue
            }
            finally {
                if (-not $child.HasExited) { Stop-Process -Id $child.Id -Force -ErrorAction SilentlyContinue }
                $child.Dispose()
            }
        }
    }

    Context 'generated PowerShell readiness probe' {
        It 'bounds a hanging fake executable when Get-DeploymentWinGetVersionWithTimeout is called directly' {
            $functions = Get-GeneratedPowerShellFunctionScript -Content $script:generatedPowerShell -Names @('Get-DeploymentWinGetVersionWithTimeout')
            . ([scriptblock]::Create($functions))
            $pidPath = Join-Path $script:root ('hanging-' + [guid]::NewGuid().ToString('N') + '.pid')
            $oldPidPath = $env:WGAM_TEST_HANG_PID
            $childId = $null
            try {
                $env:WGAM_TEST_HANG_PID = $pidPath
                $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

                $version = Get-DeploymentWinGetVersionWithTimeout -FilePath $script:hangingWinget -TimeoutSeconds 1

                $stopwatch.Stop()
                $version | Should -BeNullOrEmpty
                $stopwatch.Elapsed.TotalSeconds | Should -BeLessThan 5
                Test-Path -LiteralPath $pidPath -PathType Leaf | Should -BeTrue
                $childId = [int][System.IO.File]::ReadAllText($pidPath)
                Get-Process -Id $childId -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
            }
            finally {
                if ($null -eq $oldPidPath) { Remove-Item Env:\WGAM_TEST_HANG_PID -ErrorAction SilentlyContinue } else { $env:WGAM_TEST_HANG_PID = $oldPidPath }
                if ($childId) { Stop-Process -Id $childId -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}
