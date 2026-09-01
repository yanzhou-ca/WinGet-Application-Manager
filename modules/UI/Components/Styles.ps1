<#
.SYNOPSIS
    Creates WPF style resource dictionaries for the application.
.DESCRIPTION
    Generates XAML ResourceDictionary containing button styles (ModernButton,
    SecondaryButton, TertiaryButton, WarningButton) and the UpdatableItemStyle
    for ListView items with state-based coloring.
#>
function New-WindowsStyleResources {
    [CmdletBinding()]
    param()

    $colors = [AppConfiguration]::GetEffectiveColors()
    $typo = [AppConfiguration]::Typography

    # Selection is a soft accent-tinted fill (light ~8%, dark ~16%), not a background swap or
    # accent bar, so it never erases row state cues (redesign phase 2).
    $isDarkTheme   = $colors.Background -eq [AppConfiguration]::DarkColors.Background
    $selAlpha      = if ($isDarkTheme) { '29' } else { '14' }
    $selectionFill = '#' + $selAlpha + $colors.Primary.TrimStart('#')

    # Updates pill (hero area): accent-tinted chip, 10% base / 16% hover over the chrome tint.
    $pillBg      = '#1A' + $colors.Primary.TrimStart('#')
    $pillBgHover = '#29' + $colors.Primary.TrimStart('#')
    $xaml = @"

<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">

<Style x:Key="$([AppConfiguration]::ResourceNames.ModernButton)" TargetType="Button">
    <Setter Property="Padding" Value="14,8"/>
    <Setter Property="Margin" Value="0,0,4,0"/>
    <Setter Property="MinHeight" Value="40"/>
    <Setter Property="SnapsToDevicePixels" Value="True"/>
    <Setter Property="FontWeight" Value="$([AppConfiguration]::Weights.SemiBold)"/>
    <Setter Property="FontSize" Value="$($typo.ButtonText)"/>
    <Setter Property="BorderThickness" Value="1"/>
    <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
    <Setter Property="Background" Value="$($colors.Primary)"/>
    <Setter Property="Foreground" Value="$($colors.TextOnPrimary)"/>
    <Setter Property="BorderBrush" Value="$($colors.Primary)"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="Button">
                <Grid>
                    <Border x:Name="focusRing" BorderBrush="Transparent"
                            BorderThickness="2" CornerRadius="8"/>
                    <Border x:Name="border" Margin="2"
                            Background="{TemplateBinding Background}"
                            BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6">
                        <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                                        Margin="{TemplateBinding Padding}"/>
                    </Border>
                </Grid>
                <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="border" Property="Background" Value="$($colors.PrimaryHover)"/>
                    </Trigger>
                    <Trigger Property="IsPressed" Value="True">
                        <Setter TargetName="border" Property="Background" Value="$($colors.PrimaryPressed)"/>
                    </Trigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="focusRing" Property="BorderBrush" Value="$($colors.FocusIndicator)"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$($colors.TextOnPrimary)"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="$($colors.TextSecondary)"/>
                        <Setter TargetName="border" Property="Background" Value="$($colors.Surface)"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$($colors.Border)"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<Style x:Key="$([AppConfiguration]::ResourceNames.SecondaryButton)" TargetType="Button" BasedOn="{StaticResource $([AppConfiguration]::ResourceNames.ModernButton)}">
    <Setter Property="Background" Value="$($colors.CardBackground)"/>
    <Setter Property="Foreground" Value="$($colors.TextPrimary)"/>
    <Setter Property="BorderBrush" Value="$($colors.Border)"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="Button">
                <Grid>
                    <Border x:Name="focusRing" BorderBrush="Transparent"
                            BorderThickness="2" CornerRadius="8"/>
                    <Border x:Name="border" Margin="2"
                            Background="{TemplateBinding Background}"
                            BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6">
                        <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                                        Margin="{TemplateBinding Padding}"/>
                    </Border>
                </Grid>
                <ControlTemplate.Triggers>
                    <!-- Hover communicates with a fill change only; the hairline border stays put. -->
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="border" Property="Background" Value="$($colors.Surface)"/>
                    </Trigger>
                    <Trigger Property="IsPressed" Value="True">
                        <Setter TargetName="border" Property="Background" Value="$($colors.Border)"/>
                    </Trigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="focusRing" Property="BorderBrush" Value="$($colors.FocusIndicator)"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="$($colors.TextSecondary)"/>
                        <Setter TargetName="border" Property="Background" Value="$($colors.Surface)"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$($colors.Border)"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<!-- Ghost button: borderless and quiet by default; state shows as a light fill (redesign phase 2). -->
<Style x:Key="$([AppConfiguration]::ResourceNames.TertiaryButton)" TargetType="Button" BasedOn="{StaticResource $([AppConfiguration]::ResourceNames.SecondaryButton)}">
    <Setter Property="Background" Value="Transparent"/>
    <Setter Property="BorderBrush" Value="Transparent"/>
    <Setter Property="Foreground" Value="$($colors.TextSecondary)"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="Button">
                <Grid>
                    <Border x:Name="focusRing" BorderBrush="Transparent"
                            BorderThickness="2" CornerRadius="8"/>
                    <Border x:Name="border" Margin="2"
                            Background="{TemplateBinding Background}"
                            BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6">
                        <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                                        Margin="{TemplateBinding Padding}"/>
                    </Border>
                </Grid>
                <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="border" Property="Background" Value="$($colors.Surface)"/>
                        <Setter Property="Foreground" Value="$($colors.TextPrimary)"/>
                    </Trigger>
                    <Trigger Property="IsPressed" Value="True">
                        <Setter TargetName="border" Property="Background" Value="$($colors.Border)"/>
                    </Trigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="focusRing" Property="BorderBrush" Value="$($colors.FocusIndicator)"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="$($colors.TextDisabled)"/>
                        <Setter TargetName="border" Property="Background" Value="Transparent"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="Transparent"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<Style x:Key="$([AppConfiguration]::ResourceNames.WarningButton)" TargetType="Button" BasedOn="{StaticResource $([AppConfiguration]::ResourceNames.ModernButton)}">
    <Setter Property="Background" Value="$($colors.Warning)"/>
    <Setter Property="Foreground" Value="$($colors.TextOnPrimary)"/>
    <Setter Property="BorderBrush" Value="$($colors.Warning)"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="Button">
                <Grid>
                    <Border x:Name="focusRing" BorderBrush="Transparent"
                            BorderThickness="2" CornerRadius="8"/>
                    <Border x:Name="border" Margin="2"
                            Background="{TemplateBinding Background}"
                            BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6">
                        <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                                        Margin="{TemplateBinding Padding}"/>
                    </Border>
                </Grid>
                <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="border" Property="Background" Value="$($colors.WarningHover)"/>
                    </Trigger>
                    <Trigger Property="IsPressed" Value="True">
                        <Setter TargetName="border" Property="Background" Value="$($colors.WarningText)"/>
                    </Trigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="focusRing" Property="BorderBrush" Value="$($colors.FocusIndicator)"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$($colors.TextOnPrimary)"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="$($colors.TextSecondary)"/>
                        <Setter TargetName="border" Property="Background" Value="$($colors.Surface)"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$($colors.Border)"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<Style x:Key="$([AppConfiguration]::ResourceNames.DangerButton)" TargetType="Button" BasedOn="{StaticResource $([AppConfiguration]::ResourceNames.ModernButton)}">
    <Setter Property="Background" Value="$($colors.Error)"/>
    <Setter Property="Foreground" Value="$($colors.TextOnPrimary)"/>
    <Setter Property="BorderBrush" Value="$($colors.Error)"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="Button">
                <Grid>
                    <Border x:Name="focusRing" BorderBrush="Transparent"
                            BorderThickness="2" CornerRadius="8"/>
                    <Border x:Name="border" Margin="2"
                            Background="{TemplateBinding Background}"
                            BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6">
                        <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"
                                        Margin="{TemplateBinding Padding}"/>
                    </Border>
                </Grid>
                <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="border" Property="Background" Value="$($colors.ErrorText)"/>
                    </Trigger>
                    <Trigger Property="IsPressed" Value="True">
                        <Setter TargetName="border" Property="Background" Value="$($colors.ErrorText)"/>
                    </Trigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="focusRing" Property="BorderBrush" Value="$($colors.FocusIndicator)"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$($colors.TextOnPrimary)"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="$($colors.TextSecondary)"/>
                        <Setter TargetName="border" Property="Background" Value="$($colors.Surface)"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$($colors.Border)"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<Style x:Key="$([AppConfiguration]::ResourceNames.ApplicationListViewStyle)" TargetType="ListView">
    <Setter Property="BorderThickness" Value="0"/>
    <Setter Property="Background" Value="$($colors.CardBackground)"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="ListView">
                <Border Background="{TemplateBinding Background}"
                        BorderBrush="{TemplateBinding BorderBrush}"
                        BorderThickness="{TemplateBinding BorderThickness}">
                    <Grid>
                        <ScrollViewer x:Name="PART_ScrollViewer"
                                      Style="{DynamicResource {x:Static GridView.GridViewScrollViewerStyleKey}}"
                                      Padding="{TemplateBinding Padding}"
                                      CanContentScroll="{TemplateBinding ScrollViewer.CanContentScroll}"
                                      Focusable="False">
                            <ItemsPresenter SnapsToDevicePixels="{TemplateBinding SnapsToDevicePixels}"/>
                        </ScrollViewer>
                        <Border x:Name="emptyState" Visibility="Collapsed"
                                IsHitTestVisible="False"
                                Background="$($colors.CardBackground)"
                                Padding="24">
                            <TextBlock Text="{Binding Tag, RelativeSource={RelativeSource TemplatedParent}}"
                                       TextWrapping="Wrap"
                                       TextAlignment="Center"
                                       HorizontalAlignment="Center"
                                       VerticalAlignment="Center"
                                       MaxWidth="420"
                                       Foreground="$($colors.TextSecondary)"
                                       FontSize="$($typo.Body)"/>
                        </Border>
                    </Grid>
                </Border>
                <ControlTemplate.Triggers>
                    <Trigger Property="HasItems" Value="False">
                        <Setter TargetName="emptyState" Property="Visibility" Value="Visible"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<Style x:Key="$([AppConfiguration]::ResourceNames.UpdatableItemStyle)" TargetType="ListViewItem">
    <Setter Property="Padding" Value="4,4"/>
    <Setter Property="MinHeight" Value="40"/>
    <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
    <Setter Property="BorderThickness" Value="0,0,0,1"/>
    <Setter Property="BorderBrush" Value="$($colors.Border)"/>
    <Style.Triggers>
        <!-- Row state is carried by the State-column badge and the amber target-version cell,
             not by painting the whole row (redesign phase 2). Rows stay neutral; only hover,
             selection, and focus get surface treatment. -->
        <DataTrigger Binding="{Binding IsInMyList}" Value="True">
            <Setter Property="Foreground" Value="$($colors.Primary)"/>
        </DataTrigger>
        <Trigger Property="IsMouseOver" Value="True">
            <Setter Property="Background" Value="$($colors.Surface)"/>
        </Trigger>
        <Trigger Property="IsSelected" Value="True">
            <!-- Soft accent-tinted fill. Placed after the hover trigger so selection wins
                 when both apply; state cells keep their own colors, so nothing is erased. -->
            <Setter Property="Background" Value="$selectionFill"/>
        </Trigger>
        <Trigger Property="IsKeyboardFocused" Value="True">
            <Setter Property="BorderBrush" Value="$($colors.FocusIndicator)"/>
            <Setter Property="BorderThickness" Value="3,0,0,1"/>
        </Trigger>
    </Style.Triggers>
</Style>

<!-- Underline tabs: quiet text tabs with a 2px accent bar for the selected state, replacing
     the boxed WPF default chrome (redesign phase 3). -->
<Style TargetType="TabItem">
    <Setter Property="Padding" Value="12,9"/>
    <Setter Property="FontSize" Value="$($typo.ButtonText)"/>
    <Setter Property="Foreground" Value="$($colors.TextSecondary)"/>
    <Setter Property="Cursor" Value="Hand"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="TabItem">
                <Grid Background="Transparent">
                    <Border x:Name="tabBg" Background="Transparent" Padding="{TemplateBinding Padding}">
                        <ContentPresenter ContentSource="Header" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                    </Border>
                    <Border x:Name="underline" Height="2" Background="$($colors.Primary)"
                            VerticalAlignment="Bottom" Visibility="Collapsed"/>
                </Grid>
                <ControlTemplate.Triggers>
                    <Trigger Property="IsSelected" Value="True">
                        <Setter Property="Foreground" Value="$($colors.TextPrimary)"/>
                        <Setter Property="FontWeight" Value="$([AppConfiguration]::Weights.SemiBold)"/>
                        <Setter TargetName="underline" Property="Visibility" Value="Visible"/>
                    </Trigger>
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter Property="Foreground" Value="$($colors.TextPrimary)"/>
                        <Setter TargetName="tabBg" Property="Background" Value="$($colors.Surface)"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="$($colors.TextDisabled)"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<!-- Updates pill: the hero area's live accent chip. Fully rounded, accent-tinted,
     shown only when updates exist (redesign: hero treatment). -->
<Style x:Key="$([AppConfiguration]::ResourceNames.UpdatesPill)" TargetType="Button">
    <Setter Property="Background" Value="$pillBg"/>
    <Setter Property="Foreground" Value="$($colors.Primary)"/>
    <Setter Property="BorderThickness" Value="0"/>
    <Setter Property="Padding" Value="11,0"/>
    <Setter Property="MinHeight" Value="26"/>
    <Setter Property="VerticalAlignment" Value="Center"/>
    <Setter Property="FontSize" Value="$($typo.Caption)"/>
    <Setter Property="FontWeight" Value="$([AppConfiguration]::Weights.SemiBold)"/>
    <Setter Property="Cursor" Value="Hand"/>
    <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
    <Setter Property="SnapsToDevicePixels" Value="True"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="Button">
                <Border x:Name="pill" Background="{TemplateBinding Background}"
                        CornerRadius="13" Padding="{TemplateBinding Padding}"
                        BorderThickness="0" SnapsToDevicePixels="True">
                    <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="pill" Property="Background" Value="$pillBgHover"/>
                    </Trigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="pill" Property="BorderBrush" Value="$($colors.FocusIndicator)"/>
                        <Setter TargetName="pill" Property="BorderThickness" Value="1.5"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

</ResourceDictionary>
"@

    # Properly dispose XmlReader and StringReader to prevent handle leaks
    $stringReader = $null
    $xmlReader = $null
    try {
        $stringReader = [System.IO.StringReader]::new($xaml)
        $xmlReader = [System.Xml.XmlReader]::Create($stringReader)
        return [System.Windows.Markup.XamlReader]::Load($xmlReader)
    }
    catch {
        Write-LogMessage "Failed to create XAML style resources: $($_.Exception.Message)" -Level Error
        return $null
    }
    finally {
        if ($xmlReader) { $xmlReader.Dispose() }
        if ($stringReader) { $stringReader.Dispose() }
    }

}

