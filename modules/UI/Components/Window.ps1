# PSScriptAnalyzer: Suppress false positive warnings
<#
.SYNOPSIS
    Shows a message box asynchronously without blocking the UI thread.
.DESCRIPTION
    Displays a WPF MessageBox on the UI thread via the dispatcher without
    blocking the calling operation.
.PARAMETER Owner
    The owner window for the message box.
.PARAMETER Message
    The message text to display.
.PARAMETER Title
    The message box title.
.PARAMETER Button
    The button(s) to display.
.PARAMETER Icon
    The icon to display.
#>
function Show-MessageBoxAsync {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Owner,
        [Parameter(Mandatory)][string]$Message,
        [string]$Title = 'WinGet Application Manager',
        [string]$Button = 'OK',
        [string]$Icon = 'Information'
    )

    $ownerRef = $Owner
    $messageText = $Message
    $titleText = $Title
    $buttonValue = $Button
    $iconValue = $Icon

    # Use Dispatcher to show message box asynchronously
    $ownerRef.Dispatcher.BeginInvoke([Action] {
            [System.Windows.MessageBox]::Show($ownerRef, $messageText, $titleText, $buttonValue, $iconValue)
        }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
}

<#
.SYNOPSIS
    Creates a styled command button for the main window.
.DESCRIPTION
    Factory function that creates a Button control with standard styling,
    tooltip, and layout properties for use in the window's action bars.
.PARAMETER Content
    The button text content.
.PARAMETER Tooltip
    The tooltip text to display on hover.
.PARAMETER TabIndex
    The tab order index for keyboard navigation.
.PARAMETER Width
    The button width in pixels.
.PARAMETER IsEnabled
    Whether the button starts enabled.
.PARAMETER Margin
    The margin around the button.
#>
function New-WindowCommandButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Content,
        [Parameter(Mandatory)][string]$Tooltip,
        [Parameter(Mandatory)][int]$TabIndex,
        [int]$Width = 96,
        [bool]$IsEnabled = $true,
        [string]$Margin = "0,0,$([AppConfiguration]::Spacing.S),0",
        [string]$Visibility = 'Visible'
    )

    return (New-Object System.Windows.Controls.Button -Property @{
            Content           = $Content
            ToolTip           = $Tooltip
            MinHeight         = 40
            MinWidth          = [Math]::Max(40, $Width)
            Padding           = "$([AppConfiguration]::Spacing.SM),0"
            Margin            = $Margin
            IsEnabled         = $IsEnabled
            Visibility        = $Visibility
            TabIndex          = $TabIndex
            HorizontalContentAlignment = 'Center'
            VerticalAlignment = 'Center'
        })
}

<#
.SYNOPSIS
    Returns standard dimension metrics for window command buttons.
.DESCRIPTION
    Provides a PSCustomObject with standard widths for various window
    elements including buttons, search box, and filter combo box.
#>
function Get-WindowCommandMetrics {
    [CmdletBinding()]
    param()

    return [PSCustomObject]@{
        StandardButtonWidth = 108
        PrimaryButtonWidth  = 136
        SearchBoxWidth      = 180
        SearchBoxMinWidth   = 180
        SearchBoxMaxWidth   = 240
        SearchButtonWidth   = 80
        FilterComboWidth    = 128
        FilterComboMinWidth = 128
        FilterComboMaxWidth = 144
    }
}

function New-SubtleShadowEffect {
    [CmdletBinding()]
    param(
        [double]$BlurRadius = 12,
        [double]$Opacity = 0.10,
        [double]$ShadowDepth = 1
    )

    $effectiveColors = [AppConfiguration]::GetEffectiveColors()
    $isDark = $effectiveColors.Background -eq [AppConfiguration]::DarkColors.Background
    if ($isDark) {
        $shadowColor = [System.Windows.Media.Color]::FromRgb(0x0A, 0x0E, 0x14)
    } else {
        $shadowColor = [System.Windows.Media.Color]::FromRgb(0x1A, 0x2B, 0x3C)
    }

    return (New-Object System.Windows.Media.Effects.DropShadowEffect -Property @{
        BlurRadius  = $BlurRadius
        Direction   = 270
        Opacity     = $Opacity
        ShadowDepth = $ShadowDepth
        Color       = $shadowColor
    })
}

<#
.SYNOPSIS
    Creates and initializes the main application window.
.DESCRIPTION
    Builds the main WPF Window with color scheme, accessibility properties,
    and merges in the style resources. Sets up the main window layout and
    stores it in the script state.
