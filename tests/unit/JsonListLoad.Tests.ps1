Describe 'Test-JsonValidity / ConvertFrom-Json -Depth on Windows PowerShell 5.1' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Persistence.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'accepts a valid application-list JSON (ConvertFrom-Json -Depth is PS 6+ only)' {
        $result = Test-JsonValidity -JsonContent '[{"PackageId":"Git.Git","Name":"Git"},{"PackageId":"7zip.7zip","Name":"7-Zip"}]'
        $result.IsValid | Should -Be $true
    }

    It 'still rejects malformed JSON' {
        (Test-JsonValidity -JsonContent '{ not valid json ]').IsValid | Should -Be $false
    }
}
