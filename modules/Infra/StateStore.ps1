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
$Script:StateStoreBaseline = $null
$Script:StateMaxFileBytes = 10MB
$Script:StateSaveForceTimeoutMs = 30000

$stateMutexIdentity = try {
    ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
}
catch {
    [Environment]::UserName
}
$stateMutexIdentity = $stateMutexIdentity -replace '[^A-Za-z0-9_.-]', '_'
$Script:StateSaveMutex = [System.Threading.Mutex]::new($false, "Global\WinGetAppManager_${stateMutexIdentity}_StateSave")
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

function Read-StateFileBounded {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $maxBytes = [int]$Script:StateMaxFileBytes
    $buffer = [byte[]]::new($maxBytes + 1)
    $stream = [System.IO.FileStream]::new(
        $fullPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
        ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
    try {
        $totalRead = 0
        while ($totalRead -lt $buffer.Length) {
            $read = $stream.Read($buffer, $totalRead, $buffer.Length - $totalRead)
            if ($read -eq 0) { break }
            $totalRead += $read
        }
    }
    finally {
        $stream.Dispose()
    }

    if ($totalRead -gt $maxBytes) {
        throw "State file exceeds the 10 MiB size limit."
    }

    $encoding = New-Object System.Text.UTF8Encoding($false, $true)
    $text = $encoding.GetString($buffer, 0, $totalRead)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) {
        $text = $text.Substring(1)
    }
    return $text
}

function Get-StateFileContentHash {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $stream = [System.IO.FileStream]::new(
        $fullPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
        ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($stream)
        return [System.BitConverter]::ToString($hash).Replace('-', '')
    }
    finally {
        $sha.Dispose()
        $stream.Dispose()
    }
}

function Get-StateFileHash {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    return (Get-StateFileContentHash -Path $Path).Substring(0, 12)
}

function New-StateTemporaryPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$StatePath)

    $bytes = [byte[]]::new(32)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { [void]$rng.GetBytes($bytes) }
    finally { $rng.Dispose() }
    $token = [System.BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
    $parent = Split-Path -Path $StatePath -Parent
    return Join-Path $parent ([System.IO.Path]::GetFileName($StatePath) + ".$token.tmp")
}

