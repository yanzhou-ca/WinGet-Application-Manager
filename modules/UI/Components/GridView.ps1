<#
.SYNOPSIS
    Creates a new GridView configuration for an application ListView.
.DESCRIPTION
    Builds a GridView with checkbox selection column, state badge, category
    indicator, and sortable columns based on the view type (Installed, Search, or Document).
.PARAMETER ListView
    The ListView control to attach the GridView to.
.PARAMETER ViewType
    The type of view: Installed, Search, or Document.
#>
function New-ApplicationGridView {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Controls.ListView]$ListView,
        [Parameter(Mandatory)][string]$ViewType
    )

    $gridView = New-Object System.Windows.Controls.GridView
    $columns = @()

    switch ($ViewType) {
        "Installed" {
            $columns = @(
                @{ H = "Application Name"; B = "Name"; Align = "Left" },
                @{ H = "Package ID"; B = "PackageId"; Align = "Left" },
                @{ H = "State"; B = "State"; Align = "Center" },
                @{ H = "Current"; B = "CurrentVersion"; Align = "Left" },
                @{ H = "Latest"; B = "AvailableVersion"; Align = "Left" },
                @{ H = "Category"; B = "Category"; Align = "Left" },
                @{ H = "Publisher"; B = "Publisher"; Align = "Left" }
            )
        }
        "Search" {
            $columns = @(
                @{ H = "Application Name"; B = "Name"; Align = "Left" },
                @{ H = "Package ID"; B = "PackageId"; Align = "Left" },
                @{ H = "State"; B = "State"; Align = "Center" },
                @{ H = "Version"; B = "AvailableVersion"; Align = "Left" },
                @{ H = "Source"; B = "Source"; Align = "Left" },
                @{ H = "Publisher"; B = "Publisher"; Align = "Left" }
            )
        }
        "Document" {
            $columns = @(
                @{ H = "Application Name"; B = "Name"; Align = "Left" },
                @{ H = "Package ID"; B = "PackageId"; Align = "Left" },
                @{ H = "State"; B = "State"; Align = "Center" },
                @{ H = "Current"; B = "CurrentVersion"; Align = "Left" },
                @{ H = "Latest"; B = "AvailableVersion"; Align = "Left" },
                @{ H = "Category"; B = "Category"; Align = "Left" },
                @{ H = "Publisher"; B = "Publisher"; Align = "Left" }
            )
        }
    }

    $checkboxColumn = New-Object System.Windows.Controls.GridViewColumn -Property @{ Width = 40 }
    $checkboxTemplate = New-Object System.Windows.DataTemplate
    $checkboxFactory = New-Object System.Windows.FrameworkElementFactory([System.Windows.Controls.CheckBox])

    $binding = New-Object System.Windows.Data.Binding "IsSelected"
    $binding.Mode = [System.Windows.Data.BindingMode]::TwoWay
    $checkboxFactory.SetBinding([System.Windows.Controls.CheckBox]::IsCheckedProperty, $binding)
    $checkboxFactory.SetValue([System.Windows.FrameworkElement]::HorizontalAlignmentProperty, [System.Windows.HorizontalAlignment]::Center)

    $checkboxFactory.AddHandler(
        [System.Windows.Controls.CheckBox]::ClickEvent,
        [System.Windows.RoutedEventHandler] {
            Update-ListViewSelectAllHeaderState -ListView $ListView
            Update-UIElement -Element "Selection"
            Update-UIElement -Element "InstallButton"
        }
    )
    $checkboxTemplate.VisualTree = $checkboxFactory
    $checkboxColumn.CellTemplate = $checkboxTemplate

    $headerCheckbox = New-Object System.Windows.Controls.CheckBox -Property @{
        ToolTip = "Select/Deselect All"; HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
        IsThreeState = $true
    }
    Set-ControlAccessibility -Control $headerCheckbox -Name "Select all rows"

    $headerCheckbox.Tag = $ListView
    $headerCheckbox.Add_PreviewMouseLeftButtonDown({
            $targetListView = $this.Tag
            if (-not $targetListView -or -not $targetListView.ItemsSource) {
                return
            }

            $_.Handled = $true
            $targetState = -not ($this.IsChecked -eq $true)
            Set-ListViewCheckboxSelection -ListView $targetListView -IsSelected $targetState
        })
    $headerCheckbox.Add_PreviewKeyDown({
            if ($_.Key -eq "Space" -or $_.Key -eq "Return") {
                $targetListView = $this.Tag
                if (-not $targetListView -or -not $targetListView.ItemsSource) {
                    return
                }

                $_.Handled = $true
                $targetState = -not ($this.IsChecked -eq $true)
                Set-ListViewCheckboxSelection -ListView $targetListView -IsSelected $targetState
            }
        })
    $checkboxColumn.Header = $headerCheckbox
    $gridView.Columns.Add($checkboxColumn) | Out-Null

    # State badge DataTemplate -- uses XAML with DataTriggers for per-state coloring.
    # All colors and the font-size come from AppConfiguration design tokens so the badge
    # stays in sync if the palette is ever updated.
    $colors = [AppConfiguration]::GetEffectiveColors()
    $typo = [AppConfiguration]::Typography
    $stateBadgeXaml = @"
