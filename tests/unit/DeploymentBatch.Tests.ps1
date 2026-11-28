Describe 'New-DeploymentBatchContent + Write-TextFileNoBom (batch export)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Persistence.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'produces a batch file: @echo off, header count, and a winget install per app' {
        $git = [ApplicationInfo]::new('Git', 'Git.Git')
        $sz = [ApplicationInfo]::new('7-Zip', '7zip.7zip'); $sz.DesiredVersion = '24.00'; $sz.Source = 'msstore'
        $content = New-DeploymentBatchContent -Applications @($git, $sz) -ListName 'My Apps'

        $content | Should -Match '^@echo off'
        $content | Should -Match 'Application count: 2'
        $content | Should -Match 'winget install --id Git\.Git'
        $content | Should -Match 'winget install --id 7zip\.7zip'
        $content | Should -Match '--version 24\.00'
        $content | Should -Match '--source msstore'
    }

    It 'throws on a PackageId with injection characters' {
        $bad = [ApplicationInfo]::new('Bad', 'Git.Git & del')
        { New-DeploymentBatchContent -Applications @($bad) -ListName 'x' } | Should -Throw
    }

    It 'rejects a DesiredVersion that injects additional WinGet options' {
        $bad = [ApplicationInfo]::new('Bad', 'Bad.App')
        $bad.DesiredVersion = '1.0 --source Attacker.Source --force'
        { New-DeploymentBatchContent -Applications @($bad) -ListName 'x' } | Should -Throw
    }

    It 'rejects a Source value that injects additional WinGet options' {
        $bad = [ApplicationInfo]::new('Bad', 'Bad.App')
        $bad.Source = 'corp --accept-package-agreements'
        { New-DeploymentBatchContent -Applications @($bad) -ListName 'x' } | Should -Throw
    }

    It 'Write-TextFileNoBom writes UTF-8 without a BOM' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("wgam-bom-" + [guid]::NewGuid().ToString('N') + ".bat")
        try {
            Write-TextFileNoBom -Path $tmp -Content "@echo off`r`necho hi"
            $bytes = [System.IO.File]::ReadAllBytes($tmp)
            ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -Be $false
            ([System.IO.File]::ReadAllText($tmp)) | Should -Match '^@echo off'
        }
        finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }

    It 'switches the console to UTF-8 with absolute System32 chcp.com before any winget output' {
        $content = New-DeploymentBatchContent -Applications @([ApplicationInfo]::new('Git', 'Git.Git')) -ListName 'x'
        $lines = @($content -split '\r?\n')
        $chcpLine = '"%SystemRoot%\System32\chcp.com" 65001 >nul'
        $echoIndex = [Array]::IndexOf($lines, '@echo off')
        $chcpIndex = [Array]::IndexOf($lines, $chcpLine)
        $wingetIndex = [Array]::FindIndex($lines, [Predicate[string]]{ param($line) $line -match 'winget install' })

        $chcpIndex | Should -BeGreaterThan $echoIndex
        $chcpIndex | Should -BeLessThan $wingetIndex
    }

    It 'preserves CJK application names verbatim' {
        # CJK name built from code points: repo .ps1 sources must stay ASCII (scripts/Test-AsciiSource.ps1)
        $cjkName = -join (0x54D4, 0x54E9, 0x54D4, 0x54E9 | ForEach-Object { [char]$_ })
        $content = New-DeploymentBatchContent -Applications @([ApplicationInfo]::new($cjkName, 'Bilibili.Bilibili')) -ListName 'x'
        $content.Contains($cjkName) | Should -Be $true
    }

    It 'emits CRLF line endings only (cmd labels break in LF-only files)' {
        $content = New-DeploymentBatchContent -Applications @([ApplicationInfo]::new('Git', 'Git.Git')) -ListName 'x'
        $stripped = $content -replace "`r`n", ''
        $stripped | Should -Not -Match "`n"
        $stripped | Should -Not -Match "`r"
    }

    It 'Write-TextFileNoBom round-trips CJK content as BOM-less UTF-8' {
        $cjk = -join (0x54D4, 0x54E9 | ForEach-Object { [char]$_ })
        $expected = "@echo off`r`n`"%SystemRoot%\System32\chcp.com`" 65001 >nul`r`necho $cjk"
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("wgam-cjk-" + [guid]::NewGuid().ToString('N') + ".bat")
        try {
            Write-TextFileNoBom -Path $tmp -Content $expected
            $bytes = [System.IO.File]::ReadAllBytes($tmp)
            ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -Be $false
            [System.Text.Encoding]::UTF8.GetString($bytes) | Should -Be $expected
        }
        finally { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}
