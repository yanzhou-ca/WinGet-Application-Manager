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
        $Script:State.AllApplications.Clear()
        $Script:State.PinRegistry.Clear()
        $Script:State.DeploymentHistory.Clear()
        $Script:State.OpenDocuments.Clear()
        $Script:State.UntitledCounter = 1
        $Script:State.GUI.MainTabControl = $null
        $Script:StateStoreBaseline = $null
        foreach ($domain in @('Applications','PinRegistry','DeploymentHistory','OpenDocuments')) {
            $Script:StateDirtyFlags[$domain] = $false
        }
        $Script:StateSaveForceTimeoutMs = 30000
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

    It 'merges newer disk-only applications during a stale forced save' {
        $base = [ApplicationInfo]::new('Base', 'Base.App')
        $Script:State.AllApplications.Clear()
        $Script:State.AllApplications[$base.PackageId] = $base
        Save-ApplicationState -Force

        $disk = [System.IO.File]::ReadAllText($script:statePath) | ConvertFrom-Json
        $disk.Applications | Add-Member -NotePropertyName 'Newer.App' -NotePropertyValue ([PSCustomObject]@{
            Name = 'Newer'; PackageId = 'Newer.App'; Source = 'winget'; IsInstalled = $true
        })
        [System.IO.File]::WriteAllText($script:statePath, ($disk | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding $false))

        $Script:State.AllApplications.Clear()
        $Script:State.AllApplications[$base.PackageId] = $base
        Save-ApplicationState -Force
        Save-ApplicationState -Force

        $saved = [System.IO.File]::ReadAllText($script:statePath) | ConvertFrom-Json
        $saved.Applications.PSObject.Properties.Name | Should -Contain 'Base.App'
        $saved.Applications.PSObject.Properties.Name | Should -Contain 'Newer.App'
    }

    It 'returns false and retains dirty flags when the state write fails' {
        $Script:StateDirtyFlags['Applications'] = $true
        Mock Write-StateTemporaryFile { throw 'Simulated disk full' }

        $result = Save-ApplicationState -Force -PassThru

        $result -is [bool] | Should -BeTrue
        $result | Should -BeFalse
        $Script:StateDirtyFlags['Applications'] | Should -BeTrue
    }

    It 'does not resurrect a pin deleted after the baseline was loaded' {
        $Script:State.PinRegistry['Delete.Me'] = '1.0'
        Save-ApplicationState -Force
        Remove-PinVersion -PackageId 'Delete.Me'
        Save-ApplicationState -Force

        $saved = [System.IO.File]::ReadAllText($script:statePath) | ConvertFrom-Json
        $saved.PinRegistry.PSObject.Properties.Name | Should -Not -Contain 'Delete.Me'
    }

    It 'keeps an externally deleted pin deleted across repeated stale saves' {
        $Script:State.PinRegistry['Remote.Delete'] = '1.0'
        Save-ApplicationState -Force
        $disk = [System.IO.File]::ReadAllText($script:statePath) | ConvertFrom-Json
        $disk.PinRegistry.PSObject.Properties.Remove('Remote.Delete')
        [System.IO.File]::WriteAllText($script:statePath, ($disk | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding $false))

        Save-ApplicationState -Force
        Save-ApplicationState -Force

        $saved = [System.IO.File]::ReadAllText($script:statePath) | ConvertFrom-Json
        $saved.PinRegistry.PSObject.Properties.Name | Should -Not -Contain 'Remote.Delete'
    }

    It 'does not resurrect an open document closed after the baseline was loaded' {
        $doc = [UserListDocument]::new()
        $doc.DisplayName = 'Close Me'
        $doc.FilePath = 'close-me.json'
        $Script:State.OpenDocuments.Add($doc)
        Save-ApplicationState -Force
        $Script:State.OpenDocuments.Remove($doc) | Out-Null
        $Script:StateDirtyFlags['OpenDocuments'] = $true
        Save-ApplicationState -Force

        $saved = [System.IO.File]::ReadAllText($script:statePath) | ConvertFrom-Json
        @($saved.OpenDocuments).Count | Should -Be 0
    }

    It 'reindexes documents after a baseline deletion before applying local updates' {
        $existing = @(
            [PSCustomObject]@{ FilePath = 'a.json'; DisplayName = 'A' },
            [PSCustomObject]@{ FilePath = 'b.json'; DisplayName = 'B' }
        )
        $baseline = @([PSCustomObject]@{ FilePath = 'a.json'; DisplayName = 'A' })
        $local = @([PSCustomObject]@{ FilePath = 'b.json'; DisplayName = 'B updated' })

        $merged = @(Merge-StateOpenDocumentSnapshots -Existing $existing -Baseline $baseline -Local $local)

        $merged.Count | Should -Be 1
        $merged[0].DisplayName | Should -Be 'B updated'
    }

    It 'preserves newer disk pin values when the local value is unchanged from baseline' {
        $baseline = [PSCustomObject]@{ 'A.Pkg' = '1.0' }
        $existing = [PSCustomObject]@{ 'A.Pkg' = '2.0' }
        $local = @{ 'A.Pkg' = '1.0' }

        $merged = Merge-StatePinRegistry -Existing $existing -Baseline $baseline -Local $local

        $merged['A.Pkg'] | Should -Be '2.0'
    }

    It 'preserves newer disk application snapshots when local data is unchanged' {
        $baseline = [PSCustomObject]@{ 'A.App' = [PSCustomObject]@{ CurrentVersion = '1.0' } }
        $existing = [PSCustomObject]@{ 'A.App' = [PSCustomObject]@{ CurrentVersion = '2.0' } }
        $local = @{ 'A.App' = [PSCustomObject]@{ CurrentVersion = '1.0' } }

        $merged = Merge-StateApplicationSnapshots -Existing $existing -Baseline $baseline -Local $local

        $merged['A.App'].CurrentVersion | Should -Be '2.0'
    }

    It 'merges deployment history into a flat array' {
        $existing = @([PSCustomObject]@{ TimestampUtc = '2026-01-01T00:00:00Z'; PackageId = 'A'; Operation = 'Install'; Success = $true })
        $local = @([PSCustomObject]@{ TimestampUtc = '2026-01-02T00:00:00Z'; PackageId = 'B'; Operation = 'Install'; Success = $true })

        $merged = @(Merge-StateDeploymentHistory -Existing $existing -Local $local)

        $merged.Count | Should -Be 2
        ($merged.PackageId -join ',') | Should -Be 'A,B'
    }

    It 'merges open documents into a flat array' {
        $existing = @([PSCustomObject]@{ FilePath = 'a.json'; DisplayName = 'A' })
        $local = @([PSCustomObject]@{ FilePath = 'b.json'; DisplayName = 'B' })

        $merged = @(Merge-StateOpenDocumentSnapshots -Existing $existing -Local $local)

        $merged.Count | Should -Be 2
        ($merged.DisplayName -join ',') | Should -Be 'A,B'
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