<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
    <!-- Quiet badge: tinted text only, no pill background (redesign phase 2). -->
    <Border Padding="4,2" CornerRadius="4" Margin="4,2" HorizontalAlignment="Left" ToolTip="Package state" Background="Transparent">
        <TextBlock Text="{Binding StateLabel}" FontSize="$($typo.SmallCaption)" FontWeight="$([AppConfiguration]::Weights.SemiBold)">
            <TextBlock.Style>
                <Style TargetType="TextBlock">
                    <Setter Property="Foreground" Value="$($colors.TextSecondary)"/>
                    <Style.Triggers>
                        <DataTrigger Binding="{Binding StateLabel}" Value="Installed">
                            <Setter Property="Foreground" Value="$($colors.SuccessText)"/>
                        </DataTrigger>
                        <DataTrigger Binding="{Binding StateLabel}" Value="Update Available">
                            <Setter Property="Foreground" Value="$($colors.WarningText)"/>
                        </DataTrigger>
                    </Style.Triggers>
                </Style>
            </TextBlock.Style>
        </TextBlock>
    </Border>
</DataTemplate>
"@
    $stateBadgeTemplate = $null
    $stateSr = [System.IO.StringReader]::new($stateBadgeXaml)
    $stateXr = [System.Xml.XmlReader]::Create($stateSr)
    try { $stateBadgeTemplate = [System.Windows.Markup.XamlReader]::Load($stateXr) }
    catch { Write-Debug "State badge template load failed: $($_.Exception.Message)" }
    finally { $stateXr.Dispose(); $stateSr.Dispose() }

    # Category dot-badge DataTemplate -- a small colored dot + label, colored per category from CategoryStyles.
    # Uses DataTriggers so color lookup stays synchronized with the design token palette.
    $catStyles = [AppConfiguration]::CategoryStyles
    $catTriggerXaml = ($catStyles.Keys | ForEach-Object {
        $n = [System.Security.SecurityElement]::Escape($_)
        $c = [System.Security.SecurityElement]::Escape($catStyles[$_].Color)
        "<DataTrigger Binding=""{Binding Category}"" Value=""$n""><Setter Property=""Fill"" Value=""$c""/></DataTrigger>"
    }) -join "`n                        "
    $categoryBadgeXaml = @"
<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
    <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="4,2">
        <Ellipse Width="10" Height="10" Margin="0,0,6,0" VerticalAlignment="Center">
            <Ellipse.Style>
                <Style TargetType="Ellipse">
                    <Setter Property="Fill" Value="$($catStyles['Default'].Color)"/>
                    <Style.Triggers>
                        $catTriggerXaml
                    </Style.Triggers>
                </Style>
            </Ellipse.Style>
        </Ellipse>
        <TextBlock Text="{Binding Category}" FontSize="$($typo.Caption)"
                   VerticalAlignment="Center" TextTrimming="CharacterEllipsis"
                   ToolTip="{Binding CategoryTooltip}"/>
    </StackPanel>
</DataTemplate>
"@
    $categoryBadgeTemplate = $null
    $catSr = [System.IO.StringReader]::new($categoryBadgeXaml)
    $catXr = [System.Xml.XmlReader]::Create($catSr)
    try { $categoryBadgeTemplate = [System.Windows.Markup.XamlReader]::Load($catXr) }
    catch { Write-Debug "Category badge template load failed: $($_.Exception.Message)" }
    finally { $catXr.Dispose(); $catSr.Dispose() }

    # Target-version cell: amber + semibold when an update exists, neutral mono otherwise.
    # This carries the update signal now that rows stay unpainted (redesign phase 2).
    $availVersionXaml = @"