function Write-StateTemporaryFile {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$StatePath,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )

    $tempPath = New-StateTemporaryPath -StatePath $StatePath
    $stream = $null
    $writer = $null
    $created = $false
    try {
        # Keep the exclusive handle used for creation open while writing. Closing and reopening
        # this path would let another process replace it with a hard link between those steps.
        $stream = [System.IO.FileStream]::new(
            $tempPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::None)
        $created = $true
        $writer = [System.IO.StreamWriter]::new($stream, (New-Object System.Text.UTF8Encoding($false)))
        $writer.Write($Content)
        $writer.Flush()
        $stream.Flush($true)
        $writer.Dispose()
        $writer = $null
        $stream.Dispose()
        $stream = $null
        return $tempPath
    }
    catch {
        if ($writer) { $writer.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($created -and (Test-Path -LiteralPath $tempPath -PathType Leaf)) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Move-StateTemporaryFileToDestination {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TemporaryPath,
        [Parameter(Mandatory)][string]$DestinationPath
    )

    $destination = Get-Item -LiteralPath $DestinationPath -Force -ErrorAction SilentlyContinue
    if ($destination) {
        if ($destination.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "State backup destination is a reparse point which is not allowed: $DestinationPath"
        }
        if ($destination -isnot [System.IO.FileInfo]) {
            throw "State backup destination is not a file: $DestinationPath"
        }
        # Replace the directory entry itself; never truncate an existing hard-linked file.
        # Reflection preserves the null no-backup argument on both Windows PowerShell and .NET PowerShell.
        $replace = [System.IO.File].GetMethod('Replace', [System.Type[]]@([string], [string], [string]))
        $null = $replace.Invoke($null, [object[]]@($TemporaryPath, $DestinationPath, $null))
    }
    else {
        [System.IO.File]::Move($TemporaryPath, $DestinationPath)
    }
}

function Copy-StateFileVerified {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestinationPath
    )

    $tempPath = New-StateTemporaryPath -StatePath $DestinationPath
    $source = $null
    $stream = $null
    $sha = $null
    $created = $false
    try {
        $sourceHash = Get-StateFileContentHash -Path $SourcePath
        $source = [System.IO.FileStream]::new(
            $SourcePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
            ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
        $stream = [System.IO.FileStream]::new(
            $tempPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None)
        $created = $true
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $source.CopyTo($stream)
        $stream.Flush($true)

        # Verify both that the copied bytes match and that the source did not change mid-copy.
        $stream.Position = 0
        $copyHash = [System.BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '')
        $source.Position = 0
        $currentSourceHash = [System.BitConverter]::ToString($sha.ComputeHash($source)).Replace('-', '')
        if (-not [string]::Equals($sourceHash, $copyHash, [System.StringComparison]::Ordinal) -or
            -not [string]::Equals($sourceHash, $currentSourceHash, [System.StringComparison]::Ordinal)) {
            throw "State backup verification failed at: $DestinationPath"
        }

        $stream.Dispose()
        $stream = $null
        $source.Dispose()
        $source = $null
        $sha.Dispose()
        $sha = $null

        Move-StateTemporaryFileToDestination -TemporaryPath $tempPath -DestinationPath $DestinationPath
        $tempPath = $null
        if (-not (Test-Path -LiteralPath $DestinationPath -PathType Leaf)) {
            throw "State backup was not created at: $DestinationPath"
        }
        $backupHash = Get-StateFileContentHash -Path $DestinationPath
        if (-not [string]::Equals($sourceHash, $backupHash, [System.StringComparison]::Ordinal)) {
            throw "State backup verification failed at: $DestinationPath"
        }
    }
    catch {
        if ($sha) { $sha.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($source) { $source.Dispose() }
        if ($created -and $tempPath -and (Test-Path -LiteralPath $tempPath -PathType Leaf)) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Save-UnreadableStateCopy {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$StatePath)

    $sourceHash = Get-StateFileContentHash -Path $StatePath
    $hash = $sourceHash.Substring(0, 12)
    $preserved = $StatePath + '.unreadable-' + $hash
    $existing = Get-Item -LiteralPath $preserved -Force -ErrorAction SilentlyContinue
    $needsCopy = $true
    if ($existing) {
        if ($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Preserved state destination is a reparse point which is not allowed: $preserved"
        }
        if ($existing -isnot [System.IO.FileInfo]) {
            throw "Preserved state destination is not a file: $preserved"
        }
        $existingHash = Get-StateFileContentHash -Path $preserved
        $needsCopy = -not [string]::Equals($sourceHash, $existingHash, [System.StringComparison]::Ordinal)
    }
    if ($needsCopy) {
        Copy-StateFileVerified -SourcePath $StatePath -DestinationPath $preserved
        Write-LogMessage "The saved state could not be read by this version; a copy was kept at: $preserved" -Level Warning
    }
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

    $readable = $false
    try {
        $raw = Read-StateFileBounded -Path $StatePath
        if ([string]::IsNullOrWhiteSpace($raw)) {
            throw 'State file is empty.'
        }
        $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
        [void](Convert-ApplicationStateSchema -LoadedState $parsed)
        $readable = $true
    }
    catch {
        Write-Debug "State file is not readable by this version: $($_.Exception.Message)"
    }

    if ($readable) {
        Copy-StateFileVerified -SourcePath $StatePath -Destination ($StatePath + '.bak')
        return
    }

    Save-UnreadableStateCopy -StatePath $StatePath
}

function Get-StateDomainKeys {
    param($Value)

    if (-not $Value) { return @() }
    if ($Value -is [System.Collections.IDictionary]) { return @($Value.Keys) }
    return @($Value.PSObject.Properties.Name)
}

function Test-StateDomainContainsKey {
    param($Domain, [string]$Key)

    if (-not $Domain) { return $false }
    if ($Domain -is [System.Collections.IDictionary]) { return $Domain.Contains($Key) }
    return $null -ne $Domain.PSObject.Properties[$Key]
}

function Get-StateDomainValue {
    param($Domain, [string]$Key)

    if ($Domain -is [System.Collections.IDictionary]) { return $Domain[$Key] }
    return $Domain.$Key
}

function Test-StateDomainMap {
    param($Value)
    return ($null -ne $Value -and ($Value -is [System.Collections.IDictionary] -or $Value -is [PSCustomObject]))
}

function Test-StateDomainArray {
    param($Value)
    return ($null -ne $Value -and $Value -is [System.Collections.IList])
}

function Test-StateApplicationSnapshot {
    param($Snapshot)

    if (-not (Test-StateDomainMap -Value $Snapshot)) {
        throw 'Application snapshot must be an object.'
    }
    if (-not (Test-StateDomainContainsKey -Domain $Snapshot -Key 'PackageId')) {
        throw 'Application snapshot is missing PackageId.'
    }
    $packageId = Get-StateDomainValue -Domain $Snapshot -Key 'PackageId'
    if ($packageId -isnot [string] -or [string]::IsNullOrWhiteSpace($packageId)) {
        throw 'Application snapshot PackageId must be a non-empty string.'
    }

    foreach ($field in @('Name','Category','Priority','CurrentVersion','AvailableVersion','DesiredVersion','Publisher','Source')) {
        # Optional text fields: JSON null means absent.
        $value = Get-StateDomainValue -Domain $Snapshot -Key $field
        if ((Test-StateDomainContainsKey -Domain $Snapshot -Key $field) -and
            $null -ne $value -and $value -isnot [string]) {
            throw "Application snapshot $field must be a string."
        }
    }
    foreach ($field in @('IsInstalled','HasUpdate','IsInMyList')) {
        if ((Test-StateDomainContainsKey -Domain $Snapshot -Key $field) -and
            (Get-StateDomainValue -Domain $Snapshot -Key $field) -isnot [bool]) {
            throw "Application snapshot $field must be a boolean."
        }
    }
}

function Test-StateDocumentSnapshot {
    param($Document)

    if (-not (Test-StateDomainMap -Value $Document)) {
        throw 'State OpenDocuments entries must be objects.'
    }
    $hasStableIdentity = $false
    foreach ($field in @('FilePath','DisplayName')) {
        if (Test-StateDomainContainsKey -Domain $Document -Key $field) {
            $value = Get-StateDomainValue -Domain $Document -Key $field
            if ($null -ne $value -and $value -isnot [string]) {
                throw "State OpenDocuments $field must be a string."
            }
            if (-not [string]::IsNullOrWhiteSpace($value)) { $hasStableIdentity = $true }
        }
    }
    if (-not $hasStableIdentity) {
        throw 'State OpenDocuments entries require a non-blank FilePath or DisplayName.'
    }
    if ((Test-StateDomainContainsKey -Domain $Document -Key 'IsModified') -and
        (Get-StateDomainValue -Domain $Document -Key 'IsModified') -isnot [bool]) {
        throw 'State OpenDocuments IsModified must be a boolean.'
    }
    if (Test-StateDomainContainsKey -Domain $Document -Key 'PackageIds') {
        # Read the property directly so a one-item array is not unrolled by statement output.
        if ($Document -is [System.Collections.IDictionary]) { $packageIds = $Document['PackageIds'] }
        else { $packageIds = $Document.PackageIds }
        if (-not (Test-StateDomainArray -Value $packageIds)) {
            throw 'State OpenDocuments PackageIds must be an array.'
        }
        foreach ($packageId in $packageIds) {
            if ($packageId -isnot [string] -or [string]::IsNullOrWhiteSpace($packageId)) {
                throw 'State OpenDocuments PackageIds values must be non-empty strings.'
            }
        }
    }
    if (Test-StateDomainContainsKey -Domain $Document -Key 'Applications') {
        if ($Document -is [System.Collections.IDictionary]) { $applications = $Document['Applications'] }
        else { $applications = $Document.Applications }
        if (-not (Test-StateDomainArray -Value $applications)) {
            throw 'State OpenDocuments Applications must be an array.'
        }
        foreach ($snapshot in $applications) {
            Test-StateApplicationSnapshot -Snapshot $snapshot
        }
    }
}

function Test-ApplicationStateShape {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$LoadedState)

    if (-not (Test-StateDomainMap -Value $LoadedState)) {
        throw 'Application state must be an object.'
    }
    if ((Test-StateDomainContainsKey -Domain $LoadedState -Key 'SchemaVersion') -and
        $LoadedState.SchemaVersion -isnot [int] -and $LoadedState.SchemaVersion -isnot [long]) {
        throw 'State SchemaVersion must be an integer.'
    }

    if (Test-StateDomainContainsKey -Domain $LoadedState -Key 'Applications') {
        $applications = $LoadedState.Applications
        if (-not (Test-StateDomainMap -Value $applications)) {
            throw 'State Applications domain must be an object map.'
        }
        foreach ($key in (Get-StateDomainKeys -Value $applications)) {
            if ([string]::IsNullOrWhiteSpace([string]$key)) {
                throw 'State Applications domain contains an empty key.'
            }
            Test-StateApplicationSnapshot -Snapshot (Get-StateDomainValue -Domain $applications -Key $key)
        }
    }

    if (Test-StateDomainContainsKey -Domain $LoadedState -Key 'PinRegistry') {
        $pins = $LoadedState.PinRegistry
        if (-not (Test-StateDomainMap -Value $pins)) {
            throw 'State PinRegistry domain must be an object map.'
        }
        foreach ($key in (Get-StateDomainKeys -Value $pins)) {
            $version = Get-StateDomainValue -Domain $pins -Key $key
            if ($version -isnot [string] -or [string]::IsNullOrWhiteSpace($version)) {
                throw 'State PinRegistry values must be non-empty strings.'
            }
        }
    }

    if (Test-StateDomainContainsKey -Domain $LoadedState -Key 'DeploymentHistory') {
        $history = $LoadedState.DeploymentHistory
        if (-not (Test-StateDomainArray -Value $history)) {
            throw 'State DeploymentHistory domain must be an array.'
        }
        foreach ($entry in $history) {
            if (-not (Test-StateDomainMap -Value $entry)) {
                throw 'State DeploymentHistory entries must be objects.'
            }
            if (-not (Test-StateDomainContainsKey -Domain $entry -Key 'TimestampUtc') -or
                ((Get-StateDomainValue -Domain $entry -Key 'TimestampUtc') -isnot [string] -and
                 (Get-StateDomainValue -Domain $entry -Key 'TimestampUtc') -isnot [datetime])) {
                throw 'State DeploymentHistory TimestampUtc must be a timestamp.'
            }
            foreach ($field in @('PackageId','Operation')) {
                if (-not (Test-StateDomainContainsKey -Domain $entry -Key $field) -or
                    (Get-StateDomainValue -Domain $entry -Key $field) -isnot [string] -or
                    [string]::IsNullOrWhiteSpace((Get-StateDomainValue -Domain $entry -Key $field))) {
                    throw "State DeploymentHistory $field must be a non-empty string."
                }
            }
            if (-not (Test-StateDomainContainsKey -Domain $entry -Key 'Success') -or
                (Get-StateDomainValue -Domain $entry -Key 'Success') -isnot [bool]) {
                throw 'State DeploymentHistory Success must be a boolean.'
            }
            # Optional fields: JSON null (e.g. a result without error text) means absent.
            foreach ($field in @('Name','ErrorMessage')) {
                $value = Get-StateDomainValue -Domain $entry -Key $field
                if ((Test-StateDomainContainsKey -Domain $entry -Key $field) -and
                    $null -ne $value -and $value -isnot [string]) {
                    throw "State DeploymentHistory $field must be a string."
                }
            }
            foreach ($field in @('ExitCode','DurationMs')) {
                $value = Get-StateDomainValue -Domain $entry -Key $field
                if ((Test-StateDomainContainsKey -Domain $entry -Key $field) -and
                    $null -ne $value -and $value -isnot [int] -and
                    $value -isnot [long] -and $value -isnot [double]) {
                    throw "State DeploymentHistory $field must be numeric."
                }
            }
        }
    }

    if (Test-StateDomainContainsKey -Domain $LoadedState -Key 'OpenDocuments') {
        $documents = $LoadedState.OpenDocuments
        if (-not (Test-StateDomainArray -Value $documents)) {
            throw 'State OpenDocuments domain must be an array.'
        }
        foreach ($document in $documents) {
            Test-StateDocumentSnapshot -Document $document
        }
    }
}

function Test-StateValuesEqual {
    param($Left, $Right)

    $leftJson = ConvertTo-Json -InputObject $Left -Depth 12 -Compress
    $rightJson = ConvertTo-Json -InputObject $Right -Depth 12 -Compress
    return [string]::Equals($leftJson, $rightJson, [System.StringComparison]::Ordinal)
}

function Merge-StateApplicationSnapshots {
    param($Existing, $Baseline, [hashtable]$Local)

    $merged = @{}
    if ($Existing) {
        if ($Existing -is [System.Collections.IDictionary]) {
            foreach ($key in $Existing.Keys) { $merged[$key] = $Existing[$key] }
        }
        else {
            foreach ($property in $Existing.PSObject.Properties) { $merged[$property.Name] = $property.Value }
        }
    }
    foreach ($key in (Get-StateDomainKeys -Value $Baseline)) {
        if (-not $Local.ContainsKey($key)) { $merged.Remove($key) }
    }
    foreach ($key in $Local.Keys) {
        if ((Test-StateDomainContainsKey -Domain $Baseline -Key $key) -and
            (Test-StateValuesEqual -Left $Local[$key] -Right (Get-StateDomainValue -Domain $Baseline -Key $key))) {
            continue
        }
        $merged[$key] = $Local[$key]
    }
    return $merged
}

function Merge-StatePinRegistry {
    param($Existing, $Baseline, $Local)

    $merged = @{}
    if ($Existing) {
        if ($Existing -is [System.Collections.IDictionary]) {
            foreach ($key in $Existing.Keys) { $merged[$key] = $Existing[$key] }
        }
        else {
            foreach ($property in $Existing.PSObject.Properties) { $merged[$property.Name] = $property.Value }
        }
    }
    foreach ($key in (Get-StateDomainKeys -Value $Baseline)) {
        if (-not $Local.Contains($key)) { $merged.Remove($key) }
    }
    foreach ($key in $Local.Keys) {
        if ((Test-StateDomainContainsKey -Domain $Baseline -Key $key) -and
            (Test-StateValuesEqual -Left $Local[$key] -Right (Get-StateDomainValue -Domain $Baseline -Key $key))) {
            continue
        }
        $merged[$key] = $Local[$key]
    }
    return $merged
}

function ConvertTo-StateHistoryTimestamp {
    # PowerShell 7's ConvertFrom-Json turns ISO-8601 strings into [datetime] while in-memory entries
    # keep the 'o' string, so the same entry arrives as both. Normalize before comparing or sorting.
    param($Value)

    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed)) {
        return $parsed.ToUniversalTime()
    }
    return [datetime]::MinValue
}

