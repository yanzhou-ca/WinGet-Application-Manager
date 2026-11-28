Describe 'scripts/Generate-HashManifest.ps1' {
    BeforeAll {
        $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
        $script:generator = Join-Path $script:repoRoot 'scripts\Generate-HashManifest.ps1'
        $script:out = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-manifest-' + [guid]::NewGuid().ToString('N') + '.json')
        & $script:generator -ModuleRoot (Join-Path $script:repoRoot 'modules') -OutputPath $script:out *> $null
    }
    AfterAll { Remove-Item -LiteralPath $script:out -Force -ErrorAction SilentlyContinue }

    It 'writes the manifest as BOM-less UTF-8 on every runtime (the committed file has no BOM)' {
        $bytes = [System.IO.File]::ReadAllBytes($script:out)
        $bytes.Length | Should -BeGreaterThan 100
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
    }

    It 'uses CRLF line endings only, like the committed file pinned by .gitattributes' {
        $text = [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($script:out))
        $text | Should -Not -Match '(?<!\r)\n'
    }

    It 'lists every module file with its real SHA-256 and size' {
        $manifest = [System.IO.File]::ReadAllText($script:out) | ConvertFrom-Json
        $moduleRoot = Join-Path $script:repoRoot 'modules'
        $onDisk = @(Get-ChildItem -LiteralPath $moduleRoot -Recurse -File | Where-Object { $_.Extension -in @('.ps1', '.json') -and $_.Name -notlike '._*' })
        @($manifest.Files).Count | Should -Be $onDisk.Count
        foreach ($entry in $manifest.Files) {
            $path = Join-Path $moduleRoot ($entry.Path -replace '/', '\')
            $entry.Hash | Should -Be (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
            $entry.Size | Should -Be (Get-Item -LiteralPath $path).Length
        }
    }

    It 'fails without writing a manifest when hashing any module fails' {
        $failedOut = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-manifest-failed-' + [guid]::NewGuid().ToString('N') + '.json')
        Mock Get-FileHash { Write-Error 'Simulated hash failure' }
        try {
            { & $script:generator -ModuleRoot (Join-Path $script:repoRoot 'modules') -OutputPath $failedOut } | Should -Throw
            Test-Path -LiteralPath $failedOut | Should -BeFalse
        }
        finally {
            Remove-Item -LiteralPath $failedOut -Force -ErrorAction SilentlyContinue
        }
    }
}
