Describe 'Get-RefreshWatchdogSeconds' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','UI/Handlers/BackgroundRefresh.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TIMEOUT_WINGETLIST -ErrorAction SilentlyContinue }

    It 'lets a refresh run at least as long as the two winget list queries it performs may take' {
        # The refresh job runs `winget list` and `winget list --upgrade-available`, each allowed the
        # configured WinGetList timeout; a fixed 120 s watchdog aborted every slow-but-healthy refresh.
        $listTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetList'
        (Get-RefreshWatchdogSeconds) | Should -BeGreaterOrEqual (2 * $listTimeout)
    }

    It 'follows the WINGETAPP_TIMEOUT_WINGETLIST override' {
        $env:WINGETAPP_TIMEOUT_WINGETLIST = '1000'
        try { (Get-RefreshWatchdogSeconds) | Should -BeGreaterOrEqual 2000 }
        finally { Remove-Item Env:\WINGETAPP_TIMEOUT_WINGETLIST -ErrorAction SilentlyContinue }
    }

    It 'never drops below the old 120 s floor, even for a tiny configured timeout' {
        $env:WINGETAPP_TIMEOUT_WINGETLIST = '5'
        try { (Get-RefreshWatchdogSeconds) | Should -BeGreaterOrEqual 120 }
        finally { Remove-Item Env:\WINGETAPP_TIMEOUT_WINGETLIST -ErrorAction SilentlyContinue }
    }
}
