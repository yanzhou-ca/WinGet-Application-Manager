#region State Management Classes

class ApplicationState {
    #region Application Data Domain
    [hashtable]$AllApplications = @{}
    [string]$CurrentFilter = "All Applications"
    [hashtable]$CategoryPatterns = @{}
    [datetime]$LastRefreshTime = [datetime]::MinValue
    [bool]$RefreshInProgress = $false
    [string]$_FilterCacheKey = $null
    [object]$_FilterCacheResult = $null
    [object]$CachedStats = $null
    [hashtable]$_CachedUpdateCandidates = @{}

    # Thread safety for application data
    hidden [System.Threading.ReaderWriterLockSlim]$AppDataLock = [System.Threading.ReaderWriterLockSlim]::new()

    [void]AddApplication([object]$app) {
        if ($null -eq $app -or [string]::IsNullOrWhiteSpace([string]$app.PackageId)) {
            throw [System.ArgumentException]::new("Application object must include a non-empty PackageId.", "app")
        }

        $this.AppDataLock.EnterWriteLock()
        try {
            $this.AllApplications[$app.PackageId] = $app
        }
        finally {
            $this.AppDataLock.ExitWriteLock()
        }
    }

    [hashtable]GetApplicationsCopy() {
        $this.AppDataLock.EnterReadLock()
        try {
            $copy = @{}
            foreach ($key in $this.AllApplications.Keys) {
                $copy[$key] = $this.AllApplications[$key].Clone()
            }
            return $copy
        }
        finally {
            $this.AppDataLock.ExitReadLock()
        }
    }

    [void]ClearApplications() {
        $this.AppDataLock.EnterWriteLock()
        try {
            $this.AllApplications.Clear()
        }
        finally {
            $this.AppDataLock.ExitWriteLock()
        }
    }

    [object]GetApplication([string]$packageId) {
        $this.AppDataLock.EnterReadLock()
        try {
            if ($this.AllApplications.Contains($packageId)) {
                return $this.AllApplications[$packageId]
            }
            return $null
        }
        finally {
            $this.AppDataLock.ExitReadLock()
        }
    }

    [int]GetApplicationCount() {
        $this.AppDataLock.EnterReadLock()
        try {
            return $this.AllApplications.Count
        }
        finally {
            $this.AppDataLock.ExitReadLock()
        }
    }
    #endregion

    #region UI Domain
    [hashtable]$GUI = @{}
    #endregion

    #region Runtime Operations Domain
    [System.Collections.Generic.List[object]]$OpenDocuments = [System.Collections.Generic.List[object]]::new()
    [hashtable]$ViewSortState = @{}
    [int]$UntitledCounter = 1
    [hashtable]$ActiveJobs = @{}
    #endregion

    #region Configuration Domain
    [hashtable]$CategoryMappings = @{}
    [string]$SettingsFilePath = (Join-Path (Join-Path $env:APPDATA "PowerShellAppManager") "settings.json")
    [object]$DeploymentPolicy = $null
    [string]$DeploymentPolicyPath = $null
    [hashtable]$EffectiveColors = $null
    #endregion

    #region Operations Domain
    [object]$CurrentOperation = $null
    [object]$BulkOperationProgress = $null
    [bool]$CancelBulkOp = $false
    [System.Collections.Generic.List[object]]$LastBulkFailedApplications = [System.Collections.Generic.List[object]]::new()
    [object]$LastBulkOperationReport = $null
    [System.Collections.Generic.List[object]]$OperationHistory = [System.Collections.Generic.List[object]]::new()
    [bool]$ShowDiscoveredApps = $true
    [string]$SessionId = $null
    #endregion

    #region Pin Domain
    [hashtable]$PinRegistry = @{}
    [System.Collections.ArrayList]$DeploymentHistory = [System.Collections.ArrayList]::new()
    #endregion

    #region Search Domain
    [int]$SearchOffset = 0
    [int]$SearchPageSize = 50
    [string]$LastSearchTerm = ""
    [hashtable]$SearchResults = @{}
    #endregion

#region Observability Domain
    [hashtable]$Observability = @{
        Initialized = $false
        SessionId = $null
        CorrelationId = $null
        SessionStartUtc = $null
        EventLogPath = $null
        SummaryPath = $null
        LogDirectory = $null
        MaxLogFiles = 10
        MaxEventLogSizeBytes = 10485760
        Metrics = @{}
    }

    [string]$LogFilePath = $null
    [hashtable]$_CommandCache = @{}
    [int]$DataVersion = 0
    [hashtable]$CircuitBreaker = @{
        Failures = 0
        LastFailure = $null
        IsOpen = $false
        IsHalfOpen = $false
        Threshold = 5
        TimeoutSeconds = 60
        HalfOpenMaxCalls = 3
        HalfOpenCalls = 0
    }
    #endregion

    #region Localization Domain
    [object]$Localization = $null
    [hashtable]$LocalizedStrings = @{}
    [string]$UICulture = $null
    #endregion

    #region Performance Metrics
    [System.Diagnostics.Stopwatch]$PerformanceTimer = [System.Diagnostics.Stopwatch]::StartNew()
    [System.Collections.Generic.List[object]]$PerformanceMetrics = [System.Collections.Generic.List[object]]::new()

    # PowerShell classes ignore default parameter values, so the optional argument is an overload.
    [void]RecordMetric([string]$operation, [double]$durationMs) {
        $this.RecordMetric($operation, $durationMs, $true)
    }

