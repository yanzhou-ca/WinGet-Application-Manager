Describe 'Remediation persistence state-store safety' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/StateStore.ps1','Infra/Persistence.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'

        function New-ListDocumentTab {
            param($Document)
            $tab = [pscustomobject]@{ Tag = $Document }
            $Document.TabItem = $tab
            return $tab
        }
        function Update-AllUIElements { }

        function Reset-RemediationState {
            $Script:State.AllApplications.Clear()
            $Script:State.PinRegistry.Clear()
            $Script:State.DeploymentHistory.Clear()
            $Script:State.OpenDocuments.Clear()
            $Script:State.UntitledCounter = 1
            $Script:StateStoreBaseline = $null
            foreach ($domain in @('Applications','PinRegistry','DeploymentHistory','OpenDocuments')) {
                $Script:StateDirtyFlags[$domain] = $false
            }
        }

        function Get-RemediationUnreadableCopies {
            param([string]$StatePath)
            return @(Get-ChildItem -LiteralPath (Split-Path -Path $StatePath -Parent) -Filter 'state.json.unreadable-*' -File)
        }
    }

    BeforeEach {
        $script:tmp = Use-TempAppData
        $script:statePath = Get-StateStorePath
        Reset-RemediationState
        $Script:StateSaveForceTimeoutMs = 30000
        Mock Write-LogMessage {}
    }

    AfterEach {
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) {
            [System.IO.Directory]::Delete($script:tmp, $true)
        }
    }

    It 'makes a locked backup fail terminally instead of treating the state as backed up' {
        Save-ApplicationState -Force
        Save-ApplicationState -Force
        $original = [System.IO.File]::ReadAllText($script:statePath)
        $backupPath = $script:statePath + '.bak'
        $locked = [System.IO.File]::Open($backupPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            { Backup-StateFileBeforeOverwrite -StatePath $script:statePath } | Should -Throw
        }
        finally {
            $locked.Dispose()
        }
        [System.IO.File]::ReadAllText($script:statePath) | Should -Be $original
    }

    It 'returns failure and leaves live state unchanged when the backup is locked' {
        Save-ApplicationState -Force
        Save-ApplicationState -Force
        $original = [System.IO.File]::ReadAllText($script:statePath)
        $Script:State.AllApplications['New.App'] = [ApplicationInfo]::new('New', 'New.App')
        $Script:StateDirtyFlags['Applications'] = $true
        $locked = [System.IO.File]::Open($script:statePath + '.bak', [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            (Save-ApplicationState -Force -PassThru) | Should -BeFalse
        }
        finally {
            $locked.Dispose()
        }
        [System.IO.File]::ReadAllText($script:statePath) | Should -Be $original
        $Script:StateDirtyFlags['Applications'] | Should -BeTrue
    }

    It 'refuses a dirty-domain-only save and preserves every unreadable byte for <Case>' -ForEach @(
        @{ Case = 'malformed JSON'; Content = '{ "SchemaVersion": 2, "Applications": { broken' }
        @{ Case = 'an empty file'; Content = '' }
        @{ Case = 'an invalid domain shape'; Content = '{"SchemaVersion":2,"Applications":[],"PinRegistry":{"Keep.Me":"1.0"},"DeploymentHistory":[],"OpenDocuments":[]}' }
    ) {
        [System.IO.File]::WriteAllText($script:statePath, $Content, (New-Object System.Text.UTF8Encoding $false))
        $Script:State.PinRegistry['Local.Me'] = '2.0'
        $Script:StateDirtyFlags['PinRegistry'] = $true

        (Save-ApplicationState -PassThru) | Should -BeFalse

        [System.IO.File]::ReadAllText($script:statePath) | Should -Be $Content
        $copies = @(Get-RemediationUnreadableCopies -StatePath $script:statePath)
        $copies.Count | Should -Be 1
        [System.IO.File]::ReadAllText($copies[0].FullName) | Should -Be $Content
        $Script:StateDirtyFlags['PinRegistry'] | Should -BeTrue
        $Script:StateDirtyFlags['Applications'] | Should -BeFalse
        $Script:StateDirtyFlags['DeploymentHistory'] | Should -BeFalse
        $Script:StateDirtyFlags['OpenDocuments'] | Should -BeFalse
    }

    It 'replaces a backup hard link without overwriting its external target' {
        Save-ApplicationState -Force
        $original = [System.IO.File]::ReadAllText($script:statePath)
        $sentinel = Join-Path $script:tmp 'state-backup-sentinel.bin'
        [System.IO.File]::WriteAllText($sentinel, 'backup sentinel')
        $null = New-Item -ItemType HardLink -Path ($script:statePath + '.bak') -Target $sentinel

        Backup-StateFileBeforeOverwrite -StatePath $script:statePath

        [System.IO.File]::ReadAllText($sentinel) | Should -Be 'backup sentinel'
        [System.IO.File]::ReadAllText($script:statePath + '.bak') | Should -Be $original
    }

    It 'verifies and replaces a planted unreadable-copy hard link without overwriting its target' {
        $content = '{"SchemaVersion":99,"Applications":{}}'
        [System.IO.File]::WriteAllText($script:statePath, $content, (New-Object System.Text.UTF8Encoding $false))
        $hash = (Get-FileHash -LiteralPath $script:statePath -Algorithm SHA256).Hash.Substring(0, 12)
        $preserved = $script:statePath + '.unreadable-' + $hash
        $sentinel = Join-Path $script:tmp 'unreadable-copy-sentinel.bin'
        [System.IO.File]::WriteAllText($sentinel, 'preserved sentinel')
        $null = New-Item -ItemType HardLink -Path $preserved -Target $sentinel

        Restore-ApplicationState

        [System.IO.File]::ReadAllText($sentinel) | Should -Be 'preserved sentinel'
        [System.IO.File]::ReadAllText($preserved) | Should -Be $content
        @(Get-RemediationUnreadableCopies -StatePath $script:statePath).Count | Should -Be 1
    }

    It 'does not overwrite an external file through a planted predictable temp hard link' {
        $sentinel = Join-Path $script:tmp 'external-sentinel.bin'
        [System.IO.File]::WriteAllText($sentinel, 'external sentinel')
        $predictableTemp = $script:statePath + ".$PID.tmp"
        $null = New-Item -ItemType HardLink -Path $predictableTemp -Target $sentinel

        (Save-ApplicationState -Force -PassThru) | Should -BeTrue

        [System.IO.File]::ReadAllText($sentinel) | Should -Be 'external sentinel'
        ([System.IO.File]::ReadAllText($script:statePath) | ConvertFrom-Json).SchemaVersion | Should -Be 2
    }

    It 'writes state as BOM-less UTF-8' {
        (Save-ApplicationState -Force -PassThru) | Should -BeTrue
        $bytes = [System.IO.File]::ReadAllBytes($script:statePath)
        ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
        ([System.Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json).SchemaVersion | Should -Be 2
    }

    It 'does not reopen the exclusive state staging path for UTF-8 writing' {
        $script:sentinel = Join-Path $script:tmp 'state-staging-sentinel.bin'
        [System.IO.File]::WriteAllText($script:sentinel, 'staging sentinel')
        $script:stagingPath = Join-Path $script:tmp 'exclusive-state.tmp'
        $script:reopenAttack = $null
        Mock New-StateTemporaryPath { return $script:stagingPath }
        Mock New-Object -ParameterFilter { $TypeName -eq 'System.Text.UTF8Encoding' } {
            param($TypeName, $ArgumentList)
            try {
                Remove-Item -LiteralPath $script:stagingPath -Force -ErrorAction Stop
                $null = New-Item -ItemType HardLink -Path $script:stagingPath -Target $script:sentinel
                $script:reopenAttack = 'succeeded'
            }
            catch { $script:reopenAttack = 'denied' }
            [System.Text.UTF8Encoding]::new([bool]$ArgumentList[0])
        }

        $tempPath = Write-StateTemporaryFile -StatePath $script:statePath -Content '{"SchemaVersion":2}'

        $script:reopenAttack | Should -Be 'denied'
        [System.IO.File]::ReadAllText($script:sentinel) | Should -Be 'staging sentinel'
        [System.IO.File]::ReadAllText($tempPath) | Should -Be '{"SchemaVersion":2}'
        Remove-Item -LiteralPath $tempPath -Force
    }

    It 'removes its temporary file when the final move fails' {
        Mock Move-Item { throw 'Simulated final move failure' } -ParameterFilter { $Destination -eq $script:statePath }

        (Save-ApplicationState -Force -PassThru) | Should -BeFalse

        @(Get-ChildItem -LiteralPath (Split-Path -Path $script:statePath -Parent) -Filter 'state.json.*.tmp' -File).Count | Should -Be 0
    }

    It 'rejects and preserves a state whose <Domain> domain has the wrong shape' -ForEach @(
        @{ Domain = 'Applications'; Value = 'not-a-map' }
        @{ Domain = 'Applications'; Value = @() }
        @{ Domain = 'PinRegistry'; Value = @() }
        @{ Domain = 'DeploymentHistory'; Value = [pscustomobject]@{} }
        @{ Domain = 'OpenDocuments'; Value = [pscustomobject]@{} }
        @{ Domain = 'OpenDocuments'; Value = 'not-an-array' }
    ) {
        $state = [ordered]@{
            SchemaVersion = 2
            Applications = @{}
            PinRegistry = @{}
            DeploymentHistory = @()
            OpenDocuments = @()
        }
        $state[$Domain] = $Value
        $content = $state | ConvertTo-Json -Depth 8 -Compress
        [System.IO.File]::WriteAllText($script:statePath, $content, (New-Object System.Text.UTF8Encoding $false))

        Restore-ApplicationState

        $Script:State.AllApplications.Count | Should -Be 0
        $copies = @(Get-RemediationUnreadableCopies -StatePath $script:statePath)
        $copies.Count | Should -Be 1
        [System.IO.File]::ReadAllText($copies[0].FullName) | Should -Be $content
    }

    It 'rejects and preserves an application snapshot that is not an object' {
        $content = '{"SchemaVersion":2,"Applications":{"Git.Git":"not-a-snapshot"},"PinRegistry":{},"DeploymentHistory":[],"OpenDocuments":[]}'
        [System.IO.File]::WriteAllText($script:statePath, $content, (New-Object System.Text.UTF8Encoding $false))

        Restore-ApplicationState

        $Script:State.AllApplications.Count | Should -Be 0
        $copies = @(Get-RemediationUnreadableCopies -StatePath $script:statePath)
        $copies.Count | Should -Be 1
        [System.IO.File]::ReadAllText($copies[0].FullName) | Should -Be $content
    }

    It 'rejects and preserves an invalid open document: <Case>' -ForEach @(
        @{ Case = 'scalar PackageIds'; Document = '{"FilePath":"list.json","PackageIds":"Git.Git"}' }
        @{ Case = 'map PackageIds'; Document = '{"FilePath":"list.json","PackageIds":{"Git.Git":true}}' }
        @{ Case = 'map Applications'; Document = '{"FilePath":"list.json","Applications":{"PackageId":"Git.Git"}}' }
        @{ Case = 'missing stable identity'; Document = '{"PackageIds":["Git.Git"]}' }
        @{ Case = 'blank stable identity'; Document = '{"FilePath":" ","DisplayName":"","PackageIds":[]}' }
    ) {
        $content = '{"SchemaVersion":2,"Applications":{},"PinRegistry":{},"DeploymentHistory":[],"OpenDocuments":[' + $Document + ']}'
        [System.IO.File]::WriteAllText($script:statePath, $content, (New-Object System.Text.UTF8Encoding $false))

        Restore-ApplicationState

        $Script:State.OpenDocuments.Count | Should -Be 0
        $copies = @(Get-RemediationUnreadableCopies -StatePath $script:statePath)
        $copies.Count | Should -Be 1
        [System.IO.File]::ReadAllText($copies[0].FullName) | Should -Be $content
    }

    It 'rejects a state larger than 10 MiB and preserves the exact oversized file' {
        $maxBytes = 10MB
        $prefix = [System.Text.Encoding]::UTF8.GetBytes('{"SchemaVersion":2,"Applications":{},"PinRegistry":{},"DeploymentHistory":[],"OpenDocuments":[]}')
        $stream = [System.IO.FileStream]::new($script:statePath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $stream.Write($prefix, 0, $prefix.Length)
            $stream.SetLength($maxBytes + 1)
        }
        finally { $stream.Dispose() }

        Restore-ApplicationState

        $copies = @(Get-RemediationUnreadableCopies -StatePath $script:statePath)
        $copies.Count | Should -Be 1
        $copies[0].Length | Should -Be ($maxBytes + 1)
        (Get-FileHash -LiteralPath $script:statePath -Algorithm SHA256).Hash | Should -Be (Get-FileHash -LiteralPath $copies[0].FullName -Algorithm SHA256).Hash
    }

    It 'throws on forced-save mutex timeout and retains dirty flags' {
        $acquired = [System.Threading.ManualResetEventSlim]::new($false)
        $release = [System.Threading.ManualResetEventSlim]::new($false)
        $holder = [powershell]::Create()
        [void]$holder.AddScript({
            param($mutex, $acquired, $release)
            [void]$mutex.WaitOne()
            $acquired.Set()
            $release.Wait()
            $mutex.ReleaseMutex()
        }).AddArgument($Script:StateSaveMutex).AddArgument($acquired).AddArgument($release)
        $pending = $holder.BeginInvoke()
        try {
            $acquired.Wait(2000) | Should -BeTrue
            $Script:StateSaveForceTimeoutMs = 100
            $Script:StateDirtyFlags['Applications'] = $true
            $watch = [System.Diagnostics.Stopwatch]::StartNew()

            { Save-ApplicationState -Force -PassThru } | Should -Throw '*timed out*'

            $watch.Stop()
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 2
            $Script:StateDirtyFlags['Applications'] | Should -BeTrue
        }
        finally {
            $release.Set()
            $null = $holder.EndInvoke($pending)
            $holder.Dispose()
            $release.Dispose()
            $acquired.Dispose()
        }
    }

    It 'keeps non-forced mutex acquisition non-blocking and retains dirty flags' {
        $acquired = [System.Threading.ManualResetEventSlim]::new($false)
        $release = [System.Threading.ManualResetEventSlim]::new($false)
        $holder = [powershell]::Create()
        [void]$holder.AddScript({
            param($mutex, $acquired, $release)
            [void]$mutex.WaitOne()
            $acquired.Set()
            $release.Wait()
            $mutex.ReleaseMutex()
        }).AddArgument($Script:StateSaveMutex).AddArgument($acquired).AddArgument($release)
        $pending = $holder.BeginInvoke()
        try {
            $acquired.Wait(2000) | Should -BeTrue
            $Script:StateDirtyFlags['Applications'] = $true
            $watch = [System.Diagnostics.Stopwatch]::StartNew()

            (Save-ApplicationState -PassThru) | Should -BeFalse

            $watch.Stop()
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 1
            $Script:StateDirtyFlags['Applications'] | Should -BeTrue
        }
        finally {
            $release.Set()
            $null = $holder.EndInvoke($pending)
            $holder.Dispose()
            $release.Dispose()
            $acquired.Dispose()
        }
    }

    It 'rejects keyless documents on repeated saves instead of growing duplicates' {
        $doc = [UserListDocument]::new()
        $doc.FilePath = ''
        $doc.DisplayName = ' '
        $app = [ApplicationInfo]::new('Git', 'Git.Git')
        $doc.Applications[$app.PackageId] = $app
        $Script:State.OpenDocuments.Add($doc)

        $results = @(
            Save-ApplicationState -Force -PassThru
            Save-ApplicationState -Force -PassThru
        )

        $results.Count | Should -Be 2
        $results[0] | Should -BeFalse
        $results[1] | Should -BeFalse
        $Script:StateDirtyFlags['OpenDocuments'] | Should -BeTrue
        if (Test-Path -LiteralPath $script:statePath -PathType Leaf) {
            $saved = [System.IO.File]::ReadAllText($script:statePath) | ConvertFrom-Json
            @($saved.OpenDocuments).Count | Should -BeLessThan 2
        }
    }

    It 'keeps one stable document after repeated saves' {
        $doc = [UserListDocument]::new()
        $doc.FilePath = Join-Path $script:tmp 'stable-list.json'
        $doc.DisplayName = 'Stable list'
        $app = [ApplicationInfo]::new('Git', 'Git.Git')
        $doc.Applications[$app.PackageId] = $app
        $Script:State.OpenDocuments.Add($doc)

        (Save-ApplicationState -Force -PassThru) | Should -BeTrue
        (Save-ApplicationState -Force -PassThru) | Should -BeTrue

        $saved = [System.IO.File]::ReadAllText($script:statePath) | ConvertFrom-Json
        @($saved.OpenDocuments).Count | Should -Be 1
        $saved.OpenDocuments[0].FilePath | Should -Be $doc.FilePath
    }

    It 'advances restored Untitled numbers so a new document survives the next state save' {
        $content = '{"SchemaVersion":2,"Applications":{},"PinRegistry":{},"DeploymentHistory":[],"OpenDocuments":[{"FilePath":"","DisplayName":"Untitled-1","IsModified":false,"Applications":[{"PackageId":"First.App","Name":"First"}]},{"FilePath":"","DisplayName":"Untitled-7","IsModified":false,"Applications":[{"PackageId":"Second.App","Name":"Second"}]}]}'
        [System.IO.File]::WriteAllText($script:statePath, $content, (New-Object System.Text.UTF8Encoding $false))
        $Script:State.GUI.MainTabControl = [pscustomobject]@{
            Items = [System.Collections.ArrayList]::new()
            SelectedItem = $null
        }

        Restore-ApplicationState

        $Script:State.UntitledCounter | Should -Be 8
        $third = [ApplicationInfo]::new('Third', 'Third.App')
        (New-MyApplicationsList -InitialApps @($third)) | Should -BeTrue
        $Script:State.OpenDocuments[2].DisplayName | Should -Be 'Untitled-8'
        (Save-ApplicationState -Force -PassThru) | Should -BeTrue

        Reset-RemediationState
        Restore-ApplicationState

        @($Script:State.OpenDocuments).Count | Should -Be 3
        ($Script:State.OpenDocuments.DisplayName -join ',') | Should -Be 'Untitled-1,Untitled-7,Untitled-8'
        ($Script:State.OpenDocuments[0].Applications.Keys -join ',') | Should -Be 'First.App'
        ($Script:State.OpenDocuments[1].Applications.Keys -join ',') | Should -Be 'Second.App'
        ($Script:State.OpenDocuments[2].Applications.Keys -join ',') | Should -Be 'Third.App'
    }

    It 'still restores a valid state with all four domains' {
        $content = '{"SchemaVersion":2,"Applications":{"Git.Git":{"PackageId":"Git.Git","Name":"Git","Source":"winget"}},"PinRegistry":{"Git.Git":"2.0"},"DeploymentHistory":[{"TimestampUtc":"2026-01-01T00:00:00Z","PackageId":"Git.Git","Operation":"Install","Success":true}],"OpenDocuments":[{"FilePath":"list.json","DisplayName":"List","IsModified":false,"Applications":[{"PackageId":"Git.Git","Name":"Git"}]}]}'
        [System.IO.File]::WriteAllText($script:statePath, $content, (New-Object System.Text.UTF8Encoding $false))

        Restore-ApplicationState

        $Script:State.AllApplications['Git.Git'].Name | Should -Be 'Git'
        $Script:State.PinRegistry['Git.Git'] | Should -Be '2.0'
        $Script:State.DeploymentHistory.Count | Should -Be 1
        $Script:State.OpenDocuments.Count | Should -Be 1
        @(Get-RemediationUnreadableCopies -StatePath $script:statePath).Count | Should -Be 0
    }
}
