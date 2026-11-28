Describe 'Get-CacheIndex normalization (C1)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/CacheManager.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach { $script:tmp = Use-TempAppData }
    AfterEach  { Remove-Item -Recurse -Force $script:tmp -ErrorAction SilentlyContinue; Restore-TempAppData }

    It 'creates the cache root without throwing on Windows PowerShell 5.1 (New-Item -LiteralPath regression)' {
        { Get-PackageCacheRoot } | Should -Not -Throw
        Test-Path (Get-PackageCacheRoot) | Should -Be $true
    }

    It 'drops missing installers and returns recovered Entries and Versions as hashtables' {
        $cacheRoot = Get-PackageCacheRoot
        $indexPath = Get-CacheIndexPath
        $installerPath = Join-Path $cacheRoot 'A.Pkg\1\a.exe'
        [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $installerPath))
        [System.IO.File]::WriteAllText($installerPath, 'verified fake installer')
        @{ Version = 1; Entries = @{
            'A.Pkg' = @{ LatestVersion = '1'; Versions = @{ '1' = @{ InstallerPath = 'A/1/a.exe' } } }
            'Missing.Pkg' = @{ LatestVersion = '1'; Versions = @{ '1' = @{ InstallerPath = 'Missing/1/missing.exe'; SHA256 = ('0' * 64) } } }
        } } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $indexPath -Encoding UTF8

        $index = Get-CacheIndex
        $index.Entries.ContainsKey('Missing.Pkg') | Should -BeFalse
        $index.Entries                   | Should -BeOfType ([hashtable])
        $index.Entries['A.Pkg'].Versions | Should -BeOfType ([hashtable])

        # The operations that threw before the fix (dynamic add on a ConvertFrom-Json object):
        $newId = 'B.Pkg'
        { $index.Entries[$newId] = @{ LatestVersion = '2'; Versions = @{} } } | Should -Not -Throw
        { $index.Entries['A.Pkg'].Versions['2'] = @{ InstallerPath = 'A/2/a.exe' } } | Should -Not -Throw
    }
}
