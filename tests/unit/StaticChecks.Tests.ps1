Describe 'Static source checks' {
    BeforeAll {
        $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
        $script:sourceFiles = @(Get-ChildItem -Path (Join-Path $script:repoRoot 'modules') -Recurse -Filter '*.ps1' -File) +
                              @(Get-Item -LiteralPath (Join-Path $script:repoRoot 'winget-gui-manager.ps1'))

        function script:Get-AstOf {
            param([string]$Path)
            $tokens = $null; $errors = $null
            [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        }

        # Class methods that declare "[int]$x = 5" look fine but PowerShell ignores the default, so any
        # call that omits the argument fails with "Cannot find an overload for ...". Overloads are the fix.
        function script:Get-ClassMethodDefaultFinding {
            param([System.Management.Automation.Language.Ast]$Ast, [string]$FileName)
            $methods = $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionMemberAst] }, $true)
            foreach ($method in $methods) {
                foreach ($parameter in $method.Parameters) {
                    if ($parameter.DefaultValue) {
                        '{0}:{1} {2}(...) declares a default for ${3}' -f $FileName, $method.Extent.StartLineNumber, $method.Name, $parameter.Name.VariablePath.UserPath
                    }
                }
            }
        }

        # Write-LogMessage has exactly: -Message -Level (Info|Success|Warning|Error) -ShowInGUI -ShowPopup.
        # A call with anything else throws a parameter-binding error at the moment something already went wrong.
        function script:Get-LogMessageCallFinding {
            param([System.Management.Automation.Language.Ast]$Ast, [string]$FileName)
            $declared = @('Message', 'Level', 'ShowInGUI', 'ShowPopup', 'Verbose', 'Debug', 'ErrorAction', 'WarningAction',
                          'InformationAction', 'ErrorVariable', 'WarningVariable', 'InformationVariable', 'OutVariable', 'OutBuffer', 'PipelineVariable')
            $levels = @('Info', 'Success', 'Warning', 'Error')
            $calls = $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Write-LogMessage' }, $true)
            foreach ($call in $calls) {
                $elements = $call.CommandElements
                for ($i = 1; $i -lt $elements.Count; $i++) {
                    $element = $elements[$i]
                    if ($element -isnot [System.Management.Automation.Language.CommandParameterAst]) { continue }
                    $name = $element.ParameterName
                    if (-not ($declared | Where-Object { $_ -like "$name*" })) {
                        '{0}:{1} Write-LogMessage has no parameter -{2}' -f $FileName, $element.Extent.StartLineNumber, $name
                    }
                    if ($name -eq 'Level' -and ($i + 1) -lt $elements.Count) {
                        $value = $elements[$i + 1]
                        if ($value -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $value.Value -notin $levels) {
                            '{0}:{1} Write-LogMessage -Level ''{2}'' is not one of {3}' -f $FileName, $element.Extent.StartLineNumber, $value.Value, ($levels -join '/')
                        }
                    }
                }
            }
        }
    }

    Context 'the analyzers themselves' {
        It 'flag a class method default parameter' {
            $ast = [System.Management.Automation.Language.Parser]::ParseInput('class A { [void]M([int]$x = 5) { } }', [ref]$null, [ref]$null)
            @(Get-ClassMethodDefaultFinding -Ast $ast -FileName 'snippet').Count | Should -Be 1
        }

        It 'accept a class method with overloads instead of defaults' {
            $ast = [System.Management.Automation.Language.Parser]::ParseInput('class A { [void]M() { $this.M(5) } [void]M([int]$x) { } }', [ref]$null, [ref]$null)
            @(Get-ClassMethodDefaultFinding -Ast $ast -FileName 'snippet').Count | Should -Be 0
        }

        It 'flag an unknown Write-LogMessage parameter and an invalid level' {
            $code = 'Write-LogMessage "a" -Level Error -StatusMessage "b"; Write-LogMessage "c" -Level Debug; Write-LogMessage "d" -Level Info -ShowPopup $true'
            $ast = [System.Management.Automation.Language.Parser]::ParseInput($code, [ref]$null, [ref]$null)
            @(Get-LogMessageCallFinding -Ast $ast -FileName 'snippet').Count | Should -Be 2
        }
    }

    Context 'the code base' {
        It 'declares no default parameter values on class methods (PowerShell silently ignores them)' {
            $findings = foreach ($file in $script:sourceFiles) {
                Get-ClassMethodDefaultFinding -Ast (Get-AstOf -Path $file.FullName) -FileName $file.Name
            }
            (@($findings) -join [Environment]::NewLine) | Should -BeNullOrEmpty
        }

        It 'only calls Write-LogMessage with parameters and levels it declares' {
            $findings = foreach ($file in $script:sourceFiles) {
                Get-LogMessageCallFinding -Ast (Get-AstOf -Path $file.FullName) -FileName $file.Name
            }
            (@($findings) -join [Environment]::NewLine) | Should -BeNullOrEmpty
        }

        It 'never advertises a Ctrl+letter shortcut (tooltip / help text) that no key handler implements' {
            $wiring = [System.IO.File]::ReadAllText((Join-Path $script:repoRoot 'modules\UI\Handlers\EventWiring.ps1'))
            $uiFiles = Get-ChildItem -Path (Join-Path $script:repoRoot 'modules\UI') -Recurse -Filter '*.ps1' -File |
                Where-Object { $_.Name -notin @('EventWiring.ps1', 'InfoDialogs.ps1') }
            $findings = foreach ($file in $uiFiles) {
                $lineNumber = 0
                foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                    $lineNumber++
                    if ($line -match '^\s*#') { continue }
                    foreach ($m in [regex]::Matches($line, 'Ctrl\+([A-Za-z])\b')) {
                        $letter = $m.Groups[1].Value
                        if ($wiring -notmatch ('(?i)\$ctrl\s+-and\s+\$_\.Key\s+-eq\s+"' + $letter + '"')) {
                            '{0}:{1} advertises Ctrl+{2}, which EventWiring.ps1 does not handle' -f $file.Name, $lineNumber, $letter.ToUpper()
                        }
                    }
                }
            }
            (@($findings) -join [Environment]::NewLine) | Should -BeNullOrEmpty
        }
    }
}
