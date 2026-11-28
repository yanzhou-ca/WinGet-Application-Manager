<#
.SYNOPSIS
    Merges discovered applications with update candidates into the application database.
.DESCRIPTION
    Reconciles applications from discovery with update availability information,
    updates document applications, and atomically applies all changes to state.
.PARAMETER DiscoveredApps
    Array of installed applications discovered on the system.
.PARAMETER UpdateCandidates
    Dictionary of packages with available updates keyed by package ID.
#>
<#
.SYNOPSIS
    Projects a Get-AvailableUpdates hashtable (PackageId -> version) onto the matching
    ApplicationInfo objects in the application database. Returns an array (possibly empty).
.DESCRIPTION
    Get-AvailableUpdates returns a hashtable; piping it with `$updates | ForEach-Object` sends
    the whole hashtable as one pipeline item, so "Upgrade All" always selected nothing (A-C4).
    Iterate the keys instead.
#>
function Get-UpgradeTargetApps {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param(
        [Parameter(Mandatory)][hashtable]$Updates,
        [Parameter(Mandatory)][hashtable]$AllApplications
    )
    $apps = [System.Collections.Generic.List[object]]::new()
    foreach ($pkgId in $Updates.Keys) {
        if ($AllApplications.ContainsKey($pkgId)) {
            [void]$apps.Add($AllApplications[$pkgId])
        }
    }
    # Callers wrap in @(); return the elements (no unary-comma wrapper, which would make the
    # empty case surface as a 1-element array containing an empty array).
    return $apps.ToArray()
}

function Set-ApplicationObjectProperty {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Application,
        [Parameter(Mandatory)][string]$PropertyName,
        [AllowNull()]$Value
    )

    if ($Application.PSObject.Properties[$PropertyName]) {
        $Application.$PropertyName = $Value
        return
    }

    $Application | Add-Member -MemberType NoteProperty -Name $PropertyName -Value $Value -Force
}

function Update-ApplicationObjectComputedProperties {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Application)

    if ($Application.PSObject.Methods['UpdateComputedProperties']) {
        $Application.UpdateComputedProperties()
        return
    }

    $hasUpdate = $false
    if ($Application.PSObject.Properties['HasUpdate']) {
        $hasUpdate = [bool]$Application.HasUpdate
    }

    $isInstalled = $false
    if ($Application.PSObject.Properties['IsInstalled']) {
        $isInstalled = [bool]$Application.IsInstalled
    }

    $stateLabel = 'Available'
    if ($hasUpdate) {
        $stateLabel = 'Update Available'
    }
    elseif ($isInstalled) {
        $stateLabel = 'Installed'
    }

    Set-ApplicationObjectProperty -Application $Application -PropertyName 'StateLabel' -Value $stateLabel
}

function ConvertTo-DatabaseApplicationInfo {
    [CmdletBinding()]
    [OutputType([ApplicationInfo])]
    param([AllowNull()]$Application)

    if (-not $Application) {
        return $null
    }

    if ($Application.GetType().Name -eq 'ApplicationInfo') {
        return $Application
    }

    $packageId = [string]$Application.PackageId
    if ([string]::IsNullOrWhiteSpace($packageId)) {
        return $null
    }
    $packageId = $packageId.Trim()

    $name = [string]$Application.Name
    if ([string]::IsNullOrWhiteSpace($name)) {
        $name = $packageId
    }

    $appInfo = [ApplicationInfo]::new($name.Trim(), $packageId)
    foreach ($propertyName in @('Category', 'Priority', 'CurrentVersion', 'AvailableVersion', 'DesiredVersion', 'Publisher', 'Source')) {
        if ($Application.PSObject.Properties[$propertyName] -and $null -ne $Application.$propertyName) {
            $appInfo.$propertyName = [string]$Application.$propertyName
        }
    }

    foreach ($propertyName in @('HasUpdate', 'IsInstalled', 'IsInMyList', 'IsSelected')) {
        if ($Application.PSObject.Properties[$propertyName] -and $null -ne $Application.$propertyName) {
            if ($Application.$propertyName -is [bool]) {
                $appInfo.$propertyName = $Application.$propertyName
                continue
            }

            $parsedValue = $false
            if ([bool]::TryParse([string]$Application.$propertyName, [ref]$parsedValue)) {
                $appInfo.$propertyName = $parsedValue
            }
        }
    }

    $appInfo.UpdateComputedProperties()
    return $appInfo
}

