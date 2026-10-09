class AppConfiguration {
    static [hashtable]$Colors = @{
        Primary            = "#0E6E5F"
        PrimaryHover       = "#0C6155"
        PrimaryPressed     = "#0A5549"
        Success            = "#107C10"
        Warning            = "#E88A1A"
        Error              = "#D13B01"
        Neutral            = "#79879A"
        Surface            = "#ECEEF1"
        Background         = "#F4F5F6"
        CardBackground     = "#FFFFFF"
        Border             = "#E3E5E9"
        StatusInstalled    = "#EFF9F0"
        StatusUpdate       = "#FEF3E2"
        StatusUpdateGlow   = "#E88A1A"
        CategoryBadge      = "#E3F0EC"
        CategoryBadgeText  = "#0A5549"
        FocusIndicator     = "#0E6E5F"
        TextPrimary        = "#191B1F"
        TextSecondary      = "#5D6470"
        TextDisabled       = "#9AA3AE"
        TextOnPrimary      = "#FFFFFF"
        SuccessText        = "#0E7A0D"
        WarningText        = "#B45309"
        ErrorText          = "#C42B1C"
        InfoText           = "#0C6155"
        SurfaceSecondary   = "#F8F9FA"
        HighContrastBorder = "#000000"
        WarningHover       = "#D07A12"
    }

    static [hashtable]$DarkColors = @{
        Primary            = "#2FA08D"
        PrimaryHover       = "#3AB09C"
        PrimaryPressed     = "#289682"
        Success            = "#4DAF6E"
        Warning            = "#E8A44A"
        Error              = "#E05A57"
        Neutral            = "#8E99A8"
        Surface            = "#26292F"
        Background         = "#17181C"
        CardBackground     = "#22242A"
        Border             = "#2E3138"
        StatusInstalled    = "#1C3A28"
        StatusUpdate       = "#3A3020"
        StatusUpdateGlow   = "#E8A44A"
        CategoryBadge      = "#1E3B35"
        CategoryBadgeText  = "#7FD4C4"
        FocusIndicator     = "#2FA08D"
        TextPrimary        = "#E7E9EC"
        TextSecondary      = "#9BA1AB"
        TextDisabled       = "#5F6978"
        TextOnPrimary      = "#FFFFFF"
        SuccessText        = "#6BC48A"
        WarningText        = "#E0A458"
        ErrorText          = "#E86B68"
        InfoText           = "#7FD4C4"
        SurfaceSecondary   = "#282C33"
        HighContrastBorder = "#FFFFFF"
        WarningHover       = "#F0C078"
    }

    static [bool]$UseSystemThemeDetection = $false

    static [hashtable]$Spacing = @{
        XS = 4
        S  = 8
        SM = 12
        M  = 16
        L  = 24
        XL = 32
        XXL = 48
    }

    static [hashtable]$Typography = @{
        Headline     = 28
        Title        = 20
        Subtitle     = 16
        Body         = 14
        BodyStrong   = 14
        ButtonText   = 13
        Caption      = 12
        SmallCaption = 11
    }

    # Semantic font-weight tokens (WPF FontWeight names). Hierarchy is carried by
    # weight as well as size, so consumers set FontWeight = [AppConfiguration]::Weights.SemiBold
    # rather than hardcoding "Bold"/"SemiBold". BodyStrong (Typography) pairs Body's
    # size with Weights.SemiBold for emphasized body-level labels.
    static [hashtable]$Weights = @{
        Regular  = 'Normal'
        Medium   = 'Medium'
        SemiBold = 'SemiBold'
        Bold     = 'Bold'
    }

    # Category identity colors, desaturated ~35% toward gray so the list reads as one calm
    # family instead of a rainbow (redesign phase 2). Hues stay distinguishable.
    static [hashtable]$CategoryStyles = @{
        'Browser'       = @{ Color = "#5E81A8"; Emoji = '[WEB]' }
        'Development'   = @{ Color = "#8378AD"; Emoji = '[DEV]' }
        'Media'         = @{ Color = "#A8666B"; Emoji = '[MED]' }
        'Communication' = @{ Color = "#5E9DB4"; Emoji = '[COM]' }
        'Productivity'  = @{ Color = "#5E8A66"; Emoji = '[PRD]' }
        'Gaming'        = @{ Color = "#AD8557"; Emoji = '[GME]' }
        'Utilities'     = @{ Color = "#6E8B7A"; Emoji = '[UTL]' }
        'Security'      = @{ Color = "#A86B5C"; Emoji = '[SEC]' }
        'System'        = @{ Color = "#5B6A78"; Emoji = '[SYS]' }
        'Graphics'      = @{ Color = "#9E6FA0"; Emoji = '[GFX]' }
        'General'       = @{ Color = "#6B7F96"; Emoji = '[GEN]' }
        'Default'       = @{ Color = "#8A8886"; Emoji = '[APP]' }
    }

    static [hashtable]$ResourceNames = @{
        ModernButton             = "ModernButton"
        SecondaryButton          = "SecondaryButton"
        TertiaryButton           = "TertiaryButton"
        WarningButton            = "WarningButton"
        DangerButton             = "DangerButton"
        UpdatesPill              = "UpdatesPillButton"
        UpdatableItemStyle       = "UpdatableItemStyle"
        ApplicationListViewStyle = "ApplicationListViewStyle"
    }

    static [hashtable]$WindowSettings = @{
        Width = 1050; Height = 680
        MinWidth = 800; MinHeight = 480
    }

    static [string[]]$FilterOptions = @(
        'All Applications',
        'My List',
        'Installed',
        'Updates Available',
        'WinGet Catalog',
        'Microsoft Store'
    )

    static [int]$CacheTimeoutMinutes = 5

    static [hashtable]$Timeouts = @{
        WinGetVersion    = 15
        WinGetCapability = 10
        WinGetList       = 360
        WinGetSearch     = 90
        # Hitting an install/import timeout kills winget AND the installer it started, which can
        # leave Visual Studio, Office or a driver half-installed, so these are deliberately generous.
        # Override per machine with WINGETAPP_TIMEOUT_<KEY> (for example WINGETAPP_TIMEOUT_WINGETINSTALL).
        WinGetInstall    = 1800
        WinGetImport     = 3600
        WinGetDownload   = 900
        WinGetConfigure  = 600
        UIEventPumpMs    = 100
    }

    static [hashtable] GetEffectiveColors() {
        if (-not [AppConfiguration]::UseSystemThemeDetection -or -not [Environment]::UserInteractive) {
            return [AppConfiguration]::Colors
        }

        $isDarkMode = $false
        try {
            $systemColorsType = [type]::GetType('System.Windows.SystemColors, PresentationFramework', $false)
            if (-not $systemColorsType) {
                Add-Type -AssemblyName PresentationFramework -ErrorAction Stop
                $systemColorsType = [type]::GetType('System.Windows.SystemColors, PresentationFramework', $false)
            }

            if ($systemColorsType) {
                $windowBrush = $systemColorsType::Window
                if ($windowBrush -and $windowBrush.Color) {
                    $brightness = ($windowBrush.Color.R * 0.299) + ($windowBrush.Color.G * 0.587) + ($windowBrush.Color.B * 0.114)
                    $isDarkMode = $brightness -lt 128
                }
            }
        } catch {
            $isDarkMode = $false
        }
        if ($isDarkMode) {
            return [AppConfiguration]::DarkColors
        }
        return [AppConfiguration]::Colors
    }

    static [hashtable] GetDesignTokens() {
        $effectiveColorTokens = [AppConfiguration]::GetEffectiveColors()

        return @{
            Primitive = @{
                Color = @{
                    Blue = @{
                        '600' = [AppConfiguration]::Colors.Primary
                        '700' = [AppConfiguration]::Colors.PrimaryHover
                        '800' = [AppConfiguration]::Colors.PrimaryPressed
                    }
                    Neutral = @{
                        '50'  = [AppConfiguration]::Colors.Background
                        '100' = [AppConfiguration]::Colors.Surface
                        '200' = [AppConfiguration]::Colors.Border
                        '900' = [AppConfiguration]::Colors.TextPrimary
                    }
                    Red = @{
                        '600' = [AppConfiguration]::Colors.ErrorText
                    }
                    Green = @{
                        '600' = [AppConfiguration]::Colors.SuccessText
                    }
                    Orange = @{
                        '500' = [AppConfiguration]::Colors.Warning
                        '700' = [AppConfiguration]::Colors.WarningText
                    }
                }
                Space = @{
                    '1' = [AppConfiguration]::Spacing.XS
                    '2' = [AppConfiguration]::Spacing.S
                    '3' = [AppConfiguration]::Spacing.SM
                    '4' = [AppConfiguration]::Spacing.M
                    '6' = [AppConfiguration]::Spacing.L
                    '8' = [AppConfiguration]::Spacing.XL
                }
                Radius = @{
                    Small   = 4
                    Default = 6
                    Large   = 8
                }
                Duration = @{
                    Fast   = 150
                    Normal = 200
                }
            }
            Semantic = @{
                Color = @{
                    Background      = $effectiveColorTokens.Background
                    Surface         = $effectiveColorTokens.CardBackground
                    SurfaceMuted    = $effectiveColorTokens.Surface
                    Foreground      = $effectiveColorTokens.TextPrimary
                    MutedForeground = $effectiveColorTokens.TextSecondary
                    Primary         = $effectiveColorTokens.Primary
                    PrimaryHover    = $effectiveColorTokens.PrimaryHover
                    PrimaryPressed  = $effectiveColorTokens.PrimaryPressed
                    Border          = $effectiveColorTokens.Border
                    FocusRing       = $effectiveColorTokens.FocusIndicator
                    Success         = $effectiveColorTokens.SuccessText
                    Warning         = $effectiveColorTokens.WarningText
                    Destructive     = $effectiveColorTokens.ErrorText
                }
                Spacing = @{
                    Component = [AppConfiguration]::Spacing.M
                    ControlGap = [AppConfiguration]::Spacing.S
                    Section   = [AppConfiguration]::Spacing.L
                }
                Focus = @{
                    RingThickness = 2
                    RingOffset    = 2
                    RingColor     = $effectiveColorTokens.FocusIndicator
                }
            }
            Component = @{
                Button = @{
                    Height             = 40
                    PaddingX           = 16
                    PaddingY           = 8
                    Radius             = 6
                    FocusRingThickness = 2
                }
                Input = @{
                    Height             = 40
                    PaddingX           = 10
                    PaddingY           = 6
                    FocusRingThickness = 2
                }
                ListRow = @{
                    MinHeight = 40
                    PaddingY  = 4
                }
                Surface = @{
                    Radius        = 8
                    ShadowOpacity = 0.08
                }
            }
        }
    }

    static [string[]] ValidateConfiguration() {
        $missing = [System.Collections.Generic.List[string]]::new()
        $requiredColors = @('Primary', 'PrimaryHover', 'PrimaryPressed', 'Success', 'Warning', 'WarningHover', 'Error', 'Neutral', 'Surface', 'Background', 'CardBackground', 'Border', 'TextPrimary', 'TextSecondary', 'TextOnPrimary', 'SuccessText', 'WarningText', 'ErrorText', 'InfoText', 'SurfaceSecondary', 'CategoryBadgeText', 'FocusIndicator')
        foreach ($key in $requiredColors) {
            if (-not [AppConfiguration]::Colors.ContainsKey($key)) { $missing.Add("Colors.$key") }
        }
        $requiredSpacing = @('XS', 'S', 'SM', 'M', 'L', 'XL')
        foreach ($key in $requiredSpacing) {
            if (-not [AppConfiguration]::Spacing.ContainsKey($key)) { $missing.Add("Spacing.$key") }
        }
        $requiredTypography = @('Headline', 'Title', 'Subtitle', 'Body', 'BodyStrong', 'ButtonText', 'Caption', 'SmallCaption')
        foreach ($key in $requiredTypography) {
            if (-not [AppConfiguration]::Typography.ContainsKey($key)) { $missing.Add("Typography.$key") }
        }
        $requiredWeights = @('Regular', 'Medium', 'SemiBold', 'Bold')
        foreach ($key in $requiredWeights) {
            if (-not [AppConfiguration]::Weights.ContainsKey($key)) { $missing.Add("Weights.$key") }
        }
        $requiredCategoryStyles = @('Default')
        foreach ($key in $requiredCategoryStyles) {
            if (-not [AppConfiguration]::CategoryStyles.ContainsKey($key)) { $missing.Add("CategoryStyles.$key") }
        }
        $requiredResourceNames = @('ModernButton', 'SecondaryButton', 'TertiaryButton', 'UpdatableItemStyle', 'ApplicationListViewStyle')
        foreach ($key in $requiredResourceNames) {
            if (-not [AppConfiguration]::ResourceNames.ContainsKey($key)) { $missing.Add("ResourceNames.$key") }
        }
        $requiredWindowSettings = @('Width', 'Height', 'MinWidth', 'MinHeight')
        foreach ($key in $requiredWindowSettings) {
            if (-not [AppConfiguration]::WindowSettings.ContainsKey($key)) { $missing.Add("WindowSettings.$key") }
        }
        return $missing.ToArray()
    }

}

