Describe 'Background job module roots resolve to the modules directory' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
        $script:root = Get-AppModuleRoot
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1',
                'Core/Config.ps1', 'Core/IncrementalState.ps1', 'Core/CacheOptimizer.ps1', 'Core/Monitoring.ps1',
                'Infra/Parser.ps1', 'Infra/WinGet.ps1', 'Infra/CacheManager.ps1', 'Infra/StateStore.ps1',
                'Infra/DependencyResolver.ps1', 'Infra/RepairEngine.ps1', 'App/Services.ps1', 'App/Database.ps1',
                'App/Security.ps1', 'Infra/Persistence.ps1', 'Infra/Reporting.ps1', 'UI/Resources.ps1',
                'UI/Presenters.ps1', 'UI/Components.ps1', 'UI/Handlers.ps1')) {
            . (Join-Path $script:root $m)
        }
    }

    It 'Get-BackgroundModuleRootAbsolute points at a directory containing Core/Types.ps1' {
        $Script:ModuleRootAbsolute = $null
        $resolved = Get-BackgroundModuleRootAbsolute
        Test-Path (Join-Path $resolved 'Core/Types.ps1') | Should -Be $true
    }

    It 'no function in the Handlers tree derives a module root from $PSScriptRoot' {
        # $PSScriptRoot binds to the DEFINING file's directory. Any function that computes
        # "$PSScriptRoot/.." to reach modules/ breaks the moment it moves into a subdirectory.
        # The aggregator itself is exempt: it legitimately uses $PSScriptRoot to locate its
        # own subfolder and to seed Get-BackgroundModuleRootAbsolute.
        $handlerFiles = @()
        $handlerDir = Join-Path $script:root 'UI/Handlers'
        if (Test-Path $handlerDir) {
            $handlerFiles += (Get-ChildItem -LiteralPath $handlerDir -Filter '*.ps1' -File).FullName
        }

        $offenders = @()
        foreach ($file in $handlerFiles) {
            $lines = Get-Content -LiteralPath $file
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($lines[$i] -match '\$PSScriptRoot') {
                    $offenders += ("{0}:{1}" -f (Split-Path $file -Leaf), ($i + 1))
                }
            }
        }
        $offenders -join ', ' | Should -BeNullOrEmpty
    }

    It 'Handlers.ps1 uses $PSScriptRoot only inside Get-BackgroundModuleRootAbsolute' {
        $path = Join-Path $script:root 'UI/Handlers.ps1'
        $t = $null; $e = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$t, [ref]$e)

        $allowed = @('Get-BackgroundModuleRootAbsolute')
        $offenders = @()
        foreach ($fn in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
            if ($allowed -contains $fn.Name) { continue }
            $uses = $fn.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.VariablePath.UserPath -eq 'PSScriptRoot' }, $true)
            if ($uses.Count -gt 0) {
                $offenders += ("{0} (line {1})" -f $fn.Name, $uses[0].Extent.StartLineNumber)
            }
        }
        $offenders -join ', ' | Should -BeNullOrEmpty
    }
}
