Describe 'Validation fails closed when no meaningful checks run' {
    BeforeAll {
        $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
        $script:invokeTests = Join-Path $script:repoRoot 'scripts\Invoke-Tests.ps1'
        $script:validateRepo = Join-Path $script:repoRoot 'scripts\validate-repo.ps1'
        $script:exe = (Get-Process -Id $PID).Path
    }

    It 'Invoke-Tests exits nonzero for an empty suite' {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-empty-tests-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($dir)
        Set-Content -LiteralPath (Join-Path $dir 'Empty.Tests.ps1') -Value "Describe 'Empty' {}"
        try {
            & $script:exe -NoProfile -ExecutionPolicy Bypass -File $script:invokeTests -Path $dir *> $null
            $LASTEXITCODE | Should -Be 1
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Invoke-Tests exits nonzero when every test is skipped' {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-skipped-tests-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($dir)
        Set-Content -LiteralPath (Join-Path $dir 'Skipped.Tests.ps1') -Value "Describe 'Skipped' { It 'does not run' { Set-ItResult -Skipped } }"
        try {
            & $script:exe -NoProfile -ExecutionPolicy Bypass -File $script:invokeTests -Path $dir *> $null
            $LASTEXITCODE | Should -Be 1
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'validate-repo exits nonzero for dangerous analyzer warnings' {
        $wrapper = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-validate-danger-' + [guid]::NewGuid().ToString('N') + '.ps1')
        $content = "function Invoke-ScriptAnalyzer { [pscustomobject]@{ Severity = 'Warning'; RuleName = 'PSAvoidUsingInvokeExpression'; ScriptName = 'fixture.ps1'; Line = 1; Message = 'danger' } }`r`n& '$($script:validateRepo.Replace("'", "''"))' -SkipTests`r`nexit `$LASTEXITCODE"
        [System.IO.File]::WriteAllText($wrapper, $content)
        try {
            & $script:exe -NoProfile -ExecutionPolicy Bypass -File $wrapper *> $null
            $LASTEXITCODE | Should -Be 1
        }
        finally { Remove-Item -LiteralPath $wrapper -Force -ErrorAction SilentlyContinue }
    }

    It 'validate-repo exits nonzero when analyzer execution throws' {
        $wrapper = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-validate-analyzer-' + [guid]::NewGuid().ToString('N') + '.ps1')
        $content = "function Invoke-ScriptAnalyzer { throw 'analyzer exploded' }`r`n& '$($script:validateRepo.Replace("'", "''"))' -SkipTests`r`nexit `$LASTEXITCODE"
        [System.IO.File]::WriteAllText($wrapper, $content)
        try {
            & $script:exe -NoProfile -ExecutionPolicy Bypass -File $wrapper *> $null
            $LASTEXITCODE | Should -Be 1
        }
        finally { Remove-Item -LiteralPath $wrapper -Force -ErrorAction SilentlyContinue }
    }
}