class ApplicationInfo {
    [string]$Name
    [string]$PackageId
    [string]$Category
    [string]$Priority
    [string]$CurrentVersion
    [string]$AvailableVersion
    [string]$DesiredVersion
    [bool]$HasUpdate
    [bool]$IsInstalled
    [bool]$IsInMyList
    [string]$Publisher
    [string]$Source
    [bool]$IsSelected = $false

    [string]$StateLabel
    [string]$CategoryTooltip

    ApplicationInfo([string]$Name, [string]$PackageId) {
        if ([string]::IsNullOrWhiteSpace($Name)) { $this.Name = "Unknown Application" } else { $this.Name = $Name }
        if ([string]::IsNullOrWhiteSpace($PackageId)) { $this.PackageId = "unknown.package" } else { $this.PackageId = $PackageId }
        $this.Category = "General"
        $this.Priority = "Medium"
        $this.CurrentVersion = ""
        $this.AvailableVersion = ""
        $this.DesiredVersion = ""
        $this.HasUpdate = $false
        $this.IsInstalled = $false
        $this.IsInMyList = $false
        $this.Publisher = $this.ExtractPublisher()
        $this.Source = ""
        $this.IsSelected = $false

        $this.UpdateComputedProperties()
    }

    [void]UpdateComputedProperties() {
        if ($this.HasUpdate) { $this.StateLabel = "Update Available" }
        elseif ($this.IsInstalled) { $this.StateLabel = "Installed" }
        else { $this.StateLabel = "Available" }

        # User-facing tooltip: just name the category. (Previously leaked the raw hex color for
        # known categories and surfaced the ASCII "[APP]" tag for unknown ones -- audit #4.)
        if ([string]::IsNullOrWhiteSpace($this.Category)) {
            $this.CategoryTooltip = "Uncategorized"
        }
        else {
            $this.CategoryTooltip = "$($this.Category) category"
        }
    }