function Merge-StateDeploymentHistory {
    param($Existing, $Local)

    $seen = [System.Collections.Generic.HashSet[string]]::new()
    $merged = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in @(@($Existing) + @($Local))) {
        if (-not $entry) { continue }
        $timestamp = ConvertTo-StateHistoryTimestamp -Value $entry.TimestampUtc
        $timestampKey = if ($timestamp -eq [datetime]::MinValue) { [string]$entry.TimestampUtc } else { $timestamp.Ticks }
        $key = "{0}|{1}|{2}|{3}" -f $timestampKey, $entry.PackageId, $entry.Operation, $entry.Success
        if ($seen.Add($key)) { $merged.Add($entry) }
    }
    return @($merged | Sort-Object -Property @{ Expression = { ConvertTo-StateHistoryTimestamp -Value $_.TimestampUtc } } | Select-Object -Last 500)
}

function Get-StateDocumentKey {
    param($Document)

    if (-not $Document) { return $null }
    if (-not [string]::IsNullOrWhiteSpace([string]$Document.FilePath)) { return "path:$($Document.FilePath)" }
    if (-not [string]::IsNullOrWhiteSpace([string]$Document.DisplayName)) { return "name:$($Document.DisplayName)" }
    return $null
}

function Merge-StateOpenDocumentSnapshots {
    param($Existing, $Baseline, $Local)

    foreach ($collection in @($Existing, $Baseline, $Local)) {
        if ($null -eq $collection) { continue }
        foreach ($document in @($collection)) {
            Test-StateDocumentSnapshot -Document $document
        }
    }

    $merged = [System.Collections.Generic.List[object]]::new()
    $indexes = @{}
    foreach ($document in @($Existing)) {
        if (-not $document) { continue }
        $key = Get-StateDocumentKey -Document $document
        if ($key -and $indexes.ContainsKey($key)) { $merged[$indexes[$key]] = $document }
        else {
            if ($key) { $indexes[$key] = $merged.Count }
            $merged.Add($document)
        }
    }

    $localKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $baselineDocuments = @{}
    foreach ($document in @($Baseline)) {
        $key = Get-StateDocumentKey -Document $document
        if ($key) { $baselineDocuments[$key] = $document }
    }
    foreach ($document in @($Local)) {
        $key = Get-StateDocumentKey -Document $document
        if ($key) { [void]$localKeys.Add($key) }
    }
    if ($Baseline) {
        foreach ($document in @($Baseline)) {
            $key = Get-StateDocumentKey -Document $document
            if ($key -and -not $localKeys.Contains($key)) {
                for ($i = $merged.Count - 1; $i -ge 0; $i--) {
                    if ((Get-StateDocumentKey -Document $merged[$i]) -eq $key) { $merged.RemoveAt($i) }
                }
            }
        }
    }

    $indexes = @{}
    for ($i = 0; $i -lt $merged.Count; $i++) {
        $key = Get-StateDocumentKey -Document $merged[$i]
        if ($key) { $indexes[$key] = $i }
    }

    foreach ($document in @($Local)) {
        if (-not $document) { continue }
        $key = Get-StateDocumentKey -Document $document
        if ($key -and $baselineDocuments.ContainsKey($key) -and
            (Test-StateValuesEqual -Left $document -Right $baselineDocuments[$key])) {
            continue
        }
        if ($key -and $indexes.ContainsKey($key)) { $merged[$indexes[$key]] = $document }
        else {
            if ($key) { $indexes[$key] = $merged.Count }
            $merged.Add($document)
        }
    }
    return $merged.ToArray()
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
    param([switch]$Force, [switch]$PassThru)

    $hasDirty = $Script:StateDirtyFlags.Values -contains $true
    if (-not $Force -and -not $hasDirty) {
        if ($PassThru) { return $true }
        return
    }

    $mutexAcquired = $false
    $tempPath = $null
    $domainsToSave = $null
    try {
        # A deferred save can safely skip (another one is in progress and a later one will follow); the
        # forced save on shutdown cannot, or the last changes of the session are silently lost.
        $waitMilliseconds = if ($Force) { [Math]::Max(1, [int]$Script:StateSaveForceTimeoutMs) } else { 0 }
        try {
            $mutexAcquired = $Script:StateSaveMutex.WaitOne($waitMilliseconds)
        }
        catch [System.Threading.AbandonedMutexException] {
            # The previous owner died without releasing; ownership has passed to this thread.
            $mutexAcquired = $true
        }
        if (-not $mutexAcquired) {
            if ($Force) {
                throw [System.TimeoutException]::new("State save timed out after $waitMilliseconds ms waiting for another save operation; changes were not saved.")
            }
            Write-Debug 'State save skipped - another save operation is already running.'
            if ($PassThru) { return $false }
            return
        }

        $statePath = Get-StateStorePath
        $existingState = $null
        if (Test-Path -LiteralPath $statePath -PathType Leaf) {
            try {
                $existingContent = Read-StateFileBounded -Path $statePath
                if ([string]::IsNullOrWhiteSpace($existingContent)) {
                    throw 'State file is empty.'
                }
                $existingLoaded = $existingContent | ConvertFrom-Json -ErrorAction Stop
                $existingState = (Convert-ApplicationStateSchema -LoadedState $existingLoaded).State
            }
            catch {
                Write-Debug "Unable to merge existing state during save: $($_.Exception.Message)"
                if ($Force) {
                    # A full save rebuilds every domain, but Backup-StateFileBeforeOverwrite must
                    # still preserve this exact unreadable content before the live replacement.
                    $existingState = $null
                }
                else {
                    # A dirty-domain-only save cannot safely reconstruct the other domains.
                    # Preserve the evidence and refuse the write instead of silently dropping them.
                    Save-UnreadableStateCopy -StatePath $statePath
                    throw 'Existing application state could not be read or validated; incremental save refused.'
                }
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

        $localAppSnapshots = $null
        $localPins = $null
        $localHistory = $null
        $localDocSnapshots = $null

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
            $localAppSnapshots = $appSnapshots
            $existingApplications = if ($existingState -and $existingState.PSObject.Properties['Applications']) { $existingState.Applications } else { $null }
            $baselineApplications = if ($Script:StateStoreBaseline -and $Script:StateStoreBaseline.PSObject.Properties['Applications']) { $Script:StateStoreBaseline.Applications } else { $null }
            $appSnapshots = Merge-StateApplicationSnapshots -Existing $existingApplications -Baseline $baselineApplications -Local $appSnapshots
            $stateData | Add-Member -MemberType NoteProperty -Name 'Applications' -Value $appSnapshots -Force
            $stateData | Add-Member -MemberType NoteProperty -Name 'ApplicationsSavedAtUtc' -Value ([datetime]::UtcNow.ToString('o')) -Force
        }

        if ($domainsToSave -contains 'PinRegistry') {
            $localPins = @{}
            foreach ($key in $Script:State.PinRegistry.Keys) { $localPins[$key] = $Script:State.PinRegistry[$key] }
            $existingPins = if ($existingState -and $existingState.PSObject.Properties['PinRegistry']) { $existingState.PinRegistry } else { $null }
            $baselinePins = if ($Script:StateStoreBaseline -and $Script:StateStoreBaseline.PSObject.Properties['PinRegistry']) { $Script:StateStoreBaseline.PinRegistry } else { $null }
            $mergedPins = Merge-StatePinRegistry -Existing $existingPins -Baseline $baselinePins -Local $localPins
            $stateData | Add-Member -MemberType NoteProperty -Name 'PinRegistry' -Value $mergedPins -Force
        }

        if ($domainsToSave -contains 'DeploymentHistory') {
            $localHistory = @($Script:State.DeploymentHistory)
            $existingHistory = if ($existingState -and $existingState.PSObject.Properties['DeploymentHistory']) { $existingState.DeploymentHistory } else { @() }
            $mergedHistory = @(Merge-StateDeploymentHistory -Existing $existingHistory -Local $localHistory)
            $stateData | Add-Member -MemberType NoteProperty -Name 'DeploymentHistory' -Value $mergedHistory -Force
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
            $localDocSnapshots = $docSnapshots
            $existingDocuments = if ($existingState -and $existingState.PSObject.Properties['OpenDocuments']) { $existingState.OpenDocuments } else { @() }
            $baselineDocuments = if ($Script:StateStoreBaseline -and $Script:StateStoreBaseline.PSObject.Properties['OpenDocuments']) { $Script:StateStoreBaseline.OpenDocuments } else { @() }
            $docSnapshots = @(Merge-StateOpenDocumentSnapshots -Existing $existingDocuments -Baseline $baselineDocuments -Local $docSnapshots)
            $stateData | Add-Member -MemberType NoteProperty -Name 'OpenDocuments' -Value $docSnapshots -Force
        }

        $json = $stateData | ConvertTo-Json -Depth 12
        $tempPath = Write-StateTemporaryFile -StatePath $statePath -Content $json
        Backup-StateFileBeforeOverwrite -StatePath $statePath
        Move-Item -LiteralPath $tempPath -Destination $statePath -Force -ErrorAction Stop
        $tempPath = $null

        $baselineData = [PSCustomObject]@{}
        foreach ($domain in @('Applications', 'PinRegistry', 'DeploymentHistory', 'OpenDocuments')) {
            $value = $null
            if ($domainsToSave -contains $domain) {
                switch ($domain) {
                    'Applications' { $value = $localAppSnapshots }
                    'PinRegistry' { $value = $localPins }
                    'DeploymentHistory' { $value = $localHistory }
                    'OpenDocuments' { $value = $localDocSnapshots }
                }
            }
            elseif ($Script:StateStoreBaseline -and $Script:StateStoreBaseline.PSObject.Properties[$domain]) {
                $value = $Script:StateStoreBaseline.$domain
            }
            elseif ($existingState -and $existingState.PSObject.Properties[$domain]) {
                $value = $existingState.$domain
            }
            if ($null -ne $value) {
                $baselineData | Add-Member -MemberType NoteProperty -Name $domain -Value $value
            }
        }
        $Script:StateStoreBaseline = $baselineData

        # Dirty flags for $domainsToSave were already cleared optimistically before the
        # snapshot, so there is nothing to clear here on the success path.
        Write-Debug ('Application state saved to: ' + $statePath)
        if ($PassThru) { return $true }
    }
    catch {
        # Roll back the optimistic clear so unsaved domains are retried on the next save.
        if ($domainsToSave) {
            foreach ($domain in $domainsToSave) {
                $Script:StateDirtyFlags[$domain] = $true
            }
        }
        if ($Force -and -not $mutexAcquired -and $_.Exception -is [System.TimeoutException]) {
            throw
        }
        Write-LogMessage ('Failed to save application state: ' + $_.Exception.Message) -Level Warning
        if ($tempPath -and (Test-Path -LiteralPath $tempPath)) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
        }
        if ($PassThru) { return $false }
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

    Test-ApplicationStateShape -LoadedState $LoadedState

    $schemaVersion = 1
    if (Test-StateDomainContainsKey -Domain $LoadedState -Key 'SchemaVersion') {
        $schemaVersion = [int](Get-StateDomainValue -Domain $LoadedState -Key 'SchemaVersion')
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
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        Write-Debug "No persisted state found at: $statePath"
        $Script:StateStoreBaseline = $null
        Initialize-StateStore
        return
    }

    try {
        $content = Read-StateFileBounded -Path $statePath
        if ([string]::IsNullOrWhiteSpace($content)) {
            throw 'Persisted state file is empty.'
        }

        $loaded = $content | ConvertFrom-Json -ErrorAction Stop
        $migrationResult = Convert-ApplicationStateSchema -LoadedState $loaded
        $loaded = $migrationResult.State
        $schemaVersion = $migrationResult.SchemaVersion
        $Script:StateStoreBaseline = $loaded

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
            foreach ($restoredDoc in $restoredDocs) {
                if ($restoredDoc.DisplayName -match '^Untitled-(\d+)$') {
                    $number = 0
                    if ([int]::TryParse($Matches[1], [ref]$number) -and
                        $number -ge $Script:State.UntitledCounter -and $number -lt [int]::MaxValue) {
                        # New-MyApplicationsList uses the current value before incrementing it.
                        $Script:State.UntitledCounter = $number + 1
                    }
                }
            }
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
        try { Backup-StateFileBeforeOverwrite -StatePath $statePath }
        catch { Write-LogMessage "Failed to preserve unreadable application state: $($_.Exception.Message)" -Level Warning }
        $Script:StateStoreBaseline = $null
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

    # Normalize to the shape Test-ApplicationStateShape accepts on the next load; a raw result can
    # carry nulls or non-string values that would otherwise make the whole state file unreadable.
    $exitCode = 0
    if ($null -ne $Result.ExitCode -and -not [int]::TryParse([string]$Result.ExitCode, [ref]$exitCode)) { $exitCode = -1 }
    $durationMs = [long]0
    if ($null -ne $Result.DurationMs) { [void][long]::TryParse([string]$Result.DurationMs, [ref]$durationMs) }
    $operation = [string]$Result.Operation
    if ([string]::IsNullOrWhiteSpace($operation)) { $operation = 'Unknown' }
    $packageId = [string]$Result.PackageId
    if ([string]::IsNullOrWhiteSpace($packageId)) {
        Write-Debug 'Deployment history entry skipped: result has no PackageId.'
        return
    }

    $entry = [PSCustomObject]@{
        TimestampUtc = [datetime]::UtcNow.ToString('o')
        PackageId    = $packageId
        Name         = [string]$Result.Name
        Operation    = $operation
        Success      = [bool]$Result.Success
        ExitCode     = $exitCode
        DurationMs   = $durationMs
        ErrorMessage = [string]$Result.ErrorMessage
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

    $tempPath = $null
    try {
        if (-not $OutputPath) {
            $defaultDir = Join-Path $env:APPDATA 'PowerShellAppManager\reports'
            $null = New-Item -Path $defaultDir -ItemType Directory -Force -ErrorAction Stop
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
        $parent = Split-Path -Path $OutputPath -Parent
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            throw "Deployment history output directory does not exist: $parent"
        }

        $json = $historyData | ConvertTo-Json -Depth 12
        $tempPath = Write-StateTemporaryFile -StatePath $OutputPath -Content $json
        Move-StateTemporaryFileToDestination -TemporaryPath $tempPath -DestinationPath $OutputPath
        $tempPath = $null
        Write-LogMessage ('Deployment history exported to: ' + $OutputPath) -Level Success
        return $OutputPath
    }
    catch {
        if ($tempPath -and (Test-Path -LiteralPath $tempPath)) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
        Write-LogMessage ('Failed to export deployment history: ' + $_.Exception.Message) -Level Error
        return $null
    }
}

#endregion 12 State Persistence
