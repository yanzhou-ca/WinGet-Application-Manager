#region State Management Initialization
# This file initializes the application state using the new strongly-typed state management system

# Import the state management classes
. $PSScriptRoot\StateManagement.ps1

# Create and initialize the global state instance
$Script:State = Get-ApplicationState

# Backward compatibility adapter
<#
.SYNOPSIS
    Gets the global application state singleton.
.DESCRIPTION
    Returns the current ApplicationState instance for the session.
#>
function Get-GlobalState {
    [CmdletBinding()]
    param()

    return $Script:State
}

<#
.SYNOPSIS
    Migrates legacy state hashtable to new ApplicationState format.
.DESCRIPTION
    Copies applications, configuration, GUI state, operations, and search results from legacy hashtable.
.PARAMETER LegacyState
    The legacy state hashtable to migrate.
#>
function Update-StateFromLegacy {
    [CmdletBinding()]
    param(
        [hashtable]$LegacyState
    )

    if (-not $LegacyState) {
        return
    }

    $state = Get-ApplicationState

    # Migrate application data
    if ($LegacyState.AllApplications) {
        foreach ($app in $LegacyState.AllApplications.Values) {
            $state.AddApplication($app)
        }
    }

    # Migrate configuration
    if ($LegacyState.CategoryMappings) {
        $state.CategoryMappings = $LegacyState.CategoryMappings
    }

    if ($LegacyState.SettingsFilePath) {
        $state.SettingsFilePath = $LegacyState.SettingsFilePath
    }

    if ($LegacyState.DeploymentPolicy) {
        $state.DeploymentPolicy = $LegacyState.DeploymentPolicy
    }

    # Migrate UI state
    if ($LegacyState.GUI) {
        foreach ($guiKey in $LegacyState.GUI.Keys) {
            $state.GUI[$guiKey] = $LegacyState.GUI[$guiKey]
        }
    }

    # Migrate operations state
    if ($LegacyState.CurrentOperation) {
        $state.CurrentOperation = $LegacyState.CurrentOperation
    }

    if ($LegacyState.LastBulkFailedApplications) {
        $state.LastBulkFailedApplications = [System.Collections.Generic.List[object]]$LegacyState.LastBulkFailedApplications
    }

    # Migrate search state
    if ($LegacyState.SearchResults) {
        foreach ($app in $LegacyState.SearchResults.Values) {
            $state.SearchResults[$app.PackageId] = $app
        }
    }
}

#endregion 4 Application State Management