    [void]ToggleSelection() {
        $this.IsSelected = -not $this.IsSelected
        Write-Debug "Selection toggled for '$($this.Name)': IsSelected=$($this.IsSelected)"
    }

    hidden [string]NormalizePublisherDisplay([string]$value) {
        if ([string]::IsNullOrWhiteSpace($value)) {
            return ""
        }

        $tokens = @($value.Split(' ', [System.StringSplitOptions]::RemoveEmptyEntries))
        $normalizedTokens = [System.Collections.Generic.List[string]]::new()

        foreach ($token in $tokens) {
            if ($token.Length -le 4 -and $token -ceq $token.ToUpperInvariant()) {
                $normalizedTokens.Add($token) | Out-Null
                continue
            }

            if ($token -ceq $token.ToLowerInvariant()) {
                if ($token.Length -eq 1) {
                    $normalizedTokens.Add(([string][char]::ToUpperInvariant($token[0]))) | Out-Null
                }
                else {
                    $normalizedTokens.Add((([string][char]::ToUpperInvariant($token[0])) + $token.Substring(1))) | Out-Null
                }
                continue
            }

            $normalizedTokens.Add($token) | Out-Null
        }

        return ($normalizedTokens -join ' ')
    }

    [string]ExtractPublisher() {
        try {
            if ([string]::IsNullOrEmpty($this.PackageId) -or $this.PackageId -eq 'unknown.package') {
                return "Unknown"
            }

            # Simplified logic: Extract the first part of PackageId
            if ($this.PackageId.Contains('.')) {
                $parts = $this.PackageId.Split('.')
                $firstPart = $parts[0].Trim()

                if ([string]::IsNullOrWhiteSpace($firstPart)) {
                    return "Unknown"
                }

                # Handle common publisher prefixes
                $commonPublishers = @{
                    'Microsoft' = 'Microsoft'
                    'Google' = 'Google'
                    'Mozilla' = 'Mozilla'
                    'Adobe' = 'Adobe'
                    'Apple' = 'Apple'
                    'Oracle' = 'Oracle'
                    'JetBrains' = 'JetBrains'
                    'Valve' = 'Valve'
                    'Git' = 'Git'
                    'Python' = 'Python'
                    'Nodejs' = 'Node.js'
                    'PostgreSQL' = 'PostgreSQL'
                    'Docker' = 'Docker'
                }

                if ($commonPublishers.ContainsKey($firstPart)) {
                    return $commonPublishers[$firstPart]
                }

                # Remove special characters and normalize
                $cleanPublisher = $firstPart -replace '[_\-]+', ' '

                # For all-uppercase short names, keep as-is (like API, SDK, etc.)
                if ($cleanPublisher.Length -le 4 -and $cleanPublisher -ceq $cleanPublisher.ToUpper()) {
                    return $cleanPublisher
                }

                # Normalize display: capitalize first letter, rest lowercase
                $normalized = $this.NormalizePublisherDisplay($cleanPublisher)
                if (-not [string]::IsNullOrWhiteSpace($normalized)) {
                    return $normalized
                }
            }

            return "Unknown"
        }
        catch {
            Write-Debug "Publisher extraction failed for '$($this.PackageId)': $($_.Exception.Message)"
            return "Unknown"
        }
    }

