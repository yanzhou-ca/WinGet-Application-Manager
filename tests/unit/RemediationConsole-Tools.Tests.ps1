Describe 'RemediationConsole tool boundaries and literal paths' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        $script:moduleRoot = Get-AppModuleRoot
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1','App/Database.ps1','Infra/Persistence.ps1','Infra/Reporting.ps1','Console/Mode.ps1')) {
            . (Join-Path $script:moduleRoot $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData
    }
    AfterAll {
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }
    BeforeEach {
        $Script:State.PinRegistry.Clear()
        $Script:WinGetCapabilities = [PSCustomObject]@{
            Version = 'Unknown'; SupportsSourceAgreements = $false; SupportsPackageAgreements = $false
        }
        Mock Write-LogMessage {}
    }

    Context 'required values' {
        It 'rejects <Description> value <Value>' -ForEach @(
            @{ Description = 'name'; Value = $null },
            @{ Description = 'name'; Value = '' },
            @{ Description = 'name'; Value = '   ' },
            @{ Description = 'source name'; Value = '-Force' },
            @{ Description = 'source name'; Value = "winget`n--force" },
            @{ Description = 'package ID'; Value = ' --source=evil' },
            @{ Description = 'history identifier'; Value = '--history' }
        ) {
            Test-ConsoleRequiredValue -Value $Value -Description $Description | Should -BeFalse
        }

        it 'accepts ordinary names, package IDs, and history identifiers' -ForEach @(
            @{ Value = 'winget' },
            @{ Value = 'Microsoft.PowerShell' },
            @{ Value = 'history-2026-01' }
        ) {
            Test-ConsoleRequiredValue -Value $Value -Description 'value' | Should -BeTrue
        }
    }

    Context 'source export' {
        It 'returns false and writes no file when requested output is empty' {
            $ConsoleSubAction = 'Export'
            $ConsoleSourceName = 'winget'
            $ConsoleSourceExportPath = Join-Path $script:tmp 'sources [empty].json'
            Mock Export-WinGetSource { [PSCustomObject]@{ Success = $true; Output = ''; ErrorMessage = '' } }

            Invoke-ConsoleSourceTool | Should -BeFalse

            Test-Path -LiteralPath $ConsoleSourceExportPath | Should -BeFalse
        }

        it 'writes a bracketed requested source export path literally' {
            $ConsoleSubAction = 'Export'
            $ConsoleSourceName = 'winget'
            $ConsoleSourceExportPath = Join-Path $script:tmp 'sources [1]\export [winget].json'
            Mock Export-WinGetSource { [PSCustomObject]@{ Success = $true; Output = '{"Sources":[]}'; ErrorMessage = '' } }

            Invoke-ConsoleSourceTool | Should -BeTrue

            [System.IO.File]::ReadAllText($ConsoleSourceExportPath) | Should -Be '{"Sources":[]}'
        }
    }

    Context 'configure actions' {
        It 'returns false for Configure Show when validation status is Invalid' {
            $ConsoleSubAction = 'Show'
            $ConsoleConfigurationPath = Join-Path $script:tmp 'config [1].yml'
            Mock Get-WinGetConfiguration { [PSCustomObject]@{ FilePath = $ConsoleConfigurationPath; ValidationStatus = 'Invalid' } }

            Invoke-ConsoleConfigureTool | Should -BeFalse
        }

        it 'resolves Configure Test input and checks a bracketed path literally' {
            $ConsoleSubAction = 'Test'
            $ConsoleConfigurationPath = Join-Path $script:tmp 'config [literal].yml'
            [System.IO.File]::WriteAllText($ConsoleConfigurationPath, 'resources: []')
            $script:configureArgs = $null
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $script:configureArgs = @($Arguments)
                return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            Invoke-ConsoleConfigureTool | Should -BeTrue

            $script:configureArgs | Should -Be @('configure', 'test', '--file', $ConsoleConfigurationPath)
            Should -Invoke Invoke-WinGetCommand -Times 1 -Exactly
        }

        it 'does not invoke Configure Test for a missing bracketed input' {
            $ConsoleSubAction = 'Test'
            $ConsoleConfigurationPath = Join-Path $script:tmp 'missing [literal].yml'
            Mock Invoke-WinGetServiceCommand { throw 'Missing input must not reach winget.' }

            Invoke-ConsoleConfigureTool | Should -BeFalse
            Should -Invoke Invoke-WinGetServiceCommand -Times 0 -Exactly
        }
    }

    Context 'DSC v3 output directory' {
        it 'forwards the exact existing bracketed output directory to winget' {
            $ConsoleDscResource = 'package'
            $ConsoleDscOutputDirectory = Join-Path $script:tmp '[dsc output]'
            [void][System.IO.Directory]::CreateDirectory($ConsoleDscOutputDirectory)
            $script:dscArgs = $null
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $script:dscArgs = @($Arguments)
                return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            Invoke-ConsoleDscV3Tool | Should -BeTrue

            $script:dscArgs | Should -Be @('dscv3', 'package', '--manifest', '--output', $ConsoleDscOutputDirectory)
            Should -Invoke Invoke-WinGetCommand -Times 1 -Exactly
        }

        it 'creates and forwards the exact missing bracketed DSC output directory' {
            $ConsoleDscResource = 'package'
            $ConsoleDscOutputDirectory = Join-Path $script:tmp '[dsc parent]\new [output]'
            $script:dscArgs = $null
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $script:dscArgs = @($Arguments)
                return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            Invoke-ConsoleDscV3Tool | Should -BeTrue

            Test-Path -LiteralPath $ConsoleDscOutputDirectory -PathType Container | Should -BeTrue
            $script:dscArgs | Should -Be @('dscv3', 'package', '--manifest', '--output', $ConsoleDscOutputDirectory)
            Should -Invoke Invoke-WinGetCommand -Times 1 -Exactly
        }
    }

    Context 'deployment script export' {
        BeforeEach {
            $JsonFilePath = Join-Path $script:tmp 'input [apps].json'
            [System.IO.File]::WriteAllText($JsonFilePath, '[{"PackageId":"A.App","Name":"A"}]')
        }

        it 'exports through bracketed input and output paths' {
            $ConsoleExportScriptPath = Join-Path $script:tmp 'output [scripts]\deploy [one]'

            Invoke-ConsoleExportScript | Should -BeTrue

            Test-Path -LiteralPath ($ConsoleExportScriptPath + '.ps1') -PathType Leaf | Should -BeTrue
        }

        it 'revalidates the final extension-appended path and refuses a junction' {
            $outside = Join-Path $script:tmp 'outside-scripts'
            [void][System.IO.Directory]::CreateDirectory($outside)
            $link = Join-Path $script:tmp 'blocked.ps1'
            New-Item -ItemType Junction -Path $link -Target $outside | Out-Null
            $ConsoleExportScriptPath = Join-Path $script:tmp 'blocked'
            $script:exportError = ''
            Mock Write-LogMessage { param($Message, $Level) $script:exportError = $Message }
            try {
                Invoke-ConsoleExportScript | Should -BeFalse

                $script:exportError | Should -Match 'reparse point'
                @([System.IO.Directory]::GetFiles($outside)).Count | Should -Be 0
            }
            finally {
                [System.IO.Directory]::Delete($link)
            }
        }
    }

    Context 'optional identifier routing' {
        It 'rejects <Value> for Source <SubAction> instead of invoking winget' -ForEach @(
            @{ SubAction = 'Update'; Value = '   ' },
            @{ SubAction = 'Update'; Value = '--force' },
            @{ SubAction = 'Reset'; Value = '   ' },
            @{ SubAction = 'Reset'; Value = '--force' },
            @{ SubAction = 'Export'; Value = '   ' },
            @{ SubAction = 'Export'; Value = '--force' }
        ) {
            $ConsoleSubAction = $SubAction
            $ConsoleSourceName = $Value
            Mock Update-WinGetSource { $true }
            Mock Reset-WinGetSource { $true }
            Mock Export-WinGetSource { [PSCustomObject]@{ Success = $true; Output = 'sources'; ErrorMessage = '' } }

            Invoke-ConsoleSourceTool | Should -BeFalse
            Should -Invoke Update-WinGetSource -Times 0 -Exactly
            Should -Invoke Reset-WinGetSource -Times 0 -Exactly
            Should -Invoke Export-WinGetSource -Times 0 -Exactly
        }

        It 'rejects <Value> in Pin List filters' -ForEach @(
            @{ PackageId = '   '; Source = '' },
            @{ PackageId = '--exact'; Source = '' },
            @{ PackageId = ''; Source = '   ' },
            @{ PackageId = ''; Source = '--exact' }
        ) {
            $ConsoleSubAction = 'List'
            $ConsolePinPackageId = $PackageId
            $ConsolePinSource = $Source
            Mock Get-WinGetPins { @() }

            Invoke-ConsolePinTool | Should -BeFalse
            Should -Invoke Get-WinGetPins -Times 0 -Exactly
        }

        it 'rejects <Value> in Pin Reset source filter' -ForEach @(
            @{ Value = '   ' },
            @{ Value = '--exact' }
        ) {
            $ConsoleSubAction = 'Reset'
            $ConsolePinSource = $Value
            Mock Reset-WinGetPins { $true }

            Invoke-ConsolePinTool | Should -BeFalse
            Should -Invoke Reset-WinGetPins -Times 0 -Exactly
        }

        it 'rejects <Value> instead of exporting every configuration' -ForEach @(
            @{ Value = '   ' },
            @{ Value = '--all' }
        ) {
            $ConsoleSubAction = 'Export'
            $ConsoleConfigurationOutputPath = Join-Path $script:tmp 'configuration [export].yml'
            $ConsoleConfigurationPackageId = $Value
            Mock Export-WinGetConfiguration { $true }

            Invoke-ConsoleConfigureTool | Should -BeFalse
            Should -Invoke Export-WinGetConfiguration -Times 0 -Exactly
        }

        it 'rejects leading-dash module and resource names' -ForEach @(
            @{ Module = '--all'; Resource = 'package' },
            @{ Module = 'Configure'; Resource = '--all' }
        ) {
            $ConsoleSubAction = 'Export'
            $ConsoleConfigurationOutputPath = Join-Path $script:tmp 'configuration [resource].yml'
            $ConsoleConfigurationModule = $Module
            $ConsoleConfigurationResource = $Resource
            Mock Export-WinGetConfiguration { $true }

            Invoke-ConsoleConfigureTool | Should -BeFalse
            Should -Invoke Export-WinGetConfiguration -Times 0 -Exactly
        }
    }

    Context 'shared WinGet option value guard' {
        it 'rejects empty, option-like, control, and direction-override values' -ForEach @(
            @{ Value = $null },
            @{ Value = '' },
            @{ Value = '   ' },
            @{ Value = '--force' },
            @{ Value = "`t--force" },
            @{ Value = "winget`n--force" },
            @{ Value = "winget`0" },
            @{ Value = (([char]0x202E).ToString() + 'winget') }
        ) {
            Test-WinGetOptionValue -Value $Value -Description 'option value' | Should -BeFalse
        }

        it 'allows legitimate names, URLs, headers, and version ranges' -ForEach @(
            @{ Value = 'winget' },
            @{ Value = 'Microsoft.PowerShell' },
            @{ Value = 'https://example.test/feed/index.json?a=1&b=2' },
            @{ Value = '\\server\share\source' },
            @{ Value = 'Authorization: Basic dXNlcjpwYXNz; X-Mode=strict' },
            @{ Value = '1.2.3' },
            @{ Value = '1.2.*' },
            @{ Value = '[1.0,2.0)' }
        ) {
            Test-WinGetOptionValue -Value $Value -Description 'option value' | Should -BeTrue
        }
    }

    Context 'service value validation' {
        it 'rejects a leading-dash <VersionProperty> before building operation arguments' -ForEach @(
            @{ VersionProperty = 'DesiredVersion' },
            @{ VersionProperty = 'PinnedVersion' }
        ) {
            $app = [PSCustomObject]@{
                Name = 'A'; PackageId = 'A.App'; Source = 'winget'; IsInstalled = $false; HasUpdate = $false
                DesiredVersion = ''; PinnedVersion = ''
            }
            $app.$VersionProperty = '--force'

            { Get-ApplicationOperationArguments -Application $app -OperationType Install } | Should -Throw '*dash*'
        }

        it 'rejects an unsafe source <Field> value before invoking winget' -ForEach @(
            @{ Field = 'Name'; Value = (([char]0x202E).ToString() + 'winget') },
            @{ Field = 'Argument'; Value = "https://example.test/feed`n--force" },
            @{ Field = 'Type'; Value = '--force' },
            @{ Field = 'Header'; Value = '--force' },
            @{ Field = 'Header'; Value = "Authorization: Bearer token`r`nInjected: value" }
        ) {
            $sourceParams = @{ Name = 'winget'; Argument = 'https://example.test/feed' }
            $sourceParams[$Field] = $Value
            Mock Invoke-WinGetServiceCommand { throw 'Unsafe source value reached winget.' }

            Add-WinGetSource @sourceParams | Should -BeFalse
            Should -Invoke Invoke-WinGetServiceCommand -Times 0 -Exactly
        }

        it 'rejects an unsafe source edit header before invoking winget' {
            Mock Invoke-WinGetServiceCommand { throw 'Unsafe header reached winget.' }

            Edit-WinGetSource -Name 'winget' -Header "Authorization: Bearer token`nInjected: value" | Should -BeFalse
            Should -Invoke Invoke-WinGetServiceCommand -Times 0 -Exactly
        }

        it 'rejects a leading-dash pin version before invoking winget' {
            Mock Invoke-WinGetServiceCommand { throw 'Unsafe pin version reached winget.' }

            Add-WinGetPin -PackageId 'A.App' -Version '--force' | Should -BeFalse
            Should -Invoke Invoke-WinGetServiceCommand -Times 0 -Exactly
        }

        it 'rejects an unsafe <Field> in application details before invoking winget' -ForEach @(
            @{ Field = 'PackageId'; Value = '--exact' },
            @{ Field = 'Version'; Value = '--force' },
            @{ Field = 'Source'; Value = '--force' }
        ) {
            $detailsParams = @{ PackageId = 'A.App'; Version = '1.0'; Source = 'winget' }
            $detailsParams[$Field] = $Value
            Mock Invoke-WinGetCommand { throw 'Unsafe detail option reached winget.' }

            Get-ApplicationDetails @detailsParams | Should -BeNullOrEmpty
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        it 'rejects <Case> in native export Source before invoking winget' -ForEach @(
            @{ Case = 'a leading-dash output option'; Value = '--output=injected.json' },
            @{ Case = 'a whitespace-prefixed output option'; Value = ' --output=injected.json' },
            @{ Case = 'a Unicode line separator'; Value = ('corp' + [char]0x2028 + '--include-versions') }
        ) {
            $outputPath = Join-Path $script:tmp 'export [source].json'
            $script:issuedExportArgs = $null
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $script:issuedExportArgs = @($Arguments)
                return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            $result = Export-WinGetNativeFormat -FilePath $outputPath -Source $Value

            $script:issuedExportArgs | Should -BeNullOrEmpty
            $result | Should -BeFalse
        }

        it 'captures final winget args for a legitimate custom native export source' {
            $outputPath = Join-Path $script:tmp 'export [custom source].json'
            $script:issuedExportArgs = $null
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $script:issuedExportArgs = @($Arguments)
                return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            Export-WinGetNativeFormat -FilePath $outputPath -IncludeVersions -Source 'Contoso Private' | Should -BeTrue

            $script:issuedExportArgs | Should -Be @('export', '--output', $outputPath, '--include-versions', '--source', 'Contoso Private')
        }

        it 'rejects an unsafe <Field> for installer download before invoking winget' -ForEach @(
            @{ Field = 'Version'; Value = '--force' },
            @{ Field = 'Architecture'; Value = '--force' },
            @{ Field = 'Scope'; Value = '--force' },
            @{ Field = 'InstallerType'; Value = '--force' }
        ) {
            $app = [ApplicationInfo]::new('A', 'A.App'); $app.Source = 'winget'
            $downloadParams = @{ Application = $app; Version = '1.0'; Architecture = 'x64'; Scope = 'user'; InstallerType = 'msi' }
            $downloadParams[$Field] = $Value
            Mock Invoke-WinGetCommand { throw 'Unsafe download option reached winget.' }

            (Save-ApplicationInstaller @downloadParams).Success | Should -BeFalse
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        it 'rejects an unsafe <Field> for version queries before invoking winget' -ForEach @(
            @{ Field = 'PackageId'; Value = '--exact' },
            @{ Field = 'Source'; Value = '--force' }
        ) {
            $versionParams = @{ PackageId = 'A.App'; Source = 'winget' }
            $versionParams[$Field] = $Value
            Mock Invoke-WinGetQuery { throw 'Unsafe version option reached winget.' }

            Get-ApplicationVersions @versionParams | Should -BeNullOrEmpty
            Should -Invoke Invoke-WinGetQuery -Times 0 -Exactly
        }

        it 'rejects an unsafe source details name before invoking winget' {
            Mock Invoke-WinGetQuery { throw 'Unsafe source name reached winget.' }

            Get-WinGetSourceDetails -Name '--force' | Should -BeNullOrEmpty
            Should -Invoke Invoke-WinGetQuery -Times 0 -Exactly
        }

        it 'rejects an unsafe administrator setting name in <Command>' -ForEach @(
            @{ Command = 'Set-WinGetAdminSetting' },
            @{ Command = 'Reset-WinGetAdminSetting' }
        ) {
            Mock Test-IsElevatedSession { $true }
            Mock Invoke-WinGetServiceCommand { [PSCustomObject]@{ Success = $false; ExitCode = -1; Output = ''; ErrorMessage = 'unsafe setting' } }

            (& $Command -Name '--force').Success | Should -BeFalse
            Should -Invoke Invoke-WinGetServiceCommand -Times 0 -Exactly
        }

        it 'rejects an unsafe configure export <Field> before invoking winget' -ForEach @(
            @{ Field = 'Module'; Value = '--all' },
            @{ Field = 'Resource'; Value = '--all' }
        ) {
            $exportParams = @{ OutputPath = (Join-Path $script:tmp 'configuration [safe].yml'); Module = 'Configure'; Resource = 'package' }
            $exportParams[$Field] = $Value
            Mock Invoke-WinGetServiceCommand { throw 'Unsafe configure option reached winget.' }

            Export-WinGetConfiguration @exportParams | Should -BeFalse
            Should -Invoke Invoke-WinGetServiceCommand -Times 0 -Exactly
        }

        it 'forwards legitimate URLs, header syntax, and version ranges unchanged' {
            $script:issuedCommands = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $script:issuedCommands.Add([object]@($Arguments)) | Out-Null
                return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }
            $header = 'Authorization: Basic dXNlcjpwYXNz; X-Mode=strict'
            $argument = 'https://example.test/feed/index.json?a=1&b=2'

            Add-WinGetSource -Name 'corp' -Argument $argument -Type 'Microsoft.Rest' -TrustLevel trusted -Header $header -Explicit | Should -BeTrue
            Add-WinGetPin -PackageId 'A.App' -Version '[1.0,2.0)' -Source 'corp' -Installed | Should -BeTrue

            $script:issuedCommands.Count | Should -Be 2
            $script:issuedCommands[0] | Should -Be @('source', 'add', '--name', 'corp', '--arg', $argument, '--type', 'Microsoft.Rest', '--trust-level', 'trusted', '--header', $header, '--explicit')
            $script:issuedCommands[1] | Should -Be @('pin', 'add', '--id', 'A.App', '--exact', '--version', '[1.0,2.0)', '--source', 'corp', '--installed')
        }

        it 'rejects a leading-dash source name before invoking winget' {
            Mock Invoke-WinGetServiceCommand { throw 'Invalid source name reached winget.' }

            Add-WinGetSource -Name '--explicit' -Argument 'https://example.test/source' | Should -BeFalse
            Should -Invoke Invoke-WinGetServiceCommand -Times 0 -Exactly
        }

        it 'rejects a leading-dash source argument before invoking winget' {
            Mock Invoke-WinGetServiceCommand { throw 'Invalid source argument reached winget.' }

            Add-WinGetSource -Name 'winget' -Argument '--trust-level=trusted' | Should -BeFalse
            Should -Invoke Invoke-WinGetServiceCommand -Times 0 -Exactly
        }

        it 'rejects leading-dash pin package and source filters' -ForEach @(
            @{ PackageId = '--source'; Source = '' },
            @{ PackageId = 'A.App'; Source = '--exact' }
        ) {
            Mock Invoke-WinGetQuery { throw 'Invalid pin filter reached winget.' }

            { Get-WinGetPins -PackageId $PackageId -Source $Source -ThrowOnError } | Should -Throw
            Should -Invoke Invoke-WinGetQuery -Times 0 -Exactly
        }

        it 'rejects leading-dash package IDs and sources when building operation arguments' -ForEach @(
            @{ PackageId = '--exact'; Source = 'winget' },
            @{ PackageId = 'A.App'; Source = '--exact' }
        ) {
            $app = [ApplicationInfo]::new('A', $PackageId)
            $app.Source = $Source

            { Get-ApplicationOperationArguments -Application $app -OperationType Install } | Should -Throw '*dash*'
        }

        it 'rejects a leading-dash source update name before invoking winget' {
            Mock Invoke-WinGetCommand { throw 'Invalid source update reached winget.' }

            Update-WinGetSource -Name '--force' | Should -BeFalse
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        it 'rejects whitespace and leading-dash search terms without a query' -ForEach @(
            @{ SearchTerm = '   ' },
            @{ SearchTerm = '--exact' }
        ) {
            Mock Invoke-WinGetQuery { throw 'Invalid search term reached winget.' }

            $result = Search-WinGetApplications -SearchTerm $SearchTerm

            @($result).Count | Should -Be 1
            $result | Should -BeNullOrEmpty
            Should -Invoke Invoke-WinGetQuery -Times 0 -Exactly
        }
    }
}
