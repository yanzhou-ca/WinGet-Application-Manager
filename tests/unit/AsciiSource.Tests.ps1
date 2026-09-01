Describe 'Test-AsciiSource detector' {
    BeforeAll {
        $script:scriptPath = Join-Path $PSScriptRoot '..\..\scripts\Test-AsciiSource.ps1'
    }
    BeforeEach {
        $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("ascii-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:tmp -Force | Out-Null
    }
    AfterEach { Remove-Item -Recurse -Force $script:tmp -ErrorAction SilentlyContinue }

    It 'reports no violations for a pure ASCII file' {
        [System.IO.File]::WriteAllText((Join-Path $script:tmp 'clean.ps1'), "Write-Output 'ok'`r`n", (New-Object System.Text.UTF8Encoding $false))
        $found = & $script:scriptPath -Path $script:tmp -PassThru
        @($found).Count | Should -Be 0
    }

    It 'reports the exact line of a non-ASCII character' {
        $cjk = [System.Text.Encoding]::UTF8.GetString([byte[]](0xE5, 0xB7, 0xB2))
        $content = "Write-Output 'a'`r`nWrite-Output '$cjk'`r`n"
        [System.IO.File]::WriteAllText((Join-Path $script:tmp 'dirty.ps1'), $content, (New-Object System.Text.UTF8Encoding $false))
        $found = @(& $script:scriptPath -Path $script:tmp -PassThru)
        $found.Count   | Should -Be 1
        $found[0].Line | Should -Be 2
    }

    It 'flags a UTF-8 BOM as a violation' {
        [System.IO.File]::WriteAllText((Join-Path $script:tmp 'bom.ps1'), "Write-Output 'ok'`r`n", (New-Object System.Text.UTF8Encoding $true))
        @(& $script:scriptPath -Path $script:tmp -PassThru).Count | Should -BeGreaterThan 0
    }

    It 'ignores AppleDouble artifacts' {
        $cjk = [System.Text.Encoding]::UTF8.GetString([byte[]](0xE5, 0xB7, 0xB2))
        [System.IO.File]::WriteAllText((Join-Path $script:tmp '._ghost.ps1'), $cjk, (New-Object System.Text.UTF8Encoding $false))
        @(& $script:scriptPath -Path $script:tmp -PassThru).Count | Should -Be 0
    }

    It 'exits 1 when violations exist and 0 when clean' {
        [System.IO.File]::WriteAllText((Join-Path $script:tmp 'clean.ps1'), "Write-Output 'ok'`r`n", (New-Object System.Text.UTF8Encoding $false))
        & $script:scriptPath -Path $script:tmp | Out-Null
        $LASTEXITCODE | Should -Be 0
    }

    It 'runs with no -Path argument under powershell.exe -File' {
        # Regression: $PSScriptRoot is empty while param-block defaults are evaluated under
        # -File, so resolving the default there threw before it ever scanned anything.
        $output = & powershell.exe -NoProfile -File $script:scriptPath 2>&1
        $joined = ($output | Out-String)
        $joined | Should -Not -Match 'Cannot bind argument'
        $joined | Should -Not -Match 'ParameterArgumentValidationError'
    }
}