#>
function New-MainWindow {
    [CmdletBinding()]
    param()

    try {
        Write-Debug 'Creating main window.'
        $windowSettings = [AppConfiguration]::WindowSettings
        $effectiveColors = [AppConfiguration]::GetEffectiveColors()

        $window = New-Object System.Windows.Window -Property @{
            Title                 = (Get-LocalizedText -Key 'AppTitle' -Fallback 'WinGet Application Manager')
            Width                 = $windowSettings.Width
            Height                = $windowSettings.Height
            MinWidth              = $windowSettings.MinWidth
            MinHeight             = $windowSettings.MinHeight
            WindowStartupLocation = 'CenterScreen'
            Background            = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Background)
            # Standardize the type foundation on both root windows (dialogs do the same): a single
            # family+fallback and base size, so body text isn't left to the WPF default (audit #10).
            FontFamily            = [System.Windows.Media.FontFamily]::new('Segoe UI Variable, Segoe UI')
            FontSize              = [AppConfiguration]::Typography.Body
        }

        # Add accessibility properties to window
        Set-ControlAccessibility -Control $window -Name 'WinGet Application Manager' -HelpText 'Main application window for managing software installations via Windows Package Manager'

        # Match the native title bar to the dark palette via DWM immersive dark mode
        # (attribute 20; silently skipped on older Windows or failure).
        if ($effectiveColors.Background -eq [AppConfiguration]::DarkColors.Background) {
            $window.Add_SourceInitialized({
                    try {
                        if (-not ('DwmApi' -as [type])) {
                            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class DwmApi {
    [DllImport("dwmapi.dll", PreserveSig = true)]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
}
'@
                        }
                        $darkMode = 1
                        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($this)).Handle
                        if ($hwnd -ne [IntPtr]::Zero) {
                            [DwmApi]::DwmSetWindowAttribute($hwnd, 20, [ref]$darkMode, 4) | Out-Null
                        }
                    }
                    catch { Write-Debug "Dark title bar not applied: $($_.Exception.Message)" }
                })
        }

        $Script:State.GUI.Window = $window

        $resources = New-WindowsStyleResources
        if ($resources) { $window.Resources.MergedDictionaries.Add($resources) | Out-Null }
        if (Get-Command New-InputStyleResources -ErrorAction SilentlyContinue) {
            $inputResources = New-InputStyleResources
            if ($inputResources) { $window.Resources.MergedDictionaries.Add($inputResources) | Out-Null }
        }
        if (Get-Command New-ChromeStyleResources -ErrorAction SilentlyContinue) {
            $chromeResources = New-ChromeStyleResources
            if ($chromeResources) { $window.Resources.MergedDictionaries.Add($chromeResources) | Out-Null }
        }

        $mainGrid = New-Object System.Windows.Controls.Grid
        @('Auto', '*', 'Auto') | ForEach-Object {
            $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = $_ })) | Out-Null
        }
        $window.Content = $mainGrid

        New-MainWindowLayout -Grid $mainGrid

        Write-LogMessage 'Main window created successfully.' -Level Success
        return $window
    }
    catch {
        Write-LogMessage "Failed to create the main window: $($_.Exception.Message)" -Level Error -ShowPopup $true
        throw
    }

}

<#
.SYNOPSIS
    Creates the main window layout with action bar and tab host.
.DESCRIPTION
    Builds the main grid layout including title panel, compact action bar
    with file operations, toolbar with search and filter, tab host for
    application lists, and the onboarding banner.
.PARAMETER Grid
    The Grid panel to populate with layout elements.
