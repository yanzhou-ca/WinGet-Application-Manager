Describe 'Resource monitor process safety' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        $script:monitorPath = Join-Path (Get-AppModuleRoot) '..\monitoring\Watch-AppResources.ps1'
        $tokens = $null
        $parseErrors = $null
        $script:monitorAst = [System.Management.Automation.Language.Parser]::ParseFile($script:monitorPath, [ref]$tokens, [ref]$parseErrors)
    }

    function script:Get-MonitorFunctionBody {
        param([string]$Name)
        $definition = $script:monitorAst.Find({ param($Node) $Node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq $Name }, $true)
        if (-not $definition) { throw "Monitor function '$Name' is not defined." }
        return $definition.Body.GetScriptBlock()
    }

    It 'recognizes the primary Windows PowerShell host as well as pwsh' {
        $body = Get-MonitorFunctionBody -Name 'Get-AppProcess'
        Mock Get-Process {
            param($Name)
            $names = @($Name)
            @(
                [PSCustomObject]@{ Name = 'pwsh'; MainWindowTitle = 'Other window' },
                [PSCustomObject]@{ Name = 'powershell'; MainWindowTitle = 'WinGet Application Manager - Test' }
            ) | Where-Object { $names -contains $_.Name }
        }

        $process = & $body

        $process.Name | Should -Be 'powershell'
    }

    It 'closes only the tracked process instance' {
        $body = Get-MonitorFunctionBody -Name 'Stop-AppProcessInstance'
        $target = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c','ping -n 30 127.0.0.1','>NUL' -PassThru -WindowStyle Hidden
        $unrelated = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c','ping -n 30 127.0.0.1','>NUL' -PassThru -WindowStyle Hidden
        try {
            & $body -Process $target

            $target.WaitForExit(5000) | Should -BeTrue
            $unrelated.HasExited | Should -BeFalse
        }
        finally {
            if (-not $target.HasExited) { $target.Kill() }
            if (-not $unrelated.HasExited) { $unrelated.Kill() }
        }
    }
}
