Describe 'Settings persistence' {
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
    }

    It 'round-trips non-ASCII keywords unchanged (UTF-8 is read back as UTF-8 on every runtime)' {
        # Built from code points: repo sources must stay ASCII (scripts/Test-AsciiSource.ps1).
        $cjk = -join (0x65E5, 0x672C, 0x8A9E | ForEach-Object { [char]$_ })
        $accented = 'caf' + [char]0x00E9
        Save-Settings -Settings @{ CategoryMappings = @{ Custom = @($cjk, $accented) } }
        $loaded = Get-ApplicationSettings
        $loaded.CategoryMappings.Custom | Should -Contain $cjk
        $loaded.CategoryMappings.Custom | Should -Contain $accented
    }

    It 'does not resurrect a default category the user deleted' {
        $defaults = Get-DefaultSettings
        $victim = @($defaults.CategoryMappings.Keys)[0]
        $kept = @{}
        foreach ($key in $defaults.CategoryMappings.Keys) {
            if ($key -ne $victim) { $kept[$key] = @($defaults.CategoryMappings[$key]) }
        }
        Save-Settings -Settings @{ CategoryMappings = $kept }
        $loaded = Get-ApplicationSettings
        $loaded.CategoryMappings.ContainsKey($victim) | Should -BeFalse
        $loaded.CategoryMappings.Count | Should -Be $kept.Count
    }

    It 'still adds categories that a newer app version introduces (never saved, never deleted)' {
        $defaults = Get-DefaultSettings
        $subset = @{}
        $first = @($defaults.CategoryMappings.Keys)[0]
        $subset[$first] = @($defaults.CategoryMappings[$first])
        # Simulate a settings file written by an older build: only one category, no deletion record.
        $json = @{ CategoryMappings = $subset } | ConvertTo-Json -Depth 5
        [System.IO.File]::WriteAllText($Script:State.SettingsFilePath, $json, (New-Object System.Text.UTF8Encoding $false))
        $loaded = Get-ApplicationSettings
        $loaded.CategoryMappings.Count | Should -Be $defaults.CategoryMappings.Count
    }

    It 'returns false when the settings file cannot be replaced' {
        $Script:State.SettingsFilePath = $script:tmp

        $result = Save-Settings -Settings @{ CategoryMappings = @{} } -PassThru

        $result -is [bool] | Should -BeTrue
        $result | Should -BeFalse
    }

    It 'keeps user edits to a default category' {
        $defaults = Get-DefaultSettings
        $name = @($defaults.CategoryMappings.Keys)[0]
        $all = @{}
        foreach ($key in $defaults.CategoryMappings.Keys) { $all[$key] = @($defaults.CategoryMappings[$key]) }
        $all[$name] = @('only-this-keyword')
        Save-Settings -Settings @{ CategoryMappings = $all }
        $loaded = Get-ApplicationSettings
        @($loaded.CategoryMappings[$name]) | Should -Be @('only-this-keyword')
    }
}
