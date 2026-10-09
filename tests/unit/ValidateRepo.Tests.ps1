Describe 'scripts/validate-repo.ps1' {
    BeforeAll {
        $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
        $script:script = Join-Path $script:repoRoot 'scripts\validate-repo.ps1'
        $script:exe = (Get-Process -Id $PID).Path
    }

    It 'passes on a clean checkout, from any working directory (structure, syntax and ASCII checks)' {
        # It used to demand docs/ and .github/workflows/ (neither exists) and resolved every path
        # against the current directory, so it failed on a fresh clone and when run from elsewhere.
        Push-Location ([System.IO.Path]::GetTempPath())
        try {
            $output = & $script:exe -NoProfile -ExecutionPolicy Bypass -File $script:script -SkipTests -SkipFormatCheck 2>&1 | Out-String
            $exitCode = $LASTEXITCODE
        }
        finally { Pop-Location }

        $output | Should -Not -Match '\[FAIL\]'
        $output | Should -Match 'All validations passed successfully'
        $exitCode | Should -Be 0
    }

    It 'treats a missing Pester 5 as a failure instead of reporting success without running any test' {
        $text = [System.IO.File]::ReadAllText($script:script)
        # No silent "Pester not available" warning path that still exits 0.
        $text | Should -Not -Match 'Write-WarningMsg "Pester not available'
        $text | Should -Match 'Pester 5'
    }

    It 'does not use Run.Exit, which made Invoke-Pester terminate the script before its own summary' {
        [System.IO.File]::ReadAllText($script:script) | Should -Not -Match 'Run\.Exit\s*='
    }
}
