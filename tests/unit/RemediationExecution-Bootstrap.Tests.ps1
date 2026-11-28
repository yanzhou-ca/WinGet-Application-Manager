Describe 'RemediationExecution console runtime cleanup' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        $script:TempAppData = Use-TempAppData
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1', 'Core/IncrementalState.ps1', 'Bootstrap/Bootstrap.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $script:SavedUiMode = $UIMode
        $UIMode = 'Console'
        if (-not (Get-Command -Name Save-ApplicationState -ErrorAction SilentlyContinue)) {
            function Save-ApplicationState { param([switch]$Force) }
        }
    }
    AfterAll {
        $UIMode = $script:SavedUiMode
        $Script:IncrementalStateManager = $null
        $Script:StateSaveTimer = $null
        Restore-TempAppData
        if ($script:TempAppData -and (Test-Path -LiteralPath $script:TempAppData)) {
            Remove-Item -LiteralPath $script:TempAppData -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    BeforeEach {
        Mock Complete-OperationContext {}
        Mock Save-ApplicationState {}
        Mock Export-OperationalKpiSnapshot {}
        Mock Close-Observability {}
    }

    It 'stops the incremental manager and resets refresh state in a console host without WPF cleanup' {
        $manager = [IncrementalStateManager]::new($Script:State)
        $timer = [System.Timers.Timer]::new()
        $manager.AutoSaveTimer = $timer
        $Script:IncrementalStateManager = $manager
        $Script:State.RefreshInProgress = $true

        Complete-ApplicationRuntime -Success:$true

        $manager.AutoSaveTimer | Should -BeNullOrEmpty
        $Script:IncrementalStateManager | Should -BeNullOrEmpty
        $Script:State.RefreshInProgress | Should -BeFalse
    }

    It 'still clears the manager and refresh flag when manager cleanup throws' {
        $Script:IncrementalStateManager = [PSCustomObject]@{
            StopAutoSave = { throw 'cleanup failed' }
        }
        $Script:State.RefreshInProgress = $true

        { Complete-ApplicationRuntime -Success:$true } | Should -Not -Throw

        $Script:IncrementalStateManager | Should -BeNullOrEmpty
        $Script:State.RefreshInProgress | Should -BeFalse
    }
}
