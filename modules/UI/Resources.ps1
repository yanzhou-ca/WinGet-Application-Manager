<#
.SYNOPSIS
    Converts a ConvertFrom-Json object graph into nested hashtables.
.DESCRIPTION
    Windows PowerShell 5.1 has no ConvertFrom-Json -AsHashtable, and returns
    PSCustomObject instead. Consumers here call ContainsKey() and Keys, which
    PSCustomObject does not provide, so the graph must be converted.
.PARAMETER InputObject
    The object graph returned by ConvertFrom-Json.
#>
function ConvertTo-LocalizationHashtable {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][AllowNull()]$InputObject)

    $result = @{}
    if ($null -eq $InputObject) { return $result }

    foreach ($property in $InputObject.PSObject.Properties) {
        if ($property.Value -is [System.Management.Automation.PSCustomObject]) {
            $result[$property.Name] = ConvertTo-LocalizationHashtable -InputObject $property.Value
        }
        else {
            $result[$property.Name] = $property.Value
        }
    }

    return $result
}

<#
.SYNOPSIS
    Initializes UI localization resources and strings.
.DESCRIPTION
    Sets up the localization dictionary with all UI strings for the current
    culture and stores them in the script state for later retrieval.
.PARAMETER LocalizationPath
    Optional alternative location of Localization.json (default: next to this file). Lets tests
    exercise the "resource missing" path without moving the real, integrity-protected file.
#>
function Initialize-UIResources {
    [CmdletBinding()]
    param([string]$LocalizationPath)

    # Translation tables live in Localization.json so that every .ps1 in this repo stays
    # pure ASCII. Windows PowerShell 5.1 decodes BOM-less source as ANSI, which corrupts
    # non-ASCII literals silently; JSON is read explicitly as UTF-8 and is immune.
    # The en-US table is kept inline as the guaranteed fallback: a missing or corrupt
    # resource file must never prevent the application from starting.
    $Script:State.Localization = @{
        "en-US" = @{
            AppTitle              = "WinGet Application Manager"
            InstalledTab          = "Installed Apps"
            SearchTab             = "Search Results"
            NewListButton         = "New List"
            OpenListButton        = "Open List"
            SaveListButton        = "Save List"
            ExportScriptButton    = "Export Script"
            InstallSelectedButton = "Install / Update"
            RefreshButton         = "Refresh"
            UpdatesButton         = "Updates"
            ResetViewButton       = "Reset View"
            SettingsButton        = "Settings"
            SearchButton          = "Search"
            SearchPlaceholder     = "Search applications"
            SearchResultsFormat   = "Results: '{0}' ({1})"
            SelectionStatusFormat = "Selected: {0}"
            RefreshingButton      = "Refreshing..."
            FilterShowLabel       = "Show:"
            FilterLabel           = "Filter"
            CancelButton          = "Cancel"
            OnboardingText        = "No active list. Use New List or Open List to begin."
            SelectionHint         = "Use checkboxes for bulk actions."
            EmptyStateInstalled   = "No installed applications to show. Refresh the database or run a search."
            EmptyStateSearch      = "Search results will appear here after a WinGet search."
            EmptyStateDocument    = "This list is empty. Add applications from search or installed apps."
            EmptyStateEmpty       = "No applications to show."
        }
    }

    $localizationPath = if ([string]::IsNullOrWhiteSpace($LocalizationPath)) { Join-Path $PSScriptRoot 'Localization.json' } else { $LocalizationPath }
    if (Test-Path -LiteralPath $localizationPath) {
        try {
            $localizationRaw = [System.IO.File]::ReadAllText($localizationPath, [System.Text.Encoding]::UTF8)
            $localizationData = ConvertTo-LocalizationHashtable -InputObject ($localizationRaw | ConvertFrom-Json)
            foreach ($cultureKey in $localizationData.Keys) {
                $Script:State.Localization[$cultureKey] = $localizationData[$cultureKey]
            }
        }
        catch {
            Write-Debug "Failed to load localization resources from '$localizationPath': $($_.Exception.Message)"
        }
    }
    else {
        Write-Debug "Localization resource '$localizationPath' not found; using built-in English strings."
    }

    $currentCulture = $Script:State.UICulture

    # Fix for "ContainsKey(null)" startup crash
    if ([string]::IsNullOrWhiteSpace($currentCulture)) {
        # The display language is the UI culture; Get-Culture is only the regional number/date format.
        try { $currentCulture = [System.Globalization.CultureInfo]::CurrentUICulture.Name } catch { $currentCulture = "en-US" }
        if ([string]::IsNullOrWhiteSpace($currentCulture)) { $currentCulture = "en-US" }
        $Script:State.UICulture = $currentCulture
    }

    if (-not $Script:State.Localization.ContainsKey($currentCulture)) {
        $neutralCulture = ($currentCulture -split '-')[0]
        $cultureMatch = $Script:State.Localization.Keys | Where-Object { $_ -like "$neutralCulture-*" } | Select-Object -First 1
        if ($cultureMatch) {
            $currentCulture = $cultureMatch
        }
        else {
            $currentCulture = "en-US"
        }
    }

    $Script:State.LocalizedStrings = $Script:State.Localization[$currentCulture]

}

