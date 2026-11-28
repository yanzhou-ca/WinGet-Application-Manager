Describe 'ConvertFrom-WinGetTable handles localized headers with ASCII-only source' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        function script:U([byte[]]$b) { [System.Text.Encoding]::UTF8.GetString($b) }
    }

    It 'has no non-ASCII bytes left in Utilities.ps1' {
        $path = Join-Path (Get-AppModuleRoot) 'Core\Utilities.ps1'
        @([System.IO.File]::ReadAllBytes($path) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }

    It 'parses an English winget table unchanged' {
        $table = @(
            "Name                 Id              Version",
            "-----------------------------------------------",
            "Git                  Git.Git         2.43.0"
        ) -join "`n"

        $rows = @(ConvertFrom-WinGetTable -RawText $table)
        $rows.Count      | Should -Be 1
        $rows[0].Name    | Should -Be 'Git'
        $rows[0].Id      | Should -Be 'Git.Git'
        $rows[0].Version | Should -Be '2.43.0'
    }

    It 'maps Chinese headers to Name/Id/Version properties' {
        $name = U(0xE5, 0x90, 0x8D, 0xE7, 0xA7, 0xB0)
        $ver = U(0xE7, 0x89, 0x88, 0xE6, 0x9C, 0xAC)
        $table = @(
            "$name                 Id              $ver",
            "-----------------------------------------------",
            "Git                   Git.Git         2.43.0"
        ) -join "`n"

        $rows = @(ConvertFrom-WinGetTable -RawText $table)
        $rows.Count      | Should -Be 1
        $rows[0].Name    | Should -Be 'Git'
        $rows[0].Id      | Should -Be 'Git.Git'
        $rows[0].Version | Should -Be '2.43.0'
    }

    It 'uses display columns when a wide header precedes later columns' {
        $name = [string][char]0x540D + [char]0x79F0
        $version = [string][char]0x7248 + [char]0x672C
        $appName = [string][char]0x5E94 + [char]0x7528
        $table = @(
            "$name Id $version",
            '------------',
            "$appName App 1.0"
        ) -join "`n"

        $rows = @(ConvertFrom-WinGetTable -RawText $table)

        $rows.Count | Should -Be 1
        $rows[0].Name | Should -Be $appName
        $rows[0].Id | Should -Be 'App'
        $rows[0].Version | Should -Be '1.0'
    }

    It 'maps a Japanese Source header to the Source property' {
        $srcJa = U(0xE3, 0x82, 0xBD, 0xE3, 0x83, 0xBC, 0xE3, 0x82, 0xB9)
        $table = @(
            "Name                  Id              $srcJa",
            "-----------------------------------------------",
            "Git                   Git.Git         winget"
        ) -join "`n"

        $rows = @(ConvertFrom-WinGetTable -RawText $table)
        $rows[0].Source | Should -Be 'winget'
    }

    It 'recognizes a Russian header line via an ASCII-escaped pattern' {
        # The pattern source is pure ASCII; the sample is genuine UTF-8 bytes.
        $imya = U(0xD0, 0x98, 0xD0, 0xBC, 0xD1, 0x8F)
        $pattern = '^\s*' + [regex]::Unescape('\u0418\u043C\u044F') + '\s+(Id|ID)\b'
        "$imya   ID   Version" -match $pattern | Should -Be $true
    }

    It 'maps a German Source header (Quelle) to the Source property' {
        # Regression guard: the ASCII rewrite of the header-to-property switch dropped the
        # German 'Quelle' alternative while keeping 'Kennung' and the German 'Available'.
        # On a German-locale host every row then came back with Source unset, which
        # normalizes downstream to 'unknown' and trips the deployment source policy.
        $table = @(
            "Name                  Id              Quelle",
            "-----------------------------------------------",
            "Git                   Git.Git         winget"
        ) -join "`n"

        $rows = @(ConvertFrom-WinGetTable -RawText $table)
        $rows.Count     | Should -Be 1
        $rows[0].Source | Should -Be 'winget'
    }

    It 'maps a German Available header to the Available property' {
        $verf = [regex]::Unescape('Verf\u00FCgbar')
        $table = @(
            "Name                  Id              $verf",
            "-----------------------------------------------",
            "Git                   Git.Git         2.55.0"
        ) -join "`n"

        $rows = @(ConvertFrom-WinGetTable -RawText $table)
        $rows[0].Available | Should -Be '2.55.0'
    }

    It 'maps a German Id header (Kennung) to the Id property' {
        $table = @(
            "Name                  Kennung         Version",
            "-----------------------------------------------",
            "Git                   Git.Git         2.55.0"
        ) -join "`n"

        $rows = @(ConvertFrom-WinGetTable -RawText $table)
        $rows[0].Id | Should -Be 'Git.Git'
    }
}
