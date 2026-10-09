#region StateStore -- unified state persistence backed by ApplicationState
# PinRegistry and DeploymentHistory now live on $Script:State (ApplicationState).
# StateStore functions operate on $Script:State properties exclusively.

$Script:StateDirtyFlags = @{
    Applications     = $false
    PinRegistry      = $false
    DeploymentHistory = $false
    OpenDocuments    = $false
}

$Script:StateSaveTimer = $null
$Script:StateSaveDebounceMs = 5000
$Script:StateStoreSchemaVersion = 2

$stateMutexIdentity = try {
    ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
}
catch {
    [Environment]::UserName
}
$stateMutexIdentity = $stateMutexIdentity -replace '[^A-Za-z0-9_.-]', '_'
$stateMutexSessionId = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
$Script:StateSaveMutex = [System.Threading.Mutex]::new($false, "Local\WinGetAppManager_${stateMutexIdentity}_${stateMutexSessionId}_StateSave")
$Script:StateSaveScheduler = $null

<#
.SYNOPSIS
    Injects a custom scheduler callback to decouple StateStore from GUI dispatcher.
.DESCRIPTION
    By default, Start-StateSave may use $Script:State.GUI.Window.Dispatcher,
    which creates a tight coupling between Infra and UI layers. This function allows
    callers to inject an alternative scheduling mechanism (e.g., a test harness or
    a custom debounce implementation).
.PARAMETER SchedulerCallback
    A script block that accepts no parameters. It will be invoked to schedule
    a deferred save operation.
.EXAMPLE
    Set-StateSaveScheduler -SchedulerCallback {
        $timer = New-Object System.Timers.Timer(5000)
        $timer.AutoReset = $false
        $timer.Elapsed = { param($s, $e) Save-ApplicationState }
        $timer.Start()
    }
#>
function Set-StateSaveScheduler {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$SchedulerCallback
    )

    $Script:StateSaveScheduler = $SchedulerCallback
}

<#
.SYNOPSIS
    Returns the path to the state persistence file.
.DESCRIPTION
    Gets the APPDATA path for the application state JSON file, creating the
    directory if it does not exist.
#>
function Get-StateStorePath {
    [CmdletBinding()]
    param()

    $stateDir = Join-Path $env:APPDATA "PowerShellAppManager"
    if (-not (Test-Path $stateDir)) {
        $null = New-Item -Path $stateDir -ItemType Directory -Force -ErrorAction SilentlyContinue
    }

    $dirItem = Get-Item -Path $stateDir -Force -ErrorAction SilentlyContinue
    if ($dirItem -and ($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "State store directory '$stateDir' is a reparse point which is not allowed."
    }

    return Join-Path $stateDir "state.json"
}

<#
.SYNOPSIS
    Marks a state domain as dirty to trigger a deferred save.
.DESCRIPTION
    Sets the dirty flag for the specified domain and initiates a debounced
    state save operation.
.PARAMETER Domain
    The state domain that has changed - Applications, PinRegistry, DeploymentHistory, or OpenDocuments.
#>
function Register-StateDirty {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet("Applications", "PinRegistry", "DeploymentHistory", "OpenDocuments")]
        [string]$Domain
    )

    $Script:StateDirtyFlags[$Domain] = $true
    Start-StateSave
}

<#
.SYNOPSIS
    Initiates a deferred state save operation.
.DESCRIPTION
    Uses the injected scheduler if available, otherwise falls back to GUI
    dispatcher-based timing or immediate save.