function Merge-ApplicationDatabaseResults {
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyCollection()][array]$DiscoveredApps,
        $UpdateCandidates,
        [bool]$DiscoverySucceeded = $true
    )
    if (-not $DiscoveredApps) { $DiscoveredApps = @() }
    $updateQuerySucceeded = $null -ne $UpdateCandidates
    if (-not $UpdateCandidates) { $UpdateCandidates = @{} }
    $previousApplications = $Script:State.AllApplications
    $newDatabase = @{}
    if (-not $DiscoverySucceeded) {
        # Discovery FAILED (winget error/timeout), which is different from a genuinely empty list.
        # Seed from the current database so installed apps and their flags survive -- a failed
        # refresh must not wipe the installed-app database (I3).
        foreach ($existing in @($Script:State.AllApplications.Values)) {
            if ($existing -and -not [string]::IsNullOrWhiteSpace($existing.PackageId)) {
                $newDatabase[$existing.PackageId] = $existing
            }
        }
    }
    foreach ($rawApp in $DiscoveredApps) {
        $app = ConvertTo-DatabaseApplicationInfo -Application $rawApp
        if (-not $app -or [string]::IsNullOrWhiteSpace($app.PackageId)) { continue }
        # The update query failed: keep the last known update flags instead of reporting "no update".
        if (-not $updateQuerySucceeded -and $previousApplications -is [System.Collections.IDictionary] -and
            $previousApplications.Contains($app.PackageId)) {
            $previous = $previousApplications[$app.PackageId]
            Set-ApplicationObjectProperty -Application $app -PropertyName 'HasUpdate' -Value $previous.HasUpdate
            Set-ApplicationObjectProperty -Application $app -PropertyName 'AvailableVersion' -Value $previous.AvailableVersion
            Update-ApplicationObjectComputedProperties -Application $app
        }
        if ($UpdateCandidates.ContainsKey($app.PackageId)) {
            Set-ApplicationObjectProperty -Application $app -PropertyName 'HasUpdate' -Value $true
            Set-ApplicationObjectProperty -Application $app -PropertyName 'AvailableVersion' -Value $UpdateCandidates[$app.PackageId]
            Update-ApplicationObjectComputedProperties -Application $app
        }
        if ($newDatabase.ContainsKey($app.PackageId)) {
            $existing = $newDatabase[$app.PackageId]
            if ($app.Source -eq 'winget' -and $existing.Source -ne 'winget') {
                $newDatabase[$app.PackageId] = $app
            }
            elseif ($app.HasUpdate -and -not $existing.HasUpdate) {
                $newDatabase[$app.PackageId] = $app
            }
        }
        else {
            $newDatabase[$app.PackageId] = $app
        }
    }
    foreach ($doc in $Script:State.OpenDocuments) {
        if ($doc.Applications) {
            foreach ($listApp in $doc.Applications.Values) {
                if ($newDatabase.ContainsKey($listApp.PackageId)) {
                    $installedApp = $newDatabase[$listApp.PackageId]
                    Set-ApplicationObjectProperty -Application $installedApp -PropertyName 'IsInMyList' -Value $true
                    # Only mark the list app installed when the MATCHED entry is itself installed.
                    # Entries added by an earlier document are present here with IsInstalled=$false,
                    # so keying off mere presence falsely flagged a second document's copy as
                    # installed and copied a not-installed version string (I4).
                    if ($installedApp.IsInstalled) {
                        Set-ApplicationObjectProperty -Application $listApp -PropertyName 'IsInstalled' -Value $true
                        Set-ApplicationObjectProperty -Application $listApp -PropertyName 'CurrentVersion' -Value $installedApp.CurrentVersion
                        Set-ApplicationObjectProperty -Application $listApp -PropertyName 'HasUpdate' -Value $installedApp.HasUpdate
                        Set-ApplicationObjectProperty -Application $listApp -PropertyName 'AvailableVersion' -Value $installedApp.AvailableVersion
                    }
                    else {
                        Set-ApplicationObjectProperty -Application $listApp -PropertyName 'IsInstalled' -Value $false
                    }
                    Update-ApplicationObjectComputedProperties -Application $listApp
                }
                else {
                    Set-ApplicationObjectProperty -Application $listApp -PropertyName 'IsInMyList' -Value $true
                    Set-ApplicationObjectProperty -Application $listApp -PropertyName 'IsInstalled' -Value $false
                    Update-ApplicationObjectComputedProperties -Application $listApp
                    $newDatabase[$listApp.PackageId] = $listApp
                }
            }
        }
    }
    $state = $Script:State
    $state.AppDataLock.EnterWriteLock()
    try {
        $state.AllApplications = $newDatabase
        $state.LastRefreshTime = [datetime]::UtcNow
        $state.DataVersion = $state.DataVersion + 1
        $state._FilterCacheKey = $null
        $state._FilterCacheResult = $null
    }
    finally {
        $state.AppDataLock.ExitWriteLock()
    }

    Update-CachedApplicationStats
    if (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue) {
        Register-StateDirty -Domain "Applications"
    }
}