    [string]DetectCategory([hashtable]$CategoryMappings) {
        try {
            # Use precompiled regex patterns (if already initialized)
            $state = $null
            try {
                if (Get-Command -Name Get-ApplicationState -ErrorAction SilentlyContinue) {
                    $state = Get-ApplicationState
                }
            }
            catch {
                Write-Debug "Category pattern state unavailable: $($_.Exception.Message)"
            }

            if ($state.CategoryPatterns -and $state.CategoryPatterns.Count -gt 0) {
                $searchText = "$($this.Name) $($this.PackageId)".ToLowerInvariant()
                foreach ($category in $state.CategoryPatterns.Keys) {
                    if ($state.CategoryPatterns[$category].IsMatch($searchText)) {
                        return $category
                    }
                }
            }

            # Check system/runtime identifiers
            $systemPatterns = @(
                '^(Microsoft\.|Machine\.|X64\.|X86\.|System\.|Windows\.|ARM\.|ARM64\.|Win32\.|UWP\.|msix\.|arp\.)',
                '\.Runtime$|\.SDK$|\.Redist$'
            )

            foreach ($pattern in $systemPatterns) {
                if ($this.PackageId -match $pattern) {
                    return 'System'
                }
            }

            # Development tool detection
            $devPatterns = @('Python\.|Nodejs\.|Go\.|Rust\.|\.NET\.|Java\.|JDK\.|JRE\.|OpenJDK\.|Git\.|Docker\.')
            if ($this.PackageId -match $devPatterns) {
                return 'Development'
            }

            # If CategoryMappings provided, use them
            if ($CategoryMappings -and $CategoryMappings.Count -gt 0) {
                $searchText = "$($this.Name) $($this.PackageId)".ToLowerInvariant()
                foreach ($category in $CategoryMappings.Keys) {
                    $keywords = $CategoryMappings[$category]
                    if ($keywords -is [string]) { $keywords = @($keywords) }
                    if ($keywords -and $keywords.Count -gt 0) {
                        foreach ($keyword in $keywords) {
                            if (-not [string]::IsNullOrWhiteSpace($keyword)) {
                                if ($searchText -match "\b$([regex]::Escape($keyword.ToLowerInvariant()))\b") {
                                    return $category
                                }
                            }
                        }
                    }
                }
            }
        }
        catch {
            Write-Debug "Category detection failed for $($this.PackageId): $($_.Exception.Message)"
        }

        return "General"
    }