#>
function Start-StateSave {
    [CmdletBinding()]
    param()

    # Use injected scheduler if provided
    if ($Script:StateSaveScheduler) {
        & $Script:StateSaveScheduler
        return
    }

    # Fallback: Default behavior with GUI dispatcher detection
    if ($Script:State.GUI -and $Script:State.GUI.Window -and $Script:State.GUI.Window.Dispatcher) {
        if (-not ($Script:StateSaveTimer -is [System.Windows.Threading.DispatcherTimer])) {
            $Script:StateSaveTimer = New-Object System.Windows.Threading.DispatcherTimer
            $Script:StateSaveTimer.Interval = [TimeSpan]::FromMilliseconds($Script:StateSaveDebounceMs)
            $Script:StateSaveTimer.Add_Tick({
                $this.Stop()
                try {
                    if ($Script:StateDirtyFlags.Values -contains $true) {
                        Save-ApplicationState
                    }
                }
                catch {
                    Write-LogMessage "Deferred state save failed: $($_.Exception.Message)" -Level Warning
                }
            })
        }

        $Script:StateSaveTimer.Stop()
        $Script:StateSaveTimer.Start()
        return
    }

    Save-ApplicationState
}

<#
.SYNOPSIS
    Protects the current state file before it is replaced or after it proved unreadable.
.DESCRIPTION
    A state file this build cannot read (written by a newer version, or corrupt) used to be
    overwritten by the next save with an empty state -- the shutdown save runs even though the
    restore failed. So:
      * a readable state file is copied to state.json.bak before being replaced;
      * an unreadable one is kept as state.json.unreadable-<hash> (one copy per distinct content)
        and never becomes the .bak.
.PARAMETER StatePath
    Full path of state.json.
#>
function Backup-StateFileBeforeOverwrite {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$StatePath)

    if (-not (Test-Path -LiteralPath $StatePath -PathType Leaf)) {
        return
    }

    try {
        $raw = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) {
            return
        }

        $readable = $false
        try {
            $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
            [void](Convert-ApplicationStateSchema -LoadedState $parsed)
            $readable = $true
        }
        catch {
            Write-Debug "State file is not readable by this version: $($_.Exception.Message)"
        }

        if ($readable) {
            Copy-Item -LiteralPath $StatePath -Destination ($StatePath + '.bak') -Force
            return
        }

        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hash = [System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($raw))).Replace('-', '').Substring(0, 12)
        }
        finally {
            $sha.Dispose()
        }
        $preserved = $StatePath + '.unreadable-' + $hash
        if (-not (Test-Path -LiteralPath $preserved)) {
            Copy-Item -LiteralPath $StatePath -Destination $preserved -Force
            Write-LogMessage "The saved state could not be read by this version; a copy was kept at: $preserved" -Level Warning
        }
    }
    catch {
        Write-Debug "Could not back up the state file: $($_.Exception.Message)"
    }
}

<#
.SYNOPSIS
    Persists the current application state to disk.
.DESCRIPTION
    Writes the state to the state.json file using an atomic write operation.
    Only saves domains marked as dirty unless Force is specified. A forced (shutdown) save waits
    for a save that is already running; a routine save simply skips in that case.
.PARAMETER Force
    Switch to force save even if no domains are marked dirty.
