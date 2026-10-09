Describe 'Installer cache functions never touch installed packages' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','App/Services.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'

        # Everything below happens inside a scratch root. TEMP and LOCALAPPDATA are redirected so
        # that a regression can only ever damage scratch data, never the real profile.
        $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-cache-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:root)
        $script:saved = @{ TEMP = $env:TEMP; TMP = $env:TMP; LOCALAPPDATA = $env:LOCALAPPDATA }
        $script:fakeTemp = Join-Path $script:root 'Temp'
        $script:fakeLocal = Join-Path $script:root 'Local'
        [void][System.IO.Directory]::CreateDirectory($script:fakeTemp)
        [void][System.IO.Directory]::CreateDirectory($script:fakeLocal)
        $env:TEMP = $script:fakeTemp; $env:TMP = $script:fakeTemp; $env:LOCALAPPDATA = $script:fakeLocal
    }
    AfterAll {
        $env:TEMP = $script:saved.TEMP; $env:TMP = $script:saved.TMP; $env:LOCALAPPDATA = $script:saved.LOCALAPPDATA
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        if ($script:root -and (Test-Path -LiteralPath $script:root)) { [System.IO.Directory]::Delete($script:root, $true) }
    }
    BeforeEach {
        # Safety net: refuse to run a destructive function unless the environment is the scratch one.
        if (-not $env:LOCALAPPDATA.StartsWith($script:root) -or -not $env:TEMP.StartsWith($script:root)) {
            throw "Refusing to run: environment is not redirected to the scratch root."
        }

        $script:installedApp = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages\Vendor.App_Microsoft.Winget.Source_8wekyb3d8bbwe'
        $script:installerDir = Join-Path $env:TEMP 'WinGet\Git.Git.2.55.0'
        foreach ($d in @($script:installedApp, $script:installerDir)) {
            if (Test-Path -LiteralPath $d) { [System.IO.Directory]::Delete($d, $true) }
            [void][System.IO.Directory]::CreateDirectory($d)
        }
        [System.IO.File]::WriteAllText((Join-Path $script:installedApp 'app.exe'), 'installed portable app')
        [System.IO.File]::WriteAllText((Join-Path $script:installerDir 'Git-2.55.0-64-bit.exe'), 'downloaded installer')
    }

    It 'reports the cache root as the winget download folder under TEMP' {
        Get-WinGetInstallerCacheRoot | Should -Be (Join-Path $env:TEMP 'WinGet')
    }

    It 'clears downloaded installers but leaves installed packages untouched' {
        (Clear-InstallerCache -Force) | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:installerDir 'Git-2.55.0-64-bit.exe') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:installedApp 'app.exe') | Should -BeTrue
    }

    It 'lists and sizes only the downloaded installers' {
        $names = @(Get-CachedInstallers | ForEach-Object { $_.Name })
        $names | Should -Contain 'Git-2.55.0-64-bit.exe'
        $names | Should -Not -Contain 'app.exe'
        (Get-CacheSize) | Should -BeLessThan 0.01
    }

    It 'does not follow a junction out of the cache' {
        $outside = Join-Path $script:root 'outside'
        [void][System.IO.Directory]::CreateDirectory($outside)
        [System.IO.File]::WriteAllText((Join-Path $outside 'keep.txt'), 'must survive')
        $link = Join-Path $env:TEMP 'WinGet\linked'
        $null = & cmd.exe /c mklink /J "`"$link`"" "`"$outside`"" 2>&1
        Test-Path -LiteralPath $link | Should -BeTrue

        (Clear-InstallerCache -Force) | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $outside 'keep.txt') | Should -BeTrue
        Test-Path -LiteralPath $link | Should -BeFalse
    }

    It 'reports failure instead of "cleared successfully" when an installer is locked' {
        $locked = Join-Path $script:installerDir 'Git-2.55.0-64-bit.exe'
        $stream = [System.IO.File]::Open($locked, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        try {
            (Clear-InstallerCache -Force) | Should -BeFalse
        }
        finally {
            $stream.Dispose()
        }
        Test-Path -LiteralPath $locked | Should -BeTrue
    }
}
