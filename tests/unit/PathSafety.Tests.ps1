Describe 'Path resolution safety' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        $script:smokePath = Join-Path (Get-AppModuleRoot) '..\scripts\smoke-winget-tools.ps1'
        $tokens = $null
        $parseErrors = $null
        $script:smokeAst = [System.Management.Automation.Language.Parser]::ParseFile($script:smokePath, [ref]$tokens, [ref]$parseErrors)
    }

    It 'resolves TestHelpers module roots literally from a bracketed checkout path' {
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-path[' + [guid]::NewGuid().ToString('N') + ']')
        $testsDir = Join-Path $root 'tests'
        $modulesDir = Join-Path $root 'modules'
        [void][System.IO.Directory]::CreateDirectory($testsDir)
        [void][System.IO.Directory]::CreateDirectory($modulesDir)
        $helper = Join-Path $testsDir 'TestHelpers.ps1'
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\TestHelpers.ps1') -Destination $helper
        try {
            $exe = (Get-Process -Id $PID).Path
            $resolved = & $exe -NoProfile -ExecutionPolicy Bypass -Command ". '$helper'; Get-AppModuleRoot"
            $resolved | Should -Be $modulesDir
        }
        finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'resolves smoke paths against the PowerShell location rather than the process directory' {
        $definition = $script:smokeAst.Find({ param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq 'Resolve-SmokeFilePath' }, $true)
        $body = $definition.Body.GetScriptBlock()
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-smoke-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($root)
        $probe = Join-Path $root 'probe.txt'
        Set-Content -LiteralPath $probe -Value 'x'
        Push-Location $root
        try {
            $resolved = & $body -Name 'Probe' -Path 'probe.txt'
            $resolved | Should -Be $probe
        }
        finally { Pop-Location; Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