<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
              xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
    <TextBlock Text="{Binding AvailableVersion}" ToolTip="{Binding AvailableVersion}"
               FontFamily="Cascadia Mono, Consolas, Segoe UI"
               TextTrimming="CharacterEllipsis" Margin="4,2" VerticalAlignment="Center">
        <TextBlock.Style>
            <Style TargetType="TextBlock">
                <Setter Property="Foreground" Value="$($colors.TextSecondary)"/>
                <Style.Triggers>
                    <DataTrigger Binding="{Binding HasUpdate}" Value="True">
                        <Setter Property="Foreground" Value="$($colors.WarningText)"/>
                        <Setter Property="FontWeight" Value="$([AppConfiguration]::Weights.SemiBold)"/>
                    </DataTrigger>
                </Style.Triggers>
            </Style>
        </TextBlock.Style>
    </TextBlock>
</DataTemplate>
"@
    $availVersionTemplate = $null
    $availSr = [System.IO.StringReader]::new($availVersionXaml)
    $availXr = [System.Xml.XmlReader]::Create($availSr)
    try { $availVersionTemplate = [System.Windows.Markup.XamlReader]::Load($availXr) }
    catch { Write-Debug "Target-version template load failed: $($_.Exception.Message)" }
    finally { $availXr.Dispose(); $availSr.Dispose() }

    # Explicit column widths. Name (the primary scan target) gets the most room. NOTE: WPF GridView
    # has no star-sizing, so these are fixed px; Name is widened to reduce truncation of long app
    # names (audit #14). True fluid columns would require migrating to DataGrid.
    $columnWidths = @{
        'Name'             = 220
        'PackageId'        = 160
        'CurrentVersion'   = 100
        'AvailableVersion' = 100
        'State'            = 112
        'Category'         = 110
        'Publisher'        = 100
        'Source'           = 84
    }

    foreach ($col in $columns) {
        $column = New-Object System.Windows.Controls.GridViewColumn

        if ($col.B -eq 'State' -and $stateBadgeTemplate) {
            $column.CellTemplate = $stateBadgeTemplate
        }
        elseif ($col.B -eq 'Category' -and $categoryBadgeTemplate) {
            $column.CellTemplate = $categoryBadgeTemplate
        }
        elseif ($col.B -eq 'AvailableVersion' -and $ViewType -ne 'Search' -and $availVersionTemplate) {
            $column.CellTemplate = $availVersionTemplate
        }
        else {
            $cellTemplate = New-Object System.Windows.DataTemplate
            $textBlockFactory = New-Object System.Windows.FrameworkElementFactory([System.Windows.Controls.TextBlock])

            if ($col.B -eq 'State') {
                # Fallback plain-text path when XAML template failed to load
                $stateBinding = New-Object System.Windows.Data.Binding "StateLabel"
                $textBlockFactory.SetBinding([System.Windows.Controls.TextBlock]::TextProperty, $stateBinding)
                $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::ToolTipProperty, "Package state")
            }
            else {
                $textBinding = New-Object System.Windows.Data.Binding $col.B
                $textBlockFactory.SetBinding([System.Windows.Controls.TextBlock]::TextProperty, $textBinding)
            }

            if ($col.B -eq 'Category') {
                $tooltipBinding = New-Object System.Windows.Data.Binding "CategoryTooltip"
                $textBlockFactory.SetBinding([System.Windows.Controls.TextBlock]::ToolTipProperty, $tooltipBinding)
                $textBlockFactory.SetBinding([System.Windows.Automation.AutomationProperties]::NameProperty, $tooltipBinding)
            }
            elseif ($col.B -ne 'State') {
                $ttBinding = New-Object System.Windows.Data.Binding $col.B
                $textBlockFactory.SetBinding([System.Windows.Controls.TextBlock]::ToolTipProperty, $ttBinding)
            }

            $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::TextTrimmingProperty, [System.Windows.TextTrimming]::CharacterEllipsis)
            $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::MarginProperty, (New-Object System.Windows.Thickness 4, 2, 4, 2))

            $cellColors = [AppConfiguration]::GetEffectiveColors()
            if (-not $Script:State.GUI.BrushConverter) {
                $Script:State.GUI.BrushConverter = [System.Windows.Media.BrushConverter]::new()
            }
            $cellBrushConverter = $Script:State.GUI.BrushConverter

            if ($col.B -eq 'Name') {
                $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::FontWeightProperty, [System.Windows.FontWeights]::SemiBold)
                $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::ForegroundProperty, $cellBrushConverter.ConvertFromString($cellColors.TextPrimary))
            }
            elseif ($col.B -in @('CurrentVersion', 'AvailableVersion')) {
                $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::ForegroundProperty, $cellBrushConverter.ConvertFromString($cellColors.TextSecondary))
                $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::FontFamilyProperty, [System.Windows.Media.FontFamily]::new('Cascadia Mono, Consolas, Segoe UI'))
            }
            elseif ($col.B -eq 'Publisher') {
                $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::ForegroundProperty, $cellBrushConverter.ConvertFromString($cellColors.TextSecondary))
            }
            elseif ($col.B -eq 'PackageId') {
                $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::ForegroundProperty, $cellBrushConverter.ConvertFromString($cellColors.TextDisabled))
                $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::FontSizeProperty, [double][AppConfiguration]::Typography.SmallCaption)
                $textBlockFactory.SetValue([System.Windows.Controls.TextBlock]::FontFamilyProperty, [System.Windows.Media.FontFamily]::new('Cascadia Mono, Consolas, Segoe UI'))
            }

            $cellTemplate.VisualTree = $textBlockFactory
            $column.CellTemplate = $cellTemplate
        }

        $headerAlign = if ($col.Align -eq 'Center') { 'Center' } else { 'Left' }
        $headerButton = New-Object System.Windows.Controls.Button -Property @{
            Content = $col.H.ToUpperInvariant(); FontWeight = [AppConfiguration]::Weights.SemiBold
            FontSize = [AppConfiguration]::Typography.SmallCaption
            HorizontalContentAlignment = $headerAlign
            BorderThickness = "2"
            BorderBrush = "Transparent"
            Background = "Transparent"; Padding = "$([AppConfiguration]::Spacing.XS),3"
            Tag = @{ Property = $col.B; ListView = $ListView; Header = $col.H }
        }
        $headerButton.SetValue([System.Windows.Controls.TextBlock]::FontFamilyProperty, [System.Windows.Media.FontFamily]::new('Segoe UI Variable, Segoe UI'))
        $headerButton.Add_MouseEnter({
                if (-not $Script:State.GUI.BrushConverter) {
                    $Script:State.GUI.BrushConverter = [System.Windows.Media.BrushConverter]::new()
                }
                $colors = [AppConfiguration]::GetEffectiveColors()
                $this.Background = $Script:State.GUI.BrushConverter.ConvertFromString($colors.Surface)
            })
        $headerButton.Add_MouseLeave({
                $this.Background = [System.Windows.Media.Brushes]::Transparent
            })
        $headerButton.Add_GotKeyboardFocus({
                if (-not $Script:State.GUI.BrushConverter) {
                    $Script:State.GUI.BrushConverter = [System.Windows.Media.BrushConverter]::new()
                }
                $colors = [AppConfiguration]::GetEffectiveColors()
                $this.BorderBrush = $Script:State.GUI.BrushConverter.ConvertFromString($colors.FocusIndicator)
                $this.Background = $Script:State.GUI.BrushConverter.ConvertFromString($colors.Surface)
            })
        $headerButton.Add_LostKeyboardFocus({
                $this.BorderBrush = [System.Windows.Media.Brushes]::Transparent
                $this.Background = [System.Windows.Media.Brushes]::Transparent
            })

        $headerButton.Add_Click({
                $tagData = $this.Tag
                if ($tagData -and $tagData.ListView -and $tagData.Property -and $tagData.Property -ne 'State') {
                    Invoke-ListViewSort -ListView $tagData.ListView -SortByProperty $tagData.Property
                }
            })
        Set-ControlAccessibility -Control $headerButton -Name ("Sort by " + $col.H)

        $column.Header = $headerButton

        $colWidth = $columnWidths[$col.B]
        if ($colWidth) {
            $column.Width = [double]$colWidth
        } else {
            $column.Width = [Double]::NaN
        }

        $gridView.Columns.Add($column) | Out-Null
    }

    $gridView.AllowsColumnReorder = $true
    return $gridView

}
