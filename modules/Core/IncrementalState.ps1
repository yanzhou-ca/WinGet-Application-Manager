#region Incremental State Management

class ChangeTracker {
    [System.Collections.Generic.Dictionary[string, object]]$Changes = [System.Collections.Generic.Dictionary[string, object]]::new()
    [System.Collections.Generic.HashSet[string]]$ChangedKeys = [System.Collections.Generic.HashSet[string]]::new()
    [System.Collections.Generic.HashSet[string]]$DeletedKeys = [System.Collections.Generic.HashSet[string]]::new()
    [datetime]$LastChangeTime = [datetime]::MinValue

    [void]TrackChange([string]$key, [object]$oldValue, [object]$newValue) {
        if (-not $this.Changes.ContainsKey($key)) {
            $this.Changes[$key] = @{
                OldValue = $oldValue
                NewValue = $newValue
                ChangeTime = [datetime]::UtcNow
            }
        }
        $this.ChangedKeys.Add($key) | Out-Null
        $this.LastChangeTime = [datetime]::UtcNow
    }

    [void]TrackDeletion([string]$key) {
        $this.DeletedKeys.Add($key) | Out-Null
        $this.LastChangeTime = [datetime]::UtcNow
    }

    [hashtable]GetChangesSummary() {
        return @{
            TotalChanges = $this.Changes.Count + $this.DeletedKeys.Count
            ChangedKeys = @($this.ChangedKeys)
            DeletedKeys = @($this.DeletedKeys)
            LastChangeTime = $this.LastChangeTime
        }
    }

    [void]ClearChanges() {
        $this.Changes.Clear()
        $this.ChangedKeys.Clear()
        $this.DeletedKeys.Clear()
    }
}

class IncrementalStateManager {
    [object]$State
    [ChangeTracker]$ChangeTracker
    [string]$BaseSnapshotPath
    [string]$ChangeLogPath
    [int]$MaxChangeLogSize = 10000  # Maximum number of changes to keep
    [System.Timers.Timer]$AutoSaveTimer
    [object]$AutoSaveSubscription
    [string]$AutoSaveEventIdentifier