    [ApplicationInfo]Clone() {
        try {
            $newApp = [ApplicationInfo]::new($this.Name, $this.PackageId)
            $newApp.Category = $this.Category
            $newApp.Priority = $this.Priority
            $newApp.CurrentVersion = $this.CurrentVersion
            $newApp.AvailableVersion = $this.AvailableVersion
            $newApp.DesiredVersion = $this.DesiredVersion
            $newApp.HasUpdate = $this.HasUpdate
            $newApp.IsInstalled = $this.IsInstalled
            $newApp.IsInMyList = $this.IsInMyList
            $newApp.Publisher = $this.Publisher
            $newApp.Source = $this.Source
            $newApp.IsSelected = $this.IsSelected
            $newApp.UpdateComputedProperties()
            return $newApp
        }
        catch {
            Write-Debug "Clone operation failed for $($this.Name): $($_.Exception.Message)"
            return [ApplicationInfo]::new($this.Name, $this.PackageId)
        }
    }

    [string]GetStatusText() {
        if ($this.HasUpdate) { return "UPDATE AVAILABLE" }
        if ($this.IsInstalled) { return "Installed" }
        return "Available"
    }

    [string]GetStatusBadgeColor() {
        $colors = [AppConfiguration]::GetEffectiveColors()
        if ($this.HasUpdate) {
            if ($colors.ContainsKey('Warning')) { return $colors['Warning'] } else { return "#FFA500" }
        }
        if ($this.IsInstalled) {
            if ($colors.ContainsKey('Success')) { return $colors['Success'] } else { return "#107C10" }
        }
        if ($colors.ContainsKey('Neutral')) { return $colors['Neutral'] } else { return "#8A8886" }
    }
    [string]GetCategoryBadgeColor() {
        if ([AppConfiguration]::CategoryStyles.ContainsKey($this.Category)) {
            return [AppConfiguration]::CategoryStyles[$this.Category].Color
        }
        return [AppConfiguration]::CategoryStyles['Default'].Color
    }