    [void]RecordMetric([string]$operation, [double]$durationMs, [bool]$success) {
        $metric = @{
            Operation = $operation
            DurationMs = $durationMs
            Success = $success
            Timestamp = [datetime]::UtcNow
            MemoryMB = ([System.GC]::GetTotalMemory($false) / 1MB)
        }
        $this.PerformanceMetrics.Add($metric)

        # Keep only last 1000 metrics
        if ($this.PerformanceMetrics.Count -gt 1000) {
            $this.PerformanceMetrics.RemoveAt(0)
        }
    }

    [hashtable]GetPerformanceStats() {
        if ($this.PerformanceMetrics.Count -eq 0) {
            return @{
                TotalOperations = 0
                AverageDurationMs = 0
                SuccessRate = 100
                MemoryUsageMB = 0
            }
        }

        $successCount = 0
        $totalDuration = 0

        foreach ($metric in $this.PerformanceMetrics) {
            $totalDuration += $metric.DurationMs
            if ($metric.Success) {
                $successCount++
            }
        }

        return @{
            TotalOperations = $this.PerformanceMetrics.Count
            AverageDurationMs = [Math]::Round($totalDuration / $this.PerformanceMetrics.Count, 2)
            SuccessRate = [Math]::Round(($successCount / $this.PerformanceMetrics.Count) * 100, 2)
            MemoryUsageMB = [Math]::Round(([System.GC]::GetTotalMemory($false) / 1MB), 2)
        }
    }
    #endregion

    #region State Persistence
    [void]SaveStateSnapshot([string]$filePath) {
        $snapshot = @{
            Timestamp = [datetime]::UtcNow
            DataVersion = $this.DataVersion
            ApplicationCount = $this.GetApplicationCount()
            Configuration = @{
                CategoryMappings = $this.CategoryMappings
                SettingsFilePath = $this.SettingsFilePath
                ShowDiscoveredApps = $this.ShowDiscoveredApps
            }
            Statistics = $this.GetPerformanceStats()
        }

        $json = $snapshot | ConvertTo-Json -Depth 5 -Compress
        [System.IO.File]::WriteAllText($filePath, $json, [System.Text.Encoding]::UTF8)
    }

    [void]LoadStateSnapshot([string]$filePath) {
        if (-not (Test-Path $filePath)) {
            return
        }

        try {
            $json = [System.IO.File]::ReadAllText($filePath, [System.Text.Encoding]::UTF8)
            $snapshot = $json | ConvertFrom-Json

            # Only load compatible snapshots
            if ($snapshot.DataVersion -ge 0) {
                Write-Debug "Loaded state snapshot from $filePath"
                $this.DataVersion = $snapshot.DataVersion + 1
            }
        }
        catch {
            Write-Debug "Failed to load state snapshot: $($_.Exception.Message)"
        }
    }
    #endregion

    #region Constructor
    ApplicationState() {
        $this.GUI = @{
            Window = $null
            MainTabControl = $null
            StatusMessage = $null
            OperationDetail = $null
            BrushConverter = $null
            SelectionLabel = $null
            CancelButton = $null
            RetryFailedBtn = $null
            StatusBar = $null
            StatusBarBaseRun = $null
            StatusBarUpdatesRun = $null
            StatusBarNeutralBrush = $null
            StatusBarWarningBrush = $null
            ShortcutHelpLabel = $null
            RefreshBtn = $null
            SettingsBtn = $null
            CacheBtn = $null
            UpdatesBtn = $null
            UpdatesCountRun = $null
            UpdatesPillBtn = $null
            UpdatesPillText = $null
            Wordmark = $null
            UpgradeAllBtn = $null
            ShortcutsBtn = $null
            SearchBtn = $null
            SearchBox = $null
            SearchPlaceholder = $null
            OnboardingBanner = $null
            OnboardingText = $null
            FilterCombo = $null
            NewListBtn = $null
            OpenListBtn = $null
            SaveListBtn = $null
            ExportScriptBtn = $null
            ExportInstalledBtn = $null
            ImportBtn = $null
            InstallSelectedBtn = $null
            ApplicationsList = $null
            SearchResultsList = $null
            ProgressBar = $null
        }
        $this.PinRegistry = @{}
        $this.DeploymentHistory = [System.Collections.ArrayList]::new()
    }

    # Thread-safe singleton instance
    static [ApplicationState]$Instance = $null
    static [System.Object]$_lock = [System.Object]::new()

    static [ApplicationState]GetInstance() {
        if ($null -eq [ApplicationState]::Instance) {
            [System.Threading.Monitor]::Enter([ApplicationState]::_lock)
            try {
                if ($null -eq [ApplicationState]::Instance) {
                    [ApplicationState]::Instance = [ApplicationState]::new()
                }
            }
            finally {
                [System.Threading.Monitor]::Exit([ApplicationState]::_lock)
            }
        }
        return [ApplicationState]::Instance
    }
    #endregion
}

# Backward compatibility wrapper
<#
.SYNOPSIS
    Gets the ApplicationState singleton instance.
.DESCRIPTION
    Returns the thread-safe singleton ApplicationState instance.
#>
function Get-ApplicationState {
    [CmdletBinding()]
    param()

    return [ApplicationState]::GetInstance()
}

<#
.SYNOPSIS
    Sets the global ApplicationState singleton instance.
.DESCRIPTION
    Allows replacing the default singleton with a custom instance.
.PARAMETER State
    The ApplicationState instance to set.
#>
function Set-ApplicationState {
    [CmdletBinding()]
    param([ApplicationState]$State)

    [ApplicationState]::Instance = $State
}

#endregion State Management Classes
