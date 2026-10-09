Describe 'ConvertFrom-WinGetTable with real winget table layouts that have no Id column' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'parses `winget source list` (Name / Argument / Explicit)' {
        # Captured from winget 1.29.380.
        $raw = @(
            'Name        Argument                                      Explicit',
            '------------------------------------------------------------------',
            'msstore     https://storeedgefd.dsx.mp.microsoft.com/v9.0 false',
            'winget      https://cdn.winget.microsoft.com/cache        false',
            'winget-font https://cdn.winget.microsoft.com/fonts        true'
        ) -join "`r`n"
        $rows = ConvertFrom-WinGetTable -RawText $raw
        @($rows).Count | Should -Be 3
        $rows[1].Name | Should -Be 'winget'
        $rows[1].Argument | Should -Be 'https://cdn.winget.microsoft.com/cache'
        $rows[2].Explicit | Should -Be 'true'
    }

    It 'parses `winget source list --name` (Field / Value)' {
        $raw = @(
            'Field       Value',
            '--------------------------------------------------',
            'Name        winget',
            'Type        Microsoft.PreIndexed.Package',
            'Argument    https://cdn.winget.microsoft.com/cache',
            'Trust Level Trusted|StoreOrigin',
            'Explicit    false'
        ) -join "`r`n"
        $rows = ConvertFrom-WinGetTable -RawText $raw
        @($rows).Count | Should -Be 5
        ($rows | Where-Object { $_.Field -eq 'Trust Level' }).Value | Should -Be 'Trusted|StoreOrigin'
    }

    It 'parses `winget show --versions` (single Version column after a Found line)' {
        $raw = @(
            'Found Git [Git.Git]',
            'Version',
            '--------',
            '2.55.0.5',
            '2.55.0.4',
            '2.54.0'
        ) -join "`r`n"
        $rows = ConvertFrom-WinGetTable -RawText $raw
        @($rows).Count | Should -Be 3
        $rows[0].Version | Should -Be '2.55.0.5'
        $rows[2].Version | Should -Be '2.54.0'
    }

    It 'parses `winget features` (Feature / Status / Property / Link) after prose lines' {
        $raw = @(
            'The following experimental features are in progress.',
            'They can be configured through the settings file ''winget settings''.',
            '',
            'Feature             Status   Property          Link',
            '------------------------------------------------------------------',
            'Direct MSI          Disabled directMSI         https://aka.ms/winget-settings',
            'Resume              Enabled  resume            https://aka.ms/winget-settings'
        ) -join "`r`n"
        $rows = ConvertFrom-WinGetTable -RawText $raw
        @($rows).Count | Should -Be 2
        $rows[1].Feature | Should -Be 'Resume'
        $rows[1].Status | Should -Be 'Enabled'
    }

    It 'still returns nothing for text that has no table at all' {
        $none = ConvertFrom-WinGetTable -RawText 'No installed package found matching input criteria.'
        @($none).Count | Should -Be 0
    }
}
