Describe 'ConvertFrom-WinGetJson' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/Parser.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'parses a WinGet 1.6+ Sources-wrapped payload into normalized rows' {
        $json = '{"Sources":[{"SourceName":"winget","Packages":[{"PackageIdentifier":"Git.Git","PackageName":"Git","Version":"2.55"}]}]}'
        $rows = ConvertFrom-WinGetJson -RawText $json
        $rows.Count | Should -Be 1
        $rows[0].Id | Should -Be 'Git.Git'
        $rows[0].Source | Should -Be 'winget'
    }

    It 'returns an empty array for blank input' {
        (ConvertFrom-WinGetJson -RawText '').Count | Should -Be 0
    }
}