#>
function Save-ApplicationState {
    [CmdletBinding()]
    param([switch]$Force)

    $hasDirty = $Script:StateDirtyFlags.Values -contains $true
    if (-not $Force -and -not $hasDirty) {
        return
    }

    $mutexAcquired = $false
    try {
        # A deferred save can safely skip (another one is in progress and a later one will follow); the
        # forced save on shutdown cannot, or the last changes of the session are silently lost.
        $waitMilliseconds = if ($Force) { 10000 } else { 0 }
        try {
            $mutexAcquired = $Script:StateSaveMutex.WaitOne($waitMilliseconds)
        }
        catch [System.Threading.AbandonedMutexException] {
            # The previous owner died without releasing; ownership has passed to this thread.
            $mutexAcquired = $true
        }
        if (-not $mutexAcquired) {
            if ($Force) {
                Write-LogMessage 'State was not saved: another save operation did not finish in time.' -Level Warning
            }
            else {
                Write-Debug 'State save skipped - another save operation is already running.'
            }
            return
        }

        $statePath = Get-StateStorePath
        $existingState = $null
        if (-not $Force -and (Test-Path $statePath)) {
            try {
                $existingContent = Get-Content -Path $statePath -Raw -Encoding UTF8
                if (-not [string]::IsNullOrWhiteSpace($existingContent)) {
                    $existingLoaded = $existingContent | ConvertFrom-Json
                    $existingState = (Convert-ApplicationStateSchema -LoadedState $existingLoaded).State
                }
            }
            catch {
                Write-Debug "Unable to merge existing state during incremental save: $($_.Exception.Message)"
                $existingState = $null
            }
        }

        $stateData = [PSCustomObject]@{
            SchemaVersion = $Script:StateStoreSchemaVersion
            SavedAtUtc    = [datetime]::UtcNow.ToString('o')
            MachineId     = $env:COMPUTERNAME
        }

        if ($existingState) {
            foreach ($propertyName in @('Applications', 'ApplicationsSavedAtUtc', 'PinRegistry', 'DeploymentHistory', 'OpenDocuments')) {
                if ($existingState.PSObject.Properties[$propertyName]) {
                    $stateData | Add-Member -MemberType NoteProperty -Name $propertyName -Value $existingState.$propertyName -Force
                }
            }
        }

        # Decide which domains to persist, then optimistically clear their dirty flags
        # BEFORE snapshotting. A concurrent Register-StateDirty during the snapshot/write
        # then re-marks the domain, so the change is caught by the next save instead of
        # being silently dropped by a post-write clear (lost-update race). On failure the
        # catch block re-marks these domains dirty so they are retried.
        $domainsToSave = [System.Collections.Generic.List[string]]::new()
        foreach ($domain in @('Applications', 'PinRegistry', 'DeploymentHistory', 'OpenDocuments')) {
            if ($Force -or $Script:StateDirtyFlags[$domain]) {
                [void]$domainsToSave.Add($domain)
                $Script:StateDirtyFlags[$domain] = $false
            }
        }

        if ($domainsToSave -contains 'Applications') {
            $appSnapshots = @{}
            foreach ($key in $Script:State.AllApplications.Keys) {
                $app = $Script:State.AllApplications[$key]
                $appSnapshots[$key] = [PSCustomObject]@{
                    Name             = $app.Name
                    PackageId        = $app.PackageId
                    Category         = $app.Category
                    Priority         = $app.Priority
                    CurrentVersion   = $app.CurrentVersion
                    AvailableVersion = $app.AvailableVersion
                    DesiredVersion   = $app.DesiredVersion
                    IsInstalled      = $app.IsInstalled
                    HasUpdate        = $app.HasUpdate
                    IsInMyList       = $app.IsInMyList
                    Publisher        = $app.Publisher
                    Source           = $app.Source
                }
            }
            $stateData | Add-Member -MemberType NoteProperty -Name 'Applications' -Value $appSnapshots -Force
            $stateData | Add-Member -MemberType NoteProperty -Name 'ApplicationsSavedAtUtc' -Value ([datetime]::UtcNow.ToString('o')) -Force
        }

        if ($domainsToSave -contains 'PinRegistry') {
            $stateData | Add-Member -MemberType NoteProperty -Name 'PinRegistry' -Value $Script:State.PinRegistry -Force
        }

        if ($domainsToSave -contains 'DeploymentHistory') {
            $stateData | Add-Member -MemberType NoteProperty -Name 'DeploymentHistory' -Value $Script:State.DeploymentHistory -Force
        }

        if ($domainsToSave -contains 'OpenDocuments') {
            $docSnapshots = @()
            foreach ($doc in $Script:State.OpenDocuments) {
                if ($doc -and $doc.GetType().Name -eq 'UserListDocument') {
                    $docSnapshots += [PSCustomObject]@{
                        FilePath    = $doc.FilePath
                        DisplayName = $doc.DisplayName
                        IsModified  = $doc.IsModified
                        PackageIds  = @($doc.Applications.Keys)
                        Applications = @(
                            foreach ($app in @($doc.Applications.Values)) {
                                [PSCustomObject]@{
                                    Name             = $app.Name
                                    PackageId        = $app.PackageId
                                    Category         = $app.Category
                                    Priority         = $app.Priority
                                    CurrentVersion   = $app.CurrentVersion
                                    AvailableVersion = $app.AvailableVersion
                                    DesiredVersion   = $app.DesiredVersion
                                    IsInstalled      = $app.IsInstalled
                                    HasUpdate        = $app.HasUpdate
                                    IsInMyList       = $true
                                    Publisher        = $app.Publisher
                                    Source           = $app.Source
                                }
                            }
                        )
                    }
                }
            }
            $stateData | Add-Member -MemberType NoteProperty -Name 'OpenDocuments' -Value $docSnapshots -Force
        }

        $tempPath = $statePath + ".$PID.tmp"
        $json = $stateData | ConvertTo-Json -Depth 12
        Write-Utf8NoBomFile -Path $tempPath -Content $json
        Backup-StateFileBeforeOverwrite -StatePath $statePath
        Move-Item -LiteralPath $tempPath -Destination $statePath -Force

        # Dirty flags for $domainsToSave were already cleared optimistically before the
        # snapshot, so there is nothing to clear here on the success path.
        Write-Debug ('Application state saved to: ' + $statePath)
    }
    catch {
        # Roll back the optimistic clear so unsaved domains are retried on the next save.
        if ($domainsToSave) {
            foreach ($domain in $domainsToSave) {
                $Script:StateDirtyFlags[$domain] = $true
            }
        }
        Write-LogMessage ('Failed to save application state: ' + $_.Exception.Message) -Level Warning
    }
    finally {
        if ($mutexAcquired) {
            $null = $Script:StateSaveMutex.ReleaseMutex()
        }
    }
}