    [string]GetCategoryEmoji() {
        if ([AppConfiguration]::CategoryStyles.ContainsKey($this.Category)) {
            return [AppConfiguration]::CategoryStyles[$this.Category].Emoji
        }
        return [AppConfiguration]::CategoryStyles['Default'].Emoji
    }

}

class UserListDocument {
    [string]$FilePath = ""
    [string]$DisplayName = ""
    [bool]$IsModified = $false
    $HeaderTextBlock
    $Applications
    $TabItem
    $ListView

    UserListDocument() {
        $this.Applications = @{}
    }

    [void]SetModifiedState([bool]$isModified) {
        try {
            if ($this.IsModified -eq $isModified) { return }

            Write-Debug "Setting modified state to $isModified for $($this.DisplayName)"
            $this.IsModified = $isModified

            if ($this.HeaderTextBlock) {
                $newName = $this.DisplayName
                if ($isModified) { $newName = "$($this.DisplayName)*" }
                $this.HeaderTextBlock.Text = $newName
                Write-Debug "Tab header updated to: $newName"
            }
        }
        catch {
            Write-Debug "Failed to update tab modified state"
        }
    }

}

class ApplicationDetails {
    [string]$PackageId
    [string]$Name
    [string]$Version
    [string]$Publisher
    [string]$PublisherUrl
    [string]$Description
    [string]$Homepage
    [string]$License
    [string]$LicenseUrl
    [string]$PrivacyUrl
    [string]$Icon
    [string]$Moniker
    [string]$InstallerType
    [string]$InstallerUrl
    [string]$InstallerSha256
    [datetime]$ReleaseDate
    [string[]]$Dependencies
    [string[]]$AvailableVersions
    [bool]$IsPinned
    [string]$PinnedVersion
    [string]$Source
    [bool]$OfflineDistributionSupported

