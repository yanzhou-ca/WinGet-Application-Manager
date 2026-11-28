Describe 'Cache reliability and path safety' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','Infra/CacheManager.ps1','UI/Handlers/CacheDialog.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $Script:ModuleRootAbsolute = Get-AppModuleRoot
    }
    BeforeEach {
        $script:tmp = Use-TempAppData
        $script:savedCacheRoot = $env:WINGETAPP_PACKAGE_CACHE_ROOT
        $script:savedPath = $env:PATH
        $script:testJunction = $null
    }
    AfterEach {
        $env:PATH = $script:savedPath
        if ($null -eq $script:savedCacheRoot) { Remove-Item Env:\WINGETAPP_PACKAGE_CACHE_ROOT -ErrorAction SilentlyContinue }
        else { $env:WINGETAPP_PACKAGE_CACHE_ROOT = $script:savedCacheRoot }
        if ($script:testJunction -and (Test-Path -LiteralPath $script:testJunction)) { [System.IO.Directory]::Delete($script:testJunction) }
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }

    It 'rejects a cache root that is itself a junction' {
        $target = Join-Path $script:tmp 'target'
        [void][System.IO.Directory]::CreateDirectory($target)
        $junction = Join-Path $script:tmp 'cache-link'
        $script:testJunction = $junction
        New-Item -ItemType Junction -Path $junction -Target $target | Out-Null
        $env:WINGETAPP_PACKAGE_CACHE_ROOT = $junction

        { Get-PackageCacheRoot } | Should -Throw
    }

    It 'round-trips the cache index when the root contains square brackets' {
        $env:WINGETAPP_PACKAGE_CACHE_ROOT = Join-Path $script:tmp 'cache[1]'
        $index = [PSCustomObject]@{
            Version = 1
            Entries = @{ 'A.Pkg' = @{ PackageId = 'A.Pkg'; LatestVersion = '1'; Versions = @{} } }
            UpdatedAtUtc = $null
        }

        Save-CacheIndex -Index $index
        $loaded = Get-CacheIndex

        $loaded.Entries.ContainsKey('A.Pkg') | Should -BeTrue
    }

    It 'indexes a completed NoWait download in its background job' {
        $fakeDir = Join-Path $script:tmp 'fake'
        [void][System.IO.Directory]::CreateDirectory($fakeDir)
        $source = @'
using System;
using System.IO;
public static class CacheWinget {
    public static int Main(string[] args) {
        string dir = null;
        for (int i = 0; i < args.Length - 1; i++) { if (args[i] == "--download-directory") { dir = args[i + 1]; } }
        if (string.IsNullOrEmpty(dir)) { return 1; }
        Directory.CreateDirectory(dir);
        File.WriteAllText(Path.Combine(dir, "setup.exe"), "fake installer");
        return 0;
    }
}
'@
        $sourcePath = Join-Path $fakeDir 'CacheWinget.cs'
        [System.IO.File]::WriteAllText($sourcePath, $source)
        $exePath = Join-Path $fakeDir 'winget.exe'
        $compilePath = Join-Path $fakeDir 'compile.ps1'
        [System.IO.File]::WriteAllText($compilePath, "Add-Type -TypeDefinition ([System.IO.File]::ReadAllText('$sourcePath')) -OutputAssembly '$exePath' -OutputType ConsoleApplication")
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $compilePath *> $null
        Test-Path -LiteralPath $exePath | Should -BeTrue
        $env:PATH = "$fakeDir;$script:savedPath"
        $app = [ApplicationInfo]::new('Cache App', 'Cache.App')
        $app.Source = 'winget'
        $app.AvailableVersion = '1.0'

        $job = Save-PackageInstallerToCache -Application $app -NoWait
        try {
            Wait-Job -Job $job -Timeout 30 | Out-Null
            $path = Receive-Job -Job $job
            $path | Should -Match 'setup\.exe$'
            $index = Get-CacheIndex
            $index.Entries.ContainsKey('Cache.App') | Should -BeTrue
            $index.Entries['Cache.App'].Versions.ContainsKey('1.0') | Should -BeTrue
        }
        finally { Remove-Job -Job $job -Force -ErrorAction SilentlyContinue }
    }

    It 'runs the cache snapshot helper inside its background job' {
        $job = Start-CacheDirectorySnapshotJob -CacheDir (Get-PackageCacheRoot)
        try {
            Wait-Job -Job $job -Timeout 30 | Out-Null
            $result = Receive-Job -Job $job
            $result.Success | Should -BeTrue
        }
        finally { Remove-Job -Job $job -Force -ErrorAction SilentlyContinue }
    }

    It 'reports cache enumeration failures instead of returning partial statistics' {
        Mock Get-ChildItem { throw 'Access denied' }

        $result = Get-CacheDirectorySnapshot -CacheDir (Get-PackageCacheRoot)

        $result.Success | Should -BeFalse
        $result.ErrorMessage | Should -Match 'Access denied'
    }
}