<#
.SYNOPSIS
    Refreshes the application database by discovering installed apps and checking for updates.
.DESCRIPTION
    Retrieves the list of installed applications, queries for available updates,
    and merges the results into the central application database.
#>
function Sync-ApplicationDatabase {
    [CmdletBinding()]
    param()

    Write-LogMessage "Refreshing application database..." -Level Info

    $discoveredApps = @()
    $discoverySucceeded = $true
    if ($Script:State.ShowDiscoveredApps) {
        $discoveredApps = Get-InstalledApplication
        if ($null -eq $discoveredApps) {
            # Discovery failed (not a genuinely empty machine); keep the existing list (I3).
            Write-LogMessage "Installed-app discovery failed; keeping the last known application list." -Level Warning
            $discoverySucceeded = $false
            $discoveredApps = @()
        }
    }

    $updateCandidates = $null
    if ($Script:State._CachedUpdateCandidates -and $Script:State._CachedUpdateCandidates.Timestamp -gt (Get-Date).AddMinutes(-5)) {
        Write-Debug "Using cached update candidates from Get-InstalledApplication"
        $updateCandidates = $Script:State._CachedUpdateCandidates.Data
    } else {
        $updateCandidates = Get-AvailableUpdates
    }

    Write-LogMessage "Synchronizing application data..." -Level Info
    Merge-ApplicationDatabaseResults -DiscoveredApps $discoveredApps -UpdateCandidates $updateCandidates -DiscoverySucceeded:$discoverySucceeded
    Write-LogMessage "Application database updated successfully." -Level Success
}

<#
.SYNOPSIS
    Updates the application database with progress UI integration.
.DESCRIPTION
    Wraps Sync-ApplicationDatabase with progress indicator display
    and UI element updates for a better user experience.
#>
function Update-ApplicationDatabase {
    [CmdletBinding()]
    param()

    if (Get-Command -Name Show-Progress -ErrorAction SilentlyContinue) {
        Show-Progress
    }

    try {
        Sync-ApplicationDatabase
    }
    catch {
        Write-LogMessage "Error updating application database: $($_.Exception.Message)" -Level Error
    }
    finally {
        if (Get-Command -Name Update-UIElement -ErrorAction SilentlyContinue) {
            Update-UIElement -Element "All"
        }
        if (Get-Command -Name Hide-Progress -ErrorAction SilentlyContinue) {
            Hide-Progress
        }
    }
}