<#
.SYNOPSIS
    Creates a flat, design-token-consistent style dictionary for input controls.
.DESCRIPTION
    Returns a ResourceDictionary with implicit ComboBox and TextBox styles whose
    ControlTemplates replace the native chrome (the gray gradient toggle on ComboBox
    cannot be removed by setting Background alone) with a flat white rounded surface,
    a custom chevron, hover/focus rings, and a Tag-driven watermark. Loaded in its own
    try/catch so a template parse failure degrades only inputs, never the button styles.
#>
function New-InputStyleResources {
    [CmdletBinding()]
    param()

    $colors = [AppConfiguration]::GetEffectiveColors()
    $typo   = [AppConfiguration]::Typography
    $bg         = $colors.CardBackground
    $border     = $colors.Border
    $primary    = $colors.Primary
    $focus      = $colors.FocusIndicator
    $text       = $colors.TextPrimary
    $text2      = $colors.TextSecondary
    $textDis    = $colors.TextDisabled
    $surface    = $colors.Surface
    $catBadge   = $colors.CategoryBadge

    $xaml = @"
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">

<Style TargetType="ComboBoxItem">
    <Setter Property="Padding" Value="10,7"/>
    <Setter Property="SnapsToDevicePixels" Value="True"/>
</Style>

<Style TargetType="ComboBox">
    <Setter Property="Background" Value="$bg"/>
    <Setter Property="BorderBrush" Value="$border"/>
    <Setter Property="BorderThickness" Value="1"/>
    <Setter Property="Foreground" Value="$text"/>
    <Setter Property="Padding" Value="12,8"/>
    <Setter Property="MinHeight" Value="40"/>
    <Setter Property="VerticalContentAlignment" Value="Center"/>
    <Setter Property="SnapsToDevicePixels" Value="True"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="ComboBox">
                <Grid SnapsToDevicePixels="True">
                    <Border x:Name="focusRing" BorderBrush="Transparent" BorderThickness="2" CornerRadius="8"/>
                    <Border x:Name="border" Margin="2"
                            Background="{TemplateBinding Background}"
                            BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}"
                            CornerRadius="6" SnapsToDevicePixels="True"/>
                    <Grid Margin="2">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="28"/>
                        </Grid.ColumnDefinitions>
                        <ContentPresenter x:Name="ContentSite" Grid.Column="0" IsHitTestVisible="False"
                            Content="{TemplateBinding SelectionBoxItem}"
                            ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                            Margin="{TemplateBinding Padding}" VerticalAlignment="Center"
                            HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}"/>
                        <Path x:Name="Arrow" Grid.Column="1" Data="M0,0 L4,4 L8,0 Z" Fill="$text2"
                              HorizontalAlignment="Center" VerticalAlignment="Center"
                              IsHitTestVisible="False" Margin="0,1,0,0"/>
                    </Grid>
                    <ToggleButton x:Name="ToggleButton" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                        <ToggleButton.Template>
                            <ControlTemplate TargetType="ToggleButton">
                                <Border Background="Transparent"/>
                            </ControlTemplate>
                        </ToggleButton.Template>
                    </ToggleButton>
                    <TextBlock x:Name="Watermark" Text="{TemplateBinding Tag}" IsHitTestVisible="False"
                        Visibility="Collapsed" Foreground="$text2" Margin="{TemplateBinding Padding}"
                        VerticalAlignment="Center"
                        HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}"/>
                    <Popup x:Name="PART_Popup" AllowsTransparency="True" Focusable="False"
                        IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" PopupAnimation="Fade">
                        <Grid x:Name="DropDown" SnapsToDevicePixels="True"
                              MinWidth="{TemplateBinding ActualWidth}"
                              MaxHeight="{TemplateBinding MaxDropDownHeight}">
                            <Border x:Name="DropDownBorder" Background="$bg" BorderBrush="$border"
                                    BorderThickness="1" CornerRadius="6" Margin="0,2,0,0">
                                <ScrollViewer Margin="0,4" SnapsToDevicePixels="True"
                                              VerticalScrollBarVisibility="Auto">
                                    <StackPanel IsItemsHost="True"
                                                KeyboardNavigation.DirectionalNavigation="Contained"/>
                                </ScrollViewer>
                            </Border>
                        </Grid>
                    </Popup>
                </Grid>
                <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="border" Property="BorderBrush" Value="$primary"/>
                        <Setter TargetName="Arrow" Property="Fill" Value="$primary"/>
                    </Trigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="focusRing" Property="BorderBrush" Value="$focus"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$primary"/>
                    </Trigger>
                    <Trigger Property="IsDropDownOpen" Value="True">
                        <Setter TargetName="border" Property="BorderBrush" Value="$primary"/>
                        <Setter TargetName="Arrow" Property="Fill" Value="$primary"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="$textDis"/>
                        <Setter TargetName="border" Property="Background" Value="$surface"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$surface"/>
                        <Setter TargetName="Arrow" Property="Fill" Value="$textDis"/>
                    </Trigger>
                    <MultiTrigger>
                        <MultiTrigger.Conditions>
                            <Condition Property="SelectionBoxItem" Value=""/>
                            <Condition Property="IsDropDownOpen" Value="False"/>
                            <Condition Property="IsKeyboardFocused" Value="False"/>
                        </MultiTrigger.Conditions>
                        <Setter TargetName="Watermark" Property="Visibility" Value="Visible"/>
                    </MultiTrigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<Style TargetType="TextBox">
    <Setter Property="Background" Value="$bg"/>
    <Setter Property="BorderBrush" Value="$border"/>
    <Setter Property="BorderThickness" Value="1"/>
    <Setter Property="Foreground" Value="$text"/>
    <Setter Property="CaretBrush" Value="$text"/>
    <Setter Property="SelectionBrush" Value="$catBadge"/>
    <Setter Property="Padding" Value="12,8"/>
    <Setter Property="MinHeight" Value="40"/>
    <Setter Property="VerticalContentAlignment" Value="Center"/>
    <Setter Property="SnapsToDevicePixels" Value="True"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="TextBox">
                <Grid SnapsToDevicePixels="True">
                    <Border x:Name="focusRing" BorderBrush="Transparent" BorderThickness="2" CornerRadius="8"/>
                    <Border x:Name="border" Margin="2"
                            Background="{TemplateBinding Background}"
                            BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}"
                            CornerRadius="6" SnapsToDevicePixels="True">
                        <Grid>
                            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}"
                                VerticalAlignment="{TemplateBinding VerticalContentAlignment}"
                                HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="Hidden"/>
                            <TextBlock x:Name="watermark" Text="{TemplateBinding Tag}" IsHitTestVisible="False"
                                Visibility="Collapsed" Foreground="$text2" Margin="{TemplateBinding Padding}"
                                VerticalAlignment="{TemplateBinding VerticalContentAlignment}"
                                HorizontalAlignment="Left"/>
                        </Grid>
                    </Border>
                </Grid>
                <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="border" Property="BorderBrush" Value="$primary"/>
                    </Trigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="focusRing" Property="BorderBrush" Value="$focus"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$primary"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="$textDis"/>
                        <Setter TargetName="border" Property="Background" Value="$surface"/>
                        <Setter TargetName="border" Property="BorderBrush" Value="$surface"/>
                    </Trigger>
                    <Trigger Property="Text" Value="">
                        <Setter TargetName="watermark" Property="Visibility" Value="Visible"/>
                    </Trigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="watermark" Property="Visibility" Value="Collapsed"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<!-- Tooltips: quiet floating card, hairline edge, soft shadow (redesign phase 3). -->
