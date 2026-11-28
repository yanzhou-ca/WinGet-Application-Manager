# Regression tests for defects found while reviewing the security-remediation change set.
# Each Describe pins one defect so it cannot silently return.

Describe 'Uninstall arguments do not force a source onto source-less apps' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach { $Script:State.PinRegistry.Clear() }

    It 'omits --source when uninstalling an app winget lists without a source (<Source>)' -ForEach @(
        @{ Source = '' }, @{ Source = 'unknown' }
    ) {
        $app = [ApplicationInfo]::new('Legacy Tool', 'ARP\Machine\X64\LegacyTool')
        $app.Source = $Source
        $app.IsInstalled = $true

        $arguments = @(Get-ApplicationOperationArguments -Application $app -OperationType Uninstall)

        $arguments | Should -Not -Contain '--source'
        $arguments[0] | Should -Be 'uninstall'
    }

    It 'still passes a known source to uninstall' {
        $app = [ApplicationInfo]::new('Store App', '9NBLGGH4NNS1')
        $app.Source = 'msstore'
        $arguments = @(Get-ApplicationOperationArguments -Application $app -OperationType Uninstall)
        $arguments[[array]::IndexOf($arguments, '--source') + 1] | Should -Be 'msstore'
    }

    It 'keeps pinning an unknown install source to winget' {
        $app = [ApplicationInfo]::new('Git', 'Git.Git')
        $arguments = @(Get-ApplicationOperationArguments -Application $app -OperationType Install)
        $arguments[[array]::IndexOf($arguments, '--source') + 1] | Should -Be 'winget'
    }
}

Describe 'Get-WinGetConfiguredSourceDetails' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'parses winget source export output into SourceDetails keyed case-insensitively by name' {
        $output = @(
            '{"Arg":"https://storeedgefd.dsx.mp.microsoft.com/v9.0","Data":"","Explicit":false,"Identifier":"StoreEdgeFD","Name":"msstore","Priority":0,"TrustLevel":["Trusted"],"Type":"Microsoft.Rest"}'
            '{"Arg":"https://cdn.winget.microsoft.com/cache","Data":"Microsoft.Winget.Source_8wekyb3d8bbwe","Explicit":false,"Identifier":"Microsoft.Winget.Source_8wekyb3d8bbwe","Name":"winget","Priority":0,"TrustLevel":["Trusted","StoreOrigin"],"Type":"Microsoft.PreIndexed.Package"}'
            'not json'
            '{"Name":"incomplete"}'
        ) -join "`r`n"
        Mock Export-WinGetSource { [PSCustomObject]@{ Success = $true; Output = $output; ErrorMessage = '' } }

        $details = Get-WinGetConfiguredSourceDetails

        $details.Count | Should -Be 2
        $details.ContainsKey('WINGET') | Should -BeTrue
        $details['winget'].Identifier | Should -Be 'Microsoft.Winget.Source_8wekyb3d8bbwe'
        $details['winget'].Argument | Should -Be 'https://cdn.winget.microsoft.com/cache'
        $details['winget'].Type | Should -Be 'Microsoft.PreIndexed.Package'
        $details['msstore'].Type | Should -Be 'Microsoft.Rest'
    }

    It 'throws instead of guessing when the source export fails' {
        Mock Export-WinGetSource { [PSCustomObject]@{ Success = $false; Output = ''; ErrorMessage = 'boom' } }
        { Get-WinGetConfiguredSourceDetails } | Should -Throw '*boom*'
    }
}

