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
}
