Describe 'Policy regex allowlist anchoring (I6)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'anchors a regex: package allowlist entry (no substring bypass)' {
        Test-PackagePolicyMatch -PackageId 'Microsoft.Foo'          -Patterns @('regex:Microsoft\..+') | Should -Be $true
        Test-PackagePolicyMatch -PackageId 'Contoso.Microsoft.Evil' -Patterns @('regex:Microsoft\..+') | Should -Be $false
    }

    It 'anchors a regex: source allowlist entry (no substring bypass)' {
        Test-SourcePolicyMatch -Source 'corp'     -AllowedPatterns @('regex:corp') | Should -Be $true
        Test-SourcePolicyMatch -Source 'evilcorp' -AllowedPatterns @('regex:corp') | Should -Be $false
    }

    It 'still honors regexes that carry their own anchors/alternation' {
        Test-PackagePolicyMatch -PackageId 'Git.Git'  -Patterns @('regex:Git\.Git|Foo\.Bar') | Should -Be $true
        Test-PackagePolicyMatch -PackageId 'Evil.Git.Git.Bad' -Patterns @('regex:Git\.Git|Foo\.Bar') | Should -Be $false
    }
}