<#
.SYNOPSIS
    Gets a localized text string by its key.
.DESCRIPTION
    Returns the localized string for the given key from the loaded localization
    data. Falls back to the provided fallback text if the key is not found.
.PARAMETER Key
    The localization key to look up.
.PARAMETER Fallback
    The fallback text to return if the key is not found.
#>
function Get-LocalizedText {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory)][string]$Key,
        [string]$Fallback = ""
    )

    if ($Script:State.LocalizedStrings -and $Script:State.LocalizedStrings.ContainsKey($Key)) {
        return $Script:State.LocalizedStrings[$Key]
    }

    if (-not [string]::IsNullOrWhiteSpace($Fallback)) {
        return $Fallback
    }

    return $Key

}

<#
.SYNOPSIS
    Gets a localized and formatted text string by its key.
.DESCRIPTION
    Returns the localized string for the given key with argument substitution
    using string.Format. Falls back to the provided fallback text if the key
    is not found.
.PARAMETER Key
    The localization key to look up.
.PARAMETER Arguments
    The arguments to pass to string.Format for substitution.
.PARAMETER Fallback
    The fallback text to return if the key is not found.
#>
function Get-LocalizedFormattedText {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory)][string]$Key,
        [object[]]$Arguments = @(),
        [string]$Fallback = ""
    )

    $template = Get-LocalizedText -Key $Key -Fallback $Fallback

    try {
        return [string]::Format($template, $Arguments)
    }
    catch {
        Write-Debug "Localized format failed for key '$Key': $($_.Exception.Message)"
        return $template
    }

}

<#
.SYNOPSIS
    Sets accessibility properties on a WPF control.
.DESCRIPTION
    Applies accessibility metadata including Name, HelpText, and LabeledBy
    properties to a WPF control for screen reader and automation support.
.PARAMETER Control
    The WPF control to configure.
.PARAMETER Name
    The accessibility name for the control.
.PARAMETER HelpText
    The help text description for the control.
.PARAMETER LabeledBy
    Optional label control that should be associated as the control's label.
#>
function Set-ControlAccessibility {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Control,
        [Parameter(Mandatory)][string]$Name,
        [string]$HelpText = "",
        [System.Windows.UIElement]$LabeledBy
    )

    try {
        [System.Windows.Automation.AutomationProperties]::SetName($Control, $Name)
        if (-not [string]::IsNullOrWhiteSpace($HelpText)) {
            [System.Windows.Automation.AutomationProperties]::SetHelpText($Control, $HelpText)
        }
        if ($LabeledBy) {
            [System.Windows.Automation.AutomationProperties]::SetLabeledBy($Control, $LabeledBy)
        }
    }
    catch {
        Write-Debug "Accessibility metadata assignment failed: $($_.Exception.Message)"
    }

}

function Initialize-FluentDialogWindow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Window]$Window,
        [string]$AccessibleName = $Window.Title
    )

    $colors = [AppConfiguration]::GetEffectiveColors()
    $brushConverter = [System.Windows.Media.BrushConverter]::new()

    $Window.Background = $brushConverter.ConvertFromString($colors.Background)
    $Window.FontFamily = [System.Windows.Media.FontFamily]::new('Segoe UI Variable, Segoe UI')
    $Window.FontSize = [AppConfiguration]::Typography.Body
    $Window.MinWidth = [Math]::Max([double]$Window.MinWidth, [double]420)
    $Window.MinHeight = [Math]::Max([double]$Window.MinHeight, [double]320)
    $Window.UseLayoutRounding = $true
    $Window.SnapsToDevicePixels = $true

    try {
        if (Get-Command New-WindowsStyleResources -ErrorAction SilentlyContinue) {
            $resources = New-WindowsStyleResources
            if ($resources) {
                $Window.Resources.MergedDictionaries.Add($resources) | Out-Null
            }
        }
        if (Get-Command New-InputStyleResources -ErrorAction SilentlyContinue) {
            $inputResources = New-InputStyleResources
            if ($inputResources) {
                $Window.Resources.MergedDictionaries.Add($inputResources) | Out-Null
            }
        }
        if (Get-Command New-ChromeStyleResources -ErrorAction SilentlyContinue) {
            $chromeResources = New-ChromeStyleResources
            if ($chromeResources) {
                $Window.Resources.MergedDictionaries.Add($chromeResources) | Out-Null
            }
        }
    }
    catch {
        Write-Debug "Dialog resource initialization failed: $($_.Exception.Message)"
    }

    if (-not [string]::IsNullOrWhiteSpace($AccessibleName)) {
        Set-ControlAccessibility -Control $Window -Name $AccessibleName
    }

    $Window.Add_Loaded({
        Set-FluentDialogControlTree -Root $this
    })
}