<Style TargetType="ToolTip">
    <Setter Property="Background" Value="$bg"/>
    <Setter Property="Foreground" Value="$text"/>
    <Setter Property="FontSize" Value="$($typo.Caption)"/>
    <Setter Property="Padding" Value="8,6"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="ToolTip">
                <Border Background="{TemplateBinding Background}" BorderBrush="$border"
                        BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}"
                        SnapsToDevicePixels="True">
                    <Border.Effect>
                        <DropShadowEffect BlurRadius="10" Direction="270" Opacity="0.12" ShadowDepth="2"/>
                    </Border.Effect>
                    <ContentPresenter Margin="2"/>
                </Border>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<!-- Context menus: rounded floating surface with hairline edge; items highlight with a fill,
     submenus fly out with the same surface (redesign phase 3). -->
<Style TargetType="ContextMenu">
    <Setter Property="Background" Value="$bg"/>
    <Setter Property="FontSize" Value="$($typo.ButtonText)"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="ContextMenu">
                <Border Background="{TemplateBinding Background}" BorderBrush="$border"
                        BorderThickness="1" CornerRadius="6" Padding="4" SnapsToDevicePixels="True">
                    <Border.Effect>
                        <DropShadowEffect BlurRadius="12" Direction="270" Opacity="0.14" ShadowDepth="2"/>
                    </Border.Effect>
                    <StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Cycle"/>
                </Border>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<Style TargetType="MenuItem">
    <Setter Property="Padding" Value="8,6"/>
    <Setter Property="Foreground" Value="$text"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="MenuItem">
                <Grid>
                    <Border x:Name="itemBg" Background="Transparent" CornerRadius="4"
                            Padding="{TemplateBinding Padding}">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <ContentPresenter ContentSource="Header" RecognizesAccessKey="True"
                                              VerticalAlignment="Center"/>
                            <Path x:Name="submenuArrow" Grid.Column="1" Data="M0,0 L4,4 L0,8 Z"
                                  Fill="$text2" Stretch="Uniform" Width="6" Height="8"
                                  VerticalAlignment="Center" Margin="10,0,2,0" Visibility="Collapsed"/>
                        </Grid>
                    </Border>
                    <Popup x:Name="PART_Popup" AllowsTransparency="True" Focusable="False"
                           IsOpen="{TemplateBinding IsSubmenuOpen}" Placement="Right"
                           HorizontalOffset="-2" PopupAnimation="Fade">
                        <Border Background="$bg" BorderBrush="$border" BorderThickness="1"
                                CornerRadius="6" Padding="4" SnapsToDevicePixels="True">
                            <Border.Effect>
                                <DropShadowEffect BlurRadius="12" Direction="270" Opacity="0.14" ShadowDepth="2"/>
                            </Border.Effect>
                            <ScrollViewer CanContentScroll="True">
                                <ItemsPresenter KeyboardNavigation.DirectionalNavigation="Cycle"/>
                            </ScrollViewer>
                        </Border>
                    </Popup>
                </Grid>
                <ControlTemplate.Triggers>
                    <Trigger Property="Role" Value="TopLevelHeader">
                        <Setter TargetName="submenuArrow" Property="Visibility" Value="Visible"/>
                    </Trigger>
                    <Trigger Property="Role" Value="SubmenuHeader">
                        <Setter TargetName="submenuArrow" Property="Visibility" Value="Visible"/>
                    </Trigger>
                    <Trigger Property="IsHighlighted" Value="True">
                        <Setter TargetName="itemBg" Property="Background" Value="$surface"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="$textDis"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<Style TargetType="Separator">
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="Separator">
                <Border Height="1" Background="$border" Margin="4,3" SnapsToDevicePixels="True"/>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

