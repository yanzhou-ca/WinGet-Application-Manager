Describe 'Deployment policy engine' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/WinGet.ps1','App/Services.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData
        function script:New-App { param($Id, $Source = 'winget') $a = [ApplicationInfo]::new($Id, $Id); $a.Source = $Source; $a }
    }
    AfterAll {
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        Remove-Item Env:\WINGETAPP_DEPLOYMENT_POLICY -ErrorAction SilentlyContinue
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }
    BeforeEach {
        $Script:State.DeploymentPolicy = $null
        Remove-Item Env:\WINGETAPP_DEPLOYMENT_POLICY -ErrorAction SilentlyContinue
        Mock Test-IsElevatedSession { $true }
        Mock Write-LogMessage {}
    }

    Context 'Test-DeploymentPreflight honours every list the policy declares' {
        It 'blocks packages that match PackageBlocklistPatterns' {
            $policy = Get-DefaultDeploymentPolicy
            $policy.PackageBlocklistPatterns = @('Evil.*', 'regex:Bad\..+')
            $Script:State.DeploymentPolicy = $policy
            $result = Test-DeploymentPreflight -Applications @((New-App 'Evil.Tool'), (New-App 'Bad.Thing'), (New-App 'Good.App')) -OperationType Install
            $result.Passed | Should -BeFalse
            @($result.BlocklistViolations) | Should -Be @('Evil.Tool', 'Bad.Thing')
        }

        It 'admits only packages that match PackageAllowlistPatterns when it is set' {
            $policy = Get-DefaultDeploymentPolicy
            $policy.PackageAllowlistPatterns = @('Contoso.*')
            $Script:State.DeploymentPolicy = $policy
            $result = Test-DeploymentPreflight -Applications @((New-App 'Contoso.Agent'), (New-App 'Other.App')) -OperationType Install
            @($result.AllowlistViolations) | Should -Be @('Other.App')
            $result.Passed | Should -BeFalse
        }

        It 'treats AllowlistedPackagePatterns as an allowlist while EnforceAllowlistedPackages is on' {
            $policy = Get-DefaultDeploymentPolicy
            $policy.EnforceAllowlistedPackages = $true
            $policy.AllowlistedPackagePatterns = @('Fabrikam.*')
            $Script:State.DeploymentPolicy = $policy
            $result = Test-DeploymentPreflight -Applications @((New-App 'Fabrikam.Suite'), (New-App 'Other.App')) -OperationType Install
            @($result.AllowlistViolations) | Should -Be @('Other.App')
        }

        It 'does not turn the empty default lists into "block everything"' {
            $result = Test-DeploymentPreflight -Applications @((New-App 'Any.App')) -OperationType Install
            $result.Passed | Should -BeTrue
        }

        It 'fails closed when the policy file could not be loaded (PolicyLoadError)' {
            $policy = Get-DefaultDeploymentPolicy
            $policy.PolicyLoadError = 'Unexpected character in JSON'
            $Script:State.DeploymentPolicy = $policy
            $result = Test-DeploymentPreflight -Applications @((New-App 'Any.App')) -OperationType Install
            $result.Passed | Should -BeFalse
            ($result.Errors -join ' ') | Should -Match 'policy.*(could not|failed to) be loaded'
        }
    }

    Context 'Deployment execution enforcement' {
        It 'includes the approved source in install and uninstall arguments' {
            $app = New-App 'Corp.App' 'corp'
            $installArgs = @(Get-ApplicationOperationArguments -Application $app -OperationType Install)
            $uninstallArgs = @(Get-ApplicationOperationArguments -Application $app -OperationType Uninstall)
            $sourceIndex = [array]::IndexOf($installArgs, '--source')
            $sourceIndex | Should -BeGreaterOrEqual 0
            $installArgs[$sourceIndex + 1] | Should -Be 'corp'
            [array]::IndexOf($uninstallArgs, '--source') | Should -BeGreaterOrEqual 0
        }

        It 'uses winget explicitly when an application source is missing or unknown' {
            $app = [ApplicationInfo]::new('Git', 'Git.Git')
            $args = @(Get-ApplicationOperationArguments -Application $app -OperationType Install)
            $sourceIndex = [array]::IndexOf($args, '--source')
            $sourceIndex | Should -BeGreaterOrEqual 0
            $args[$sourceIndex + 1] | Should -Be 'winget'
        }

        It 'blocks an import package from an unauthorized source before invoking WinGet' {
            $policy = Get-DefaultDeploymentPolicy
            $policy.AllowedSources = @('corp')
            $policy.RequireElevationForInstall = $false
            $Script:State.DeploymentPolicy = $policy
            $importPath = Join-Path $script:tmp 'unauthorized-import.json'
            [PSCustomObject]@{
                Packages = @([PSCustomObject]@{ PackageId = 'Evil.App'; Source = 'evil'; Version = '1.0' })
            } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $importPath -Encoding UTF8
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            $result = Import-WinGetPackages -FilePath $importPath

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'source policy|unauthorized source'
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'refuses configuration apply when the deployment policy failed to load' {
            $policy = Get-DefaultDeploymentPolicy
            $policy.PolicyLoadError = 'broken policy'
            $Script:State.DeploymentPolicy = $policy
            $configPath = Join-Path $script:tmp 'config.yml'
            Set-Content -LiteralPath $configPath -Value '# fixture' -Encoding UTF8
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            (Invoke-WinGetConfiguration -FilePath $configPath) | Should -BeFalse
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'refuses configuration history when the operation is disabled by policy' {
            $policy = Get-DefaultDeploymentPolicy
            $policy.AllowConfigurationOperations = $false
            $Script:State.DeploymentPolicy = $policy
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            (Invoke-WinGetConfigurationHistory -HistoryIdentifier 'abc') | Should -BeFalse
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }
    }

    Context 'Import-DeploymentPolicy' {
        It 'loads a valid policy file, including from a path with square brackets' {
            $dir = Join-Path $script:tmp '[policies]'
            [void][System.IO.Directory]::CreateDirectory($dir)
            $file = Join-Path $dir 'policy.json'
            [System.IO.File]::WriteAllText($file, '{ "AllowedSources": ["corp"], "RequireElevationForInstall": false }', (New-Object System.Text.UTF8Encoding $false))
            Import-DeploymentPolicy -PolicyPath $file
            @((Get-DeploymentPolicy).AllowedSources) | Should -Be @('corp')
            (Get-DeploymentPolicy).RequireElevationForInstall | Should -BeFalse
            (Get-DeploymentPolicy).PolicyLoadError | Should -BeNullOrEmpty
        }

        It 'records a load error (and so fails closed) for corrupt JSON' {
            $file = Join-Path $script:tmp 'corrupt.json'
            [System.IO.File]::WriteAllText($file, '{ not json', (New-Object System.Text.UTF8Encoding $false))
            Import-DeploymentPolicy -PolicyPath $file
            (Get-DeploymentPolicy).PolicyLoadError | Should -Not -BeNullOrEmpty
            (Test-DeploymentPreflight -Applications @((New-App 'Any.App')) -OperationType Install).Passed | Should -BeFalse
        }

        It 'records a load error when an explicitly requested file does not exist instead of silently using the open default' {
            Import-DeploymentPolicy -PolicyPath (Join-Path $script:tmp 'missing-policy.json') -Required
            (Get-DeploymentPolicy).PolicyLoadError | Should -Match 'not found'
        }

        It 'warns about keys it does not understand instead of ignoring them silently' {
            $file = Join-Path $script:tmp 'typo.json'
            [System.IO.File]::WriteAllText($file, '{ "AllowedSourcez": ["corp"] }', (New-Object System.Text.UTF8Encoding $false))
            Import-DeploymentPolicy -PolicyPath $file
            Should -Invoke Write-LogMessage -ParameterFilter { $Level -eq 'Warning' -and $Message -match 'AllowedSourcez' } -Times 1 -Exactly
        }
    }

    Context 'Initialize-DeploymentPolicyFromEnvironment (startup)' {
        It 'leaves the built-in policy alone when WINGETAPP_DEPLOYMENT_POLICY is not set' {
            Initialize-DeploymentPolicyFromEnvironment
            $Script:State.DeploymentPolicy | Should -BeNullOrEmpty
        }

        It 'loads the policy file named by WINGETAPP_DEPLOYMENT_POLICY' {
            $file = Join-Path $script:tmp 'env-policy.json'
            [System.IO.File]::WriteAllText($file, '{ "AllowedSources": ["fromenv"] }', (New-Object System.Text.UTF8Encoding $false))
            $env:WINGETAPP_DEPLOYMENT_POLICY = $file
            Initialize-DeploymentPolicyFromEnvironment
            @((Get-DeploymentPolicy).AllowedSources) | Should -Be @('fromenv')
        }

        It 'fails closed when the variable points at a file that is not there' {
            $env:WINGETAPP_DEPLOYMENT_POLICY = (Join-Path $script:tmp 'nowhere.json')
            Initialize-DeploymentPolicyFromEnvironment
            (Get-DeploymentPolicy).PolicyLoadError | Should -Not -BeNullOrEmpty
        }
    }
}
