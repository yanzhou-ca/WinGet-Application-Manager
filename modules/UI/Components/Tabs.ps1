function Test-ContextMenuKey {
    [CmdletBinding()]
    param([string]$Key, [System.Windows.Input.ModifierKeys]$Modifiers)

    return ($Key -eq 'Application' -or ($Key -eq 'F10' -and ($Modifiers -band [System.Windows.Input.ModifierKeys]::Shift) -ne 0))
}

<#
.SYNOPSIS
    Creates a new application ListView with GridView and context menu.
.DESCRIPTION
    Creates a virtualized ListView configured with the UpdatableItemStyle and
    a GridView layout based on the view type. Attaches context menu and keyboard
    handlers for selecting and managing applications.
.PARAMETER ViewType
    The type of view determining column configuration: Installed, Search, or Document.
#>
function New-ApplicationListView {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ViewType)

$effectiveColors = [AppConfiguration]::GetEffectiveColors()
$emptyStateText = switch ($ViewType) {
    'Installed' { Get-LocalizedText -Key 'EmptyStateInstalled' -Fallback 'No installed applications to show. Refresh the database or run a search.' }
    'Search' { Get-LocalizedText -Key 'EmptyStateSearch' -Fallback 'Search results will appear here after a WinGet search.' }
    'Document' { Get-LocalizedText -Key 'EmptyStateDocument' -Fallback 'This list is empty. Add applications from search or installed apps.' }
    default { Get-LocalizedText -Key 'EmptyStateEmpty' -Fallback 'No applications to show.' }
}
$listView = New-Object System.Windows.Controls.ListView -Property @{
    SelectionMode = "Single"; BorderThickness = "0"; Margin = "1"; Padding = "0"
    Tag = $emptyStateText
    Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.CardBackground)
}
$listView.SetValue([System.Windows.Controls.VirtualizingStackPanel]::IsVirtualizingProperty, $true)
$listView.SetValue([System.Windows.Controls.VirtualizingStackPanel]::VirtualizationModeProperty, [System.Windows.Controls.VirtualizationMode]::Recycling)
$listView.SetValue([System.Windows.Controls.ScrollViewer]::CanContentScrollProperty, $true)

if ($Script:State.GUI.Window -and $Script:State.GUI.Window.Resources) {
    $listStyle = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.ApplicationListViewStyle)
    if ($listStyle) { $listView.Style = $listStyle }

    $style = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.UpdatableItemStyle)
    if ($style) { $listView.ItemContainerStyle = $style }
}

$listView.View = New-ApplicationGridView -ListView $listView -ViewType $ViewType
return $listView

}

<#
.SYNOPSIS
    Creates a new application tab for the main tab control.
.DESCRIPTION
    Creates a TabItem containing a ListView for displaying applications.
    The tab header is localized based on the tab type.
.PARAMETER TabType
    The type of tab: Installed or Search.
#>
function New-ApplicationTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TabType)

$tabHeader = Get-LocalizedText -Key "SearchTab" -Fallback "Search Results"
if ($TabType -eq "Installed") { $tabHeader = Get-LocalizedText -Key "InstalledTab" -Fallback "Installed Apps" }
$tabItem = New-Object System.Windows.Controls.TabItem -Property @{
    Header = $tabHeader; Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.S)"; MinWidth = 150
}

$listView = New-ApplicationListView -ViewType $TabType

if ($TabType -eq "Installed") {
    $Script:State.GUI.ApplicationsList = $listView
} else {
    $Script:State.GUI.SearchResultsList = $listView
}

$tabItem.Content = $listView