function Set-FluentButtonStyle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Controls.Button]$Button,
        [ValidateSet('Primary', 'Secondary', 'Tertiary', 'Warning')]
        [string]$Variant = 'Secondary'
    )

    $resourceKey = switch ($Variant) {
        'Primary' { [AppConfiguration]::ResourceNames.ModernButton }
        'Tertiary' { [AppConfiguration]::ResourceNames.TertiaryButton }
        'Warning' { [AppConfiguration]::ResourceNames.WarningButton }
        default { [AppConfiguration]::ResourceNames.SecondaryButton }
    }

    if (-not $Button.Style) {
        try {
            $style = $Button.TryFindResource($resourceKey)
            if (-not $style -and $Script:State.GUI.Window) {
                $style = $Script:State.GUI.Window.FindResource($resourceKey)
            }
            if ($style) {
                $Button.Style = $style
            }
        }
        catch {
            Write-Debug "Button style '$resourceKey' was not available: $($_.Exception.Message)"
        }
    }

    $Button.MinHeight = [Math]::Max([double]$Button.MinHeight, [double]40)
    $Button.MinWidth = [Math]::Max([double]$Button.MinWidth, [double]40)
    if ($Button.Padding.Left -lt 12 -or $Button.Padding.Top -lt 6) {
        # Match the main-window ModernButton padding (12,8) so a button looks identical whether it
        # lives in the main window or a dialog (audit #9).
        $Button.Padding = [System.Windows.Thickness]::new(12, 8, 12, 8)
    }
}

function Set-FluentInputStyle {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Controls.Control]$Control)

    $colors = [AppConfiguration]::GetEffectiveColors()
    $brushConverter = [System.Windows.Media.BrushConverter]::new()

    $Control.FontSize = [AppConfiguration]::Typography.Body
    $Control.BorderBrush = $brushConverter.ConvertFromString($colors.Border)
    $Control.BorderThickness = [System.Windows.Thickness]::new(1)
    $Control.Background = $brushConverter.ConvertFromString($colors.CardBackground)
    $Control.Foreground = $brushConverter.ConvertFromString($colors.TextPrimary)

    if ($Control -is [System.Windows.Controls.TextBox] -or $Control -is [System.Windows.Controls.ComboBox]) {
        $Control.MinHeight = [Math]::Max([double]$Control.MinHeight, [double]40)
        $Control.Padding = [System.Windows.Thickness]::new(12, 8, 12, 8)
        $Control.VerticalContentAlignment = [System.Windows.VerticalAlignment]::Center
    }

    if ($Control -is [System.Windows.Controls.ListBox] -or $Control -is [System.Windows.Controls.DataGrid]) {
        $Control.BorderBrush = $brushConverter.ConvertFromString($colors.Border)
        $Control.Background = $brushConverter.ConvertFromString($colors.CardBackground)
    }
}

function Set-FluentDialogControlTree {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.DependencyObject]$Root)

    $colors = [AppConfiguration]::GetEffectiveColors()
    $brushConverter = [System.Windows.Media.BrushConverter]::new()

    if ($Root -is [System.Windows.Controls.Button]) {
        $variant = if ($Root.IsDefault) { 'Primary' } else { 'Secondary' }
        Set-FluentButtonStyle -Button $Root -Variant $variant
    }
    elseif ($Root -is [System.Windows.Controls.TextBox] -or
            $Root -is [System.Windows.Controls.ComboBox] -or
            $Root -is [System.Windows.Controls.ListBox] -or
            $Root -is [System.Windows.Controls.DataGrid]) {
        Set-FluentInputStyle -Control $Root
        if ($Root -is [System.Windows.Controls.TextBox] -or $Root -is [System.Windows.Controls.ComboBox]) {
            # Promote an existing ToolTip into a visible watermark (the implicit input template
            # renders Tag as placeholder text), so empty inputs read as intentional, not broken.
            if ([string]::IsNullOrWhiteSpace([string]$Root.Tag) -and -not [string]::IsNullOrWhiteSpace([string]$Root.ToolTip)) {
                $Root.Tag = [string]$Root.ToolTip
            }
            # Force-apply the flat template: implicit styles do not always penetrate TabItem content,
            # so resolve the type-keyed style explicitly and assign it (idempotent where it does apply).
            if ($null -eq $Root.Style) {
                $implicit = $Root.TryFindResource($Root.GetType())
                if ($implicit -is [System.Windows.Style]) { $Root.Style = $implicit }
            }
        }
    }
    elseif ($Root -is [System.Windows.Controls.TextBlock]) {
        $localForeground = $Root.ReadLocalValue([System.Windows.Controls.TextBlock]::ForegroundProperty)
        if ($localForeground -eq [System.Windows.DependencyProperty]::UnsetValue) {
            $Root.Foreground = $brushConverter.ConvertFromString($colors.TextPrimary)
        }
    }

    foreach ($child in [System.Windows.LogicalTreeHelper]::GetChildren($Root)) {
        if ($child -is [System.Windows.DependencyObject]) {
            Set-FluentDialogControlTree -Root $child
        }
    }
}

#endregion 12.5 UI Tokens, Localization, and Accessibility Resources