Describe 'Settings persistence after the merge-on-save change' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Core/Config.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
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
        $Script:State.SettingsFilePath = Join-Path $script:tmp ("settings-" + [guid]::NewGuid().ToString('N') + ".json")
        Mock Write-LogMessage {}
    }

    It 'saves and reloads a category that has a single keyword (passed as a bare string)' {
        $mappings = (Get-DefaultSettings).CategoryMappings
        $mappings['Solo'] = 'onlyone'

        (Save-Settings -Settings @{ CategoryMappings = $mappings } -PassThru) | Should -BeTrue
        $loaded = Get-ApplicationSettings

        @($loaded.CategoryMappings['Solo']) | Should -Be @('onlyone')
    }

    It 'loads a legacy settings file whose single-keyword category is a string without dropping the rest' {
        $json = '{"CategoryMappings":{"Solo":"kw","Multi":["a","b"]},"DeletedCategories":[]}'
        [System.IO.File]::WriteAllText($Script:State.SettingsFilePath, $json, (New-Object System.Text.UTF8Encoding $false))

        $loaded = Get-ApplicationSettings

        @($loaded.CategoryMappings['Solo']) | Should -Be @('kw')
        @($loaded.CategoryMappings['Multi']) | Should -Be @('a', 'b')
    }

    It 'persists the removal of a custom category instead of merging it back from disk' {
        $all = (Get-DefaultSettings).CategoryMappings
        $all['CustomKeep'] = @('keep')
        $all['CustomDrop'] = @('drop')
        Save-Settings -Settings @{ CategoryMappings = $all }

        $kept = (Get-DefaultSettings).CategoryMappings
        $kept['CustomKeep'] = @('keep')
        $removed = Get-RemovedSettingsCategory -OriginalItems @([PSCustomObject]@{ Key = 'CustomKeep' }, [PSCustomObject]@{ Key = 'CustomDrop' }) -NewMappings $kept
        Save-Settings -Settings @{ CategoryMappings = $kept; DeletedCategories = $removed }
        $loaded = Get-ApplicationSettings

        $removed | Should -Be @('CustomDrop')
        $loaded.CategoryMappings.ContainsKey('CustomKeep') | Should -BeTrue
        $loaded.CategoryMappings.ContainsKey('CustomDrop') | Should -BeFalse
    }

    It 'lets a deleted built-in category be re-created' {
        $withoutBrowser = (Get-DefaultSettings).CategoryMappings
        $withoutBrowser.Remove('Browser')
        Save-Settings -Settings @{ CategoryMappings = $withoutBrowser }
        (Get-ApplicationSettings).CategoryMappings.ContainsKey('Browser') | Should -BeFalse

        $restored = (Get-DefaultSettings).CategoryMappings
        Save-Settings -Settings @{ CategoryMappings = $restored }

        (Get-ApplicationSettings).CategoryMappings.ContainsKey('Browser') | Should -BeTrue
    }
}

Describe 'State store reads back what it writes' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/StateStore.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }
    BeforeEach {
        $script:tmp = Use-TempAppData
        $Script:State.AllApplications.Clear()
        $Script:State.PinRegistry.Clear()
        $Script:State.DeploymentHistory.Clear()
        $Script:State.OpenDocuments.Clear()
        $Script:StateStoreBaseline = $null
        Mock Write-LogMessage {}
    }
    AfterEach { Restore-TempAppData; if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) } }

    It 'round-trips a deployment history entry whose result carried no error text' {
        Add-DeploymentHistory -Result ([PSCustomObject]@{
            PackageId = 'Git.Git'; Name = 'Git'; Operation = 'Install'; Success = $true
            ExitCode = 0; DurationMs = 1234; ErrorMessage = $null
        })
        Save-ApplicationState -Force
        $Script:State.DeploymentHistory.Clear()

        Restore-ApplicationState

        $Script:State.DeploymentHistory.Count | Should -Be 1
        $Script:State.DeploymentHistory[0].ErrorMessage | Should -Be ''
        @(Get-ChildItem -LiteralPath (Split-Path (Get-StateStorePath)) -Filter '*.unreadable-*').Count | Should -Be 0
    }

    It 'accepts JSON null in optional text and numeric fields' {
        $state = '{"SchemaVersion":2,"DeploymentHistory":[{"TimestampUtc":"2026-01-01T00:00:00Z","PackageId":"A.App","Operation":"Install","Success":true,"Name":null,"ErrorMessage":null,"ExitCode":null,"DurationMs":null}],"OpenDocuments":[{"FilePath":null,"DisplayName":"Untitled-1","IsModified":false,"PackageIds":[]}]}' |
            ConvertFrom-Json

        { Test-ApplicationStateShape -LoadedState $state } | Should -Not -Throw
    }

    It 'merges one history entry seen as a [datetime] from disk and as a string in memory exactly once' {
        $stamp = [datetime]::SpecifyKind([datetime]'2026-03-04T05:06:07.1234567', [System.DateTimeKind]::Utc)
        $fromDisk = [PSCustomObject]@{ TimestampUtc = $stamp; PackageId = 'A.App'; Operation = 'Install'; Success = $true }
        $inMemory = [PSCustomObject]@{ TimestampUtc = $stamp.ToString('o'); PackageId = 'A.App'; Operation = 'Install'; Success = $true }
        $later = [PSCustomObject]@{ TimestampUtc = $stamp.AddMinutes(1).ToString('o'); PackageId = 'B.App'; Operation = 'Install'; Success = $true }

        $merged = @(Merge-StateDeploymentHistory -Existing @($later, $fromDisk) -Local @($inMemory))

        $merged.Count | Should -Be 2
        $merged[0].PackageId | Should -Be 'A.App'
        $merged[1].PackageId | Should -Be 'B.App'
    }
}

