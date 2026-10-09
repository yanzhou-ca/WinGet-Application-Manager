Describe 'Get-CachedInstallerPath integrity (C2/M4)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/CacheManager.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach { $script:tmp = Use-TempAppData }
    AfterEach  { Remove-Item -Recurse -Force $script:tmp -ErrorAction SilentlyContinue; Restore-TempAppData }

    It 'fails closed when a version entry has no recorded hash (M4)' {
        $probe = Join-Path $script:tmp 'probe.bin'; Set-Content -LiteralPath $probe -Value 'y' -NoNewline
        $entry = [pscustomobject]@{ InstallerPath = 'probe.bin' }   # no SHA256
        Test-CachedInstallerIntegrity -InstallerPath $probe -VersionEntry $entry | Should -Be $false
    }

    It 'returns a cached installer via the fallback path (no LatestVersion) when the hash matches' {
        $pkgDir = Join-Path (Get-PackageCacheRoot) 'Foo.Bar\1.0'
        [System.IO.Directory]::CreateDirectory($pkgDir) | Out-Null
        $file = Join-Path $pkgDir 'setup.exe'
        Set-Content -LiteralPath $file -Value 'original' -NoNewline
        $good = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
        @{ Version=1; Entries=@{ 'Foo.Bar'=@{ Versions=@{ '1.0'=@{ InstallerPath='Foo.Bar/1.0/setup.exe'; SHA256=$good } } } } } |
            ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Get-CacheIndexPath) -Encoding UTF8

        Get-CachedInstallerPath -PackageId 'Foo.Bar' | Should -Not -BeNullOrEmpty
    }

    It 'returns $null when the cached file no longer matches its recorded SHA256 (C2)' {
        $pkgDir = Join-Path (Get-PackageCacheRoot) 'Foo.Bar\1.0'
        [System.IO.Directory]::CreateDirectory($pkgDir) | Out-Null
        $file = Join-Path $pkgDir 'setup.exe'
        Set-Content -LiteralPath $file -Value 'original' -NoNewline
        $good = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
        @{ Version=1; Entries=@{ 'Foo.Bar'=@{ LatestVersion='1.0'; Versions=@{ '1.0'=@{ InstallerPath='Foo.Bar/1.0/setup.exe'; SHA256=$good } } } } } |
            ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Get-CacheIndexPath) -Encoding UTF8

        Set-Content -LiteralPath $file -Value 'TAMPERED-CONTENT' -NoNewline   # flip file after hashing
        Get-CachedInstallerPath -PackageId 'Foo.Bar' | Should -Be $null
    }
}
