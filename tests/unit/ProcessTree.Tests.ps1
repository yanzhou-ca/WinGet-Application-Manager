Describe 'Stop-ProcessTree (C4)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'terminates a long-running child process without throwing on this runtime' {
        $p = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c','ping -n 30 127.0.0.1 >NUL' -PassThru -WindowStyle Hidden
        try {
            { Stop-ProcessTree -Process $p } | Should -Not -Throw
            $p.WaitForExit(5000) | Should -Be $true
            $p.HasExited | Should -Be $true
        }
        finally {
            if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit(2000) }
        }
    }

    It 'does not throw when the process has already exited' {
        $p = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c','exit 0' -PassThru -WindowStyle Hidden
        $p.WaitForExit(5000) | Out-Null
        { Stop-ProcessTree -Process $p } | Should -Not -Throw
    }

    It 'terminates descendant processes as well as the root process' {
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-tree-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($root)
        $parentScript = Join-Path $root 'parent.ps1'
        $childPidPath = Join-Path $root 'child.pid'
        $parentCode = @'
param([string]$ChildPidPath)
$child = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c','ping -n 30 127.0.0.1','>NUL' -PassThru -WindowStyle Hidden
[System.IO.File]::WriteAllText($ChildPidPath, [string]$child.Id)
Wait-Process -Id $child.Id
'@
        Set-Content -LiteralPath $parentScript -Value $parentCode -Encoding ASCII
        $parent = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',$parentScript,'-ChildPidPath',$childPidPath) -PassThru -WindowStyle Hidden
        $childId = $null
        try {
            $deadline = [datetime]::UtcNow.AddSeconds(5)
            while (-not (Test-Path -LiteralPath $childPidPath) -and [datetime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 50 }
            Test-Path -LiteralPath $childPidPath | Should -BeTrue
            $childId = [int][System.IO.File]::ReadAllText($childPidPath)

            Stop-ProcessTree -Process $parent

            $parent.WaitForExit(5000) | Should -BeTrue
            $deadline = [datetime]::UtcNow.AddSeconds(5)
            while ((Get-Process -Id $childId -ErrorAction SilentlyContinue) -and [datetime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 50 }
            Get-Process -Id $childId -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        }
        finally {
            if ($childId) { Stop-Process -Id $childId -Force -ErrorAction SilentlyContinue }
            if (-not $parent.HasExited) { $parent.Kill() }
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'returns promptly when a descendant keeps redirected output pipes open' {
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-async-pipe-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($root)
        $childPidPath = Join-Path $root 'child.pid'
        $cmdPath = Join-Path $root 'spawn.cmd'
        $cmd = "@echo off`r`nstart `"wgam-async-child`" /b powershell.exe -NoProfile -Command `"Set-Content -LiteralPath '$childPidPath' `$PID; Start-Sleep -Seconds 12`"`r`nexit /b 0`r`n"
        [System.IO.File]::WriteAllText($cmdPath, $cmd)
        $childId = $null
        try {
            $job = Start-WinGetAsyncJob -WingetPath 'cmd.exe' -ArgumentString ('/d /c ""{0}""' -f $cmdPath) -TimeoutSeconds 1
            $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $result = Receive-WinGetAsyncJob -Job $job -TimeoutSeconds 3
            $stopwatch.Stop()

            $stopwatch.Elapsed.TotalSeconds | Should -BeLessThan 7
            $result.ExitCode | Should -Be 0
            if (Test-Path -LiteralPath $childPidPath) { $childId = [int][System.IO.File]::ReadAllText($childPidPath) }
        }
        finally {
            if ($childId) { Stop-Process -Id $childId -Force -ErrorAction SilentlyContinue }
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