Describe 'Report files can be overwritten' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Reporting.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('report-overwrite-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:tmp)
    }
    AfterAll { if (Test-Path -LiteralPath $script:tmp) { [System.IO.Directory]::Delete($script:tmp, $true) } }

    It 'replaces an existing report and leaves no temporary file behind' {
        $path = Join-Path $script:tmp 'report.md'
        [System.IO.File]::WriteAllText($path, 'old')

        Write-ReportAtomicFile -Path $path -Content 'new'

        [System.IO.File]::ReadAllText($path) | Should -Be 'new'
        @(Get-ChildItem -LiteralPath $script:tmp -Filter '*.tmp').Count | Should -Be 0
    }
}

Describe 'Background jobs run with the configured policy and pins' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('job-policy-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:tmp)
        $script:savedPolicyPath = $env:WINGETAPP_DEPLOYMENT_POLICY
        $script:savedSigned = $env:WINGETAPP_REQUIRE_SIGNED_POLICY

        function script:Get-FunctionAst {
            param([string]$RelativePath, [string]$Name)
            $tokens = $null; $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path (Get-AppModuleRoot) $RelativePath), [ref]$tokens, [ref]$errors)
            return $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $Name }, $true)
        }
    }
    AfterAll {
        $env:WINGETAPP_DEPLOYMENT_POLICY = $script:savedPolicyPath
        $env:WINGETAPP_REQUIRE_SIGNED_POLICY = $script:savedSigned
        $Script:State.DeploymentPolicy = $null
        $Script:State.PinRegistry.Clear()
        if (Test-Path -LiteralPath $script:tmp) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }

    It 'reloads the policy named by WINGETAPP_DEPLOYMENT_POLICY and seeds the captured pins' {
        $policyPath = Join-Path $script:tmp 'policy.json'
        [System.IO.File]::WriteAllText($policyPath, '{"AllowPackageImport": false}')
        $env:WINGETAPP_DEPLOYMENT_POLICY = $policyPath
        $env:WINGETAPP_REQUIRE_SIGNED_POLICY = '0'
        $Script:State.DeploymentPolicy = $null
        $Script:State.PinRegistry.Clear()
        Mock Write-LogMessage {}

        Initialize-BackgroundJobDeploymentContext -PinRegistry @{ 'Git.Git' = '2.40.0' }

        (Get-DeploymentPolicy).AllowPackageImport | Should -BeFalse
        $Script:State.PinRegistry['Git.Git'] | Should -Be '2.40.0'
    }

    It 'Get-PinRegistrySnapshot copies the live registry' {
        $Script:State.PinRegistry.Clear()
        $Script:State.PinRegistry['A.App'] = '1.0'
        $snapshot = Get-PinRegistrySnapshot
        $Script:State.PinRegistry['A.App'] = '2.0'
        $snapshot['A.App'] | Should -Be '1.0'
    }

    It '<Function> initializes the deployment context inside its job' -ForEach @(
        @{ Function = 'Start-ApplicationImport'; File = 'UI/Handlers/EventWiring.ps1' }
        @{ Function = 'Start-ToolsMutation'; File = 'UI/Handlers/ToolsWindow.ps1' }
    ) {
        $function = Get-FunctionAst -RelativePath $File -Name $Function
        $function | Should -Not -BeNullOrEmpty
        $function.Extent.Text | Should -Match 'Initialize-BackgroundJobDeploymentContext -PinRegistry \$PinRegistry'
        $function.Extent.Text | Should -Match '\(Get-PinRegistrySnapshot\)'
    }

    It 'Start-ToolsMutation shows results by default' {
        $function = Get-FunctionAst -RelativePath 'UI/Handlers/ToolsWindow.ps1' -Name 'Start-ToolsMutation'
        $parameter = $function.Body.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'ShowResult' }
        $parameter.StaticType | Should -Be ([bool])
        $parameter.DefaultValue.Extent.Text | Should -Be '$true'
    }
}