    ApplicationDetails([string]$PackageId) {
        $this.PackageId = $PackageId
        $this.Dependencies = @()
        $this.AvailableVersions = @()
        $this.IsPinned = $false
        $this.OfflineDistributionSupported = $false
    }

    [bool]HasMetadata() {
        return -not [string]::IsNullOrWhiteSpace($this.Description) -or
               -not [string]::IsNullOrWhiteSpace($this.Homepage) -or
               -not [string]::IsNullOrWhiteSpace($this.License)
    }
}

class WinGetSource {
    [string]$Name
    [string]$Argument
    [string]$Type
    [string]$Data
    [string]$Identifier
    [string]$TrustLevel
    [bool]$Explicit
    [datetime]$Updated

    WinGetSource([string]$Name) {
        $this.Name = $Name
        $this.Explicit = $false
    }

    [string]GetDisplayName() {
        if ($this.Name -eq 'winget') { return 'WinGet Community Repository' }
        if ($this.Name -eq 'msstore') { return 'Microsoft Store' }
        if ($this.Name -eq 'winget-font') { return 'WinGet Font Repository' }
        return $this.Name
    }

    [bool]IsDefault() {
        return $this.Name -in @('winget', 'msstore', 'winget-font')
    }
}

class PinInfo {
    [string]$PackageId
    [string]$Version
    [datetime]$PinnedAt
    [string]$PinnedBy
    [ValidateSet('Blocking', 'Pinning', 'None')]$PinType

    PinInfo([string]$PackageId, [string]$Version) {
        $this.PackageId = $PackageId
        $this.Version = $Version
        $this.PinnedAt = Get-Date
        $this.PinType = 'Pinning'
    }
}

class DownloadTask {
    [string]$PackageId
    [string]$Name
    [string]$Version
    [string]$Destination
    [ValidateSet('Pending', 'Downloading', 'Completed', 'Failed', 'Cancelled')]$Status
    [long]$BytesDownloaded
    [long]$TotalBytes
    [datetime]$StartedAt
    [datetime]$CompletedAt
    [string]$ErrorMessage
    [string]$InstallerType
    [string]$Architecture
    [string]$Source

    DownloadTask([string]$PackageId, [string]$Name) {
        $this.PackageId = $PackageId
        $this.Name = $Name
        $this.Status = 'Pending'
        $this.BytesDownloaded = 0
        $this.TotalBytes = 0
        $this.StartedAt = Get-Date
    }

    [double]GetProgressPercent() {
        if ($this.TotalBytes -eq 0) { return 0 }
        return [Math]::Round(($this.BytesDownloaded / $this.TotalBytes) * 100, 2)
    }

    [string]GetProgressText() {
        $percent = $this.GetProgressPercent()
        if ($this.TotalBytes -gt 0) {
            $downloaded = [System.Math]::Round($this.BytesDownloaded / 1MB, 2)
            $total = [System.Math]::Round($this.TotalBytes / 1MB, 2)
            return "$downloaded MB / $total MB ($percent%)"
        }
        return "$percent%"
    }
}

class WinGetConfiguration {
    [string]$FilePath
    [string]$Name
    [string]$Description
    [ValidateSet('Valid', 'Invalid', 'Unknown')]$ValidationStatus
    [string[]]$Packages
    [hashtable]$Resources
    [datetime]$CreatedAt
    [datetime]$ModifiedAt

    WinGetConfiguration([string]$FilePath) {
        $this.FilePath = $FilePath
        $this.ValidationStatus = 'Unknown'
        $this.Packages = @()
        $this.Resources = @{}
        if (Test-Path $FilePath) {
            $this.CreatedAt = (Get-Item $FilePath).CreationTime
            $this.ModifiedAt = (Get-Item $FilePath).LastWriteTime
        }
    }
}

class WinGetFeature {
    [string]$Name
    [string]$Description
    [bool]$IsEnabled
    [bool]$IsExperimental

    WinGetFeature([string]$Name) {
        $this.Name = $Name
        $this.IsEnabled = $false
        $this.IsExperimental = $true
    }
}
