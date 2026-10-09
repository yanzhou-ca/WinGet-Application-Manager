Describe 'State store never destroys a state file it could not read' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/StateStore.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }
    BeforeEach {
        $script:tmp = Use-TempAppData
        $script:statePath = Get-StateStorePath
        Mock Write-LogMessage {}
    }
    AfterEach { Restore-TempAppData; if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) } }

    It 'keeps a copy of a state file written by a NEWER schema before the shutdown save replaces it' {
        $newer = '{ "SchemaVersion": 99, "Applications": { "Git.Git": { "PackageId": "Git.Git", "Name": "Git" } }, "FutureOnlyField": "keep me" }'
        [System.IO.File]::WriteAllText($script:statePath, $newer, (New-Object System.Text.UTF8Encoding $false))

        Restore-ApplicationState                       # refuses: schema is newer than this build supports
        Save-ApplicationState -Force                   # what Complete-ApplicationRuntime does on shutdown

        $kept = @(Get-ChildItem -LiteralPath (Split-Path $script:statePath) -Filter 'state.json.unreadable-*')
        $kept.Count | Should -Be 1
        [System.IO.File]::ReadAllText($kept[0].FullName) | Should -Be $newer
        ([System.IO.File]::ReadAllText($script:statePath) | ConvertFrom-Json).SchemaVersion | Should -Be 2
    }

    It 'keeps a copy of a corrupt state file as well' {
        $corrupt = '{ "SchemaVersion": 2, "Applications": { broken'
        [System.IO.File]::WriteAllText($script:statePath, $corrupt, (New-Object System.Text.UTF8Encoding $false))

        Restore-ApplicationState
        Save-ApplicationState -Force

        $kept = @(Get-ChildItem -LiteralPath (Split-Path $script:statePath) -Filter 'state.json.unreadable-*')
        $kept.Count | Should -Be 1
        [System.IO.File]::ReadAllText($kept[0].FullName) | Should -Be $corrupt
    }

    It 'does not pile up copies when the same unreadable file is seen again' {
        [System.IO.File]::WriteAllText($script:statePath, '{ "SchemaVersion": 99 }', (New-Object System.Text.UTF8Encoding $false))
        Restore-ApplicationState
        Restore-ApplicationState
        @(Get-ChildItem -LiteralPath (Split-Path $script:statePath) -Filter 'state.json.unreadable-*').Count | Should -Be 1
    }

    It 'keeps the previous good state as state.json.bak when it saves a new one' {
        Save-ApplicationState -Force
        $first = [System.IO.File]::ReadAllText($script:statePath)
        Start-Sleep -Milliseconds 20
        Save-ApplicationState -Force
        $second = [System.IO.File]::ReadAllText($script:statePath)

        $second | Should -Not -Be $first
        [System.IO.File]::ReadAllText($script:statePath + '.bak') | Should -Be $first
    }

    It 'does not replace a good .bak with a corrupt state file' {
        Save-ApplicationState -Force
        $good = [System.IO.File]::ReadAllText($script:statePath)
        Save-ApplicationState -Force                       # .bak now holds $good-or-newer valid state
        $validBak = [System.IO.File]::ReadAllText($script:statePath + '.bak')
        [System.IO.File]::WriteAllText($script:statePath, '{ garbage', (New-Object System.Text.UTF8Encoding $false))

        Save-ApplicationState -Force

        [System.IO.File]::ReadAllText($script:statePath + '.bak') | Should -Be $validBak
    }

    It 'a forced (shutdown) save waits for a save that is already running instead of silently doing nothing' {
        $holder = [powershell]::Create()
        [void]$holder.AddScript({
            param($mutex)
            [void]$mutex.WaitOne()
            Start-Sleep -Milliseconds 1500
            $mutex.ReleaseMutex()
        }).AddArgument($Script:StateSaveMutex)
        $pending = $holder.BeginInvoke()
        try {
            Start-Sleep -Milliseconds 400                  # let the other thread take the mutex
            Test-Path -LiteralPath $script:statePath | Should -BeFalse

            Save-ApplicationState -Force

            Test-Path -LiteralPath $script:statePath | Should -BeTrue
        }
        finally {
            $null = $holder.EndInvoke($pending)
            $holder.Dispose()
        }
    }
}
