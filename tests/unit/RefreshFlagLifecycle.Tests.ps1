Describe 'RefreshInProgress session lifecycle' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        $script:TempAppData = Use-TempAppData
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1',
                'Core/Config.ps1', 'Core/IncrementalState.ps1', 'Core/CacheOptimizer.ps1', 'Core/Monitoring.ps1',
                'Infra/Parser.ps1', 'Infra/WinGet.ps1', 'Infra/CacheManager.ps1', 'Infra/StateStore.ps1',
                'Infra/DependencyResolver.ps1', 'Infra/RepairEngine.ps1', 'App/Services.ps1', 'App/Database.ps1',
                'App/Security.ps1', 'Infra/Persistence.ps1', 'Infra/Reporting.ps1', 'Console/Mode.ps1',
                'Bootstrap/Bootstrap.ps1', 'Bootstrap/EntryPoints.ps1', 'UI/Resources.ps1',
                'UI/Presenters.ps1', 'UI/Components.ps1', 'UI/Handlers.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    AfterAll {
        # Initialize-ApplicationRuntime started observability against the temp folder deleted below; the
        # state object is a process-lifetime singleton, so later test files would keep writing events there
        # ("Failed to emit observability event: Could not find a part of the path").
        $Script:State.Observability.Initialized = $false
        $Script:State.Observability.EventLogPath = $null
        $Script:State.Observability.SummaryPath = $null
        Restore-TempAppData
        if ($script:TempAppData -and (Test-Path $script:TempAppData)) {
            Remove-Item -LiteralPath $script:TempAppData -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    AfterEach {
        $Script:State.RefreshInProgress = $false
    }

    # ApplicationState is a process-lifetime singleton ([ApplicationState]::Instance), so
    # RefreshInProgress survives from one Start-ApplicationManager call to the next within the
    # same PowerShell session. If a session ends while a refresh is in flight -- the user closes
    # the window during the startup refresh, or a UI exception aborts the poll timer's tick --
    # the flag stays $true. Every later launch then short-circuits at the guard in
    # Start-ApplicationDatabaseBackgroundRefresh, logs "Refresh already in progress." and starts
    # no job, so nothing is ever left to clear the flag: the app is wedged until the process dies.

    It 'clears a stale RefreshInProgress flag when a new session starts' {
        $Script:State.RefreshInProgress = $true

        $null = Initialize-ApplicationRuntime

        $Script:State.RefreshInProgress | Should -BeFalse -Because 'no refresh can be in flight before the session has a window'
    }

    It 'clears RefreshInProgress when the session tears down' {
        $Script:State.RefreshInProgress = $true

        Complete-ApplicationRuntime -Success:$true

        $Script:State.RefreshInProgress | Should -BeFalse -Because 'the dispatcher is gone, so the poll timer can no longer reset the flag'
    }

    It 'lets a refresh start again after a session ended mid-refresh' {
        # End-to-end shape of the reported bug: session 1 leaves the flag set, session 2 must
        # still be able to reach past the guard.
        $Script:State.RefreshInProgress = $true
        Complete-ApplicationRuntime -Success:$true
        $null = Initialize-ApplicationRuntime

        $Script:State.RefreshInProgress | Should -BeFalse

        # The guard is the only thing that returned $false without doing any work.
        Mock Start-Job { throw 'refresh reached the job-start step' }
        { Start-ApplicationDatabaseBackgroundRefresh } | Should -Not -Throw
        $Script:State.RefreshInProgress | Should -BeFalse -Because 'the catch block resets the flag when start-up fails'
    }
}
