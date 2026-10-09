Describe 'Row checkbox in the application grid' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        $script:tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-grid-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:tmp)
    }
    AfterAll { if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) } }

    # Characterization test (an audit suspicion that the handler lost its $ListView after the builder
    # returned was investigated and did NOT reproduce in a real, laid-out ListView -- PowerShell keeps
    # the defining scope alive for delegates). It pins the behaviour so a future refactor cannot break it.
    It 'refreshes the select-all header of the ListView the row belongs to, and the selection/install buttons' {
        # WPF controls need an STA thread, so this runs in its own host: powershell.exe is MTA by default.
        $modules = @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1', 'UI/Components/GridView.ps1') |
            ForEach-Object { "'" + (Join-Path (Get-AppModuleRoot) $_) + "'" }
        $child = @"
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
foreach (`$m in @($($modules -join ','))) { . `$m }

# Collaborators the handler calls; replaced by recorders so the test sees exactly what the handler passed.
function Set-ControlAccessibility { param(`$Control, `$Name) }
function Update-ListViewSelectAllHeaderState { param(`$ListView) `$global:headerListView = `$ListView }
function Update-UIElement { param([string]`$Element, `$ListView, `$Apps) `$global:elementUpdates += @(`$Element) }
`$global:elementUpdates = @()
`$global:headerListView = `$null

# Build the grid inside a function that returns, exactly like the application does.
function Build-Grid { param(`$lv) return (New-ApplicationGridView -ListView `$lv -ViewType 'Installed') }
`$listView = New-Object System.Windows.Controls.ListView
`$listView.View = (Build-Grid `$listView)
`$items = New-Object 'System.Collections.Generic.List[object]'
`$items.Add([ApplicationInfo]::new('Git', 'Git.Git'))
`$listView.ItemsSource = `$items

# Realize the rows (template handlers are only attached to elements of a real visual tree).
`$listView.Measure((New-Object System.Windows.Size(900, 600)))
`$listView.Arrange((New-Object System.Windows.Rect(0, 0, 900, 600)))
`$listView.UpdateLayout()

function Find-Visual {
    param(`$Root, [type]`$Type)
    `$count = [System.Windows.Media.VisualTreeHelper]::GetChildrenCount(`$Root)
    for (`$i = 0; `$i -lt `$count; `$i++) {
        `$child = [System.Windows.Media.VisualTreeHelper]::GetChild(`$Root, `$i)
        if (`$Type.IsInstanceOfType(`$child)) { `$child }
        Find-Visual -Root `$child -Type `$Type
    }
}
`$rowBox = @(Find-Visual -Root `$listView -Type ([System.Windows.Controls.CheckBox])) | Where-Object { `$_.DataContext -is [ApplicationInfo] } | Select-Object -First 1
if (-not `$rowBox) { 'ROW=missing'; exit 0 }
`$rowBox.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, `$rowBox)))

if ([object]::ReferenceEquals(`$global:headerListView, `$listView)) { 'HEADER=same-listview' } elseif (`$null -eq `$global:headerListView) { 'HEADER=null' } else { 'HEADER=other' }
'UPDATES=' + (`$global:elementUpdates -join ',')
"@
        $file = Join-Path $script:tmp 'grid-child.ps1'
        [System.IO.File]::WriteAllText($file, $child)
        $exe = (Get-Process -Id $PID).Path
        $output = & $exe -NoProfile -STA -ExecutionPolicy Bypass -File $file 2>&1 | Out-String

        $output | Should -Not -Match 'ROW=missing'
        $output | Should -Match 'HEADER=same-listview'
        $output | Should -Match 'UPDATES=Selection,InstallButton'
    }
}
