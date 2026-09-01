Describe 'Test-ModuleIntegrity fail-closed enforcement' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        $script:entry = (Resolve-Path (Join-Path $PSScriptRoot '..\..\winget-gui-manager.ps1')).Path
        $script:realManifest = (Resolve-Path (Join-Path $PSScriptRoot '..\..\manifest.json')).Path

        # Launch the entry script in a child powershell.exe with a chosen manifest, and report
        # whether it loaded. WINGETAPP_HASH_MANIFEST lets us point at a fixture without ever
        # touching the real manifest.json.
        function script:Invoke-EntryWithManifest {
            param([string]$ManifestPath, [string]$Require)
            $cmd = @"
`$env:WINGETAPP_HASH_MANIFEST = '$ManifestPath'
`$env:WINGETAPP_REQUIRE_INTEGRITY = '$Require'
try {
    . '$script:entry' *> `$null
    if (Get-Command Start-ApplicationManager -ErrorAction SilentlyContinue) { 'LOADED' } else { 'NOT_LOADED' }
}
catch { 'BLOCKED' }
"@
            $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command $cmd 2>&1
            return (($out | Where-Object { $_ -match '^(LOADED|NOT_LOADED|BLOCKED)$' } | Select-Object -Last 1) | Out-String).Trim()
        }
    }

    BeforeEach {
        $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("integ-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:tmp -Force | Out-Null
    }
    AfterEach { Remove-Item -Recurse -Force $script:tmp -ErrorAction SilentlyContinue }

    It 'loads with the real manifest and enforcement enabled' {
        Invoke-EntryWithManifest -ManifestPath $script:realManifest -Require '1' | Should -Be 'LOADED'
    }

    It 'refuses to start when the manifest is UNPARSEABLE and enforcement is enabled' {
        # Regression: the parse failure was caught and returned success without consulting
        # WINGETAPP_REQUIRE_INTEGRITY, so corrupting one byte of manifest.json bypassed
        # fail-closed enforcement entirely and tampered modules loaded.
        $corrupt = Join-Path $script:tmp 'corrupt.json'
        Set-Content -LiteralPath $corrupt -Value '{ this is not valid json' -Encoding UTF8
        Invoke-EntryWithManifest -ManifestPath $corrupt -Require '1' | Should -Be 'BLOCKED'
    }

    It 'refuses to start when the manifest has an EMPTY Files array and enforcement is enabled' {
        $empty = Join-Path $script:tmp 'empty.json'
        Set-Content -LiteralPath $empty -Value '{ "Files": [] }' -Encoding UTF8
        Invoke-EntryWithManifest -ManifestPath $empty -Require '1' | Should -Be 'BLOCKED'
    }

    It 'refuses to start when the manifest is MISSING and enforcement is enabled' {
        $missing = Join-Path $script:tmp 'does-not-exist.json'
        Invoke-EntryWithManifest -ManifestPath $missing -Require '1' | Should -Be 'BLOCKED'
    }

    It 'still starts on a corrupt manifest when enforcement is NOT enabled' {
        $corrupt = Join-Path $script:tmp 'corrupt2.json'
        Set-Content -LiteralPath $corrupt -Value '{ nope' -Encoding UTF8
        Invoke-EntryWithManifest -ManifestPath $corrupt -Require '0' | Should -Be 'LOADED'
    }
}
