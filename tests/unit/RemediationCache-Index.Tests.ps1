Describe 'Cache index and download remediations' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','Infra/CacheManager.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $script:moduleRoot = Get-AppModuleRoot

        function New-RemediationIndex {
            param([hashtable]$Entries = @{})
            return [PSCustomObject]@{ Version = 1; Entries = $Entries; UpdatedAtUtc = $null }
        }

        function New-RemediationInstaller {
            param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$RelativePath)
            $fullPath = Join-Path $Root ($RelativePath -replace '/', '\')
            [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $fullPath))
            [System.IO.File]::WriteAllText($fullPath, 'verified fake installer')
            return [PSCustomObject]@{
                FullPath = $fullPath
                SHA256 = (Get-FileHash -LiteralPath $fullPath -Algorithm SHA256).Hash
                Length = (Get-Item -LiteralPath $fullPath).Length
            }
        }

        function Wait-RemediationPath {
            param([Parameter(Mandatory)][string[]]$Paths, [Parameter(Mandatory)][datetime]$Deadline)
            while ([datetime]::UtcNow -lt $Deadline) {
                $missing = @($Paths | Where-Object { -not (Test-Path -LiteralPath $_) })
                if ($missing.Count -eq 0) { return }
                Start-Sleep -Milliseconds 25
            }
            throw "Timed out waiting for: $($Paths -join ', ')"
        }
    }

    BeforeEach {
        $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-remediation-cache-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:tmp)
        $script:cacheRoot = Join-Path $script:tmp 'cache'
        $script:savedCacheRoot = $env:WINGETAPP_PACKAGE_CACHE_ROOT
        $env:WINGETAPP_PACKAGE_CACHE_ROOT = $script:cacheRoot
        Mock Write-LogMessage {}
    }

    AfterEach {
        if ($null -eq $script:savedCacheRoot) { Remove-Item Env:\WINGETAPP_PACKAGE_CACHE_ROOT -ErrorAction SilentlyContinue }
        else { $env:WINGETAPP_PACKAGE_CACHE_ROOT = $script:savedCacheRoot }
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) {
            # Remove links as links before recursive cleanup, never by walking their targets.
            $pending = [System.Collections.Generic.Stack[string]]::new()
            $pending.Push($script:tmp)
            while ($pending.Count -gt 0) {
                $directory = $pending.Pop()
                foreach ($child in [System.IO.Directory]::EnumerateDirectories($directory)) {
                    if (([System.IO.File]::GetAttributes($child) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                        [System.IO.Directory]::Delete($child)
                    }
                    else { $pending.Push($child) }
                }
            }
            [System.IO.Directory]::Delete($script:tmp, $true)
        }
    }

    It 'does not write through a package directory swapped to a junction after validation' {
        $outside = Join-Path $script:tmp 'outside'
        [void][System.IO.Directory]::CreateDirectory($outside)
        $app = [ApplicationInfo]::new('Swap App', 'Swap.App')
        $app.Source = 'winget'
        $app.AvailableVersion = '1.0'
        Mock Test-ValidWinGetPackage { $true }
        Mock Get-WinGetArguments { param($BaseArgs, $CommandName) return $BaseArgs }
        Mock Get-CommandTimeoutSeconds { param($TimeoutKey, $FallbackSeconds) return 5 }
        Mock Invoke-WinGetCommand {
            param($Arguments, $TimeoutSeconds, $RetryCount, $RetryDelaySeconds)
            $directory = $Arguments[[Array]::IndexOf($Arguments, '--download-directory') + 1]
            try { [System.IO.Directory]::Delete($directory) } catch { }
            if (-not (Test-Path -LiteralPath $directory)) {
                New-Item -ItemType Junction -Path $directory -Target $outside | Out-Null
            }
            [System.IO.File]::WriteAllText((Join-Path $directory 'payload.exe'), 'download payload')
            return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
        }

        $result = Save-PackageInstallerToCache -Application $app -Version '1.0'

        Test-Path -LiteralPath (Join-Path $outside 'payload.exe') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:cacheRoot 'Swap.App\1.0\payload.exe') | Should -BeTrue
        $result | Should -Be (Join-Path $script:cacheRoot 'Swap.App\1.0\payload.exe')
    }

    It 'does not clobber hard-link sentinels through predictable index temp names' {
        $indexPath = Get-CacheIndexPath
        $indexSentinel = Join-Path $script:tmp 'index-sentinel.bin'
        $integritySentinel = Join-Path $script:tmp 'integrity-sentinel.bin'
        [System.IO.File]::WriteAllText($indexSentinel, 'INDEX-SENTINEL')
        [System.IO.File]::WriteAllText($integritySentinel, 'INTEGRITY-SENTINEL')
        $indexTemp = "$indexPath.$PID.tmp"
        $integrityTemp = "$indexPath.integrity.$PID.tmp"
        New-Item -ItemType HardLink -Path $indexTemp -Target $indexSentinel | Out-Null
        New-Item -ItemType HardLink -Path $integrityTemp -Target $integritySentinel | Out-Null
        $index = New-RemediationIndex @{ 'Safe.Pkg' = @{ PackageId = 'Safe.Pkg'; LatestVersion = '1'; Versions = @{} } }

        try {
            Save-CacheIndex -Index $index
        }
        finally {
            # Old code moves the first link but leaves the unused sidecar link behind.
            foreach ($link in @($indexTemp, $integrityTemp)) {
                if (Test-Path -LiteralPath $link) { [System.IO.File]::Delete($link) }
            }
        }

        [System.IO.File]::ReadAllText($indexSentinel) | Should -Be 'INDEX-SENTINEL'
        [System.IO.File]::ReadAllText($integritySentinel) | Should -Be 'INTEGRITY-SENTINEL'
        @(Get-ChildItem -LiteralPath $script:cacheRoot -Filter '*.tmp' -File).Count | Should -Be 0
        (Get-CacheIndex).Entries.ContainsKey('Safe.Pkg') | Should -BeTrue
    }

    It 'removes the random temp file when opened-handle validation fails' {
        $null = Get-PackageCacheRoot
        Mock Assert-CacheOpenedHandle { throw 'Forced handle validation failure.' }

        { Write-CacheAtomicFile -Root $script:cacheRoot -RelativePath 'cache-index.json' -Bytes ([System.Text.Encoding]::UTF8.GetBytes('{}')) } |
            Should -Throw '*Forced handle validation failure*'

        @(Get-ChildItem -LiteralPath $script:cacheRoot -Filter '*.tmp' -File).Count | Should -Be 0
    }

    It 'normalizes a trailing separator for sidecar root binding' {
        $env:WINGETAPP_PACKAGE_CACHE_ROOT = $script:cacheRoot + '\'
        $index = New-RemediationIndex @{ 'Trailing.Pkg' = @{ PackageId = 'Trailing.Pkg'; LatestVersion = '1'; Versions = @{} } }

        Save-CacheIndex -Index $index

        Get-PackageCacheRoot | Should -Be $script:cacheRoot
        $indexPath = Get-CacheIndexPath
        $sidecar = [System.IO.File]::ReadAllBytes("$indexPath.integrity")
        $entropy = [System.Text.Encoding]::UTF8.GetBytes('WinGetAppManager.CacheIndex.Integrity.v1')
        $plaintext = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $sidecar, $entropy, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $payload = [System.Text.Encoding]::UTF8.GetString($plaintext) | ConvertFrom-Json
        $payload.Root | Should -Be $script:cacheRoot
        $payload.IndexPath | Should -Be $indexPath
    }

    It 'preserves both entries when two processes save stale indexes after a barrier' {
        $seed = New-RemediationIndex @{ 'Seed.Pkg' = @{ PackageId = 'Seed.Pkg'; LatestVersion = '1'; Versions = @{} } }
        Save-CacheIndex -Index $seed
        $childScript = Join-Path $script:tmp 'save-index-child.ps1'
        $goPath = Join-Path $script:tmp 'go.txt'
        $childSource = @'
param(
    [Parameter(Mandatory)][string]$ModuleRoot,
    [Parameter(Mandatory)][string]$CacheRoot,
    [Parameter(Mandatory)][string]$PackageId,
    [Parameter(Mandatory)][string]$ReadyPath,
    [Parameter(Mandatory)][string]$GoPath
)
$ErrorActionPreference = 'Stop'
$env:WINGETAPP_PACKAGE_CACHE_ROOT = $CacheRoot
$env:WINGETAPP_TELEMETRY_OPTOUT = '1'
. (Join-Path $ModuleRoot 'Infra/CacheManager.ps1')
function Write-LogMessage { param($Message, $Level = 'Info') }
$index = Get-CacheIndex
$index.Entries[$PackageId] = @{ PackageId = $PackageId; LatestVersion = '1'; Versions = @{} }
[System.IO.File]::WriteAllText($ReadyPath, 'ready')
$deadline = [datetime]::UtcNow.AddSeconds(20)
while (-not (Test-Path -LiteralPath $GoPath)) {
    if ([datetime]::UtcNow -ge $deadline) { throw 'Barrier timed out.' }
    Start-Sleep -Milliseconds 25
}
Save-CacheIndex -Index $index
'@
        [System.IO.File]::WriteAllText($childScript, $childSource)
        $hostPath = (Get-Process -Id $PID).Path
        $processes = @()
        try {
            foreach ($id in @('Concurrent.A', 'Concurrent.B')) {
                $readyPath = Join-Path $script:tmp "$id.ready"
                $stdoutPath = Join-Path $script:tmp "$id.out"
                $stderrPath = Join-Path $script:tmp "$id.err"
                $childCacheRoot = if ($id -eq 'Concurrent.B') { $script:cacheRoot + '/' } else { $script:cacheRoot }
                $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $childScript,
                    $script:moduleRoot, $childCacheRoot, $id, $readyPath, $goPath) |
                    ForEach-Object { '"' + $_ + '"' }
                $processes += Start-Process -FilePath $hostPath -ArgumentList $arguments -WindowStyle Hidden -PassThru `
                    -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
            }
            Wait-RemediationPath -Paths @((Join-Path $script:tmp 'Concurrent.A.ready'), (Join-Path $script:tmp 'Concurrent.B.ready')) `
                -Deadline ([datetime]::UtcNow.AddSeconds(25))
            [System.IO.File]::WriteAllText($goPath, 'go')
            foreach ($process in $processes) {
                if (-not $process.WaitForExit(30000)) { throw 'Cache index child process timed out.' }
            }
            $loaded = Get-CacheIndex
            $loaded.Entries.ContainsKey('Seed.Pkg') | Should -BeTrue
            $loaded.Entries.ContainsKey('Concurrent.A') | Should -BeTrue
            $loaded.Entries.ContainsKey('Concurrent.B') | Should -BeTrue
        }
        finally {
            foreach ($process in $processes) {
                if (-not $process.HasExited) { $process.Kill() }
            }
        }
    }

    It 'retains a verified index and integrity backup before replacing the snapshot' {
        $indexPath = Get-CacheIndexPath
        $first = New-RemediationIndex @{ 'First.Pkg' = @{ PackageId = 'First.Pkg'; LatestVersion = '1'; Versions = @{} } }
        Save-CacheIndex -Index $first
        $originalIndex = [System.IO.File]::ReadAllBytes($indexPath)
        $originalIntegrity = [System.IO.File]::ReadAllBytes("$indexPath.integrity")
        $second = New-RemediationIndex @{ 'Second.Pkg' = @{ PackageId = 'Second.Pkg'; LatestVersion = '1'; Versions = @{} } }

        Save-CacheIndex -Index $second

        Test-Path -LiteralPath "$indexPath.bak" | Should -BeTrue
        Test-Path -LiteralPath "$indexPath.integrity.bak" | Should -BeTrue
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes("$indexPath.bak")) |
            Should -Be ([Convert]::ToBase64String($originalIndex))
        [Convert]::ToBase64String([System.IO.File]::ReadAllBytes("$indexPath.integrity.bak")) |
            Should -Be ([Convert]::ToBase64String($originalIntegrity))
        $entropy = [System.Text.Encoding]::UTF8.GetBytes('WinGetAppManager.CacheIndex.Integrity.v1')
        $plaintext = [System.Security.Cryptography.ProtectedData]::Unprotect(
            [System.IO.File]::ReadAllBytes("$indexPath.integrity.bak"), $entropy,
            [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $payload = [System.Text.Encoding]::UTF8.GetString($plaintext) | ConvertFrom-Json
        $payload.ContentHash | Should -Be (Get-FileHash -LiteralPath "$indexPath.bak" -Algorithm SHA256).Hash
    }

    It 'does not write outside when the cache root is swapped at the former temp-move boundary' {
        $indexPath = Get-CacheIndexPath
        $outside = Join-Path $script:tmp 'outside'
        [void][System.IO.Directory]::CreateDirectory($outside)
        $outsideIndex = Join-Path $outside 'cache-index.json'
        [System.IO.File]::WriteAllText($outsideIndex, 'OUTSIDE-INDEX-SENTINEL')
        Save-CacheIndex -Index (New-RemediationIndex @{
            'Before.Pkg' = @{ PackageId = 'Before.Pkg'; LatestVersion = '1'; Versions = @{} }
        })
        $script:swapAttempted = $false
        Mock Move-Item {
            param($LiteralPath, $Destination, $Force, $ErrorAction)
            if (-not $script:swapAttempted -and $LiteralPath.StartsWith($indexPath + '.', [System.StringComparison]::OrdinalIgnoreCase)) {
                $script:swapAttempted = $true
                $oldRoot = $script:cacheRoot + '-old'
                [System.IO.Directory]::Move($script:cacheRoot, $oldRoot)
                New-Item -ItemType Junction -Path $script:cacheRoot -Target $outside | Out-Null
                $tempName = Split-Path -Path $LiteralPath -Leaf
                [System.IO.File]::Move((Join-Path $oldRoot $tempName), $LiteralPath)
            }
            Microsoft.PowerShell.Management\Move-Item @PSBoundParameters
        }

        Save-CacheIndex -Index (New-RemediationIndex @{
            'After.Pkg' = @{ PackageId = 'After.Pkg'; LatestVersion = '1'; Versions = @{} }
        })

        [System.IO.File]::ReadAllText($outsideIndex) | Should -Be 'OUTSIDE-INDEX-SENTINEL'
        ((Get-Item -LiteralPath $script:cacheRoot).Attributes -band [System.IO.FileAttributes]::ReparsePoint) | Should -Be 0
        @(Get-ChildItem -LiteralPath $outside -Filter '*.tmp' -File).Count | Should -Be 0
    }

    It 'rebuilds verified installers after tampering so the next save preserves A and B and adds C' {
        $installerA = New-RemediationInstaller -Root $script:cacheRoot -RelativePath 'A.Pkg/1/setup.exe'
        $installerB = New-RemediationInstaller -Root $script:cacheRoot -RelativePath 'B.Pkg/1/setup.exe'
        $installerC = New-RemediationInstaller -Root $script:cacheRoot -RelativePath 'C.Pkg/1/setup.exe'
        $original = New-RemediationIndex @{
            'A.Pkg' = @{ PackageId = 'A.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = @{
                '1' = @{ InstallerPath = 'A.Pkg/1/setup.exe'; FileName = 'setup.exe'; SizeBytes = $installerA.Length; SHA256 = $installerA.SHA256 }
            } }
            'B.Pkg' = @{ PackageId = 'B.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = @{
                '1' = @{ InstallerPath = 'B.Pkg/1/setup.exe'; FileName = 'setup.exe'; SizeBytes = $installerB.Length; SHA256 = $installerB.SHA256 }
            } }
        }
        Save-CacheIndex -Index $original
        $indexPath = Get-CacheIndexPath
        $tampered = [System.IO.File]::ReadAllText($indexPath) | ConvertFrom-Json
        $tampered.UpdatedAtUtc = 'tampered'
        [System.IO.File]::WriteAllText($indexPath, ($tampered | ConvertTo-Json -Depth 10))

        $rebuilt = Get-CacheIndex
        $rebuilt.Entries.ContainsKey('A.Pkg') | Should -BeTrue
        $rebuilt.Entries.ContainsKey('B.Pkg') | Should -BeTrue
        $incoming = New-RemediationIndex @{
            'C.Pkg' = @{ PackageId = 'C.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = @{
                '1' = @{ InstallerPath = 'C.Pkg/1/setup.exe'; FileName = 'setup.exe'; SizeBytes = $installerC.Length; SHA256 = $installerC.SHA256 }
            } }
        }
        Save-CacheIndex -Index $incoming
        $loaded = Get-CacheIndex

        $loaded.Entries.ContainsKey('A.Pkg') | Should -BeTrue
        $loaded.Entries.ContainsKey('B.Pkg') | Should -BeTrue
        $loaded.Entries.ContainsKey('C.Pkg') | Should -BeTrue
        Test-Path -LiteralPath $installerA.FullPath | Should -BeTrue
        Test-Path -LiteralPath $installerB.FullPath | Should -BeTrue
        Test-Path -LiteralPath $installerC.FullPath | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:cacheRoot -Filter 'cache-index.quarantine-*.json' -File).Count | Should -Be 1
    }

    It 'keeps an unverifiable recorded hash quarantined and blocks later saves' {
        $installer = New-RemediationInstaller -Root $script:cacheRoot -RelativePath 'A.Pkg/1/setup.exe'
        $original = New-RemediationIndex @{
            'A.Pkg' = @{ PackageId = 'A.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = @{
                '1' = @{ InstallerPath = 'A.Pkg/1/setup.exe'; FileName = 'setup.exe'; SizeBytes = $installer.Length; SHA256 = $installer.SHA256 }
            } }
        }
        Save-CacheIndex -Index $original
        $indexPath = Get-CacheIndexPath
        $tampered = [System.IO.File]::ReadAllText($indexPath) | ConvertFrom-Json
        $tampered.Entries.'A.Pkg'.Versions.'1'.SHA256 = '0' * 64
        [System.IO.File]::WriteAllText($indexPath, ($tampered | ConvertTo-Json -Depth 10))

        $rebuilt = Get-CacheIndex
        @($rebuilt.QuarantinedVersions).Count | Should -Be 1
        $rebuilt.Entries.ContainsKey('A.Pkg') | Should -BeFalse
        Save-CacheIndex -Index (New-RemediationIndex @{
            'B.Pkg' = @{ PackageId = 'B.Pkg'; LatestVersion = '1'; Versions = @{} }
        })
        $loaded = Get-CacheIndex

        @($loaded.QuarantinedVersions).Count | Should -Be 1
        $loaded.Entries.ContainsKey('A.Pkg') | Should -BeFalse
        $loaded.Entries.ContainsKey('B.Pkg') | Should -BeFalse
        Test-Path -LiteralPath $installer.FullPath | Should -BeTrue
        @(Get-ChildItem -LiteralPath $script:cacheRoot -Filter 'cache-index.quarantine-*.json' -File).Count | Should -Be 1
    }

    It 'selects only an installer matching a legacy recorded hash when aaa.exe sorts first' {
        $aaaPath = Join-Path $script:cacheRoot 'Legacy.Pkg\1\aaa.exe'
        [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $aaaPath))
        [System.IO.File]::WriteAllText($aaaPath, 'unrecorded installer')
        $installer = New-RemediationInstaller -Root $script:cacheRoot -RelativePath 'Legacy.Pkg/1/setup.exe'
        $legacy = New-RemediationIndex @{
            'Legacy.Pkg' = @{ PackageId = 'Legacy.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = @{
                '1' = @{ InstallerPath = 'Legacy.Pkg/1/setup.exe'; FileName = 'setup.exe'; SizeBytes = $installer.Length; SHA256 = $installer.SHA256 }
            } }
        }
        [System.IO.File]::WriteAllText((Get-CacheIndexPath), ($legacy | ConvertTo-Json -Depth 10))

        $loaded = Get-CacheIndex

        $loaded.Entries.ContainsKey('Legacy.Pkg') | Should -BeTrue
        $loaded.Entries['Legacy.Pkg'].Versions['1'].InstallerPath | Should -Be 'Legacy.Pkg/1/setup.exe'
        $loaded.Entries['Legacy.Pkg'].Versions['1'].SHA256 | Should -Be $installer.SHA256
        Test-Path -LiteralPath $aaaPath | Should -BeTrue
    }

    It 'rebuilds a missing integrity sidecar from safe files instead of trusting old metadata' {
        $installer = New-RemediationInstaller -Root $script:cacheRoot -RelativePath 'Legit.Pkg/1/setup.exe'
        $corrupt = New-RemediationInstaller -Root $script:cacheRoot -RelativePath 'Corrupt.Pkg/1/setup.exe'
        $outside = Join-Path $script:tmp 'outside'
        [void][System.IO.Directory]::CreateDirectory($outside)
        [System.IO.File]::WriteAllText((Join-Path $outside 'external.exe'), 'outside')
        $linkedVersion = Join-Path $script:cacheRoot 'Linked.Pkg\1'
        [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $linkedVersion))
        New-Item -ItemType Junction -Path $linkedVersion -Target $outside | Out-Null
        $untrusted = New-RemediationIndex @{
            'Legit.Pkg' = @{ PackageId = 'Legit.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = @{
                '1' = @{ InstallerPath = 'Legit.Pkg/1/setup.exe'; SHA256 = $installer.SHA256 }
            } }
            'Corrupt.Pkg' = @{ PackageId = 'Corrupt.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = @{
                '1' = @{ InstallerPath = 'Corrupt.Pkg/1/setup.exe'; SHA256 = ('0' * 64) }
            } }
            'Phantom.Pkg' = @{ PackageId = 'Phantom.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = @{
                '1' = @{ InstallerPath = 'Phantom.Pkg/1/missing.exe'; SHA256 = ('0' * 64) }
            } }
            'Linked.Pkg' = @{ PackageId = 'Linked.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = @{
                '1' = @{ InstallerPath = 'Linked.Pkg/1/external.exe'; SHA256 = ('0' * 64) }
            } }
        }
        $indexPath = Get-CacheIndexPath
        [System.IO.File]::WriteAllText($indexPath, ($untrusted | ConvertTo-Json -Depth 10))

        $loaded = Get-CacheIndex

        $loaded.Entries.ContainsKey('Legit.Pkg') | Should -BeTrue
        $loaded.Entries['Legit.Pkg'].Versions['1'].SHA256 | Should -Be $installer.SHA256
        $loaded.Entries.ContainsKey('Corrupt.Pkg') | Should -BeFalse
        Test-Path -LiteralPath $corrupt.FullPath | Should -BeTrue
        $loaded.Entries.ContainsKey('Phantom.Pkg') | Should -BeFalse
        $loaded.Entries.ContainsKey('Linked.Pkg') | Should -BeFalse
        Test-Path -LiteralPath "$indexPath.integrity" | Should -BeTrue
        (Get-CacheIndex).Entries['Legit.Pkg'].Versions['1'].SHA256 | Should -Be $installer.SHA256
    }
}
