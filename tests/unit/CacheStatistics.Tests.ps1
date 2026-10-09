Describe 'Offline installer cache statistics and removal' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/CacheManager.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }
    BeforeEach {
        $script:tmp = Use-TempAppData
        Mock Write-LogMessage {}
        $root = Get-PackageCacheRoot
        # A.Pkg has versions 1 and 2 (10 and 20 bytes); B.Pkg has version 1 (5 bytes).
        $files = @{
            'A.Pkg/1/a1.exe' = 10
            'A.Pkg/2/a2.exe' = 20
            'B.Pkg/1/b1.exe' = 5
        }
        foreach ($relative in $files.Keys) {
            $full = Join-Path $root ($relative -replace '/', '\')
            [void][System.IO.Directory]::CreateDirectory((Split-Path $full -Parent))
            [System.IO.File]::WriteAllBytes($full, (New-Object byte[] $files[$relative]))
        }
        $index = @{
            Version = 1
            Entries = @{
                'A.Pkg' = @{ PackageId = 'A.Pkg'; LatestVersion = '2'; Source = 'winget'; Versions = @{
                    '1' = @{ InstallerPath = 'A.Pkg/1/a1.exe'; SizeBytes = 10 }
                    '2' = @{ InstallerPath = 'A.Pkg/2/a2.exe'; SizeBytes = 20 } } }
                'B.Pkg' = @{ PackageId = 'B.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = @{
                    '1' = @{ InstallerPath = 'B.Pkg/1/b1.exe'; SizeBytes = 5 } } }
            }
        }
        [System.IO.File]::WriteAllText((Get-CacheIndexPath), ($index | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding $false))
    }
    AfterEach { Restore-TempAppData; if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) } }

    It 'Get-CacheStatistics counts packages, versions and bytes' {
        $stats = Get-CacheStatistics
        $stats.PackageCount | Should -Be 2          # used to count the hashtable's own members (Count, Keys, ...)
        $stats.VersionCount | Should -Be 3
        $stats.TotalSizeBytes | Should -Be 35
    }

    It 'Get-CacheStatistics reports one package as one, not as the number of hashtable properties' {
        $null = Remove-CacheEntry -PackageId 'B.Pkg'
        (Get-CacheStatistics).PackageCount | Should -Be 1
    }

    It 'Remove-CacheEntry removes every version of a package: files, folder and index entry' {
        Remove-CacheEntry -PackageId 'A.Pkg' | Should -BeTrue
        Test-Path -LiteralPath (Join-Path (Get-PackageCacheRoot) 'A.Pkg') | Should -BeFalse
        $index = Get-CacheIndex
        $index.Entries.ContainsKey('A.Pkg') | Should -BeFalse
        $index.Entries.ContainsKey('B.Pkg') | Should -BeTrue
    }

    It 'Remove-CacheEntry removes one version and points LatestVersion at what is left' {
        Remove-CacheEntry -PackageId 'A.Pkg' -Version '2' | Should -BeTrue
        Test-Path -LiteralPath (Join-Path (Get-PackageCacheRoot) 'A.Pkg\2\a2.exe') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path (Get-PackageCacheRoot) 'A.Pkg\1\a1.exe') | Should -BeTrue
        $entry = (Get-CacheIndex).Entries['A.Pkg']
        $entry.Versions.ContainsKey('2') | Should -BeFalse
        $entry.Versions.ContainsKey('1') | Should -BeTrue
        $entry.LatestVersion | Should -Be '1'
    }

    It 'Remove-CacheEntry returns false for an unknown package or version' {
        Remove-CacheEntry -PackageId 'Nope.Pkg' | Should -BeFalse
        Remove-CacheEntry -PackageId 'A.Pkg' -Version '99' | Should -BeFalse
    }
}
