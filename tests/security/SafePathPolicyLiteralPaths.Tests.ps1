Describe 'Test-SafePathPolicy treats the path literally (no wildcard interpretation)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach {
        $script:base = Join-Path ([System.IO.Path]::GetTempPath()) ("wgam-lit-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:base -Force | Out-Null
    }
    AfterEach {
        if ($script:base -and (Test-Path -LiteralPath $script:base)) {
            # Remove junctions as links first so the recursive delete never walks through them.
            foreach ($d in [System.IO.Directory]::GetDirectories($script:base)) {
                if (([System.IO.File]::GetAttributes($d) -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { [System.IO.Directory]::Delete($d) }
            }
            [System.IO.Directory]::Delete($script:base, $true)
        }
    }

    It 'accepts an existing file whose name contains square brackets' {
        $file = Join-Path $script:base 'list [2026].json'
        [System.IO.File]::WriteAllText($file, '[]')
        # With -Path, "[2026]" is a character class, so Test-Path looked for "list 2.json" etc. and said
        # "Path does not exist" for a file that is right there.
        Test-SafePathPolicy -Path $file -BaseDirectory $script:base | Should -Be $file
    }

    It 'accepts a file inside a directory whose name contains square brackets' {
        $dir = Join-Path $script:base '[Work Lists]'
        [void][System.IO.Directory]::CreateDirectory($dir)
        $file = Join-Path $dir 'apps.json'
        [System.IO.File]::WriteAllText($file, '[]')
        Test-SafePathPolicy -Path $file -BaseDirectory $script:base | Should -Be $file
    }

    It 'still rejects a path that really does not exist' {
        { Test-SafePathPolicy -Path (Join-Path $script:base 'nope [1].json') -BaseDirectory $script:base } | Should -Throw '*does not exist*'
    }

    It 'still detects a reparse point in a bracketed directory name' {
        $real = Join-Path $script:base 'real'
        [void][System.IO.Directory]::CreateDirectory($real)
        $junction = Join-Path $script:base '[link]'
        New-Item -ItemType Junction -Path $junction -Target $real | Out-Null
        { Test-SafePathPolicy -Path (Join-Path $junction 'x.json') -AllowNonExisting -BaseDirectory $script:base } | Should -Throw '*reparse point*'
    }
}