Describe 'Main window Closing handler' {
    It 'cancels through named event args, never through $_ inside the catch block' {
        . "$PSScriptRoot/../TestHelpers.ps1"
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path (Get-AppModuleRoot) 'Bootstrap/EntryPoints.ps1'), [ref]$tokens, [ref]$errors)
        $closing = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Member.Extent.Text -eq 'Add_Closing'
        }, $true)
        $handler = $closing.Arguments[0].ScriptBlock

        $handler.ParamBlock | Should -Not -BeNullOrEmpty
        $handler.Extent.Text | Should -Not -Match '\$_\.Cancel'
        $handler.Extent.Text | Should -Match '\$closingArgs\.Cancel = \$true'
    }
}

Describe 'Elevated winget resolution trusts the App Execution Alias through its package' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach {
        $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ('alias-trust-' + [guid]::NewGuid().ToString('N'))
        $script:savedLocal = $env:LOCALAPPDATA
        $script:savedProgramFiles = $env:ProgramFiles
        $script:savedPath = $env:PATH
        $env:LOCALAPPDATA = Join-Path $script:root 'local'
        $env:ProgramFiles = Join-Path $script:root 'pf'
        $env:PATH = Join-Path $script:root 'empty'
        $script:alias = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
        $script:packageExe = Join-Path $env:ProgramFiles 'WindowsApps\Microsoft.DesktopAppInstaller_1.30.310.0_x64__8wekyb3d8bbwe\winget.exe'
        foreach ($file in @($script:alias, $script:packageExe)) {
            [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $file))
            [System.IO.File]::WriteAllText($file, 'x')
        }
        $Script:WinGetTrustedAppInstallerPath = $null
        Mock Test-IsElevatedSession { $true }
        # The real alias is an AppExecLink reparse point that cannot be opened for reading.
        Mock Get-Item -ParameterFilter { $LiteralPath -eq $script:alias } {
            [PSCustomObject]@{ Attributes = [System.IO.FileAttributes]'Archive, ReparsePoint' }
        }
        Mock Get-WinGetAppInstallerExecutable { $script:packageExe }
    }
    AfterEach {
        $env:LOCALAPPDATA = $script:savedLocal
        $env:ProgramFiles = $script:savedProgramFiles
        $env:PATH = $script:savedPath
        $Script:WinGetTrustedAppInstallerPath = $null
        Remove-Item -LiteralPath $script:root -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'returns the alias when the registered App Installer winget.exe is validly signed' {
        Mock Get-AuthenticodeSignature {
            if ($LiteralPath -eq $script:alias) { throw [System.IO.IOException]::new('The file cannot be accessed by the system.') }
            [PSCustomObject]@{ Status = 'Valid' }
        }

        Get-WinGetExecutablePath | Should -Be ([System.IO.Path]::GetFullPath($script:alias))
    }

    It 'rejects the alias when the package signature is not valid' {
        Mock Get-AuthenticodeSignature {
            if ($LiteralPath -eq $script:alias) { throw [System.IO.IOException]::new('The file cannot be accessed by the system.') }
            [PSCustomObject]@{ Status = 'HashMismatch' }
        }

        Get-WinGetExecutablePath | Should -BeNullOrEmpty
    }

    It 'rejects the alias when the App Installer package lives outside Program Files\WindowsApps' {
        $elsewhere = Join-Path $script:root 'elsewhere\winget.exe'
        [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $elsewhere))
        [System.IO.File]::WriteAllText($elsewhere, 'x')
        Mock Get-WinGetAppInstallerExecutable { $elsewhere }
        Mock Get-AuthenticodeSignature { [PSCustomObject]@{ Status = 'Valid' } } -ParameterFilter { $LiteralPath -ne $script:alias }
        Mock Get-AuthenticodeSignature { throw [System.IO.IOException]::new('The file cannot be accessed by the system.') } -ParameterFilter { $LiteralPath -eq $script:alias }

        # The package directory itself is still a valid elevated candidate; the alias is not.
        Get-WinGetExecutablePath | Should -Not -Be ([System.IO.Path]::GetFullPath($script:alias))
    }
}

Describe 'Observability data sanitizing is bounded' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'keeps a PSObject-wrapped value type as the value' {
        $wrapped = [psobject]42
        $result = ConvertTo-ObservabilitySafeData -Value @{ Count = $wrapped }
        $result.Count | Should -Be 42
        $result.Count | Should -BeOfType [int]
    }

    It 'terminates on a cyclic object graph' {
        $node = [PSCustomObject]@{ Name = 'a'; Next = $null }
        $node.Next = $node

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $result = ConvertTo-ObservabilitySafeData -Value @{ Node = $node }
        $sw.Stop()

        $result.Node.Name | Should -Be 'a'
        $sw.Elapsed.TotalSeconds | Should -BeLessThan 10
    }
}