#>
function New-MainWindowLayout {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Controls.Grid]$Grid)

    $effectiveColors = [AppConfiguration]::GetEffectiveColors()
    $commandMetrics = Get-WindowCommandMetrics

    # Flat chrome: the toolbar is no longer a floating bordered+shadowed card. It sits on the
    # window background, separated from the content below by a single hairline, so the tab/list
    # surface remains the only elevated card in the window (redesign phase 1). A faint tonal
    # tint lets the two-tier zone read as one distinct strip without becoming a card again
    # (hero treatment: 55% white in light theme, 5% white in dark).
    $isDarkChrome = $effectiveColors.Background -eq [AppConfiguration]::DarkColors.Background
    $chromeTint   = if ($isDarkChrome) { '#0DFFFFFF' } else { '#8CFFFFFF' }
    $combinedBar = New-Object System.Windows.Controls.Border -Property @{
        Background      = [System.Windows.Media.BrushConverter]::new().ConvertFromString($chromeTint)
        BorderBrush     = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Border)
        BorderThickness = '0,0,0,1'
        Padding         = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.SM)"
        Margin          = '0'
    }
    [System.Windows.Controls.Grid]::SetRow($combinedBar, 0)
    $Grid.Children.Add($combinedBar) | Out-Null

    $hairlineBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Border)

    # Two-tier toolbar. Tier 0 is a compact menu strip; tier 1 is the taller
    # working toolbar. A hairline divides them so the card reads as two distinct
    # elevation zones (hierarchy). Both tiers share one fixed button width and
    # gap, so their left clusters column-align into a strict grid instead of the
    # ragged, content-sized WrapPanel flow this replaced.
    $menuBtnWidth  = 110
    $workBtnWidth  = 110
    $btnGap        = [AppConfiguration]::Spacing.XS
    $menuBtnHeight = 32
    $workBtnHeight = 40

    $toolbarGrid = New-Object System.Windows.Controls.Grid
    @('Auto', 'Auto', 'Auto') | ForEach-Object {
        $toolbarGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = $_ })) | Out-Null
    }
    $combinedBar.Child = $toolbarGrid

    $tier0Grid = New-Object System.Windows.Controls.Grid -Property @{ VerticalAlignment = 'Center' }
    $tier0Grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = 'Auto' })) | Out-Null
    $tier0Grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = '*' })) | Out-Null
    $tier0Grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = 'Auto' })) | Out-Null
    [System.Windows.Controls.Grid]::SetRow($tier0Grid, 0)
    $toolbarGrid.Children.Add($tier0Grid) | Out-Null

    $menuStack = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal'; VerticalAlignment = 'Center' }
    [System.Windows.Controls.Grid]::SetColumn($menuStack, 0)
    $tier0Grid.Children.Add($menuStack) | Out-Null

    # Identity anchor: product glyph + wordmark open the menu strip, separated from the
    # ghost buttons by a thin vertical hairline (hero treatment). The wordmark collapses
    # to glyph-only below 900px window width via the SizeChanged handler further below.
    $appGlyph = New-Object System.Windows.Shapes.Path -Property @{
        Data               = [System.Windows.Media.Geometry]::Parse('M10,2.2 L17,5.9 V14.1 L10,17.8 L3,14.1 V5.9 Z M3.2,6 L10,9.8 L16.8,6 M10,9.8 V17.8')
        Stroke             = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Primary)
        StrokeThickness    = 1.5
        StrokeStartLineCap = 'Round'
        StrokeEndLineCap   = 'Round'
        Width              = 18
        Height             = 18
        Stretch            = [System.Windows.Media.Stretch]::Uniform
        VerticalAlignment  = 'Center'
    }
    $Script:State.GUI.Wordmark = New-Object System.Windows.Controls.TextBlock -Property @{
        Text              = (Get-LocalizedText -Key 'AppTitle' -Fallback 'WinGet Application Manager')
        FontSize          = [AppConfiguration]::Typography.ButtonText
        FontWeight        = [AppConfiguration]::Weights.SemiBold
        Foreground        = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.TextPrimary)
        VerticalAlignment = 'Center'
        Margin            = '8,0,0,0'
    }
    $idSeparator = New-Object System.Windows.Controls.Border -Property @{
        Width = 1; Height = 18; Background = $hairlineBrush
        Margin = '12,0,12,0'; VerticalAlignment = 'Center'
    }
    $menuStack.Children.Add($appGlyph) | Out-Null
    $menuStack.Children.Add($Script:State.GUI.Wordmark) | Out-Null
    $menuStack.Children.Add($idSeparator) | Out-Null

    $Script:State.GUI.NewListBtn = New-WindowCommandButton -Content (Get-LocalizedText -Key 'NewListButton' -Fallback 'New List') -Tooltip 'Create a new application list' -TabIndex 1 -Width $menuBtnWidth
    $Script:State.GUI.OpenListBtn = New-WindowCommandButton -Content (Get-LocalizedText -Key 'OpenListButton' -Fallback 'Open List') -Tooltip 'Open an existing application list (Ctrl+O)' -TabIndex 2 -Width $menuBtnWidth
    $Script:State.GUI.SaveListBtn = New-WindowCommandButton -Content (Get-LocalizedText -Key 'SaveListButton' -Fallback 'Save List') -Tooltip 'Save the active list (open a document tab first) (Ctrl+S)' -TabIndex 3 -Width $menuBtnWidth -IsEnabled $false
    $Script:State.GUI.ExportScriptBtn = New-WindowCommandButton -Content (Get-LocalizedText -Key 'ExportScriptButton' -Fallback 'Export Script') -Tooltip 'Export install commands (open a document tab first)' -TabIndex 4 -Width $menuBtnWidth -IsEnabled $false
    $Script:State.GUI.ExportInstalledBtn = New-WindowCommandButton -Content 'Export' -Tooltip 'Export your currently installed apps to JSON or a deploy script' -TabIndex 5 -Width $menuBtnWidth
    $Script:State.GUI.ImportBtn = New-WindowCommandButton -Content 'Import' -Tooltip 'Import packages from a Winget export file' -TabIndex 6 -Width $menuBtnWidth
    $Script:State.GUI.SettingsBtn = New-WindowCommandButton -Content (Get-LocalizedText -Key 'SettingsButton' -Fallback 'Settings') -Tooltip 'Edit application categories and other settings' -TabIndex 7 -Width $menuBtnWidth
    $Script:State.GUI.ToolsBtn = New-WindowCommandButton -Content 'Tools' -Tooltip 'Source, pins, settings, and configuration tools' -TabIndex 8 -Width $menuBtnWidth
    $helpIcon = New-Object System.Windows.Controls.TextBlock -Property @{ Text = '?'; FontSize = [AppConfiguration]::Typography.Subtitle; FontWeight = [AppConfiguration]::Weights.SemiBold; VerticalAlignment = 'Center'; HorizontalAlignment = 'Center' }
    $Script:State.GUI.ShortcutsBtn = New-WindowCommandButton -Content $helpIcon -Tooltip 'Show keyboard shortcuts (F1)' -TabIndex 9 -Width 40
    # Primary action lives on tier 1's right end, always visible with a disabled state
    # instead of appearing/disappearing in the status bar (redesign phase 2).
    $Script:State.GUI.InstallSelectedBtn = New-WindowCommandButton -Content (Get-LocalizedText -Key 'InstallSelectedButton' -Fallback 'Install / Update') -Tooltip 'Install or update checked applications' -TabIndex 10 -Width $commandMetrics.PrimaryButtonWidth -IsEnabled $false -Margin "$([AppConfiguration]::Spacing.XS),0,0,0" -Visibility 'Visible'

    $tertiaryStyle = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.TertiaryButton)
    $menuButtons = @($Script:State.GUI.NewListBtn, $Script:State.GUI.OpenListBtn, $Script:State.GUI.SaveListBtn,
                     $Script:State.GUI.ExportScriptBtn, $Script:State.GUI.ExportInstalledBtn, $Script:State.GUI.ImportBtn,
                     $Script:State.GUI.SettingsBtn, $Script:State.GUI.ToolsBtn)
    # Ghost menu buttons size to their content (fixed 110px cells were a holdover from the
    # bordered look); this also makes room for the identity anchor (hero treatment).
    foreach ($btn in $menuButtons) {
        $btn.Style = $tertiaryStyle
        $btn.MinWidth = 40
        $btn.Height = $menuBtnHeight
        $btn.MinHeight = $menuBtnHeight
        $btn.FontSize = [AppConfiguration]::Typography.Caption
        $btn.FontWeight = [AppConfiguration]::Weights.Medium
        $btn.Padding = '10,0'
        $btn.Margin = "0,0,$btnGap,0"
        $menuStack.Children.Add($btn) | Out-Null
    }

    # Right cluster: the live updates pill (visible only when updates exist; it replaces the
    # tier-1 Updates button as the updates-filter affordance) plus the help button.
    $tier0Right = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal'; VerticalAlignment = 'Center' }
    [System.Windows.Controls.Grid]::SetColumn($tier0Right, 2)
    $tier0Grid.Children.Add($tier0Right) | Out-Null

    $pillIcon = New-Object System.Windows.Shapes.Path -Property @{
        Data               = [System.Windows.Media.Geometry]::Parse('M6,1.5 V7.5 M3.2,5 L6,7.7 L8.8,5 M2,10.5 H10')
        Stroke             = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Primary)
        StrokeThickness    = 1.4
        StrokeStartLineCap = 'Round'
        StrokeEndLineCap   = 'Round'
        Width              = 11
        Height             = 11
        Stretch            = [System.Windows.Media.Stretch]::Uniform
        VerticalAlignment  = 'Center'
        Margin             = '0,0,6,0'
    }
    $Script:State.GUI.UpdatesPillText = New-Object System.Windows.Controls.TextBlock -Property @{
        Text = '0 updates'; VerticalAlignment = 'Center'
    }
    $pillContent = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal' }
    $pillContent.Children.Add($pillIcon) | Out-Null
    $pillContent.Children.Add($Script:State.GUI.UpdatesPillText) | Out-Null

    $Script:State.GUI.UpdatesPillBtn = New-Object System.Windows.Controls.Button -Property @{
        Content           = $pillContent
        Style             = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.UpdatesPill)
        ToolTip           = 'Filter to show only available updates'
        Visibility        = 'Collapsed'
        Margin            = "0,0,$btnGap,0"
        VerticalAlignment = 'Center'
    }
    Set-ControlAccessibility -Control $Script:State.GUI.UpdatesPillBtn -Name 'Show updates' -HelpText 'Filter the list to applications with available updates'
    $tier0Right.Children.Add($Script:State.GUI.UpdatesPillBtn) | Out-Null

    $Script:State.GUI.ShortcutsBtn.Style = $tertiaryStyle
    $Script:State.GUI.ShortcutsBtn.Height = $menuBtnHeight
    $Script:State.GUI.ShortcutsBtn.MinHeight = $menuBtnHeight
    $Script:State.GUI.ShortcutsBtn.Padding = '0'
    $Script:State.GUI.ShortcutsBtn.Margin = '0'
    $tier0Right.Children.Add($Script:State.GUI.ShortcutsBtn) | Out-Null

    # Glyph-only identity below 900px window width.
    $Script:State.GUI.Window.Add_SizeChanged({
            if ($Script:State.GUI.Wordmark) {
                $Script:State.GUI.Wordmark.Visibility = if ($this.ActualWidth -lt 900) { 'Collapsed' } else { 'Visible' }
            }
        })

    $Script:State.GUI.InstallSelectedBtn.Style = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.ModernButton)

    $tierDivider = New-Object System.Windows.Controls.Border -Property @{
        Height = 1; Background = $hairlineBrush
        Margin = "0,$([AppConfiguration]::Spacing.SM),0,$([AppConfiguration]::Spacing.SM)"
    }
    [System.Windows.Controls.Grid]::SetRow($tierDivider, 1)
    $toolbarGrid.Children.Add($tierDivider) | Out-Null

    $tier1Grid = New-Object System.Windows.Controls.Grid -Property @{ VerticalAlignment = 'Center' }
    $tier1Grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = 'Auto' })) | Out-Null
    $tier1Grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = '*' })) | Out-Null
    $tier1Grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = 'Auto' })) | Out-Null
    [System.Windows.Controls.Grid]::SetRow($tier1Grid, 2)
    $toolbarGrid.Children.Add($tier1Grid) | Out-Null

    $toolsStack = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal'; VerticalAlignment = 'Center' }
    [System.Windows.Controls.Grid]::SetColumn($toolsStack, 0)
    $tier1Grid.Children.Add($toolsStack) | Out-Null

    $queryStack = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal'; VerticalAlignment = 'Center'; Margin = "$([AppConfiguration]::Spacing.M),0,0,0" }
    [System.Windows.Controls.Grid]::SetColumn($queryStack, 2)
    $tier1Grid.Children.Add($queryStack) | Out-Null

    $Script:State.GUI.RefreshBtn = New-WindowCommandButton -Content (Get-LocalizedText -Key 'RefreshButton' -Fallback 'Refresh') -Tooltip 'Refresh the application database (F5)' -TabIndex 20 -Width $workBtnWidth
    $Script:State.GUI.UpdatesBtn = New-WindowCommandButton -Content 'Updates' -Tooltip 'Filter to show only available updates' -TabIndex 21 -Width $workBtnWidth
    $Script:State.GUI.UpgradeAllBtn = New-WindowCommandButton -Content 'Upgrade All' -Tooltip 'Upgrade all packages with available updates' -TabIndex 22 -Width $workBtnWidth
    $Script:State.GUI.CacheBtn = New-WindowCommandButton -Content 'Cache' -Tooltip 'Show and clear the installers winget has downloaded' -TabIndex 23 -Width $workBtnWidth

    $Script:State.GUI.UpdatesCountRun = New-Object System.Windows.Documents.Run
    $updatesTextBlock = New-Object System.Windows.Controls.TextBlock
    $updatesTextBlock.Inlines.Add((Get-LocalizedText -Key 'UpdatesButton' -Fallback 'Updates')) | Out-Null
    $updatesTextBlock.Inlines.Add($Script:State.GUI.UpdatesCountRun) | Out-Null
    $Script:State.GUI.UpdatesBtn.Content = $updatesTextBlock

    $secondaryStyle = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.SecondaryButton)
    # The Updates filter button leaves tier 1: the accent pill in tier 0 is now the
    # updates affordance (hero treatment). UpdatesBtn stays created and wired so the
    # presenter count logic and any references keep working.
    @($Script:State.GUI.RefreshBtn, $Script:State.GUI.UpgradeAllBtn,
        $Script:State.GUI.CacheBtn) | ForEach-Object {
        $_.Style = $secondaryStyle
        $_.Width = $workBtnWidth
        $_.MinWidth = $workBtnWidth
        $_.Height = $workBtnHeight
        $_.MinHeight = $workBtnHeight
        $_.Margin = "0,0,$btnGap,0"
        $toolsStack.Children.Add($_) | Out-Null
    }

    $Script:State.GUI.SearchBox = New-Object System.Windows.Controls.TextBox -Property @{
        Padding = '12,0,72,0'; MinHeight = $workBtnHeight; VerticalContentAlignment = 'Center'; FontSize = [AppConfiguration]::Typography.ButtonText
        ToolTip = 'Search for applications (Enter to search)'; MaxLength = 100; TabIndex = 25
        MinWidth = $commandMetrics.SearchBoxMinWidth; MaxWidth = $commandMetrics.SearchBoxMaxWidth
    }
    Set-ControlAccessibility -Control $Script:State.GUI.SearchBox -Name 'Search applications' -HelpText 'Type to search for applications. Press Enter to execute search.'

    $searchInputGrid = New-Object System.Windows.Controls.Grid -Property @{ MinWidth = $commandMetrics.SearchBoxMinWidth; MaxWidth = $commandMetrics.SearchBoxMaxWidth; HorizontalAlignment = 'Left'; VerticalAlignment = 'Center'; Margin = "0,0,$([AppConfiguration]::Spacing.SM),0" }
    $Script:State.GUI.SearchPlaceholder = New-Object System.Windows.Controls.TextBlock -Property @{
        Text = (Get-LocalizedText -Key 'SearchPlaceholder' -Fallback 'Search applications'); Margin = "$([AppConfiguration]::Spacing.SM),0,0,0"; Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.TextSecondary)
        VerticalAlignment = 'Center'; IsHitTestVisible = $false
        FontSize = [AppConfiguration]::Typography.ButtonText
    }
    Set-ControlAccessibility -Control $Script:State.GUI.SearchPlaceholder -Name 'Search placeholder' -HelpText 'Placeholder text indicating this is a search field'
    $Script:State.GUI.SearchPlaceholder.Visibility = 'Visible'
    $Script:State.GUI.SearchBox.Add_TextChanged({
            if ([string]::IsNullOrWhiteSpace($this.Text)) {
                $Script:State.GUI.SearchPlaceholder.Visibility = 'Visible'
                $Script:State.GUI.SearchClearBtn.Visibility = 'Collapsed'
                $Script:State.GUI.SearchBtn.Visibility = 'Visible'
            }
            else {
                $Script:State.GUI.SearchPlaceholder.Visibility = 'Collapsed'
                $Script:State.GUI.SearchClearBtn.Visibility = 'Visible'
                $Script:State.GUI.SearchBtn.Visibility = 'Visible'
            }
        })
    $Script:State.GUI.SearchClearBtn = New-Object System.Windows.Controls.Button -Property @{
        Content = [char]0x2715; Width = 28; Height = 28; Padding = '0'
        HorizontalAlignment = 'Right'; VerticalAlignment = 'Center'; Visibility = 'Collapsed'
        ToolTip = 'Clear search'; Background = 'Transparent'; BorderThickness = '0'
        Margin = '0,0,32,0'
    }
    Set-ControlAccessibility -Control $Script:State.GUI.SearchClearBtn -Name 'Clear search' -HelpText 'Clear the search text'
    $Script:State.GUI.SearchClearBtn.Add_Click({
        $Script:State.GUI.SearchBox.Clear()
        $Script:State.GUI.SearchPlaceholder.Visibility = 'Visible'
        $Script:State.GUI.SearchClearBtn.Visibility = 'Collapsed'
        $null = $Script:State.GUI.SearchBox.Focus()
    })
    $searchGlyph = New-Object System.Windows.Controls.TextBlock -Property @{
        Text = [char]0xE721
        FontFamily = [System.Windows.Media.FontFamily]::new('Segoe MDL2 Assets')
        FontSize = 13
        VerticalAlignment = 'Center'
        HorizontalAlignment = 'Center'
    }
    $Script:State.GUI.SearchBtn = New-Object System.Windows.Controls.Button -Property @{
        Content = $searchGlyph; Width = 28; Height = 28; Padding = '0'
        HorizontalAlignment = 'Right'; VerticalAlignment = 'Center'
        ToolTip = 'Search (Enter)'; Background = 'Transparent'; BorderThickness = '0'
    }
    Set-ControlAccessibility -Control $Script:State.GUI.SearchBtn -Name 'Search' -HelpText 'Execute search'
    $searchInputGrid.Children.Add($Script:State.GUI.SearchBox) | Out-Null
    $searchInputGrid.Children.Add($Script:State.GUI.SearchPlaceholder) | Out-Null
    $searchInputGrid.Children.Add($Script:State.GUI.SearchClearBtn) | Out-Null
    $searchInputGrid.Children.Add($Script:State.GUI.SearchBtn) | Out-Null
    $queryStack.Children.Add($searchInputGrid) | Out-Null

    $filterLabel = New-Object System.Windows.Controls.TextBlock -Property @{
        Text = (Get-LocalizedText -Key 'FilterShowLabel' -Fallback 'Show:'); FontWeight = [AppConfiguration]::Weights.SemiBold; VerticalAlignment = 'Center'; Margin = "$([AppConfiguration]::Spacing.S),0,$([AppConfiguration]::Spacing.XS),0"
        ToolTip = 'Filters the locally-cached installed applications list'
    }
    $queryStack.Children.Add($filterLabel) | Out-Null

    $Script:State.GUI.FilterCombo = New-Object System.Windows.Controls.ComboBox -Property @{
        Padding = "$([AppConfiguration]::Spacing.SM),0"; MinHeight = $workBtnHeight; MinWidth = $commandMetrics.FilterComboMinWidth; MaxWidth = $commandMetrics.FilterComboMaxWidth; TabIndex = 30
        HorizontalContentAlignment = 'Center'; VerticalContentAlignment = 'Center'
        ToolTip = 'Filters local installed/discovered apps. Use the Search box to query the full WinGet catalog.'
    }
    Set-ControlAccessibility -Control $Script:State.GUI.FilterCombo -Name 'Application filter' -HelpText 'Select a filter to show specific applications: All, Installed, Updates Available, etc.' -LabeledBy $filterLabel
    $Script:State.GUI.FilterCombo.SetValue([System.Windows.Controls.TextBlock]::TextAlignmentProperty, [System.Windows.TextAlignment]::Center)

    $filterComboItemStyle = New-Object System.Windows.Style([System.Windows.Controls.ComboBoxItem])
    $filterComboItemStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.Control]::HorizontalContentAlignmentProperty, [System.Windows.HorizontalAlignment]::Center))) | Out-Null
    $filterComboItemStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.Control]::VerticalContentAlignmentProperty, [System.Windows.VerticalAlignment]::Center))) | Out-Null
    $filterComboItemStyle.Setters.Add((New-Object System.Windows.Setter([System.Windows.Controls.TextBlock]::TextAlignmentProperty, [System.Windows.TextAlignment]::Center))) | Out-Null
    $Script:State.GUI.FilterCombo.ItemContainerStyle = $filterComboItemStyle
    $filterTooltips = @{
        'All Applications' = 'Show all discovered and installed applications'
        'My List' = 'Show applications from your custom lists'
        'Installed' = 'Show only installed applications'
        'Updates Available' = 'Show applications with newer versions'
        'WinGet Catalog' = 'Show from WinGet community repository'
        'Microsoft Store' = 'Show from Microsoft Store source'
    }
    [AppConfiguration]::FilterOptions | ForEach-Object {
        $filterText = $_
        $comboItem = New-Object System.Windows.Controls.ComboBoxItem -Property @{ Content = $filterText; HorizontalContentAlignment = 'Center'; VerticalContentAlignment = 'Center' }
        if ($filterTooltips.ContainsKey($filterText)) {
            $comboItem.ToolTip = $filterTooltips[$filterText]
        }
        $Script:State.GUI.FilterCombo.Items.Add($comboItem) | Out-Null
    }
    $Script:State.GUI.FilterCombo.SelectedIndex = 0
    $queryStack.Children.Add($Script:State.GUI.FilterCombo) | Out-Null
    $queryStack.Children.Add($Script:State.GUI.InstallSelectedBtn) | Out-Null

    $tabHostGrid = New-Object System.Windows.Controls.Grid -Property @{ Margin = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.SM)" }
    $tabHostGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = 'Auto' })) | Out-Null
    $tabHostGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = '*' })) | Out-Null
    [System.Windows.Controls.Grid]::SetRow($tabHostGrid, 1)
    $Grid.Children.Add($tabHostGrid) | Out-Null

    # Quiet info-bar treatment: 10% accent tint + accent text instead of the neutral surface
    # strip (redesign phase 4).
    $infoTint = if ($isDarkChrome) { '#29' + $effectiveColors.Primary.TrimStart('#') } else { '#1A' + $effectiveColors.Primary.TrimStart('#') }
    $Script:State.GUI.OnboardingBanner = New-Object System.Windows.Controls.Border -Property @{
        Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($infoTint)
        BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Border)
        BorderThickness = '0,0,0,1'
        CornerRadius = '0'
        Padding = "$([AppConfiguration]::Spacing.SM),$([AppConfiguration]::Spacing.XS)"
        Margin = "0,0,0,0"
        Visibility = 'Collapsed'
    }
    [System.Windows.Controls.Grid]::SetRow($Script:State.GUI.OnboardingBanner, 0)
    $tabHostGrid.Children.Add($Script:State.GUI.OnboardingBanner) | Out-Null
    $onboardingDock = New-Object System.Windows.Controls.DockPanel -Property @{ LastChildFill = $true }
    $Script:State.GUI.OnboardingText = New-Object System.Windows.Controls.TextBlock -Property @{
        Text = (Get-LocalizedText -Key 'OnboardingText' -Fallback 'No active list. Use New List or Open List to begin.')
        TextWrapping = 'NoWrap'
        TextTrimming = 'CharacterEllipsis'
        Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Primary)
        VerticalAlignment = 'Center'
        FontSize = [AppConfiguration]::Typography.Caption
    }
    $onboardingDock.Children.Add($Script:State.GUI.OnboardingText) | Out-Null

    $onboardingCloseBtn = New-Object System.Windows.Controls.Button -Property @{
        Content = [char]0x2715
        Width = 28; Height = 28; Padding = '0'
        Margin = "$([AppConfiguration]::Spacing.S),0,0,0"
        ToolTip = 'Dismiss this message'
        HorizontalAlignment = 'Right'
        VerticalAlignment = 'Center'
        Background = 'Transparent'
        BorderThickness = '0'
        FontSize = 12
    }
    $onboardingCloseBtn.Add_Click({
        $Script:State.GUI.OnboardingBanner.Visibility = 'Collapsed'
    })
    $onboardingDock.Children.Add($onboardingCloseBtn) | Out-Null

    $Script:State.GUI.OnboardingBanner.Child = $onboardingDock

    $tabSurface = New-Object System.Windows.Controls.Border -Property @{
        Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.CardBackground)
        BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Border)
        BorderThickness = '1'
        CornerRadius = '8'
        Effect = New-SubtleShadowEffect -BlurRadius 20 -Opacity 0.12 -ShadowDepth 2
    }
    [System.Windows.Controls.Grid]::SetRow($tabSurface, 1)
    $tabHostGrid.Children.Add($tabSurface) | Out-Null

    $Script:State.GUI.MainTabControl = New-Object System.Windows.Controls.TabControl -Property @{
        BorderThickness = '0'
        Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.CardBackground)
        BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Border)
    }
    $tabSurface.Child = $Script:State.GUI.MainTabControl
    Set-ControlAccessibility -Control $Script:State.GUI.MainTabControl -Name 'Application views'

    $Script:State.GUI.MainTabControl.Items.Add((New-ApplicationTab -TabType 'Installed')) | Out-Null
    $Script:State.GUI.MainTabControl.Items.Add((New-ApplicationTab -TabType 'Search')) | Out-Null

    New-StatusBar -Grid $Grid

}

