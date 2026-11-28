Describe 'Secondary UI safety contracts' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Persistence.ps1','Infra/Reporting.ps1','UI/Components/Tabs.ps1','Bootstrap/EntryPoints.ps1','UI/Handlers/ToolsWindow.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    It 'recognizes the Menu key and Shift+F10 but not unmodified F10' {
        (Test-ContextMenuKey -Key 'Application' -Modifiers ([System.Windows.Input.ModifierKeys]::None)) | Should -BeTrue
        (Test-ContextMenuKey -Key 'F10' -Modifiers ([System.Windows.Input.ModifierKeys]::Shift)) | Should -BeTrue
        (Test-ContextMenuKey -Key 'F10' -Modifiers ([System.Windows.Input.ModifierKeys]::None)) | Should -BeFalse
    }

    It 'saves every modified document, including documents without a tab' {
        $withTab = [PSCustomObject]@{ DisplayName = 'With tab'; IsModified = $true; TabItem = [PSCustomObject]@{} }
        $withoutTab = [PSCustomObject]@{ DisplayName = 'Without tab'; IsModified = $true; TabItem = $null }
        Mock Save-MyApplicationsList { $true }

        $result = Save-AllModifiedDocuments -Documents @($withTab, $withoutTab)

        $result | Should -BeTrue
        Should -Invoke Save-MyApplicationsList -ParameterFilter { $Document.DisplayName -eq 'Without tab' } -Times 1 -Exactly
    }

    It 'omits Explicit for header-only edits and sends it only for an actual change' {
        $sources = @([PSCustomObject]@{ Name = 'corp'; Explicit = $true })
        $unchanged = Get-SourceEditParameters -Name 'corp' -Header 'Authorization: token' -ExplicitChecked $true -Sources $sources
        $changed = Get-SourceEditParameters -Name 'corp' -Header 'Authorization: token' -ExplicitChecked $false -Sources $sources

        $unchanged.ContainsKey('Explicit') | Should -BeFalse
        $unchanged.Header | Should -Be 'Authorization: token'
        $changed.ContainsKey('Explicit') | Should -BeTrue
        $changed.Explicit | Should -BeFalse
    }

    It 'returns false when a Tools export write fails' {
        Mock Write-Utf8NoBomFile { throw 'disk full' }
        Mock Write-LogMessage {}

        (Write-ToolsExportFile -Path 'C:\Temp\export.json' -Content '{}') | Should -BeFalse
    }
}