function Convert-ApplicationStateSchema {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$LoadedState)

    $schemaVersion = 1
    if ($LoadedState.PSObject.Properties['SchemaVersion']) {
        $schemaVersion = [int]$LoadedState.SchemaVersion
    }

    if ($schemaVersion -gt $Script:StateStoreSchemaVersion) {
        throw "State schema version $schemaVersion is newer than supported version $Script:StateStoreSchemaVersion."
    }

    if ($schemaVersion -lt 1) {
        throw "State schema version $schemaVersion is not supported."
    }

    if ($schemaVersion -lt 2) {
        if (-not $LoadedState.PSObject.Properties['DeploymentHistory']) {
            $LoadedState | Add-Member -NotePropertyName 'DeploymentHistory' -NotePropertyValue @()
        }
        if (-not $LoadedState.PSObject.Properties['OpenDocuments']) {
            $LoadedState | Add-Member -NotePropertyName 'OpenDocuments' -NotePropertyValue @()
        }
        $schemaVersion = 2
    }

    return [PSCustomObject]@{
        State = $LoadedState
        SchemaVersion = $schemaVersion
    }
}

function ConvertFrom-StateApplicationSnapshot {
    [CmdletBinding()]
    [OutputType([ApplicationInfo])]
    param([Parameter(Mandatory)]$Snapshot)

    $packageId = [string]$Snapshot.PackageId
    if ([string]::IsNullOrWhiteSpace($packageId)) {
        return $null
    }

    $name = if ($Snapshot.Name) { [string]$Snapshot.Name } else { $packageId }
    $app = [ApplicationInfo]::new($name, $packageId)
    $app.Category = if ($Snapshot.Category) { [string]$Snapshot.Category } else { "General" }
    $app.Priority = if ($Snapshot.Priority) { [string]$Snapshot.Priority } else { "Medium" }
    $app.CurrentVersion = if ($Snapshot.CurrentVersion) { [string]$Snapshot.CurrentVersion } else { "" }
    $app.AvailableVersion = if ($Snapshot.AvailableVersion) { [string]$Snapshot.AvailableVersion } else { "" }
    $app.DesiredVersion = if ($Snapshot.DesiredVersion) { [string]$Snapshot.DesiredVersion } else { "" }
    $app.IsInstalled = [bool]$Snapshot.IsInstalled
    $app.HasUpdate = [bool]$Snapshot.HasUpdate
    $app.IsInMyList = $true
    $app.Publisher = if ($Snapshot.Publisher) { [string]$Snapshot.Publisher } else { "Unknown" }
    $app.Source = if ($Snapshot.Source) { [string]$Snapshot.Source } else { "" }
    $app.UpdateComputedProperties()
    return $app
}

