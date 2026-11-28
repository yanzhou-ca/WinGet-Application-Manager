Describe 'Remediation persistence application-list files and validation' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Persistence.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        function Update-AllUIElements { }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData

        function New-RemediationListDocument {
            $app = [ApplicationInfo]::new('Git', 'Git.Git')
            $app.Source = 'winget'
            $app.DesiredVersion = '2.0'
            $doc = [UserListDocument]::new()
            $doc.DisplayName = 'List'
            $doc.Applications[$app.PackageId] = $app
            return $doc
        }
    }

    AfterEach {
        Get-ChildItem -LiteralPath $script:tmp -Filter '*.tmp' -File -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
        }
    }

    AfterAll {
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) {
            Get-ChildItem -LiteralPath $script:tmp -Directory -Force | Where-Object {
                $_.Attributes -band [System.IO.FileAttributes]::ReparsePoint
            } | ForEach-Object { [System.IO.Directory]::Delete($_.FullName) }
            [System.IO.Directory]::Delete($script:tmp, $true)
        }
    }

    BeforeEach {
        Mock Write-LogMessage {}
        $script:listPath = Join-Path $script:tmp ('list-' + [guid]::NewGuid().ToString('N') + '.json')
    }

    It 'saves an existing bracketed path literally and leaves no temporary file' {
        $script:listPath = Join-Path $script:tmp 'list [2026].json'
        $doc = New-RemediationListDocument

        (Save-MyApplicationsList -FilePath $script:listPath -Document $doc) | Should -BeTrue

        Test-Path -LiteralPath $script:listPath -PathType Leaf | Should -BeTrue
        ([System.IO.File]::ReadAllText($script:listPath) | ConvertFrom-Json).Applications[0].PackageId | Should -Be 'Git.Git'
        @(Get-ChildItem -LiteralPath $script:tmp -Filter '*.tmp' -File).Count | Should -Be 0
    }

    It 'revalidates the final bracketed path after appending json and leaves no temporary file' {
        $script:listPath = Join-Path $script:tmp 'list [2026]'
        $doc = New-RemediationListDocument

        (Save-MyApplicationsList -FilePath $script:listPath -Document $doc) | Should -BeTrue

        $finalPath = $script:listPath + '.json'
        $doc.FilePath | Should -Be $finalPath
        Test-Path -LiteralPath $finalPath -PathType Leaf | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:tmp -Filter '*.tmp' -File).Count | Should -Be 0
    }

    It 'rejects a junction at the final path created by extension appending' {
        $outside = Join-Path $script:tmp 'outside-final'
        [void][System.IO.Directory]::CreateDirectory($outside)
        $victim = Join-Path $outside 'victim.txt'
        [System.IO.File]::WriteAllText($victim, 'unchanged')
        $inputPath = Join-Path $script:tmp 'linked-list'
        $null = New-Item -ItemType Junction -Path ($inputPath + '.json') -Target $outside

        (Save-MyApplicationsList -FilePath $inputPath -Document (New-RemediationListDocument)) | Should -BeFalse

        [System.IO.File]::ReadAllText($victim) | Should -Be 'unchanged'
        @(Get-ChildItem -LiteralPath $outside -File).Count | Should -Be 1
    }

    It 'replaces a backup hard link without overwriting its external target' {
        $original = '{"SchemaVersion":"1.1","Applications":[{"Name":"Old","PackageId":"Old.App"}]}'
        [System.IO.File]::WriteAllText($script:listPath, $original, (New-Object System.Text.UTF8Encoding $false))
        $sentinel = Join-Path $script:tmp 'backup-sentinel.bin'
        [System.IO.File]::WriteAllText($sentinel, 'backup sentinel')
        $null = New-Item -ItemType HardLink -Path ($script:listPath + '.bak') -Target $sentinel

        (Save-MyApplicationsList -FilePath $script:listPath -Document (New-RemediationListDocument)) | Should -BeTrue

        [System.IO.File]::ReadAllText($sentinel) | Should -Be 'backup sentinel'
        [System.IO.File]::ReadAllText($script:listPath + '.bak') | Should -Be $original
        ([System.IO.File]::ReadAllText($script:listPath) | ConvertFrom-Json).Applications[0].PackageId | Should -Be 'Git.Git'
    }

    It 'denies a new writer while copying a list backup' {
        $prefix = '{"Applications":[{"PackageId":"Old.App"}]}'
        $original = $prefix + (' ' * (32MB - $prefix.Length))
        [System.IO.File]::WriteAllText($script:listPath, $original, (New-Object System.Text.UTF8Encoding $false))
        $backupPath = $script:listPath + '.bak'
        $backupTempPath = Join-Path $script:tmp 'writer-check.bak.tmp'
        [System.IO.File]::WriteAllText($backupPath, 'previous backup')
        $tempPathMock = { param([string]$DestinationPath) $backupTempPath }.GetNewClosure()
        Mock New-PersistenceTemporaryPath -MockWith $tempPathMock
        $ready = [System.Threading.ManualResetEventSlim]::new($false)
        $holder = [powershell]::Create()
        [void]$holder.AddScript({
            param([string]$SourcePath, [string]$TempPath, [System.Threading.ManualResetEventSlim]$Ready)
            $Ready.Set()
            $info = [System.IO.FileInfo]::new($TempPath)
            $deadline = [datetime]::UtcNow.AddSeconds(10)
            while ([datetime]::UtcNow -lt $deadline) {
                $info.Refresh()
                if ($info.Exists -and $info.Length -gt 65536) {
                    try {
                        $writer = [System.IO.FileStream]::new($SourcePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
                        $writer.Dispose()
                        return 'opened'
                    }
                    catch { return 'denied' }
                }
                [System.Threading.Thread]::Sleep(1)
            }
            return 'timed-out'
        }).AddArgument($script:listPath).AddArgument($backupTempPath).AddArgument($ready)
        $pending = $holder.BeginInvoke()
        try {
            $ready.Wait(2000) | Should -BeTrue
            Copy-PersistenceBackup -SourcePath $script:listPath -BackupPath $backupPath
            $holder.EndInvoke($pending) | Should -Be 'denied'
        }
        finally {
            $holder.Dispose()
            $ready.Dispose()
        }

        [System.IO.File]::ReadAllText($backupPath) | Should -Be $original
        @(Get-ChildItem -LiteralPath $script:tmp -Filter '*.tmp' -File).Count | Should -Be 0
    }

    It 'keeps the source delete-shareable but denies writers through atomic backup replacement' {
        $original = '{"Applications":[{"PackageId":"Old.App"}]}'
        $sourcePath = $script:listPath
        [System.IO.File]::WriteAllText($sourcePath, $original, (New-Object System.Text.UTF8Encoding $false))
        $backupPath = $sourcePath + '.bak'
        $backupTempPath = Join-Path $script:tmp 'replacement-gap.bak.tmp'
        [System.IO.File]::WriteAllText($backupPath, 'previous backup')
        $shareResults = @{}
        $tempPathMock = { return $backupTempPath }.GetNewClosure()
        Mock New-PersistenceTemporaryPath -MockWith $tempPathMock
        $moveMock = {
            try {
                $reader = [System.IO.FileStream]::new(
                    $sourcePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
                    ([System.IO.FileShare]::Read -bor [System.IO.FileShare]::Delete))
                $reader.Dispose()
                $shareResults.Delete = 'opened'
            }
            catch { $shareResults.Delete = 'denied' }
            try {
                $writer = [System.IO.FileStream]::new(
                    $sourcePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write,
                    [System.IO.FileShare]::ReadWrite)
                $writer.Dispose()
                $shareResults.Write = 'opened'
            }
            catch { $shareResults.Write = 'denied' }
            $replace = [System.IO.File].GetMethod('Replace', [System.Type[]]@([string], [string], [string]))
            $null = $replace.Invoke($null, [object[]]@([string]$backupTempPath, [string]$backupPath, $null))
        }.GetNewClosure()
        Mock Move-Item -MockWith $moveMock

        Copy-PersistenceBackup -SourcePath $sourcePath -BackupPath $backupPath

        $shareResults.Delete | Should -Be 'opened'
        $shareResults.Write | Should -Be 'denied'
        [System.IO.File]::ReadAllText($backupPath) | Should -Be $original
        $writer = [System.IO.FileStream]::new(
            $sourcePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::ReadWrite)
        $writer.Dispose()
        @(Get-ChildItem -LiteralPath $script:tmp -Filter '*.tmp' -File).Count | Should -Be 0
    }

    It 'denies a same-length concurrent source modification during a list save' {
        $prefix = '{"Applications":[{"PackageId":"Old.App"}]}'
        $replacementPrefix = '{"Applications":[{"PackageId":"New.App"}]}'
        $original = $prefix + (' ' * (32MB - $prefix.Length))
        [System.IO.File]::WriteAllText($script:listPath, $original, (New-Object System.Text.UTF8Encoding $false))
        $backupPath = $script:listPath + '.bak'
        $backupTempPath = Join-Path $script:tmp 'mutation-check.bak.tmp'
        [System.IO.File]::WriteAllText($backupPath, 'previous backup')
        $realPersistenceTempPath = (Get-Command New-PersistenceTemporaryPath).ScriptBlock
        $tempPathMock = {
            param([string]$DestinationPath)
            if ($DestinationPath -eq $backupPath) { return $backupTempPath }
            & $realPersistenceTempPath -DestinationPath $DestinationPath
        }.GetNewClosure()
        Mock New-PersistenceTemporaryPath -MockWith $tempPathMock
        $ready = [System.Threading.ManualResetEventSlim]::new($false)
        $holder = [powershell]::Create()
        [void]$holder.AddScript({
            param([string]$SourcePath, [byte[]]$Replacement, [string]$TempPath, [System.Threading.ManualResetEventSlim]$Ready)
            $Ready.Set()
            $info = [System.IO.FileInfo]::new($TempPath)
            $deadline = [datetime]::UtcNow.AddSeconds(10)
            while ([datetime]::UtcNow -lt $deadline) {
                $info.Refresh()
                if ($info.Exists -and $info.Length -gt 65536) {
                    try {
                        $writer = [System.IO.FileStream]::new($SourcePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
                        $writer.Position = 0
                        $writer.Write($Replacement, 0, $Replacement.Length)
                        $writer.Flush()
                        $writer.Dispose()
                        return 'modified'
                    }
                    catch { return 'denied' }
                }
                [System.Threading.Thread]::Sleep(1)
            }
            return 'timed-out'
        }).AddArgument($script:listPath).AddArgument([System.Text.Encoding]::UTF8.GetBytes($replacementPrefix)).AddArgument($backupTempPath).AddArgument($ready)
        $pending = $holder.BeginInvoke()
        try {
            $ready.Wait(2000) | Should -BeTrue
            $saveResult = Save-MyApplicationsList -FilePath $script:listPath -Document (New-RemediationListDocument)
            $holder.EndInvoke($pending) | Should -Be 'denied'
            $saveResult | Should -BeTrue
        }
        finally {
            $holder.Dispose()
            $ready.Dispose()
        }

        ([System.IO.File]::ReadAllText($script:listPath) | ConvertFrom-Json).Applications[0].PackageId | Should -Be 'Git.Git'
        [System.IO.File]::ReadAllText($backupPath) | Should -Be $original
        @(Get-ChildItem -LiteralPath $script:tmp -Filter '*.tmp' -File).Count | Should -Be 0
    }

    It 'fails without replacing the live list when a same-length backup hash mismatches' {
        $original = '{"Applications":[{"PackageId":"Old.App"}]}'
        [System.IO.File]::WriteAllText($script:listPath, $original, (New-Object System.Text.UTF8Encoding $false))
        $backupPath = $script:listPath + '.bak'
        [System.IO.File]::WriteAllText($backupPath, 'previous backup')
        $realStreamHash = (Get-Command Get-PersistenceStreamHash).ScriptBlock
        $hashState = @{ Calls = 0 }
        $hashMock = {
            param([System.IO.Stream]$Stream)
            $hashState.Calls++
            if ($hashState.Calls -eq 2) { return ('F' * 64) }
            & $realStreamHash -Stream $Stream
        }.GetNewClosure()
        Mock Get-PersistenceStreamHash -MockWith $hashMock

        (Save-MyApplicationsList -FilePath $script:listPath -Document (New-RemediationListDocument)) | Should -BeFalse

        [System.IO.File]::ReadAllText($script:listPath) | Should -Be $original
        [System.IO.File]::ReadAllText($backupPath) | Should -Be 'previous backup'
        @(Get-ChildItem -LiteralPath $script:tmp -Filter '*.tmp' -File).Count | Should -Be 0
    }

    It 'rejects a junction used as the backup sibling' {
        $original = '{"SchemaVersion":"1.1","Applications":[{"Name":"Old","PackageId":"Old.App"}]}'
        [System.IO.File]::WriteAllText($script:listPath, $original, (New-Object System.Text.UTF8Encoding $false))
        $outside = Join-Path $script:tmp 'outside-backup'
        [void][System.IO.Directory]::CreateDirectory($outside)
        $null = New-Item -ItemType Junction -Path ($script:listPath + '.bak') -Target $outside

        (Save-MyApplicationsList -FilePath $script:listPath -Document (New-RemediationListDocument)) | Should -BeFalse

        [System.IO.File]::ReadAllText($script:listPath) | Should -Be $original
        @(Get-ChildItem -LiteralPath $outside -File).Count | Should -Be 0
    }

    It 'does not overwrite an external file through a planted predictable temp hard link' {
        $sentinel = Join-Path $script:tmp 'temp-sentinel.bin'
        [System.IO.File]::WriteAllText($sentinel, 'temp sentinel')
        $null = New-Item -ItemType HardLink -Path ($script:listPath + '.tmp') -Target $sentinel

        (Save-MyApplicationsList -FilePath $script:listPath -Document (New-RemediationListDocument)) | Should -BeTrue

        [System.IO.File]::ReadAllText($sentinel) | Should -Be 'temp sentinel'
        ([System.IO.File]::ReadAllText($script:listPath) | ConvertFrom-Json).Applications[0].PackageId | Should -Be 'Git.Git'
    }

    It 'cleans its temporary file when the final list move fails' {
        Mock Move-Item { throw 'Simulated list move failure' } -ParameterFilter { $Destination -eq $script:listPath }

        (Save-MyApplicationsList -FilePath $script:listPath -Document (New-RemediationListDocument)) | Should -BeFalse

        @(Get-ChildItem -LiteralPath $script:tmp -Filter '*.tmp' -File).Count | Should -Be 0
    }

    It 'rejects malformed list field <Case>' -ForEach @(
        @{ Case = 'object PackageId'; Json = '{"SchemaVersion":"1.1","Applications":[{"Name":"Git","PackageId":{"Id":"Git.Git"}}]}' }
        @{ Case = 'array PackageId'; Json = '{"SchemaVersion":"1.1","Applications":[{"Name":"Git","PackageId":["Git.Git"]}]}' }
        @{ Case = 'array Name'; Json = '{"SchemaVersion":"1.1","Applications":[{"Name":["Git"],"PackageId":"Git.Git"}]}' }
        @{ Case = 'object Source'; Json = '{"SchemaVersion":"1.1","Applications":[{"Name":"Git","PackageId":"Git.Git","Source":{"Name":"winget"}}]}' }
        @{ Case = 'array DesiredVersion'; Json = '{"SchemaVersion":"1.1","Applications":[{"Name":"Git","PackageId":"Git.Git","DesiredVersion":["2.0"]}]}' }
        @{ Case = 'string SchemaVersion 999'; Json = '{"SchemaVersion":"999","Applications":[{"Name":"Git","PackageId":"Git.Git"}]}' }
        @{ Case = 'numeric SchemaVersion 999'; Json = '{"SchemaVersion":999,"Applications":[{"Name":"Git","PackageId":"Git.Git"}]}' }
        @{ Case = 'map Applications'; Json = '{"SchemaVersion":"1.1","Applications":{"PackageId":{"Id":"Git.Git"}}}' }
        @{ Case = 'flat map Applications'; Json = '{"SchemaVersion":"1.1","Applications":{"PackageId":"Git.Git","Name":"Git"}}' }
        @{ Case = 'string Applications'; Json = '{"SchemaVersion":"1.1","Applications":"Git.Git"}' }
        @{ Case = 'null Name'; Json = '{"SchemaVersion":"1.1","Applications":[{"Name":null,"PackageId":"Git.Git"}]}' }
        @{ Case = 'object Category'; Json = '{"Applications":[{"PackageId":"Git.Git","Category":{"Name":"Development"}}]}' }
        @{ Case = 'array Priority'; Json = '{"Applications":[{"PackageId":"Git.Git","Priority":["High"]}]}' }
        @{ Case = 'numeric Priority'; Json = '{"Applications":[{"PackageId":"Git.Git","Priority":1}]}' }
        @{ Case = 'object VersionPin'; Json = '{"Applications":[{"PackageId":"Git.Git","VersionPin":{"Version":"2.0"}}]}' }
        @{ Case = 'array Version'; Json = '{"Applications":[{"PackageId":"Git.Git","Version":["2.0"]}]}' }
        @{ Case = 'numeric DesiredVersion'; Json = '{"Applications":[{"PackageId":"Git.Git","DesiredVersion":2}]}' }
    ) {
        (Test-JsonValidity -JsonContent $Json).IsValid | Should -BeFalse
    }

    It 'rejects unknown top-level and application item shapes' -ForEach @(
        @{ Case = 'scalar document'; Json = '42' }
        @{ Case = 'scalar application item'; Json = '{"SchemaVersion":"1.1","Applications":[42]}' }
    ) {
        (Test-JsonValidity -JsonContent $Json).IsValid | Should -BeFalse
    }

    It 'accepts supported list schema <SchemaVersion>' -ForEach @(
        @{ SchemaVersion = '1.0' }
        @{ SchemaVersion = '1.1' }
        @{ SchemaVersion = '<missing>' }
    ) {
        $schema = if ($SchemaVersion -eq '<missing>') { '' } else { ',"SchemaVersion":"' + $SchemaVersion + '"' }
        $json = '{"Applications":[{"Name":"Git","PackageId":"Git.Git","Source":"winget","DesiredVersion":"2.0"}]' + $schema + '}'
        (Test-JsonValidity -JsonContent $json).IsValid | Should -BeTrue
    }

    It 'continues to accept a legacy top-level application array' {
        (Test-JsonValidity -JsonContent '[{"Name":"Git","PackageId":"Git.Git"}]').IsValid | Should -BeTrue
    }

    It 'accepts string metadata and version fields consumed by the list loader' {
        $json = '{"Applications":[{"PackageId":"Git.Git","Category":"Development","Priority":"High","VersionPin":"2.0","Version":"1.0"}]}'
        (Test-JsonValidity -JsonContent $json).IsValid | Should -BeTrue
    }

    It 'writes persistence temporary UTF-8 without reopening its exclusive path' {
        $script:sentinel = Join-Path $script:tmp 'persistence-staging-sentinel.bin'
        [System.IO.File]::WriteAllText($script:sentinel, 'staging sentinel')
        $script:stagingPath = Join-Path $script:tmp 'exclusive-write.tmp'
        $script:reopenAttack = $null
        Mock New-PersistenceTemporaryPath { return $script:stagingPath }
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
        $destination = Join-Path $script:tmp 'exclusive-write.json'

        try {
            $tempPath = Write-PersistenceTemporaryFile -DestinationPath $destination -Content '{"ok":true}'

            $script:reopenAttack | Should -Be 'denied'
            [System.IO.File]::ReadAllText($script:sentinel) | Should -Be 'staging sentinel'
            [System.IO.File]::ReadAllText($tempPath) | Should -Be '{"ok":true}'
        }
        finally {
            if ($tempPath) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
        }
    }
}