</ResourceDictionary>
"@

    $stringReader = $null
    $xmlReader = $null
    try {
        $stringReader = [System.IO.StringReader]::new($xaml)
        $xmlReader = [System.Xml.XmlReader]::Create($stringReader)
        return [System.Windows.Markup.XamlReader]::Load($xmlReader)
    }
    catch {
        Write-LogMessage "Failed to create input style resources (inputs fall back to native): $($_.Exception.Message)" -Level Warning
        return $null
    }
    finally {
        if ($xmlReader) { $xmlReader.Dispose() }
        if ($stringReader) { $stringReader.Dispose() }
    }

}

<#
.SYNOPSIS
    Creates chrome style resources: minimal scrollbar and custom checkbox.
.DESCRIPTION
    Returns a ResourceDictionary with implicit ScrollBar and CheckBox styles:
    a 12px transparent-track scrollbar with a 6px rounded thumb, and a 16px rounded
    accent checkbox. Kept in its own dictionary so a template parse failure degrades
    only these chrome elements, never buttons or inputs (redesign phase 4).
#>
function New-ChromeStyleResources {
    [CmdletBinding()]
    param()

    $colors = [AppConfiguration]::GetEffectiveColors()
    $bg       = $colors.CardBackground
    $border   = $colors.Border
    $primary  = $colors.Primary
    $focus    = $colors.FocusIndicator
    $surface  = $colors.Surface
    $textDis  = $colors.TextDisabled
    $onPrim   = $colors.TextOnPrimary

    # Thumb tint ladder: translucent black in light theme, translucent white in dark.
    $isDarkTheme     = $colors.Background -eq [AppConfiguration]::DarkColors.Background
    $thumbBase       = if ($isDarkTheme) { '#40FFFFFF' } else { '#40000000' }
    $thumbHover      = if ($isDarkTheme) { '#66FFFFFF' } else { '#66000000' }
    $thumbPressed    = if ($isDarkTheme) { '#80FFFFFF' } else { '#80000000' }

    $xaml = @"
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">

<!-- Minimal scrollbar: transparent 12px track, no arrow/page chrome, 6px rounded thumb
     that deepens on hover and drag (redesign phase 4). -->
<Style x:Key="ChromeScrollRepeat" TargetType="RepeatButton">
    <Setter Property="Background" Value="Transparent"/>
    <Setter Property="BorderThickness" Value="0"/>
    <Setter Property="IsTabStop" Value="False"/>
    <Setter Property="Focusable" Value="False"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="RepeatButton">
                <Border Background="Transparent"/>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<Style x:Key="ChromeScrollThumb" TargetType="Thumb">
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="Thumb">
                <Border x:Name="thumbBg" Background="$thumbBase" CornerRadius="3" SnapsToDevicePixels="True"/>
                <ControlTemplate.Triggers>
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="thumbBg" Property="Background" Value="$thumbHover"/>
                    </Trigger>
                    <Trigger Property="IsDragging" Value="True">
                        <Setter TargetName="thumbBg" Property="Background" Value="$thumbPressed"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

<ControlTemplate x:Key="ChromeScrollBarVertical" TargetType="ScrollBar">
    <Grid Background="{TemplateBinding Background}" Width="12">
        <Track x:Name="PART_Track" IsDirectionReversed="True">
            <Track.DecreaseRepeatButton>
                <RepeatButton Style="{StaticResource ChromeScrollRepeat}"/>
            </Track.DecreaseRepeatButton>
            <Track.IncreaseRepeatButton>
                <RepeatButton Style="{StaticResource ChromeScrollRepeat}"/>
            </Track.IncreaseRepeatButton>
            <Track.Thumb>
                <Thumb Style="{StaticResource ChromeScrollThumb}" Width="6" HorizontalAlignment="Center"/>
            </Track.Thumb>
        </Track>
    </Grid>
</ControlTemplate>

<ControlTemplate x:Key="ChromeScrollBarHorizontal" TargetType="ScrollBar">
    <Grid Background="{TemplateBinding Background}" Height="12">
        <Track x:Name="PART_Track" IsDirectionReversed="False">
            <Track.DecreaseRepeatButton>
                <RepeatButton Style="{StaticResource ChromeScrollRepeat}"/>
            </Track.DecreaseRepeatButton>
            <Track.IncreaseRepeatButton>
                <RepeatButton Style="{StaticResource ChromeScrollRepeat}"/>
            </Track.IncreaseRepeatButton>
            <Track.Thumb>
                <Thumb Style="{StaticResource ChromeScrollThumb}" Height="6" VerticalAlignment="Center"/>
            </Track.Thumb>
        </Track>
    </Grid>
</ControlTemplate>

<Style TargetType="ScrollBar">
    <Setter Property="Background" Value="Transparent"/>
    <Setter Property="Template" Value="{StaticResource ChromeScrollBarVertical}"/>
    <Style.Triggers>
        <Trigger Property="Orientation" Value="Horizontal">
            <Setter Property="Template" Value="{StaticResource ChromeScrollBarHorizontal}"/>
        </Trigger>
    </Style.Triggers>
</Style>

<!-- Custom checkbox: 16px rounded box, hairline border, accent fill + white check when
     checked, accent dash when indeterminate (select-all header), accent border on hover
     (redesign phase 4). -->
<Style TargetType="CheckBox">
    <Setter Property="VerticalContentAlignment" Value="Center"/>
    <Setter Property="Cursor" Value="Hand"/>
    <Setter Property="Template">
        <Setter.Value>
            <ControlTemplate TargetType="CheckBox">
                <Grid Background="Transparent">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <Border x:Name="box" Width="16" Height="16" CornerRadius="4"
                            BorderBrush="$border" BorderThickness="1" Background="$bg"
                            VerticalAlignment="Center" SnapsToDevicePixels="True">
                        <Path x:Name="check" Data="M3,8.5 L6.5,12 L13,4" Stroke="$onPrim" StrokeThickness="2"
                              StrokeStartLineCap="Round" StrokeEndLineCap="Round"
                              Stretch="None" HorizontalAlignment="Center" VerticalAlignment="Center"
                              Visibility="Collapsed"/>
                    </Border>
                    <ContentPresenter Grid.Column="1" Margin="6,0,0,0" VerticalAlignment="Center"
                                      RecognizesAccessKey="True"/>
                </Grid>
                <ControlTemplate.Triggers>
                    <Trigger Property="IsChecked" Value="True">
                        <Setter TargetName="box" Property="Background" Value="$primary"/>
                        <Setter TargetName="box" Property="BorderBrush" Value="$primary"/>
                        <Setter TargetName="check" Property="Visibility" Value="Visible"/>
                    </Trigger>
                    <Trigger Property="IsChecked" Value="{x:Null}">
                        <Setter TargetName="box" Property="Background" Value="$primary"/>
                        <Setter TargetName="box" Property="BorderBrush" Value="$primary"/>
                        <Setter TargetName="check" Property="Visibility" Value="Visible"/>
                        <Setter TargetName="check" Property="Data" Value="M4,8 L12,8"/>
                    </Trigger>
                    <Trigger Property="IsMouseOver" Value="True">
                        <Setter TargetName="box" Property="BorderBrush" Value="$primary"/>
                    </Trigger>
                    <Trigger Property="IsKeyboardFocused" Value="True">
                        <Setter TargetName="box" Property="BorderBrush" Value="$focus"/>
                    </Trigger>
                    <Trigger Property="IsEnabled" Value="False">
                        <Setter Property="Foreground" Value="$textDis"/>
                        <Setter TargetName="box" Property="Background" Value="$surface"/>
                        <Setter TargetName="box" Property="BorderBrush" Value="$surface"/>
                    </Trigger>
                </ControlTemplate.Triggers>
            </ControlTemplate>
        </Setter.Value>
    </Setter>
</Style>

</ResourceDictionary>
"@

    $stringReader = $null
    $xmlReader = $null
    try {
        $stringReader = [System.IO.StringReader]::new($xaml)
        $xmlReader = [System.Xml.XmlReader]::Create($stringReader)
        return [System.Windows.Markup.XamlReader]::Load($xmlReader)
    }
    catch {
        Write-LogMessage "Failed to create chrome style resources (scrollbar/checkbox fall back to native): $($_.Exception.Message)" -Level Warning
        return $null
    }
    finally {
        if ($xmlReader) { $xmlReader.Dispose() }
        if ($stringReader) { $stringReader.Dispose() }
    }

}