    IncrementalStateManager([object]$state) {
        if ($null -eq $state) {
            throw [System.ArgumentNullException]::new("state")
        }

        $this.State = $state
        $this.ChangeTracker = [ChangeTracker]::new()

        $baseDir = Join-Path $env:LOCALAPPDATA "PowerShellAppManager\State"
        if (-not (Test-Path $baseDir)) {
            New-Item -Path $baseDir -ItemType Directory -Force | Out-Null
        }

        $dirItem = Get-Item -Path $baseDir -Force -ErrorAction SilentlyContinue
        if ($dirItem -and ($dirItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Incremental state directory '$baseDir' is a reparse point which is not allowed."
        }

        $this.BaseSnapshotPath = Join-Path $baseDir "base-snapshot.json"
        $this.ChangeLogPath = Join-Path $baseDir "change-log.json"
    }

    # Save incremental changes
    [void]SaveChanges() {
        $changes = $this.ChangeTracker.GetChangesSummary()

        if ($changes.TotalChanges -eq 0) {
            return
        }

        $changeLog = @{
            Timestamp = [datetime]::UtcNow
            SessionId = $this.State.SessionId
            Changes = $changes
            StateVersion = $this.State.DataVersion
        }

        # Load existing change log
        $existingLog = @()
        if (Test-Path $this.ChangeLogPath) {
            try {
                $json = [System.IO.File]::ReadAllText($this.ChangeLogPath, [System.Text.Encoding]::UTF8)
                $existingLog = $json | ConvertFrom-Json
                if ($existingLog -isnot [array]) {
                    $existingLog = @($existingLog)
                }
            }
            catch {
                Write-Debug "Failed to load existing change log: $($_.Exception.Message)"
                $existingLog = @()
            }
        }

        # Add new changes
        $existingLog += $changeLog

        # Keep only last N changes
        if ($existingLog.Count -gt $this.MaxChangeLogSize) {
            $existingLog = $existingLog | Select-Object -Last $this.MaxChangeLogSize
        }

        # Save updated change log
        $json = $existingLog | ConvertTo-Json -Depth 10 -Compress
        [System.IO.File]::WriteAllText($this.ChangeLogPath, $json, [System.Text.Encoding]::UTF8)

        # Clear tracked changes after saving
        $this.ChangeTracker.ClearChanges()
    }

    # Create a full base snapshot
    [void]CreateBaseSnapshot() {
        $snapshot = @{
            Timestamp = [datetime]::UtcNow
            StateVersion = $this.State.DataVersion
            ApplicationCount = $this.State.GetApplicationCount()
            Configuration = @{
                CategoryMappings = $this.State.CategoryMappings
                SettingsFilePath = $this.State.SettingsFilePath
                ShowDiscoveredApps = $this.State.ShowDiscoveredApps
            }
            PerformanceStats = $this.State.GetPerformanceStats()
        }

        $json = $snapshot | ConvertTo-Json -Depth 5 -Compress
        [System.IO.File]::WriteAllText($this.BaseSnapshotPath, $json, [System.Text.Encoding]::UTF8)

        # Clear change log after creating new base
        if (Test-Path $this.ChangeLogPath) {
            Remove-Item $this.ChangeLogPath -Force -ErrorAction SilentlyContinue
        }
    }

    # Restore state from base snapshot and changes
    [void]RestoreState() {
        if (-not (Test-Path $this.BaseSnapshotPath)) {
            return
        }

        try {
            # Load base snapshot
            $json = [System.IO.File]::ReadAllText($this.BaseSnapshotPath, [System.Text.Encoding]::UTF8)
            $snapshot = $json | ConvertFrom-Json

            # Apply base configuration
            if ($snapshot.Configuration) {
                $this.State.CategoryMappings = $snapshot.Configuration.CategoryMappings
                $this.State.SettingsFilePath = $snapshot.Configuration.SettingsFilePath
                $this.State.ShowDiscoveredApps = $snapshot.Configuration.ShowDiscoveredApps
            }

            $this.State.DataVersion = $snapshot.StateVersion + 1

            Write-Debug "Restored base state from snapshot"
        }
        catch {
            Write-Debug "Failed to restore base snapshot: $($_.Exception.Message)"
        }
    }

    # Get state reconstruction (base + changes)
    [hashtable]GetReconstructedState() {
        $localState = @{
            BaseSnapshot = $null
            ChangeLog = @()
            CurrentState = @{
                ApplicationCount = $this.State.GetApplicationCount()
                PerformanceStats = $this.State.GetPerformanceStats()
                DataVersion = $this.State.DataVersion
            }
        }

        if (Test-Path $this.BaseSnapshotPath) {
            try {
                $json = [System.IO.File]::ReadAllText($this.BaseSnapshotPath, [System.Text.Encoding]::UTF8)
                $localState.BaseSnapshot = $json | ConvertFrom-Json
            }
            catch {
                Write-Debug "Failed to load base snapshot for reconstruction"
            }
        }

        if (Test-Path $this.ChangeLogPath) {
            try {
                $json = [System.IO.File]::ReadAllText($this.ChangeLogPath, [System.Text.Encoding]::UTF8)
                $localState.ChangeLog = $json | ConvertFrom-Json
            }
            catch {
                Write-Debug "Failed to load change log for reconstruction"
            }
        }

        return $localState
    }

    # PowerShell classes ignore default parameter values, so each optional argument is an overload.
    [void]StartAutoSave() {
        $this.StartAutoSave(300)
    }

    # Auto-save changes periodically
    [void]StartAutoSave([int]$intervalSeconds) {
        $this.StopAutoSave()

        $timer = New-Object System.Timers.Timer
        $timer.Interval = $intervalSeconds * 1000
        $timer.AutoReset = $true

        $eventIdentifier = "WinGetAppManager.IncrementalState.AutoSave.$([guid]::NewGuid().ToString('N'))"
        $this.AutoSaveSubscription = Register-ObjectEvent -InputObject $timer -EventName Elapsed -SourceIdentifier $eventIdentifier -MessageData $this -Action {
            try {
                $manager = $Event.MessageData
                $manager.SaveChanges()
                Write-Debug "Auto-saved incremental changes"
            }
            catch {
                Write-Debug "Auto-save failed: $($_.Exception.Message)"
            }
        }

        $this.AutoSaveEventIdentifier = $eventIdentifier
        $this.AutoSaveTimer = $timer
        $timer.Start()
    }

    [void]StopAutoSave() {
        if (-not [string]::IsNullOrWhiteSpace($this.AutoSaveEventIdentifier)) {
            try {
                Unregister-Event -SourceIdentifier $this.AutoSaveEventIdentifier -ErrorAction SilentlyContinue
            }
            catch {
                Write-Debug "Failed to unregister auto-save event: $($_.Exception.Message)"
            }
            $this.AutoSaveEventIdentifier = ""
        }

        if ($this.AutoSaveSubscription) {
            try {
                Remove-Job -Id $this.AutoSaveSubscription.Id -Force -ErrorAction SilentlyContinue
            }
            catch {
                Write-Debug "Failed to remove auto-save job: $($_.Exception.Message)"
            }
            $this.AutoSaveSubscription = $null
        }

        if ($this.AutoSaveTimer) {
            $this.AutoSaveTimer.Stop()
            $this.AutoSaveTimer.Dispose()
            $this.AutoSaveTimer = $null
        }
    }

    [void]Cleanup() {
        $this.Cleanup(7)
    }

    # Cleanup old state files
    [void]Cleanup([int]$maxAgeDays) {
        $cutoffTime = [datetime]::UtcNow.AddDays(-$maxAgeDays)
        foreach ($ownedPath in @($this.BaseSnapshotPath, $this.ChangeLogPath)) {
            if (Test-Path -LiteralPath $ownedPath -PathType Leaf) {
                $item = Get-Item -LiteralPath $ownedPath -Force
                if ($item.LastWriteTimeUtc -lt $cutoffTime) {
                    Remove-Item -LiteralPath $ownedPath -Force -ErrorAction Stop
                }
            }
        }
    }
}

# Factory function to create incremental state manager
<#
.SYNOPSIS
    Creates an IncrementalStateManager instance.

.DESCRIPTION
    Factory function that creates and initializes a new IncrementalStateManager object
    for managing incremental state persistence and change tracking.

.PARAMETER State
    The ApplicationState object to manage (defaults to current application state).
#>
function Get-IncrementalStateManager {
    [CmdletBinding()]
    param([ApplicationState]$State = (Get-ApplicationState))

    $manager = [IncrementalStateManager]::new($State)
    return $manager
}

# Wrapper functions for common operations
<#
.SYNOPSIS
    Saves state changes incrementally to disk.

.DESCRIPTION
    Wrapper function that saves tracked state changes using the IncrementalStateManager.
    Can optionally create a new base snapshot or start auto-save timer.

.PARAMETER State
    The ApplicationState object to save (defaults to current application state).

.PARAMETER CreateBaseSnapshot
    When specified, creates a new full base snapshot instead of incremental changes.

.PARAMETER AutoStart
    When specified, starts the auto-save timer for periodic incremental saves.
#>
function Save-StateIncrementally {
    [CmdletBinding()]
    param(
        [ApplicationState]$State = (Get-ApplicationState),
        [switch]$CreateBaseSnapshot,
        [switch]$AutoStart,
        [switch]$PassThru
    )

    if ($Script:IncrementalStateManager) {
        $Script:IncrementalStateManager.StopAutoSave()
        if ([object]::ReferenceEquals($Script:IncrementalStateManager.State, $State)) {
            $manager = $Script:IncrementalStateManager
        }
        else {
            $manager = Get-IncrementalStateManager -State $State
        }
    }
    else {
        $manager = Get-IncrementalStateManager -State $State
    }
    $Script:IncrementalStateManager = $manager

    if ($CreateBaseSnapshot) {
        $manager.CreateBaseSnapshot()
    }
    else {
        $manager.SaveChanges()
    }

    if ($AutoStart) {
        $manager.StartAutoSave()
    }
    if ($PassThru) { return $manager }
}

<#
.SYNOPSIS
    Restores application state from base snapshot.

.DESCRIPTION
    Loads the base snapshot and applies it to the provided ApplicationState object.
    Used to reset state to a known good baseline.

.PARAMETER State
    The ApplicationState object to restore (defaults to current application state).
#>
function Restore-StateIncrementally {
    [CmdletBinding()]
    param([ApplicationState]$State = (Get-ApplicationState))

    $manager = Get-IncrementalStateManager -State $State
    $manager.RestoreState()
}

<#
.SYNOPSIS
    Gets reconstructed state from base snapshot and change log.

.DESCRIPTION
    Returns a hashtable containing the base snapshot, change log, and current state
    metadata. Used for debugging and state reconstruction analysis.

.PARAMETER State
    The ApplicationState object to reconstruct (defaults to current application state).
#>
function Get-StateReconstruction {
    [CmdletBinding()]
    param([ApplicationState]$State = (Get-ApplicationState))

    $manager = Get-IncrementalStateManager -State $State
    return $manager.GetReconstructedState()
}

#endregion Incremental State Management
