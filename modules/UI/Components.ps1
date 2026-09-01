$componentSubmoduleRoot = Join-Path $PSScriptRoot "Components"
$componentSubmodules = @(
    "Styles.ps1",
    "Window.ps1",
    "Tabs.ps1",
    "GridView.ps1"
)

foreach ($componentSubmodule in $componentSubmodules) {
    $componentSubmodulePath = Join-Path $componentSubmoduleRoot $componentSubmodule
    if (-not (Test-Path $componentSubmodulePath)) {
        throw "Required UI component submodule missing: $componentSubmodulePath"
    }

    . $componentSubmodulePath
}

#endregion 12 GUI Creation and UI Factories
