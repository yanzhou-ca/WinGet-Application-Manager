Describe 'Get-RefreshWatchdogSeconds' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','UI/Presenters.ps1','UI/Handlers/BackgroundRefresh.ps1')) {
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

    It 'unregisters and removes a timed-out refresh job while resetting UI state' {
        $job = Start-Job { Start-Sleep -Seconds 30 }
        try {
            Register-UiBackgroundJob -Job $job -Name 'WatchdogTest'
            $Script:State.RefreshInProgress = $true
            Mock Hide-Progress {}

            Complete-RefreshBackgroundJob -Job $job -ShowProgressIndicator

            $Script:State.ActiveJobs.ContainsKey($job.Id) | Should -BeFalse
            Get-Job -Id $job.Id -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
            $Script:State.RefreshInProgress | Should -BeFalse
            Should -Invoke Hide-Progress -Times 1 -Exactly
        }
        finally {
            Unregister-UiBackgroundJob -Job $job
            Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            $Script:State.RefreshInProgress = $false
        }
    }
}
