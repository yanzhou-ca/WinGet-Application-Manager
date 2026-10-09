Describe 'Get-CommandTimeoutSeconds' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $script:savedCulture = [System.Threading.Thread]::CurrentThread.CurrentCulture
    }
    AfterAll {
        [System.Threading.Thread]::CurrentThread.CurrentCulture = $script:savedCulture
        Remove-Item Env:\WINGETAPP_TIMEOUT_WINGETINSTALL -ErrorAction SilentlyContinue
    }

    It 'gives installs enough time for large products (Visual Studio, Office) before the process tree is killed' {
        # Killing winget after the timeout also kills the installer it launched, leaving a half-installed product.
        (Get-CommandTimeoutSeconds -TimeoutKey 'WinGetInstall') | Should -BeGreaterOrEqual 1800
    }

    It 'has dedicated, generous timeouts for import and download instead of sharing the install key' {
        (Get-CommandTimeoutSeconds -TimeoutKey 'WinGetImport') | Should -BeGreaterOrEqual 1800
        (Get-CommandTimeoutSeconds -TimeoutKey 'WinGetDownload') | Should -BeGreaterOrEqual 900
    }

    It 'uses the caller fallback for a key that is not configured' {
        (Get-CommandTimeoutSeconds -TimeoutKey 'NoSuchOperation' -FallbackSeconds 77) | Should -Be 77
    }

    It 'honours the WINGETAPP_TIMEOUT_* environment override' {
        $env:WINGETAPP_TIMEOUT_WINGETINSTALL = '123'
        try { (Get-CommandTimeoutSeconds -TimeoutKey 'WinGetInstall') | Should -Be 123 }
        finally { Remove-Item Env:\WINGETAPP_TIMEOUT_WINGETINSTALL -ErrorAction SilentlyContinue }
    }

    It 'honours the environment override on a Turkish-locale machine (dotted/dotless I)' {
        $env:WINGETAPP_TIMEOUT_WINGETINSTALL = '456'
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('tr-TR')
            (Get-CommandTimeoutSeconds -TimeoutKey 'WinGetInstall') | Should -Be 456
        }
        finally {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = $script:savedCulture
            Remove-Item Env:\WINGETAPP_TIMEOUT_WINGETINSTALL -ErrorAction SilentlyContinue
        }
    }
}
