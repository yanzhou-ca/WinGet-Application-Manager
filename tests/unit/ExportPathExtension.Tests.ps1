Describe 'Export dialog file name follows the chosen format' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','UI/Handlers/ExportDialog.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'maps every format in the dialog to its file extension' -ForEach @(
        @{ Index = 0; Ext = '.json' }       # winget native
        @{ Index = 1; Ext = '.json' }       # custom list
        @{ Index = 2; Ext = '.ps1' }
        @{ Index = 3; Ext = '.bat' }
        @{ Index = 4; Ext = '.csv' }
        @{ Index = 5; Ext = '.html' }
        @{ Index = 6; Ext = '.md' }
        @{ Index = 7; Ext = '.spdx.json' }
        @{ Index = 8; Ext = '.cdx.json' }
    ) {
        Get-ExportFormatExtension -FormatIndex $Index | Should -Be $Ext
    }

    It 'switches the default file name to the new format' -ForEach @(
        @{ Index = 2; Expected = 'C:\Docs\exported-apps.ps1' }
        @{ Index = 3; Expected = 'C:\Docs\exported-apps.bat' }
        @{ Index = 7; Expected = 'C:\Docs\exported-apps.spdx.json' }
    ) {
        Set-ExportPathExtension -Path 'C:\Docs\exported-apps.json' -FormatIndex $Index | Should -Be $Expected
    }

    It 'replaces a compound SBOM extension cleanly when the format changes again' {
        Set-ExportPathExtension -Path 'C:\Docs\exported-apps.spdx.json' -FormatIndex 5 | Should -Be 'C:\Docs\exported-apps.html'
        Set-ExportPathExtension -Path 'C:\Docs\exported-apps.cdx.json' -FormatIndex 0 | Should -Be 'C:\Docs\exported-apps.json'
    }

    It 'leaves a file name the user typed with an unrelated extension alone' {
        Set-ExportPathExtension -Path 'C:\Docs\inventory.txt' -FormatIndex 2 | Should -Be 'C:\Docs\inventory.txt'
    }

    It 'reapplies the selected format after a browse selection' {
        Set-ExportDialogPathFromSelection -Path 'C:\Docs\exported-apps.json' -FormatIndex 2 | Should -Be 'C:\Docs\exported-apps.ps1'
    }

    It 'handles an empty path and a path without a directory' {
        Set-ExportPathExtension -Path '' -FormatIndex 2 | Should -Be ''
        Set-ExportPathExtension -Path 'apps.json' -FormatIndex 4 | Should -Be 'apps.csv'
    }
}
