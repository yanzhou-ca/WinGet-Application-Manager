Describe 'Test-SafePathPolicy reparse-point ancestor walk (I5)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach {
        $script:base = Join-Path ([System.IO.Path]::GetTempPath()) ("wgam-i5-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:base -Force | Out-Null
    }
    AfterEach { Remove-Item -Recurse -Force $script:base -ErrorAction SilentlyContinue }

    It 'detects a junction in an existing ancestor even when the immediate parent does not exist' {
        $real = Join-Path $script:base 'real'
        New-Item -ItemType Directory -Path $real -Force | Out-Null
        $junc = Join-Path $script:base 'junc'
        New-Item -ItemType Junction -Path $junc -Target $real | Out-Null

        # 'newsub' under the junction does not exist yet (the -AllowNonExisting artifact case).
        $target = Join-Path $junc 'newsub\r.json'
        { Test-SafePathPolicy -Path $target -AllowNonExisting -BaseDirectory $script:base } |
            Should -Throw -ExpectedMessage '*reparse point*'
    }

    It 'accepts a clean non-existing path under the base (no reparse points)' {
        $target = Join-Path $script:base 'plain\newsub\r.json'
        { Test-SafePathPolicy -Path $target -AllowNonExisting -BaseDirectory $script:base } | Should -Not -Throw
    }
}