<#
.SYNOPSIS
    Restores application state from the persisted state file.
.DESCRIPTION
    Reads the state.json file and populates the application state, including
    applications, pin registry, deployment history, and open documents.
#>
function Restore-ApplicationState {
    [CmdletBinding()]
    param()

    $statePath = Get-StateStorePath
    if (-not (Test-Path $statePath)) {
        Write-Debug "No persisted state found at: $statePath"
        Initialize-StateStore
        return
    }

    try {
        $content = Get-Content -Path $statePath -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($content)) {
            Write-Debug "Persisted state file is empty."
            Initialize-StateStore
            return
        }

        $loaded = $content | ConvertFrom-Json
        $migrationResult = Convert-ApplicationStateSchema -LoadedState $loaded
        $loaded = $migrationResult.State
        $schemaVersion = $migrationResult.SchemaVersion

        if ($loaded.PSObject.Properties['Applications']) {
            foreach ($key in $loaded.Applications.PSObject.Properties.Name) {
                $snapshot = $loaded.Applications.$key
                $app = ConvertFrom-StateApplicationSnapshot -Snapshot $snapshot
                if ($app) {
                    $app.IsInMyList = [bool]$snapshot.IsInMyList
                    $Script:State.AllApplications[$key] = $app
                }
            }
            Write-LogMessage ("Restored " + @($loaded.Applications.PSObject.Properties).Count + " applications from persisted state.") -Level Info
        }

        if ($loaded.PSObject.Properties['PinRegistry']) {
            foreach ($key in $loaded.PinRegistry.PSObject.Properties.Name) {
                $Script:State.PinRegistry[$key] = $loaded.PinRegistry.$key
            }
        }

        if ($loaded.PSObject.Properties['DeploymentHistory']) {
            $restoredHistory = [System.Collections.ArrayList]::new()
            foreach ($item in $loaded.DeploymentHistory) {
                [void]$restoredHistory.Add($item)
            }
            $Script:State.DeploymentHistory = $restoredHistory
        }

        # Restore OpenDocuments
        if ($loaded.PSObject.Properties['OpenDocuments']) {
            $restoredDocs = [System.Collections.Generic.List[object]]::new()
            foreach ($docSnapshot in $loaded.OpenDocuments) {
                # Reconstruct document from saved PackageIds. Empty open lists are
                # still valid UI state and should survive application restart.
                $appsInDoc = @{}
                if ($docSnapshot.PSObject.Properties['Applications']) {
                    foreach ($snapshot in @($docSnapshot.Applications)) {
                        $app = ConvertFrom-StateApplicationSnapshot -Snapshot $snapshot
                        if ($app) {
                            if ($Script:State.AllApplications.ContainsKey($app.PackageId)) {
                                $Script:State.AllApplications[$app.PackageId].IsInMyList = $true
                                $appsInDoc[$app.PackageId] = $Script:State.AllApplications[$app.PackageId]
                            }
                            else {
                                $appsInDoc[$app.PackageId] = $app
                            }
                        }
                    }
                }
                elseif ($docSnapshot.PackageIds) {
                    foreach ($pkgId in $docSnapshot.PackageIds) {
                        if ($Script:State.AllApplications.ContainsKey($pkgId)) {
                            $appsInDoc[$pkgId] = $Script:State.AllApplications[$pkgId]
                        }
                    }
                }

                # Create a minimal UserListDocument for restoration
                $restoredDoc = [UserListDocument]::new()
                $restoredDoc.DisplayName = $docSnapshot.DisplayName
                $restoredDoc.FilePath = $docSnapshot.FilePath
                $restoredDoc.IsModified = $docSnapshot.IsModified
                $restoredDoc.Applications = $appsInDoc
                $restoredDocs.Add($restoredDoc)
                Write-Debug "Restored document: $($docSnapshot.DisplayName) with $($appsInDoc.Count) apps"
            }
            $Script:State.OpenDocuments = $restoredDocs
            Write-LogMessage ("Restored " + $restoredDocs.Count + " open documents.") -Level Info
        }

        $Script:State.DataVersion = $schemaVersion
        $Script:State._FilterCacheKey = $null
        $Script:State._FilterCacheResult = $null
        if (Get-Command -Name Update-CachedApplicationStats -ErrorAction SilentlyContinue) {
            Update-CachedApplicationStats
        }
        Write-LogMessage "Application state restored." -Level Info
    }
    catch {
        Write-LogMessage "Failed to restore application state: $($_.Exception.Message)" -Level Warning
        # Keep what could not be read before anything (the shutdown save) replaces it.
        Backup-StateFileBeforeOverwrite -StatePath $statePath
        Initialize-StateStore
    }
}

