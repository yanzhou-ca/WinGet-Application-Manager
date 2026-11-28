Describe 'Offline cache junction and root boundary regressions' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/CacheManager.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }

        function New-RemediationPathIndex {
            param([Parameter(Mandatory)][hashtable]$Versions)
            return [PSCustomObject]@{
                Version = 1
                Entries = @{ 'Boundary.Pkg' = @{ PackageId = 'Boundary.Pkg'; LatestVersion = '1'; Source = 'winget'; Versions = $Versions } }
                UpdatedAtUtc = $null
            }
        }
    }

    BeforeEach {
        $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-remediation-paths-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:tmp)
        $script:cacheRoot = Join-Path $script:tmp 'cache'
        $script:outside = Join-Path $script:tmp 'outside'
        [void][System.IO.Directory]::CreateDirectory($script:outside)
        [System.IO.File]::WriteAllText((Join-Path $script:outside 'keep.bin'), 'outside sentinel')
        $script:sentinel = Join-Path $script:outside 'keep.bin'
        $script:savedCacheRoot = $env:WINGETAPP_PACKAGE_CACHE_ROOT
        $env:WINGETAPP_PACKAGE_CACHE_ROOT = $script:cacheRoot
        Mock Write-LogMessage {}
    }

    AfterEach {
        if ($null -eq $script:savedCacheRoot) { Remove-Item Env:\WINGETAPP_PACKAGE_CACHE_ROOT -ErrorAction SilentlyContinue }
        else { $env:WINGETAPP_PACKAGE_CACHE_ROOT = $script:savedCacheRoot }
        if ($script:cacheRoot -and (Test-Path -LiteralPath $script:cacheRoot)) {
            $directories = [System.Collections.Generic.Stack[string]]::new()
            $directories.Push($script:cacheRoot)
            while ($directories.Count -gt 0) {
                $directory = $directories.Pop()
                foreach ($child in [System.IO.Directory]::EnumerateDirectories($directory)) {
                    if (([System.IO.File]::GetAttributes($child) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                        [System.IO.Directory]::Delete($child)
                    }
                    else { $directories.Push($child) }
                }
            }
            [System.IO.Directory]::Delete($script:cacheRoot, $true)
        }
        [System.IO.File]::ReadAllText($script:sentinel) | Should -Be 'outside sentinel'
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }

    It 'does not count installer bytes reached through a junction during cache enumeration' {
        $versionDir = Join-Path $script:cacheRoot 'Boundary.Pkg\1'
        [void][System.IO.Directory]::CreateDirectory($versionDir)
        [System.IO.Directory]::Delete($versionDir)
        New-Item -ItemType Junction -Path $versionDir -Target $script:outside | Out-Null
        $index = New-RemediationPathIndex @{
            '1' = @{ InstallerPath = 'Boundary.Pkg/1/keep.bin'; SizeBytes = 999999 }
        }
        Save-CacheIndex -Index $index

        $stats = Get-CacheStatistics

        $stats.TotalSizeBytes | Should -Be 0
        $stats.VersionCount | Should -Be 1
        [System.IO.File]::ReadAllText($script:sentinel) | Should -Be 'outside sentinel'
    }

    It 'blocks deletion when an indexed installer path escapes the cache root' {
        $index = New-RemediationPathIndex @{
            '1' = @{ InstallerPath = '../outside/keep.bin'; SHA256 = ('0' * 64) }
        }
        Save-CacheIndex -Index $index

        { Remove-CacheEntry -PackageId 'Boundary.Pkg' -Version '1' } | Should -Throw '*escapes the cache root*'

        [System.IO.File]::ReadAllText($script:sentinel) | Should -Be 'outside sentinel'
        (Get-CacheIndex).Entries['Boundary.Pkg'].Versions.ContainsKey('1') | Should -BeTrue
    }

    It 'does not delete an outside installer when the version directory is swapped to a junction' {
        $localFile = Join-Path $script:cacheRoot 'Boundary.Pkg\1\local.bin'
        [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $localFile))
        [System.IO.File]::WriteAllText($localFile, 'local')
        $outsideInstaller = Join-Path $script:outside 'local.bin'
        [System.IO.File]::WriteAllText($outsideInstaller, 'outside installer sentinel')
        $index = New-RemediationPathIndex @{
            '1' = @{ InstallerPath = 'Boundary.Pkg/1/local.bin'; SHA256 = (Get-FileHash -LiteralPath $localFile -Algorithm SHA256).Hash }
        }
        Save-CacheIndex -Index $index
        $cacheRoot = $script:cacheRoot
        $outside = $script:outside
        $versionDir = Join-Path $cacheRoot 'Boundary.Pkg\1'
        $removeMock = {
            param($Path, $LiteralPath, $Force, $ErrorAction)
            $targetPath = if ($LiteralPath) { $LiteralPath } else { $Path }
            if ($targetPath -eq $localFile) {
                [System.IO.Directory]::Delete($versionDir, $true)
                New-Item -ItemType Junction -Path $versionDir -Target $outside | Out-Null
                [System.IO.File]::Delete($targetPath)
                return
            }
            Microsoft.PowerShell.Management\Remove-Item @PSBoundParameters
        }.GetNewClosure()
        Mock Remove-Item -MockWith $removeMock

        Remove-CacheEntry -PackageId 'Boundary.Pkg' -Version '1'

        Test-Path -LiteralPath $outsideInstaller | Should -BeTrue
        [System.IO.File]::ReadAllText($outsideInstaller) | Should -Be 'outside installer sentinel'
    }

    It 'removes a package tree without recursing into a nested junction' {
        $localFile = Join-Path $script:cacheRoot 'Boundary.Pkg\1\local.bin'
        [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $localFile))
        [System.IO.File]::WriteAllText($localFile, 'local')
        $link = Join-Path $script:cacheRoot 'Boundary.Pkg\linked'
        New-Item -ItemType Junction -Path $link -Target $script:outside | Out-Null
        $index = New-RemediationPathIndex @{
            '1' = @{ InstallerPath = 'Boundary.Pkg/1/local.bin'; SHA256 = (Get-FileHash -LiteralPath $localFile -Algorithm SHA256).Hash }
        }
        Save-CacheIndex -Index $index

        Remove-CacheEntry -PackageId 'Boundary.Pkg' | Should -BeTrue

        Test-Path -LiteralPath (Join-Path $script:cacheRoot 'Boundary.Pkg') | Should -BeFalse
        [System.IO.File]::ReadAllText($script:sentinel) | Should -Be 'outside sentinel'
        (Get-CacheIndex).Entries.ContainsKey('Boundary.Pkg') | Should -BeFalse
    }
}
