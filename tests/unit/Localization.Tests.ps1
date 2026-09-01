Describe 'Localization loads from Localization.json' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'UI/Resources.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'exposes Localization as a hashtable supporting ContainsKey' {
        Initialize-UIResources
        $Script:State.Localization | Should -BeOfType ([hashtable])
        $Script:State.Localization.ContainsKey('en-US') | Should -Be $true
    }

    It 'exposes LocalizedStrings as a hashtable supporting ContainsKey' {
        Initialize-UIResources
        $Script:State.LocalizedStrings | Should -BeOfType ([hashtable])
        $Script:State.LocalizedStrings.ContainsKey('AppTitle') | Should -Be $true
    }

    It 'loads every culture from the JSON resource' {
        Initialize-UIResources
        foreach ($culture in @('en-US', 'zh-CN', 'ja-JP', 'ko-KR', 'fr-FR', 'de-DE')) {
            $Script:State.Localization.ContainsKey($culture) | Should -Be $true -Because "culture $culture must load"
        }
    }

    It 'returns the English app title for en-US' {
        $Script:State.UICulture = 'en-US'
        Initialize-UIResources
        Get-LocalizedText -Key 'AppTitle' | Should -Be 'WinGet Application Manager'
    }

    It 'preserves non-English strings byte-for-byte through the JSON round trip' {
        $Script:State.UICulture = 'zh-CN'
        Initialize-UIResources
        $expected = [System.Text.Encoding]::UTF8.GetString([byte[]](0xE5, 0xB7, 0xB2, 0xE5, 0xAE, 0x89, 0xE8, 0xA3, 0x85, 0xE5, 0xBA, 0x94, 0xE7, 0x94, 0xA8))
        Get-LocalizedText -Key 'InstalledTab' | Should -Be $expected
    }

    It 'falls back to a neutral culture match' {
        $Script:State.UICulture = 'zh-TW'
        Initialize-UIResources
        $Script:State.LocalizedStrings.ContainsKey('AppTitle') | Should -Be $true
    }

    It 'falls back to en-US for an unknown culture' {
        $Script:State.UICulture = 'xx-YY'
        Initialize-UIResources
        Get-LocalizedText -Key 'AppTitle' | Should -Be 'WinGet Application Manager'
    }

    It 'still starts when the JSON resource is missing' {
        $json = Join-Path (Get-AppModuleRoot) 'UI\Localization.json'
        $backup = "$json.bak"
        Move-Item -LiteralPath $json -Destination $backup -Force
        try {
            $Script:State.UICulture = 'en-US'
            { Initialize-UIResources } | Should -Not -Throw
            Get-LocalizedText -Key 'AppTitle' | Should -Be 'WinGet Application Manager'
        }
        finally { Move-Item -LiteralPath $backup -Destination $json -Force }
    }

    It 'has no non-ASCII bytes left in Resources.ps1' {
        $path = Join-Path (Get-AppModuleRoot) 'UI\Resources.ps1'
        @([System.IO.File]::ReadAllBytes($path) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}
