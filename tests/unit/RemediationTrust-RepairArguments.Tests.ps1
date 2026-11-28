Describe 'RemediationTrust repair argument preservation' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1', 'Infra/WinGet.ps1', 'Infra/RepairEngine.ps1', 'App/Services.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }

        function script:Get-CapturedArgumentValue {
            param([Parameter(Mandatory)][string]$Name)
            $index = [array]::IndexOf($script:capturedRepairArgs, $Name)
            if ($index -lt 0) { throw "Missing repair argument '$Name'." }
            return $script:capturedRepairArgs[$index + 1]
        }
    }

    BeforeEach {
        $script:capturedRepairArgs = $null
        $Script:State.PinRegistry.Clear()
        Mock Write-LogMessage {}
        Mock Invoke-WinGetCommand {
            param($Arguments)
            $script:capturedRepairArgs = @($Arguments)
            [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
        }
    }

    It 'passes the approved source and DesiredVersion to repair' {
        $app = [PSCustomObject]@{
            Name = 'Contoso Tool'; PackageId = 'Contoso.Tool'; Source = 'corp'
            DesiredVersion = '1.2.3'; PinnedVersion = ''
        }

        $result = Invoke-ApplicationRepair -Application $app

        $result.Success | Should -BeTrue
        $script:capturedRepairArgs[0] | Should -Be 'repair'
        Get-CapturedArgumentValue '--source' | Should -Be 'corp'
        Get-CapturedArgumentValue '--version' | Should -Be '1.2.3'
    }

    It 'defaults an unknown repair source to winget' {
        $app = [PSCustomObject]@{
            Name = 'Contoso Tool'; PackageId = 'Contoso.Tool'; Source = 'unknown'
            DesiredVersion = ''; PinnedVersion = ''
        }

        (Invoke-ApplicationRepair -Application $app).Success | Should -BeTrue

        Get-CapturedArgumentValue '--source' | Should -Be 'winget'
        @($script:capturedRepairArgs) | Should -Not -Contain '--version'
    }

    It 'prefers PinnedVersion over DesiredVersion in repair arguments' {
        $app = [PSCustomObject]@{
            Name = 'Contoso Tool'; PackageId = 'Contoso.Tool'; Source = 'corp'
            DesiredVersion = '9.9.9'; PinnedVersion = '2.0.0'
        }

        (Invoke-ApplicationRepair -Application $app).Success | Should -BeTrue

        Get-CapturedArgumentValue '--source' | Should -Be 'corp'
        Get-CapturedArgumentValue '--version' | Should -Be '2.0.0'
    }

    It 'retains Force together with source and version arguments' {
        $app = [PSCustomObject]@{
            Name = 'Contoso Tool'; PackageId = 'Contoso.Tool'; Source = 'winget'
            DesiredVersion = '1.2.3'; PinnedVersion = ''
        }

        (Invoke-ApplicationRepair -Application $app -Force).Success | Should -BeTrue

        Get-CapturedArgumentValue '--source' | Should -Be 'winget'
        Get-CapturedArgumentValue '--version' | Should -Be '1.2.3'
        @($script:capturedRepairArgs) | Should -Contain '--force'
    }

    It 'uses the case-insensitive registry pin for repair ahead of conflicting carried and desired versions' {
        $Script:State.PinRegistry['contoso.tool'] = '3.0.0'
        $app = [PSCustomObject]@{
            Name = 'Contoso Tool'; PackageId = 'Contoso.Tool'; Source = 'corp'
            DesiredVersion = '9.9.9'; PinnedVersion = '8.0.0'
        }

        (Invoke-ApplicationRepair -Application $app).Success | Should -BeTrue

        Get-CapturedArgumentValue '--source' | Should -Be 'corp'
        Get-CapturedArgumentValue '--version' | Should -Be '3.0.0'
    }

    It 'uses the registry pin for both install and upgrade arguments ahead of conflicting requested versions' {
        $Script:State.PinRegistry['contoso.tool'] = '3.0.0'
        foreach ($isUpgrade in @($false, $true)) {
            $app = [PSCustomObject]@{
                Name = 'Contoso Tool'; PackageId = 'Contoso.Tool'; Source = 'corp'
                IsInstalled = $isUpgrade; HasUpdate = $isUpgrade
                DesiredVersion = '9.9.9'; PinnedVersion = '8.0.0'
            }

            $args = @(Get-ApplicationOperationArguments -Application $app -OperationType Install)

            $args[0] | Should -Be $(if ($isUpgrade) { 'upgrade' } else { 'install' })
            $versionIndex = [array]::IndexOf($args, '--version')
            $versionIndex | Should -BeGreaterOrEqual 0
            $args[$versionIndex + 1] | Should -Be '3.0.0'
            @($args | Where-Object { $_ -in @('8.0.0', '9.9.9') }).Count | Should -Be 0
        }
    }
}