<#
.SYNOPSIS
    Initializes the state store with default values and migrations.
.DESCRIPTION
    Migrates legacy pin files if the pin registry is empty and ensures
    the deployment history list is initialized.
#>
function Initialize-StateStore {
    [CmdletBinding()]
    param()

    if ($Script:State.PinRegistry.Count -eq 0) {
        $migrated = Move-LegacyPinFile
        if ($migrated -gt 0) {
            Write-LogMessage "Migrated $migrated pin(s) from legacy pins.json to unified state." -Level Info
            Register-StateDirty -Domain "PinRegistry"
        }
    }

    if ($Script:State.DeploymentHistory.Count -eq 0) {
        $Script:State.DeploymentHistory = [System.Collections.ArrayList]::new()
    }
}

<#
.SYNOPSIS
    Migrates pins from the legacy pins.json file to the unified state.
.DESCRIPTION
    Reads the legacy pins file from LOCALAPPDATA and imports any pins that
    do not already exist in the current PinRegistry.
#>
function Move-LegacyPinFile {
    [CmdletBinding()]
    [OutputType([System.Int32])]
    param()

    $legacyPath = Join-Path $env:LOCALAPPDATA 'WinGetAppManager\pins.json'
    if (-not (Test-Path $legacyPath)) {
        return 0
    }

    try {
        $content = Get-Content -Path $legacyPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        if ([string]::IsNullOrWhiteSpace($content)) {
            return 0
        }
        $legacy = $content | ConvertFrom-Json -ErrorAction SilentlyContinue
        if (-not $legacy) {
            return 0
        }

        $count = 0
        foreach ($prop in $legacy.PSObject.Properties) {
            if (-not $Script:State.PinRegistry.ContainsKey($prop.Name)) {
                $Script:State.PinRegistry[$prop.Name] = $prop.Value.Version
                $count++
            }
        }

        if ($count -gt 0) {
            Write-LogMessage "Migrated $count legacy pin(s) from $legacyPath." -Level Info
        }
        return $count
    }
    catch {
        Write-LogMessage "Failed to migrate legacy pin file: $($_.Exception.Message)" -Level Warning
        return 0
    }
}

<#
.SYNOPSIS
    Returns the current pin registry dictionary.
#>
function Get-PinRegistry {
    [CmdletBinding()]
    param()

    return $Script:State.PinRegistry
}

<#
.SYNOPSIS
    Sets or updates the local desired-version policy for a package.
.DESCRIPTION
    Stores the desired version for a package ID in the local application state.
    Native WinGet pins are managed separately through the winget pin command.
.PARAMETER PackageId
    The package identifier to pin.
.PARAMETER Version
    The specific version to pin.
#>
function Set-PinVersion {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [Parameter(Mandatory)][string]$Version
    )

    $Script:State.PinRegistry[$PackageId] = $Version
    Register-StateDirty -Domain "PinRegistry"
    Write-LogMessage "Set desired version for $PackageId to $Version." -Level Info
}

<#
.SYNOPSIS
    Removes the local desired-version policy for a specific package.
.PARAMETER PackageId
    The package identifier whose desired-version policy should be removed.