<#
.SYNOPSIS
    Creates the toolbar with refresh, updates, and search controls.
.DESCRIPTION
    Builds the toolbar section containing Refresh, Updates, Upgrade All,
    and Cache buttons, plus the search box with placeholder and the
    filter dropdown for installed applications.
.PARAMETER Grid
    The Grid panel to add the toolbar to.
#>
function New-Toolbar {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Controls.Grid]$Grid)
}

<#
.SYNOPSIS
    Creates the status bar with progress indicator and status displays.
.DESCRIPTION
    Builds the bottom status bar with status message, operation detail,
    selection label, cancel button, retry failed button, progress bar,
    and application count summary.
.PARAMETER Grid
    The Grid panel to add the status bar to.
#>
function New-StatusBar {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Controls.Grid]$Grid)

    $effectiveColors = [AppConfiguration]::GetEffectiveColors()

    # Flat chrome: status bar becomes a hairline-topped strip on the window background
    # instead of a third floating card (redesign phase 1).
    $statusBar = New-Object System.Windows.Controls.Border -Property @{
        Background      = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Background)
        BorderBrush     = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Border)
        BorderThickness = '0,1,0,0'
        Padding         = "$([AppConfiguration]::Spacing.M),$([AppConfiguration]::Spacing.SM)"
        Margin          = '0'
    }
    [System.Windows.Controls.Grid]::SetRow($statusBar, 2)
    $Grid.Children.Add($statusBar) | Out-Null

    $statusGrid = New-Object System.Windows.Controls.Grid
    $statusGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = 'Auto' })) | Out-Null
    $statusGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = 'Auto' })) | Out-Null
    $statusGrid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = '*' })) | Out-Null
    $statusGrid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = 'Auto' })) | Out-Null
    $statusBar.Child = $statusGrid

    $Script:State.GUI.StatusMessage = New-Object System.Windows.Controls.TextBlock -Property @{
        FontWeight = [AppConfiguration]::Weights.SemiBold; VerticalAlignment = 'Center'; TextTrimming = 'CharacterEllipsis'; MaxWidth = 420
        FontSize = [AppConfiguration]::Typography.Body
    }
    $Script:State.GUI.OperationDetail = New-Object System.Windows.Controls.TextBlock -Property @{
        Margin = "$([AppConfiguration]::Spacing.SM),0,0,0"; VerticalAlignment = 'Center'; TextTrimming = 'CharacterEllipsis'
        MaxWidth = 420; Visibility = 'Collapsed'
        Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.InfoText)
        FontSize = [AppConfiguration]::Typography.Caption
    }
    $Script:State.GUI.SelectionLabel = New-Object System.Windows.Controls.TextBlock -Property @{
        Margin = "$([AppConfiguration]::Spacing.M),0,0,0"; VerticalAlignment = 'Center'; TextTrimming = 'CharacterEllipsis'
        FontSize = [AppConfiguration]::Typography.Caption
        Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.TextSecondary)
    }

    $Script:State.GUI.CancelButton = New-Object System.Windows.Controls.Button -Property @{
        Content = (Get-LocalizedText -Key 'CancelButton' -Fallback 'Cancel'); Margin = "$([AppConfiguration]::Spacing.M),0,0,0"
        Visibility = 'Collapsed'
        ToolTip = 'Cancel the current bulk operation'
    }
    # Route through the DangerButton style so it gets the same focus ring, hover/pressed states,
    # and sizing as every other button (was hand-styled, so it had no keyboard focus indicator).
    $Script:State.GUI.CancelButton.Style = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.DangerButton)
    $Script:State.GUI.CancelButton.Add_Click({
            # Non-blocking cancellation - no MessageBox that blocks UI thread
            # while background operation continues processing.
            $Script:State.CancelBulkOp = $true
            $this.Content = 'Cancelling'
            $this.IsEnabled = $false
        })

    $Script:State.GUI.RetryFailedBtn = New-Object System.Windows.Controls.Button -Property @{
        Content = 'Retry Failed'; Margin = "$([AppConfiguration]::Spacing.SM),0,0,0"
        Visibility = 'Collapsed'
        ToolTip = 'Retry only the failed packages from the last bulk operation'
    }
    $Script:State.GUI.RetryFailedBtn.Style = $Script:State.GUI.Window.FindResource([AppConfiguration]::ResourceNames.WarningButton)

    $Script:State.GUI.StatusBar = New-Object System.Windows.Controls.TextBlock -Property @{
        HorizontalAlignment = 'Right'; VerticalAlignment = 'Center'; TextTrimming = 'CharacterEllipsis'
        # Counts read like data, not prose: mono with tabular figures (redesign phase 2).
        FontFamily = [System.Windows.Media.FontFamily]::new('Cascadia Mono, Consolas, Segoe UI')
    }
    # Pre-create Runs for selective per-segment coloring.
    # BaseRun = -Total / Installed- counts (always neutral gray).
    # UpdatesRun = - | Updates: X- (orange when X > 0, hidden when 0).
    $neutralBrush    = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Neutral)
    $updatesOrangeBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.WarningText)
    $Script:State.GUI.StatusBarBaseRun    = New-Object System.Windows.Documents.Run -Property @{ Foreground = $neutralBrush }
    $Script:State.GUI.StatusBarUpdatesRun = New-Object System.Windows.Documents.Run -Property @{ Foreground = $neutralBrush }
    $Script:State.GUI.StatusBarNeutralBrush  = $neutralBrush
    $Script:State.GUI.StatusBarWarningBrush  = $updatesOrangeBrush
    $Script:State.GUI.StatusBar.Inlines.Add($Script:State.GUI.StatusBarBaseRun)    | Out-Null
    $Script:State.GUI.StatusBar.Inlines.Add($Script:State.GUI.StatusBarUpdatesRun) | Out-Null

    $leftPanel = New-Object System.Windows.Controls.StackPanel -Property @{ Orientation = 'Horizontal'; VerticalAlignment = 'Center' }
    $leftPanel.Children.Add($Script:State.GUI.StatusMessage) | Out-Null
    $leftPanel.Children.Add($Script:State.GUI.OperationDetail) | Out-Null
    $leftPanel.Children.Add($Script:State.GUI.SelectionLabel) | Out-Null
    $leftPanel.Children.Add($Script:State.GUI.CancelButton) | Out-Null
    $leftPanel.Children.Add($Script:State.GUI.RetryFailedBtn) | Out-Null

    [System.Windows.Controls.Grid]::SetRow($leftPanel, 0)
    [System.Windows.Controls.Grid]::SetColumn($leftPanel, 0)
    [System.Windows.Controls.Grid]::SetRow($Script:State.GUI.StatusBar, 0)
    [System.Windows.Controls.Grid]::SetColumn($Script:State.GUI.StatusBar, 1)
    $statusGrid.Children.Add($leftPanel) | Out-Null
    $statusGrid.Children.Add($Script:State.GUI.StatusBar) | Out-Null

    $Script:State.GUI.ProgressBar = New-Object System.Windows.Controls.ProgressBar -Property @{
        IsIndeterminate = $false; Visibility = 'Collapsed'; Height = 3; Minimum = 0; Maximum = 100
        Margin = "0,$([AppConfiguration]::Spacing.S),0,0"
        Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Primary)
        Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString($effectiveColors.Surface)
    }
    [System.Windows.Controls.Grid]::SetRow($Script:State.GUI.ProgressBar, 1)
    [System.Windows.Controls.Grid]::SetColumnSpan($Script:State.GUI.ProgressBar, 2)
    $statusGrid.Children.Add($Script:State.GUI.ProgressBar) | Out-Null

    Set-ControlAccessibility -Control $Script:State.GUI.NewListBtn -Name 'Create New List'
    Set-ControlAccessibility -Control $Script:State.GUI.OpenListBtn -Name 'Open List'
    Set-ControlAccessibility -Control $Script:State.GUI.SaveListBtn -Name 'Save List'
    Set-ControlAccessibility -Control $Script:State.GUI.ExportScriptBtn -Name 'Export Deployment Script'
    Set-ControlAccessibility -Control $Script:State.GUI.ExportInstalledBtn -Name 'Export Installed Applications'
    Set-ControlAccessibility -Control $Script:State.GUI.InstallSelectedBtn -Name 'Install Selected Applications'
    Set-ControlAccessibility -Control $Script:State.GUI.RefreshBtn -Name 'Refresh Database'
    Set-ControlAccessibility -Control $Script:State.GUI.UpdatesBtn -Name 'Show Updates'
    Set-ControlAccessibility -Control $Script:State.GUI.SettingsBtn -Name 'Open Settings'
    Set-ControlAccessibility -Control $Script:State.GUI.ShortcutsBtn -Name 'Open Help'
    Set-ControlAccessibility -Control $Script:State.GUI.CacheBtn -Name 'Open Package Cache'
    Set-ControlAccessibility -Control $Script:State.GUI.SearchBox -Name 'Search Box'
    Set-ControlAccessibility -Control $Script:State.GUI.FilterCombo -Name 'Filter Applications'
    Set-ControlAccessibility -Control $Script:State.GUI.CancelButton -Name 'Cancel Current Operation'
    Set-ControlAccessibility -Control $Script:State.GUI.RetryFailedBtn -Name 'Retry Failed Operations'
    Set-ControlAccessibility -Control $Script:State.GUI.StatusMessage -Name 'Status Message'
    Set-ControlAccessibility -Control $Script:State.GUI.OperationDetail -Name 'Operation Detail'
    Set-ControlAccessibility -Control $Script:State.GUI.SelectionLabel -Name 'Selection Status'
    Set-ControlAccessibility -Control $Script:State.GUI.StatusBar -Name 'Application Summary'
    Set-ControlAccessibility -Control $Script:State.GUI.ProgressBar -Name 'Operation Progress'
    Set-ControlAccessibility -Control $Script:State.GUI.OnboardingBanner -Name 'List onboarding'
    Set-ControlAccessibility -Control $onboardingCloseBtn -Name 'Dismiss onboarding message' -HelpText 'Close the onboarding banner'

}