Set-Alias -Name Refresh-ApplicationDatabase -Value Sync-ApplicationDatabase -Scope Script

<#
.SYNOPSIS
    Returns applications filtered by the current filter criteria.
.DESCRIPTION
    Uses the CurrentFilter state to return a filtered subset of applications
    with caching for performance optimization.
#>
function Get-FilteredApplications {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param()

    try {
        $allApps = @($Script:State.AllApplications.Values)

        # FIX: Always coerce CurrentFilter to a plain string for reliable switch comparison.
        # The background refresh runs in a separate runspace and deserialized state
        # can sometimes produce wrapper types that fail exact-match string comparison.
        $filter = [string]$Script:State.CurrentFilter
        Write-Debug "Get-FilteredApplications: filter='$filter' apps=$($allApps.Count)"

        if ($allApps.Count -eq 0) {
            Write-Debug "Get-FilteredApplications: no apps in AllApplications"
            return @()
        }

        $filterSignatureParts = [System.Collections.Generic.List[string]]::new()
        foreach ($app in @($allApps | Sort-Object PackageId)) {
            [void]$filterSignatureParts.Add(('{0}:{1}:{2}:{3}:{4}' -f $app.PackageId, [bool]$app.IsInMyList, [bool]$app.IsInstalled, [bool]$app.HasUpdate, $app.Source))
        }
        $filterStateSignature = ($filterSignatureParts -join '|').GetHashCode()

        # Use cached results if filter and relevant app state haven't changed
        $cacheKey = "$filter`_$($allApps.Count)_$($Script:State.DataVersion)_$filterStateSignature"
        if ($Script:State._FilterCacheKey -eq $cacheKey -and $null -ne $Script:State._FilterCacheResult) {
            return $Script:State._FilterCacheResult
        }

        $result = switch ($filter) {
            "All Applications"  { @($allApps) }
            "My List"           { @($allApps | Where-Object { $_.IsInMyList }) }
            "Installed"         { @($allApps | Where-Object { $_.IsInstalled }) }
            "Updates Available" { @($allApps | Where-Object { $_.HasUpdate }) }
            "WinGet Catalog"    { @($allApps | Where-Object { $_.Source -eq 'winget' }) }
            "Microsoft Store"   { @($allApps | Where-Object { $_.Source -eq 'msstore' }) }
            default {
                Write-Debug "Get-FilteredApplications: unknown filter '$filter', returning all $($allApps.Count) apps"
                @($allApps)
            }
        }

        $Script:State._FilterCacheKey = $cacheKey
        $Script:State._FilterCacheResult = $result
        return $result
    }
    catch {
        Write-LogMessage "Error filtering applications: $($_.Exception.Message)" -Level Error
        return @()
    }
}

<#
.SYNOPSIS
    Updates the cached application statistics in state.
.DESCRIPTION
    Computes counts for total applications, installed, updates available,
    in my list, WinGet catalog, and Microsoft Store sources.
#>
function Update-CachedApplicationStats {
    [CmdletBinding()]
    param()

    try {
        $allApps = @($Script:State.AllApplications.Values)
        $Script:State.CachedStats = @{
            Total     = $allApps.Count
            MyList    = @($allApps | Where-Object { $_.IsInMyList }).Count
            Installed = @($allApps | Where-Object { $_.IsInstalled }).Count
            Updates   = @($allApps | Where-Object { $_.HasUpdate }).Count
            WinGet    = @($allApps | Where-Object { $_.Source -eq 'winget' }).Count
            MsStore   = @($allApps | Where-Object { $_.Source -eq 'msstore' }).Count
        }
    }
    catch {
        Write-Debug "Failed to refresh cached statistics: $($_.Exception.Message)"
    }
}

#endregion 9 Application Database Management