#>
function Remove-PinVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PackageId)

    if ($Script:State.PinRegistry.ContainsKey($PackageId)) {
        $Script:State.PinRegistry.Remove($PackageId)
        Register-StateDirty -Domain "PinRegistry"
        Write-LogMessage "Removed desired-version policy for $PackageId." -Level Info
    }
}

<#
.SYNOPSIS
    Returns the locally desired version for a package, if any.
.PARAMETER PackageId
    The package identifier to look up.
#>
function Get-PinnedVersion {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PackageId)

    if ($Script:State.PinRegistry.ContainsKey($PackageId)) {
        return $Script:State.PinRegistry[$PackageId]
    }
    return $null
}

<#
.SYNOPSIS
    Adds an entry to the deployment history.
.DESCRIPTION
    Records a deployment result with timestamp, package info, operation details,
    and outcome. Maintains a rolling window of up to 500 entries.
.PARAMETER Result
    The result object containing deployment information.
#>
function Add-DeploymentHistory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Result
    )

    $entry = [PSCustomObject]@{
        TimestampUtc = [datetime]::UtcNow.ToString('o')
        PackageId    = $Result.PackageId
        Name        = $Result.Name
        Operation   = $Result.Operation
        Success     = [bool]$Result.Success
        ExitCode    = $Result.ExitCode
        DurationMs  = $Result.DurationMs
        ErrorMessage = $Result.ErrorMessage
    }

    [void]$Script:State.DeploymentHistory.Add($entry)

    $maxHistory = 500
    while ($Script:State.DeploymentHistory.Count -gt $maxHistory) {
        [void]$Script:State.DeploymentHistory.RemoveAt(0)
    }

    Register-StateDirty -Domain "DeploymentHistory"
}

<#
.SYNOPSIS
    Clears all application state from memory and disk.
.DESCRIPTION
    Saves current state, removes the state file, and clears all in-memory
    collections including applications, pins, and deployment history.
#>
function Clear-ApplicationState {
    [CmdletBinding()]
    param()

    Save-ApplicationState -Force
    $statePath = Get-StateStorePath
    if (Test-Path $statePath) {
        Remove-Item -Path $statePath -Force -ErrorAction SilentlyContinue
    }
    $Script:State.AllApplications.Clear()
    $Script:State.PinRegistry.Clear()
    $Script:State.DeploymentHistory.Clear()
    Write-LogMessage "Application state cleared." -Level Info
}

<#
.SYNOPSIS
    Exports deployment history to a JSON file.
.DESCRIPTION
    Writes the deployment history to a timestamped JSON file in the reports
    directory, or to a specified output path.
.PARAMETER OutputPath
    Optional custom output path for the export file.
#>
function Export-DeploymentHistory {
    [CmdletBinding()]
    param(
        [string]$OutputPath
    )

    if (-not $OutputPath) {
        $defaultDir = Join-Path $env:APPDATA 'PowerShellAppManager\reports'
        $null = New-Item -Path $defaultDir -ItemType Directory -Force -ErrorAction SilentlyContinue
        $fileName = 'deployment-history-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.json'
        $OutputPath = Join-Path $defaultDir $fileName
    }

    $historyData = @{
        ExportedAtUtc = [datetime]::UtcNow.ToString('o')
        MachineId     = $env:COMPUTERNAME
        TotalEntries  = $Script:State.DeploymentHistory.Count
        Entries       = @($Script:State.DeploymentHistory)
    }

    if (Get-Command -Name Test-SafePathPolicy -ErrorAction SilentlyContinue) {
        $OutputPath = Test-SafePathPolicy -Path $OutputPath -AllowNonExisting
    }
    else {
        $OutputPath = [System.IO.Path]::GetFullPath($OutputPath)
    }

    $json = $historyData | ConvertTo-Json -Depth 12
    Set-Content -LiteralPath $OutputPath -Value $json -Encoding UTF8
    Write-LogMessage ('Deployment history exported to: ' + $OutputPath) -Level Success
    return $OutputPath
}

#endregion 12 State Persistence