$listView.Add_ContextMenuOpening({
    $currentListView = $this
    $isUserListTab = $false
    $parent = $currentListView.Parent
    while ($parent -and $parent -isnot [System.Windows.Controls.TabItem]) {
        $parent = $parent.Parent
    }
    if ($parent -is [System.Windows.Controls.TabItem]) {
        $isUserListTab = $parent.Tag -and $parent.Tag.GetType().Name -eq 'UserListDocument'
    }

    $contextMenu = New-ApplicationContextMenu -ListView $currentListView -ForMyListTab $isUserListTab

    if ($contextMenu -and $contextMenu.Items.Count -gt 0) {
        $currentListView.ContextMenu = $contextMenu
    } else {
        $_.Handled = $true
    }
})
# Add keyboard context menu activation (Menu key or Shift+F10)
$listView.Add_KeyDown({
    if (Test-ContextMenuKey -Key $_.Key -Modifiers $_.KeyboardDevice.Modifiers) {
        $currentListView = $this
        $isUserListTab = $false
        $parent = $currentListView.Parent
        while ($parent -and $parent -isnot [System.Windows.Controls.TabItem]) {
            $parent = $parent.Parent
        }
        if ($parent -is [System.Windows.Controls.TabItem]) {
            $isUserListTab = $parent.Tag -and $parent.Tag.GetType().Name -eq 'UserListDocument'
        }

        $contextMenu = New-ApplicationContextMenu -ListView $currentListView -ForMyListTab $isUserListTab
        if ($contextMenu -and $contextMenu.Items.Count -gt 0) {
            $currentListView.ContextMenu = $contextMenu
            $contextMenu.IsOpen = $true
        }
        $_.Handled = $true
    }
})

return $tabItem

}

<#
.SYNOPSIS
    Creates a new document tab for an open application list.
.DESCRIPTION
    Creates a TabItem with a close button for managing a UserListDocument.
    The tab header displays the document name with a modification marker.
.PARAMETER Document
    The UserListDocument to display in this tab.
#>
function New-ListDocumentTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Document)

$tabItem = New-Object System.Windows.Controls.TabItem -Property @{ Padding = "$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.S),$([AppConfiguration]::Spacing.XS),$([AppConfiguration]::Spacing.S)"; Tag = $Document; MinWidth = 150 }

$headerGrid = New-Object System.Windows.Controls.Grid
$headerGrid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = "*" })) | Out-Null
$headerGrid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = "Auto" })) | Out-Null
$tabItem.Header = $headerGrid

$Document.HeaderTextBlock = New-Object System.Windows.Controls.TextBlock -Property @{
    VerticalAlignment = "Center"; Text = $Document.DisplayName
    MaxWidth = 100; TextTrimming = "CharacterEllipsis"
}

$closeButton = New-Object System.Windows.Controls.Button -Property @{
    Content = "x"; FontWeight = [AppConfiguration]::Weights.SemiBold; Width = 28; Height = 28; Margin = "$([AppConfiguration]::Spacing.S),0,0,0"
    BorderThickness = "0"; Background = [System.Windows.Media.Brushes]::Transparent; Tag = $tabItem
    ToolTip = "Close this tab"
}
$closeButton.Add_MouseEnter({
    $colors = [AppConfiguration]::GetEffectiveColors()
    $this.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($colors.Surface)
})
$closeButton.Add_MouseLeave({
    $this.Background = [System.Windows.Media.Brushes]::Transparent
})

$closeButton.Add_Click({
    $tabToClose = $this.Tag
    if ($tabToClose) {
        # Delegate unsaved-changes check to Close-DocumentTab (single responsibility)
        Close-DocumentTab -TabItem $tabToClose
    }
})

[System.Windows.Controls.Grid]::SetColumn($Document.HeaderTextBlock, 0)
[System.Windows.Controls.Grid]::SetColumn($closeButton, 1)
$headerGrid.Children.Add($Document.HeaderTextBlock) | Out-Null
$headerGrid.Children.Add($closeButton) | Out-Null

Set-ControlAccessibility -Control $closeButton -Name "Close document tab"

$Document.ListView = New-ApplicationListView -ViewType "Document"

$tabItem.Content = $Document.ListView

$Document.ListView.Add_ContextMenuOpening({
    $currentListView = $this
    $contextMenu = New-ApplicationContextMenu -ListView $currentListView -ForMyListTab $true

    if ($contextMenu -and $contextMenu.Items.Count -gt 0) {
        $currentListView.ContextMenu = $contextMenu
    } else {
        $_.Handled = $true
    }
})
# Add keyboard context menu activation for document list view
$Document.ListView.Add_KeyDown({
    if (Test-ContextMenuKey -Key $_.Key -Modifiers $_.KeyboardDevice.Modifiers) {
        $currentListView = $this
        $contextMenu = New-ApplicationContextMenu -ListView $currentListView -ForMyListTab $true
        if ($contextMenu -and $contextMenu.Items.Count -gt 0) {
            $currentListView.ContextMenu = $contextMenu
            $contextMenu.IsOpen = $true
        }
        $_.Handled = $true
    }
})

$Document.TabItem = $tabItem
return $tabItem

}
