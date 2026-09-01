<#
.SYNOPSIS
    Gets the absolute modules root path for background jobs.
.DESCRIPTION
    Kept in this aggregator on purpose. $PSScriptRoot binds to the directory of the file
    that DEFINES a function, so this resolver only computes modules/ correctly while it
    lives in modules/UI/. Moving it into modules/UI/Handlers/ would make it resolve to
    modules/UI/ and silently break every background job. It also caches into
    $script:ModuleRootAbsolute, the same variable winget-gui-manager.ps1 sets, so a wrong
    value here poisons the refresh job, the search job, and the bulk runspace at once.
#>
function Get-BackgroundModuleRootAbsolute {
    [CmdletBinding()]
    [OutputType([System.String])]
    param()

    if (-not [string]::IsNullOrWhiteSpace($script:ModuleRootAbsolute) -and (Test-Path -LiteralPath $script:ModuleRootAbsolute)) {
        return $script:ModuleRootAbsolute
    }

    $resolved = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..') -ErrorAction Stop
    $script:ModuleRootAbsolute = $resolved.Path.TrimEnd('\')
    return $script:ModuleRootAbsolute
}

$handlerSubmoduleRoot = Join-Path $PSScriptRoot "Handlers"
$handlerSubmodules = @(
    "BackgroundRefresh.ps1",
    "EventWiring.ps1",
    "Search.ps1",
    "ContextMenu.ps1",
    "BulkOperations.ps1",
    "ToolsWindow.ps1",
    "CacheDialog.ps1",
    "ExportDialog.ps1",
    "DetailsDialog.ps1",
    "InfoDialogs.ps1"
)

foreach ($handlerSubmodule in $handlerSubmodules) {
    $handlerSubmodulePath = Join-Path $handlerSubmoduleRoot $handlerSubmodule
    if (-not (Test-Path -LiteralPath $handlerSubmodulePath)) {
        throw "Required UI handler submodule missing: $handlerSubmodulePath"
    }

    . $handlerSubmodulePath
}

#endregion 13 Event Handlers and User Interaction
