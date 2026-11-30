<#
.SYNOPSIS
    Resolves a file path for a console artifact, generating a timestamped default if no path is specified.
.DESCRIPTION
    If RequestedPath is empty, creates a timestamped artifact file in the APPDATA reports directory.
    Otherwise resolves the path, validates safe path policy, and ensures parent directories exist.
.PARAMETER RequestedPath
    Optional requested output path for the artifact.
.PARAMETER ArtifactName
    The base name for the artifact file.
#>
function Resolve-ConsoleArtifactPath {
    [CmdletBinding()]
    param(
        [string]$RequestedPath,
        [Parameter(Mandatory)][string]$ArtifactName,
        [string]$Extension = '.json'
    )

if ([string]::IsNullOrWhiteSpace($RequestedPath)) {
    $reportDirectory = Join-Path $env:APPDATA "PowerShellAppManager\reports"
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $resolvedPath = [System.IO.Path]::GetFullPath((Join-Path $reportDirectory "$ArtifactName-$stamp$Extension"))
} else {
    $resolvedPath = [System.IO.Path]::GetFullPath($RequestedPath)
}

$resolvedPath = Test-SafePathPolicy -Path $resolvedPath -AllowNonExisting
$parentDirectory = [System.IO.Path]::GetDirectoryName($resolvedPath)
if ($parentDirectory -and -not (Test-Path -LiteralPath $parentDirectory)) {
    $null = [System.IO.Directory]::CreateDirectory($parentDirectory)
}

return $resolvedPath

}

<#
.SYNOPSIS
    Resolves a file path for a console checkpoint state file.
.DESCRIPTION
    If RequestedPath is empty, creates a checkpoint file in the APPDATA checkpoints directory.
    Otherwise resolves the path, validates safe path policy, and ensures parent directories exist.
.PARAMETER RequestedPath
    Optional requested path for the checkpoint file.
#>
function Resolve-ConsoleCheckpointPath {
    [CmdletBinding()]
    param([string]$RequestedPath)

if ([string]::IsNullOrWhiteSpace($RequestedPath)) {
    $checkpointDirectory = Join-Path $env:APPDATA "PowerShellAppManager\checkpoints"
    $resolvedPath = [System.IO.Path]::GetFullPath((Join-Path $checkpointDirectory "console-apply-checkpoint.json"))
} else {
    $resolvedPath = [System.IO.Path]::GetFullPath($RequestedPath)
}

$resolvedPath = Test-SafePathPolicy -Path $resolvedPath -AllowNonExisting
$parentDirectory = [System.IO.Path]::GetDirectoryName($resolvedPath)
if ($parentDirectory -and -not (Test-Path -LiteralPath $parentDirectory)) {
    $null = [System.IO.Directory]::CreateDirectory($parentDirectory)
}

return $resolvedPath

}

<#
.SYNOPSIS
    Creates a new checkpoint state object for tracking apply plan progress.
.DESCRIPTION
    Returns a PSCustomObject representing the initial state of a checkpoint for tracking
    which packages have been successfully processed during a console apply operation.
.PARAMETER OperationType
    The operation type, typically "Install" or "Uninstall".
.PARAMETER PlanId
    The unique identifier for the deployment plan.
#>
function New-ConsoleCheckpointState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$OperationType,
        [Parameter(Mandatory)][string]$PlanId
    )

return [PSCustomObject]@{
    SchemaVersion = "1.1"
    OperationType = $OperationType
    PlanId        = $PlanId
    UpdatedAtUtc  = [datetime]::UtcNow.ToString('o')
    Results       = @()
}

}

<#
.SYNOPSIS
    Loads an existing checkpoint state from disk, or returns a fresh state if none exists.
.DESCRIPTION
    Reads a checkpoint and verifies its identity. Resume callers use FailClosed so missing,
    corrupt, stale, or schema-invalid state can never silently become a fresh apply.
.PARAMETER CheckpointPath
    The path to the checkpoint JSON file.
.PARAMETER OperationType
    The expected operation type stored in the checkpoint.
.PARAMETER PlanId
    The expected plan identifier stored in the checkpoint.
.PARAMETER FailClosed
    Reject every invalid or missing checkpoint instead of returning fresh state.
#>
function ConvertFrom-ConsoleCheckpointTimestamp {
    [CmdletBinding()]
    [OutputType([System.DateTime])]
    param([AllowNull()][object]$Value)

if ($Value -is [datetime]) {
    if ($Value.Kind -ne [DateTimeKind]::Utc) { throw 'Checkpoint timestamp is not UTC.' }
    return $Value
}
if ($Value -is [System.DateTimeOffset]) { return $Value.UtcDateTime }

$parsed = [datetime]::MinValue
if (-not [datetime]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture,
    [Globalization.DateTimeStyles]::RoundtripKind, [ref]$parsed) -or $parsed.Kind -ne [DateTimeKind]::Utc) {
    throw 'Checkpoint timestamp is not a valid UTC value.'
}
return $parsed

}

function Get-ConsoleCheckpointState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CheckpointPath,
        [Parameter(Mandatory)][string]$OperationType,
        [Parameter(Mandatory)][string]$PlanId,
        [switch]$FailClosed
    )

$defaultState = New-ConsoleCheckpointState -OperationType $OperationType -PlanId $PlanId
if (-not (Test-Path -LiteralPath $CheckpointPath -PathType Leaf)) {
    if ($FailClosed) { throw "Checkpoint file '$CheckpointPath' does not exist." }
    return $defaultState
}

try {
    $content = Get-Content -LiteralPath $CheckpointPath -Raw -Encoding UTF8 -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($content)) {
        if ($FailClosed) { throw 'Checkpoint file is empty.' }
        return $defaultState
    }

    $loaded = if ($PSVersionTable.PSVersion.Major -ge 6) {
        $content | ConvertFrom-Json -NoEnumerate -ErrorAction Stop
    } else {
        $content | ConvertFrom-Json -ErrorAction Stop
    }
    if ($FailClosed -and $loaded -is [array]) { throw 'Checkpoint root must be an object.' }
    if ($loaded -is [array]) { $loaded = $loaded[0] }
    if (-not $loaded) {
        if ($FailClosed) { throw 'Checkpoint file does not contain an object.' }
        return $defaultState
    }

    if ($FailClosed) {
        if (-not $loaded.PSObject.Properties['SchemaVersion'] -or [string]$loaded.SchemaVersion -ne '1.1') {
            throw 'Checkpoint SchemaVersion is missing or unsupported.'
        }
        if (-not $loaded.PSObject.Properties['OperationType'] -or
            $loaded.OperationType -notin @('Install', 'Uninstall') -or $loaded.OperationType -ne $OperationType) {
            throw "Checkpoint OperationType does not match requested '$OperationType'."
        }
        if (-not $loaded.PSObject.Properties['PlanId'] -or [string]::IsNullOrWhiteSpace([string]$loaded.PlanId)) {
            throw 'Checkpoint PlanId is missing.'
        }
        if ($loaded.PlanId -ne $PlanId) {
            throw "Checkpoint PlanId '$($loaded.PlanId)' does not match requested '$PlanId'."
        }
        if (-not $loaded.PSObject.Properties['UpdatedAtUtc']) {
            throw 'Checkpoint UpdatedAtUtc is missing.'
        }

        $now = [datetime]::UtcNow
        $updatedAt = ConvertFrom-ConsoleCheckpointTimestamp -Value $loaded.UpdatedAtUtc
        if ($updatedAt -gt $now.AddMinutes(5)) {
            throw 'Checkpoint UpdatedAtUtc is more than five minutes in the future.'
        }
        if ($updatedAt -lt $now.AddDays(-7)) {
            throw 'Checkpoint UpdatedAtUtc is more than seven days old.'
        }
        if (-not $loaded.PSObject.Properties['Results'] -or $loaded.Results -isnot [array]) {
            throw 'Checkpoint Results must be an array.'
        }

        $seenPackageIds = @{}
        foreach ($entry in $loaded.Results) {
            if (-not $entry -or -not $entry.PSObject.Properties['PackageId'] -or
                -not (Test-ValidWinGetPackage -PackageId ([string]$entry.PackageId))) {
                throw 'Checkpoint Results contains an invalid package ID.'
            }
            $packageId = [string]$entry.PackageId
            if ($seenPackageIds.ContainsKey($packageId)) {
                throw "Checkpoint Results contains duplicate package ID '$packageId'."
            }
            $seenPackageIds[$packageId] = $true
            if (-not $entry.PSObject.Properties['Name'] -or [string]::IsNullOrWhiteSpace([string]$entry.Name) -or
                -not $entry.PSObject.Properties['Success'] -or $entry.Success -isnot [bool] -or
                -not $entry.PSObject.Properties['ExitCode'] -or
                -not ($entry.ExitCode -is [int] -or $entry.ExitCode -is [long]) -or
                -not $entry.PSObject.Properties['DurationMs'] -or
                -not ($entry.DurationMs -is [int] -or $entry.DurationMs -is [long]) -or [double]$entry.DurationMs -lt 0 -or
                -not $entry.PSObject.Properties['ErrorMessage'] -or $entry.ErrorMessage -isnot [string]) {
                throw "Checkpoint result for '$packageId' has an invalid shape."
            }
            if ($entry.PSObject.Properties['Status']) {
                if ([string]$entry.Status -notin @('Success', 'Failed') -or
                    ([string]$entry.Status -eq 'Success') -ne [bool]$entry.Success) {
                    throw "Checkpoint result for '$packageId' has an invalid status."
                }
            }
            if ($entry.PSObject.Properties['TargetFingerprint'] -and
                ($entry.TargetFingerprint -isnot [string] -or $entry.TargetFingerprint -cnotmatch '^[0-9a-f]{64}$')) {
                throw "Checkpoint result for '$packageId' has an invalid target fingerprint."
            }
            if ($entry.PSObject.Properties['UpdatedAtUtc']) {
                $entryUpdatedAt = ConvertFrom-ConsoleCheckpointTimestamp -Value $entry.UpdatedAtUtc
                if ($entryUpdatedAt -gt $now.AddMinutes(5)) {
                    throw "Checkpoint result for '$packageId' has a future UpdatedAtUtc."
                }
            }
        }

        return [PSCustomObject]@{
            SchemaVersion = '1.1'
            OperationType = $OperationType
            PlanId        = $PlanId
            UpdatedAtUtc  = $updatedAt.ToString('o')
            Results       = @($loaded.Results)
        }
    }

    if ($loaded.PSObject.Properties['OperationType'] -and $loaded.OperationType -ne $OperationType) {
        throw "Checkpoint operation '$($loaded.OperationType)' does not match requested '$OperationType'."
    }

    if (-not $loaded.PSObject.Properties['PlanId'] -or [string]::IsNullOrWhiteSpace([string]$loaded.PlanId)) {
        throw "Checkpoint is missing required plan identity metadata."
    }

    if ($loaded.PlanId -ne $PlanId) {
        Write-LogMessage "Checkpoint plan '$($loaded.PlanId)' does not match requested plan '$PlanId'; starting a fresh checkpoint." -Level Warning
        return $defaultState
    }

    $state = [PSCustomObject]@{
        SchemaVersion = "1.1"
        OperationType = $OperationType
        PlanId        = $PlanId
        UpdatedAtUtc  = [datetime]::UtcNow.ToString('o')
        Results       = @()
    }

    if ($loaded.PSObject.Properties['Results'] -and $loaded.Results) {
        $state.Results = @($loaded.Results)
    }

    return $state
}
catch {
    $msg = $_.Exception.Message
    if ($FailClosed) {
        throw "Failed to load checkpoint state '$CheckpointPath': $msg"
    }
    if ($msg -match 'Conversion from JSON|ConvertFrom-Json|Unexpected character|JSON') {
        Write-LogMessage "Corrupt checkpoint file '$CheckpointPath' -- starting fresh: $msg" -Level Warning
        return $defaultState
    }
    throw "Failed to load checkpoint state '$CheckpointPath': $msg"
}

}

function Test-ConsoleCheckpointResultFresh {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param([Parameter(Mandatory)]$Result)

if (-not $Result -or -not $Result.PSObject.Properties['UpdatedAtUtc']) { return $false }
try { $updatedAt = ConvertFrom-ConsoleCheckpointTimestamp -Value $Result.UpdatedAtUtc }
catch { return $false }
$now = [datetime]::UtcNow
return ($updatedAt -le $now.AddMinutes(5) -and $updatedAt -ge $now.AddDays(-7))

}

<#
.SYNOPSIS
    Persists the checkpoint state to disk using an atomic write operation.
.DESCRIPTION
    Updates the UpdatedAtUtc timestamp and writes the checkpoint state to the specified path
    using a temporary file and move operation to ensure atomic writes.
.PARAMETER CheckpointState
    The checkpoint state object to save.
.PARAMETER CheckpointPath
    The destination path for the checkpoint file.
#>
function New-ConsoleCheckpointEntry {
    <#
    .SYNOPSIS
        Builds one checkpoint result, typed exactly as Get-ConsoleCheckpointState -FailClosed
        requires, so a resume never rejects a checkpoint that this code wrote.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Application,
        [Parameter(Mandatory)][bool]$Success,
        [AllowNull()]$ExitCode,
        [AllowNull()]$DurationMs,
        [AllowNull()][AllowEmptyString()][string]$ErrorMessage,
        [Parameter(Mandatory)][string]$TargetFingerprint
    )

$parsedExitCode = [long]0
$exitCodeValue = if ($null -ne $ExitCode -and [long]::TryParse([string]$ExitCode, [ref]$parsedExitCode)) { $parsedExitCode } else { [long]-1 }
$parsedDuration = [long]0
if ($null -ne $DurationMs) { [void][long]::TryParse([string]$DurationMs, [ref]$parsedDuration) }
$name = [string]$Application.Name
if ([string]::IsNullOrWhiteSpace($name)) { $name = [string]$Application.PackageId }

return [PSCustomObject]@{
    Name              = $name
    PackageId         = [string]$Application.PackageId
    Success           = $Success
    ExitCode          = $exitCodeValue
    DurationMs        = [Math]::Max([long]0, $parsedDuration)
    ErrorMessage      = [string]$ErrorMessage
    Status            = if ($Success) { 'Success' } else { 'Failed' }
    UpdatedAtUtc      = [datetime]::UtcNow.ToString('o')
    TargetFingerprint = $TargetFingerprint
}

}

function Save-ConsoleCheckpointState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$CheckpointState,
        [Parameter(Mandatory)][string]$CheckpointPath
    )

try {
    $CheckpointState.UpdatedAtUtc = [datetime]::UtcNow.ToString('o')
    $json = $CheckpointState | ConvertTo-Json -Depth 8
    $tempPath = "$CheckpointPath.tmp"
    Write-Utf8NoBomFile -Path $tempPath -Content $json
    Move-Item -LiteralPath $tempPath -Destination $CheckpointPath -Force -ErrorAction Stop
}
catch {
    Write-LogMessage "Failed to write checkpoint file '$CheckpointPath': $($_.Exception.Message)" -Level Warning
    throw
}

}

<#
.SYNOPSIS
    Removes a checkpoint file from disk if it exists.
.PARAMETER CheckpointPath
    The path to the checkpoint file to remove.
#>
function Remove-ConsoleCheckpointState {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$CheckpointPath)

try {
    if (Test-Path -LiteralPath $CheckpointPath) {
        Remove-Item -LiteralPath $CheckpointPath -Force -ErrorAction SilentlyContinue
    }
}
catch {
    Write-LogMessage "Failed to remove checkpoint file '$CheckpointPath': $($_.Exception.Message)" -Level Warning
}

}

<#
.SYNOPSIS
    Converts a preflight result object into a simplified summary object.
.DESCRIPTION
    Extracts key metrics from a preflight check result including pass/fail status,
    error/warning counts, and violation counts for reporting purposes.
.PARAMETER PreflightResult
    The raw preflight result object from a preflight check.
#>
function ConvertTo-PreflightSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$PreflightResult)

$pinnedVersionViolationCount = 0
if ($PreflightResult.PSObject.Properties['PinnedVersionViolations']) {
    $pinnedVersionViolationCount = @($PreflightResult.PinnedVersionViolations).Count
}

return [PSCustomObject]@{
    Passed                   = [bool]$PreflightResult.Passed
    RequiresElevation        = [bool]$PreflightResult.RequiresElevation
    IsElevated               = [bool]$PreflightResult.IsElevated
    ErrorCount               = @($PreflightResult.Errors).Count
    WarningCount             = @($PreflightResult.Warnings).Count
    SourceViolationCount     = @($PreflightResult.SourceViolations).Count
    AllowlistViolationCount  = @($PreflightResult.AllowlistViolations).Count
    PinnedVersionViolationCount = $pinnedVersionViolationCount
    Errors                   = @($PreflightResult.Errors)
    Warnings                 = @($PreflightResult.Warnings)
}

}

<#
.SYNOPSIS
    Parses a JSON file containing application definitions and returns structured application objects.
.DESCRIPTION
    Reads a JSON file with application definitions, validates its structure, and creates ApplicationInfo
    objects for each entry. Package IDs not found in the database are tracked separately.
.PARAMETER InputFilePath
    The path to the JSON input file containing application definitions.
#>
function Get-ConsoleApplicationsFromJson {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InputFilePath)

$applications = [System.Collections.Generic.List[ApplicationInfo]]::new()
$missingPackageIds = [System.Collections.Generic.List[string]]::new()
$errors = [System.Collections.Generic.List[string]]::new()

try {
    $resolvedInputPath = [System.IO.Path]::GetFullPath($InputFilePath)
    if (-not (Test-Path -LiteralPath $resolvedInputPath -PathType Leaf)) {
        $errors.Add("JSON input file not found: $resolvedInputPath")
        return [PSCustomObject]@{
            Applications     = @()
            MissingPackageIds = @()
            Errors           = @($errors)
        }
    }

    if ($resolvedInputPath -notmatch '\.json$') {
        $errors.Add("JSON input must be a .json file: $resolvedInputPath")
        return [PSCustomObject]@{
            Applications      = @()
            MissingPackageIds = @()
            Errors            = @($errors)
        }
    }

    $jsonContent = Get-Content -LiteralPath $resolvedInputPath -Raw -Encoding UTF8
    $validation = Test-JsonValidity -JsonContent $jsonContent
    if (-not $validation.IsValid) {
        $errors.Add("Invalid JSON list file: $($validation.Error)")
        return [PSCustomObject]@{
            Applications      = @()
            MissingPackageIds = @()
            Errors            = @($errors)
        }
    }

    $parsedJson = if ($PSVersionTable.PSVersion.Major -ge 6) {
        $jsonContent | ConvertFrom-Json -NoEnumerate
    } else {
        $jsonContent | ConvertFrom-Json
    }
    $jsonApps = @()
    if ($parsedJson -is [array]) {
        $jsonApps = @($parsedJson)
    } elseif ($parsedJson.PSObject.Properties['Applications']) {
        $jsonApps = @($parsedJson.Applications)
    } elseif ($parsedJson.PSObject.Properties['PackageId']) {
        $jsonApps = @($parsedJson)
    }

    foreach ($jsonApp in $jsonApps) {
        if (-not $jsonApp.PSObject.Properties['PackageId']) {
            continue
        }

        $packageId = [string]$jsonApp.PackageId
        if ([string]::IsNullOrWhiteSpace($packageId)) {
            continue
        }
        $packageId = $packageId.Trim()

        # Validate the imported identifier against the same rules the winget-search path uses
        # (Test-ValidWinGetPackage). This is defense-in-depth: downstream argument building
        # already calls Test-ArgumentSafety, but rejecting malformed IDs here gives a clear
        # error instead of a confusing winget resolution failure.
        if ((Get-Command -Name Test-ValidWinGetPackage -ErrorAction SilentlyContinue) -and
            -not (Test-ValidWinGetPackage -PackageId $packageId)) {
            $errors.Add("Skipped invalid PackageId '$packageId' (not a valid WinGet package identifier).")
            continue
        }

        $desiredVersion = ""
        foreach ($versionProperty in @('DesiredVersion', 'VersionPin', 'Version')) {
            if ($jsonApp.PSObject.Properties[$versionProperty] -and -not [string]::IsNullOrWhiteSpace([string]$jsonApp.$versionProperty)) {
                $desiredVersion = [string]$jsonApp.$versionProperty
                break
            }
        }

        if ($Script:State.AllApplications.ContainsKey($packageId)) {
            $existingApp = $Script:State.AllApplications[$packageId].Clone()
            if (-not [string]::IsNullOrWhiteSpace($desiredVersion)) {
                $existingApp.DesiredVersion = $desiredVersion.Trim()
            }
            $applications.Add($existingApp)
            continue
        }

        $name = $packageId
        if ($jsonApp.PSObject.Properties['Name'] -and -not [string]::IsNullOrWhiteSpace([string]$jsonApp.Name)) {
            $name = [string]$jsonApp.Name
        }

        $newApp = [ApplicationInfo]::new($name.Trim(), $packageId)
        if ($jsonApp.PSObject.Properties['Source'] -and -not [string]::IsNullOrWhiteSpace([string]$jsonApp.Source)) {
            $newApp.Source = [string]$jsonApp.Source
        }
        if ($jsonApp.PSObject.Properties['Category'] -and -not [string]::IsNullOrWhiteSpace([string]$jsonApp.Category)) {
            $newApp.Category = [string]$jsonApp.Category
        }
        if ($jsonApp.PSObject.Properties['Priority'] -and -not [string]::IsNullOrWhiteSpace([string]$jsonApp.Priority)) {
            $newApp.Priority = [string]$jsonApp.Priority
        }
        if (-not [string]::IsNullOrWhiteSpace($desiredVersion)) {
            $newApp.DesiredVersion = $desiredVersion.Trim()
        }

        $applications.Add($newApp)
        $missingPackageIds.Add($packageId)
    }
}
catch {
    $errors.Add("Failed to parse JSON input file: $($_.Exception.Message)")
}

return [PSCustomObject]@{
    Applications      = $applications.ToArray()
    MissingPackageIds = @($missingPackageIds)
    Errors            = @($errors)
}

}

<#
.SYNOPSIS
    Resolves the target application set based on provided selectors.
.DESCRIPTION
    Collects applications from multiple sources including package IDs, search terms, JSON input,
    and update-only filters. Returns a structured set with applications, unresolved IDs, and
    selection hints that indicate how applications were selected.
.PARAMETER OperationType
    The operation type - "Install" or "Uninstall".
.PARAMETER PackageIds
    Array of specific package IDs to target.
.PARAMETER SearchTerm
    A search term to find applications by name.
.PARAMETER UpdatesOnly
    Switch to target only applications that have available updates.
.PARAMETER InputJsonPath
    Path to a JSON file containing application definitions.
#>
function Get-ConsoleTargetApplications {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet("Install", "Uninstall")][string]$OperationType,
        [string[]]$PackageIds = @(),
        [string]$SearchTerm = "",
        [switch]$UpdatesOnly,
        [string]$InputJsonPath
    )

$candidates = @{}
$unresolvedPackageIds = [System.Collections.Generic.List[string]]::new()
$errors = [System.Collections.Generic.List[string]]::new()
$warnings = [System.Collections.Generic.List[string]]::new()
$selectionHints = [System.Collections.Generic.List[string]]::new()
$hasNarrowSelector = $false

$addCandidate = {
    param([ApplicationInfo]$App)

    if (-not $App -or [string]::IsNullOrWhiteSpace($App.PackageId)) {
        return
    }

    $key = $App.PackageId.Trim()
    if (-not $candidates.ContainsKey($key)) {
        $candidates[$key] = $App.Clone()
        return
    }

    $existing = $candidates[$key]
    if (-not $existing.IsInstalled -and $App.IsInstalled) {
        $candidates[$key] = $App.Clone()
    } elseif (-not $existing.HasUpdate -and $App.HasUpdate) {
        $candidates[$key] = $App.Clone()
    }
}

if (-not [string]::IsNullOrWhiteSpace($InputJsonPath)) {
    $hasNarrowSelector = $true
    $fromJson = Get-ConsoleApplicationsFromJson -InputFilePath $InputJsonPath
    foreach ($errorText in $fromJson.Errors) {
        $errors.Add($errorText)
    }
    foreach ($app in $fromJson.Applications) {
        & $addCandidate -App $app
    }
    foreach ($missingId in $fromJson.MissingPackageIds) {
        $unresolvedPackageIds.Add($missingId)
    }
    $selectionHints.Add("json")
}

if ($PackageIds -and $PackageIds.Count -gt 0) {
    $hasNarrowSelector = $true
    foreach ($rawPackageId in $PackageIds) {
        if ([string]::IsNullOrWhiteSpace($rawPackageId)) {
            $errors.Add('Package ID cannot be empty or whitespace.')
            continue
        }

        $packageId = $rawPackageId.Trim()
        if ($packageId.StartsWith('-') -or -not (Test-ValidWinGetPackage -PackageId $packageId)) {
            $errors.Add("Invalid package ID '$packageId'.")
            continue
        }
        if ($Script:State.AllApplications.ContainsKey($packageId)) {
            & $addCandidate -App $Script:State.AllApplications[$packageId]
            continue
        }

        if ($OperationType -eq "Install") {
            $searchResults = Search-WinGetApplications -SearchTerm $packageId
            if ($null -eq $searchResults) {
                $errors.Add("Search failed while resolving package ID '$packageId'.")
                continue
            }
            $exactMatch = $searchResults | Where-Object { $_.PackageId -eq $packageId } | Select-Object -First 1
            if ($exactMatch) {
                & $addCandidate -App $exactMatch
                continue
            }
        }

        $unresolvedPackageIds.Add($packageId)
    }
    $selectionHints.Add("package-ids")
}

if (-not [string]::IsNullOrWhiteSpace($SearchTerm)) {
    $hasNarrowSelector = $true
    $searchResults = Search-WinGetApplications -SearchTerm $SearchTerm
    if ($null -eq $searchResults) {
        $errors.Add("Search failed for console search term '$SearchTerm'.")
    } else {
        foreach ($searchApp in $searchResults) {
            & $addCandidate -App $searchApp
        }
    }
    $selectionHints.Add("search")
}

if ($UpdatesOnly) {
    if ($hasNarrowSelector) {
        $filtered = @{}
        foreach ($key in @($candidates.Keys)) {
            $candidate = $candidates[$key]
            $desiredMismatch = $candidate.IsInstalled -and
                -not [string]::IsNullOrWhiteSpace($candidate.DesiredVersion) -and
                $candidate.DesiredVersion.Trim() -ne $candidate.CurrentVersion
            if ($candidate.HasUpdate -or $desiredMismatch) {
                $filtered[$key] = $candidate
            }
        }
        $candidates = $filtered
    } else {
        $updateApps = @($Script:State.AllApplications.Values | Where-Object {
            $_.HasUpdate -or ($_.IsInstalled -and -not [string]::IsNullOrWhiteSpace($_.DesiredVersion) -and $_.DesiredVersion.Trim() -ne $_.CurrentVersion)
        })
        foreach ($updateApp in $updateApps) {
            & $addCandidate -App $updateApp
        }
    }
    $selectionHints.Add("updates-only")
}

if ($selectionHints.Count -eq 0) {
    $warnings.Add("Explicit target selectors are required. Provide package IDs, a search term, a JSON list, or updates-only.")
}

$sortedCandidates = @($candidates.Values | Sort-Object Name, PackageId)

# The request as the user stated it. Plan identity is derived from this, not from the resolved
# candidates, whose live state (and, for updates-only, membership) changes as packages are applied.
$jsonSelector = ''
if (-not [string]::IsNullOrWhiteSpace($InputJsonPath)) {
    try { $jsonSelector = [System.IO.Path]::GetFullPath($InputJsonPath).ToLowerInvariant() }
    catch { $jsonSelector = $InputJsonPath.Trim().ToLowerInvariant() }
}
$selectors = [PSCustomObject]@{
    PackageIds  = @($PackageIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        ForEach-Object { $_.Trim().ToLowerInvariant() } | Sort-Object -Unique)
    SearchTerm  = ([string]$SearchTerm).Trim().ToLowerInvariant()
    JsonPath    = $jsonSelector
    UpdatesOnly = [bool]$UpdatesOnly
}

return [PSCustomObject]@{
    Applications       = $sortedCandidates
    UnresolvedPackageIds = @($unresolvedPackageIds | Sort-Object -Unique)
    Errors              = @($errors)
    Warnings           = @($warnings)
    SelectionHints     = @($selectionHints)
    Selectors          = $selectors
    Ring               = "All"
    RingPercent        = 100
    RingExcluded       = @()
}

}

<#
.SYNOPSIS
    Determines whether the target set was created with an explicit selector.
.DESCRIPTION
    Checks if the selection hints in the target set include one of the explicit selector
    types (json, package-ids, search, updates-only). Used to enforce that console deployments
    require explicit targeting.
.PARAMETER TargetSet
    The target application set returned from Get-ConsoleTargetApplications.
#>
function Test-ConsoleHasExplicitSelector {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$TargetSet)

$explicitHints = @('json', 'package-ids', 'search', 'updates-only')
$selectionHints = @($TargetSet.SelectionHints)
foreach ($hint in $explicitHints) {
    if ($selectionHints -contains $hint) {
        return $true
    }
}

return $false

}

<#
.SYNOPSIS
    Returns the deployment percentage for a given ring.
.DESCRIPTION
    Maps ring names (Pilot, Stage, Broad) to their corresponding deployment percentages.
    Allows override via RingPercentOverride parameter for testing or custom deployments.
.PARAMETER Ring
    The ring name - "Pilot", "Stage", "Broad", or "All".
.PARAMETER RingPercentOverride
    Optional override for the ring percentage (1-100).
#>
function Get-ConsoleRingPercent {
    [CmdletBinding()]
    [OutputType([System.Int32])]
    param(
        [Parameter(Mandatory)][string]$Ring,
        [int]$RingPercentOverride = 0
    )

if ($RingPercentOverride -lt 0 -or $RingPercentOverride -gt 100) {
    throw "Ring percentage override must be in 0..100 (0 means unset)."
}

if ($RingPercentOverride -gt 0) {
    return $RingPercentOverride
}

switch ($Ring) {
    "Pilot" { return 20 }
    "Stage" { return 60 }
    "Broad" { return 100 }
    default  { return 100 }
}

}

<#
.SYNOPSIS
    Computes a deterministic selection percentage from a seed string.
.DESCRIPTION
    Uses SHA256 hashing of the seed to produce a consistent 0-99 value. Same seed
    always produces the same percentage, enabling stable ring-based selection.
.PARAMETER Seed
    The string to hash for deterministic selection.
#>
function Get-DeterministicSelectionPercent {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Seed)

$bytes = [System.Text.Encoding]::UTF8.GetBytes($Seed)
$sha = [System.Security.Cryptography.SHA256]::Create()
try {
    $hash = $sha.ComputeHash($bytes)
    $value = [BitConverter]::ToUInt32($hash, 0)
    return ($value % 100)
}
finally {
    $sha.Dispose()
}

}

<#
.SYNOPSIS
    Applies ring-based filtering to select a subset of applications for deployment.
.DESCRIPTION
    Uses deterministic selection based on package ID to determine which applications
    fall within the target ring percentage. Applications outside the ring are marked
    as excluded but remain in the target set for reporting.
.PARAMETER TargetSet
    The target application set with applications to filter.
.PARAMETER Ring
    The deployment ring - "All", "Pilot", "Stage", or "Broad".
.PARAMETER RingPercentOverride
    Optional override for ring percentage.
#>
function Select-ConsoleDeploymentRing {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$TargetSet,
        [Parameter(Mandatory)][ValidateSet("All", "Pilot", "Stage", "Broad")][string]$Ring,
        [int]$RingPercentOverride = 0
    )

if ($RingPercentOverride -lt 0 -or $RingPercentOverride -gt 100) {
    throw "Ring percentage override must be in 0..100 (0 means unset)."
}
if ($Ring -eq "All") {
    if ($RingPercentOverride -ne 0) {
        throw 'A nonzero ring percentage override cannot be combined with Ring All.'
    }
    return $TargetSet
}

$targetPercent = Get-ConsoleRingPercent -Ring $Ring -RingPercentOverride $RingPercentOverride

$selected = [System.Collections.Generic.List[ApplicationInfo]]::new()
$excluded = [System.Collections.Generic.List[string]]::new()

foreach ($app in $TargetSet.Applications) {
    $seed = $app.PackageId.ToLowerInvariant()
    $bucket = Get-DeterministicSelectionPercent -Seed $seed
    if ($bucket -lt $targetPercent) {
        $selected.Add($app)
    } else {
        $excluded.Add($app.PackageId)
    }
}

return [PSCustomObject]@{
    Applications       = $selected.ToArray()
    UnresolvedPackageIds = @($TargetSet.UnresolvedPackageIds)
    Errors              = @($TargetSet.Errors)
    Warnings           = @($TargetSet.Warnings)
    SelectionHints     = @($TargetSet.SelectionHints + "ring-$($Ring.ToLowerInvariant())")
    Selectors          = $TargetSet.Selectors
    Ring               = $Ring
    RingPercent        = $targetPercent
    RingExcluded       = @($excluded)
}

}

function ConvertTo-ConsoleFingerprintHash {
    [CmdletBinding()]
    [OutputType([System.String])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

$sha = [System.Security.Cryptography.SHA256]::Create()
try {
    $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text))
}
finally {
    $sha.Dispose()
}
return ([System.BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())

}

function ConvertTo-ConsoleCanonicalField {
    # name=<length>:<value> per field. Length-prefixing makes the encoding unambiguous for free-form
    # values and, unlike ConvertTo-Json (which escapes < > & ' only on Windows PowerShell), yields
    # identical text on every runtime, so a checkpoint written by one can be resumed by the other.
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()][AllowEmptyCollection()]$Value
    )

$parts = foreach ($item in @($Value)) {
    $text = if ($item -is [bool]) { if ($item) { 'true' } else { 'false' } } else { [string]$item }
    "$($text.Length):$text"
}
return "$Name=" + (@($parts) -join ',')

}

<#
.SYNOPSIS
    Generates the plan identifier: a SHA256 fingerprint of the deployment request.
.DESCRIPTION
    Hashes what was asked for -- operation, ring, ring percentage, selector kinds and the selector
    values (package IDs, search term, JSON list, updates-only) -- and deliberately not the live
    package state. Applying packages changes exactly that state (and, for updates-only, which
    packages are selected), so a state-based identifier made -ConsoleResume refuse every
    checkpoint after a partial apply. Whether a recorded success may be reused is decided per
    package from Get-ConsoleApplicationTargetFingerprint instead.

    Target sets built without Selectors (callers other than Get-ConsoleTargetApplications) fall
    back to the identities of the requested packages, still excluding their state.
.PARAMETER OperationType
    The operation type - "Install" or "Uninstall".
.PARAMETER TargetSet
    The target application set to fingerprint.
#>
function Get-ConsolePlanFingerprint {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet("Install", "Uninstall")][string]$OperationType,
        [Parameter(Mandatory)]$TargetSet
    )

$lines = [System.Collections.Generic.List[string]]::new()
$lines.Add("operation=$OperationType")
$lines.Add("ring=$($TargetSet.Ring)")
$lines.Add("ringPercent=$($TargetSet.RingPercent)")

foreach ($hint in @($TargetSet.SelectionHints | Sort-Object)) {
    $lines.Add("hint=$hint")
}

$selectors = $null
if ($TargetSet.PSObject.Properties['Selectors']) { $selectors = $TargetSet.Selectors }
if ($selectors) {
    $lines.Add((ConvertTo-ConsoleCanonicalField -Name 'packageIds' -Value @(
        $selectors.PackageIds | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
            ForEach-Object { ([string]$_).Trim().ToLowerInvariant() } | Sort-Object -Unique)))
    $lines.Add((ConvertTo-ConsoleCanonicalField -Name 'searchTerm' -Value ([string]$selectors.SearchTerm).Trim().ToLowerInvariant()))
    $lines.Add((ConvertTo-ConsoleCanonicalField -Name 'jsonPath' -Value ([string]$selectors.JsonPath).Trim().ToLowerInvariant()))
    $lines.Add((ConvertTo-ConsoleCanonicalField -Name 'updatesOnly' -Value ([bool]$selectors.UpdatesOnly)))
}
else {
    $identities = @(@($TargetSet.Applications | ForEach-Object { [string]$_.PackageId }) + @($TargetSet.UnresolvedPackageIds)) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        ForEach-Object { $_.Trim().ToLowerInvariant() } | Sort-Object -Unique
    foreach ($identity in $identities) {
        $lines.Add("target=$identity")
    }
}

return (ConvertTo-ConsoleFingerprintHash -Text ($lines -join "`n"))

}

<#
.SYNOPSIS
    Fingerprints one package's live state and effective pin for checkpoint reuse.
.DESCRIPTION
    A checkpoint records this value, computed just before the package was applied. On resume a
    recorded success is reused only while the live value still matches: any external change --
    a newer update, a new pin, a changed desired version or source, an uninstall -- makes the
    package eligible for re-evaluation instead of being skipped on stale evidence. A match after a
    success means winget still reports the same pending work (an upgrade loop or a lagging
    inventory), and running it again would only repeat the same operation.
.PARAMETER OperationType
    The operation type - "Install" or "Uninstall".
.PARAMETER Application
    The application whose state is fingerprinted.
#>
function Get-ConsoleApplicationTargetFingerprint {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory)][ValidateSet("Install", "Uninstall")][string]$OperationType,
        [Parameter(Mandatory)]$Application
    )

$normalize = {
    param($Value)
    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) { return '' }
    return $text.Trim().ToLowerInvariant()
}

$registryPinVersion = ''
if ($Script:State -and $Script:State.PinRegistry) {
    foreach ($pinKey in @($Script:State.PinRegistry.Keys)) {
        if ([string]$pinKey -eq [string]$Application.PackageId) {
            $registryPinVersion = & $normalize $Script:State.PinRegistry[$pinKey]
            break
        }
    }
}

$pinnedVersion = ''
if ($Application.PSObject.Properties['PinnedVersion']) { $pinnedVersion = & $normalize $Application.PinnedVersion }

$lines = @(
    (ConvertTo-ConsoleCanonicalField -Name 'operation' -Value $OperationType)
    (ConvertTo-ConsoleCanonicalField -Name 'packageId' -Value (& $normalize $Application.PackageId))
    (ConvertTo-ConsoleCanonicalField -Name 'desiredVersion' -Value (& $normalize $Application.DesiredVersion))
    (ConvertTo-ConsoleCanonicalField -Name 'pinnedVersion' -Value $pinnedVersion)
    (ConvertTo-ConsoleCanonicalField -Name 'source' -Value (& $normalize $Application.Source))
    (ConvertTo-ConsoleCanonicalField -Name 'isInstalled' -Value ([bool]$Application.IsInstalled))
    (ConvertTo-ConsoleCanonicalField -Name 'currentVersion' -Value (& $normalize $Application.CurrentVersion))
    (ConvertTo-ConsoleCanonicalField -Name 'hasUpdate' -Value ([bool]$Application.HasUpdate))
    (ConvertTo-ConsoleCanonicalField -Name 'availableVersion' -Value (& $normalize $Application.AvailableVersion))
    (ConvertTo-ConsoleCanonicalField -Name 'registryPinVersion' -Value $registryPinVersion)
)
return (ConvertTo-ConsoleFingerprintHash -Text ($lines -join "`n"))

}

<#
.SYNOPSIS
    Creates a deployment plan with eligibility assessment and preflight checks.
.DESCRIPTION
    Evaluates each application for eligibility based on operation type, runs preflight
    validation, and produces a complete plan bundle including the plan object, eligible
    applications, and raw preflight results.
.PARAMETER TargetSet
    The target application set with applications to plan.
.PARAMETER OperationType
    The operation type - "Install" or "Uninstall".
#>
function New-ConsoleDeploymentPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$TargetSet,
        [Parameter(Mandatory)][ValidateSet("Install", "Uninstall")][string]$OperationType
    )

$planItems = [System.Collections.Generic.List[object]]::new()
$eligibleApps = [System.Collections.Generic.List[ApplicationInfo]]::new()

foreach ($app in $TargetSet.Applications) {
    $isEligible = $false
    $reason = ""

    if ($OperationType -eq "Install") {
        if (-not $app.IsInstalled) {
            $isEligible = $true
            $reason = "NotInstalled"
        } elseif ($app.HasUpdate) {
            $isEligible = $true
            $reason = "UpdateAvailable"
        } elseif (-not [string]::IsNullOrWhiteSpace($app.DesiredVersion) -and
            $app.DesiredVersion.Trim() -ne $app.CurrentVersion) {
            $isEligible = $true
            $reason = "DesiredVersionMismatch"
        } else {
            $reason = "AlreadyInstalledAndCurrent"
        }
    } else {
        if ($app.IsInstalled) {
            $isEligible = $true
            $reason = "Installed"
        } else {
            $reason = "NotInstalled"
        }
    }

    if ($isEligible) {
        $eligibleApps.Add($app)
    }

    $planItems.Add([PSCustomObject]@{
        Name             = $app.Name
        PackageId        = $app.PackageId
        DesiredVersion   = $app.DesiredVersion
        Source           = $app.Source
        IsInstalled      = $app.IsInstalled
        HasUpdate        = $app.HasUpdate
        CurrentVersion   = $app.CurrentVersion
        AvailableVersion = $app.AvailableVersion
        Eligible         = $isEligible
        Reason           = $reason
    }) | Out-Null
}

$resolutionErrors = [System.Collections.Generic.List[string]]::new()
foreach ($errorText in @($TargetSet.Errors)) {
    if (-not [string]::IsNullOrWhiteSpace([string]$errorText)) { $resolutionErrors.Add([string]$errorText) }
}
foreach ($packageId in @($TargetSet.UnresolvedPackageIds)) {
    $resolutionErrors.Add("Unresolved package ID: $packageId")
}

$preflightRaw = [PSCustomObject]@{
    OperationType       = $OperationType
    ApplicationCount    = $eligibleApps.Count
    Passed              = ($resolutionErrors.Count -eq 0)
    RequiresElevation   = $false
    IsElevated          = Test-IsElevatedSession
    Errors              = $resolutionErrors.ToArray()
    Warnings            = @($TargetSet.Warnings)
    SourceViolations    = @()
    AllowlistViolations = @()
    PinnedVersionViolations = @()
}

if ($eligibleApps.Count -gt 0) {
    $preflightRaw = Test-DeploymentPreflight -Applications $eligibleApps.ToArray() -OperationType $OperationType
    $preflightErrors = @($preflightRaw.Errors) + @($resolutionErrors)
    $preflightWarnings = @($preflightRaw.Warnings) + @($TargetSet.Warnings)
    $preflightRaw.Errors = $preflightErrors
    $preflightRaw.Warnings = $preflightWarnings
    $preflightRaw.Passed = ($preflightErrors.Count -eq 0)
}

$planFingerprint = Get-ConsolePlanFingerprint -OperationType $OperationType -TargetSet $TargetSet

$plan = [PSCustomObject]@{
    PlanId               = $planFingerprint
    PlanFingerprint      = $planFingerprint
    GeneratedAtUtc       = [datetime]::UtcNow.ToString('o')
    OperationType        = $OperationType
    SelectionHints       = @($TargetSet.SelectionHints)
    RequestedCount       = @($TargetSet.Applications).Count
    EligibleCount        = $eligibleApps.Count
    SkippedCount         = @($TargetSet.Applications).Count - $eligibleApps.Count
    UnresolvedCount      = @($TargetSet.UnresolvedPackageIds).Count
    UnresolvedPackageIds = @($TargetSet.UnresolvedPackageIds)
    Ring                 = $TargetSet.Ring
    RingPercent          = $TargetSet.RingPercent
    RingExcludedCount    = @($TargetSet.RingExcluded).Count
    RingExcluded         = @($TargetSet.RingExcluded)
    Warnings             = @($TargetSet.Warnings)
    Preflight            = ConvertTo-PreflightSummary -PreflightResult $preflightRaw
    Items                = $planItems.ToArray()
}

return [PSCustomObject]@{
    Plan                = $plan
    EligibleApplications = $eligibleApps.ToArray()
    PreflightRaw        = $preflightRaw
}

}

<#
.SYNOPSIS
    Writes the application inventory summary to the information stream.
.DESCRIPTION
    Displays statistics about installed applications, available updates, and applications
    in the user's list. Shows top 10 available updates when present.
#>
function Write-ConsoleInventorySummary {
    [CmdletBinding()]
    param()

$allApps = $Script:State.AllApplications.Values
$wingetApps = @($allApps | Where-Object { $_.Source -eq 'winget' })
$msstoreApps = @($allApps | Where-Object { $_.Source -eq 'msstore' })

Write-Information "`nApplication Statistics:" -InformationAction Continue
Write-Information ("-" * 60) -InformationAction Continue
# These content lines need -InformationAction Continue like the headers above; without it the
# default SilentlyContinue preference suppressed them, so the Statistics/Top Updates sections
# printed only their headers with no data.
Write-Information "  Installed (WinGet):      $(($wingetApps | Where-Object { $_.IsInstalled }).Count)" -InformationAction Continue
Write-Information "  Installed (MS Store):    $(($msstoreApps | Where-Object { $_.IsInstalled }).Count)" -InformationAction Continue
Write-Information "  Updates Available:       $(($allApps | Where-Object { $_.HasUpdate }).Count)" -InformationAction Continue
Write-Information "  In Lists:                $(($allApps | Where-Object { $_.IsInMyList }).Count)" -InformationAction Continue
Write-Information "  Total Discovered:        $(@($allApps).Count)" -InformationAction Continue

$updatesAvailable = @($allApps | Where-Object { $_.HasUpdate })
if ($updatesAvailable.Count -gt 0) {
    Write-Information "`nTop Updates:" -InformationAction Continue
    Write-Information ("-" * 60) -InformationAction Continue
    $updatesAvailable | Sort-Object Name | Select-Object -First 10 | ForEach-Object {
        $sourceLabel = '[WinGet]'
        if ($_.Source -eq 'msstore') { $sourceLabel = '[Store]' }
        Write-Information ("  - {0,-30} {1} {2} -> {3}" -f $_.Name, $sourceLabel, $_.CurrentVersion, $_.AvailableVersion) -InformationAction Continue
    }
}

}

<#
.SYNOPSIS
    Writes the deployment plan summary to the information stream.
.DESCRIPTION
    Displays detailed information about the plan including counts, ring settings,
    preflight warnings/errors, unresolved package IDs, and a preview of items.
.PARAMETER Plan
    The deployment plan object to summarize.
#>
function Write-ConsolePlanSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Plan)

Write-Information "`nConsole Deployment Plan" -InformationAction Continue
Write-Information ("-" * 60) -InformationAction Continue
Write-Information "  Plan ID:                 $($Plan.PlanId)" -InformationAction Continue
Write-Information "  Operation:               $($Plan.OperationType)" -InformationAction Continue
Write-Information "  Requested:               $($Plan.RequestedCount)" -InformationAction Continue
Write-Information "  Eligible:                $($Plan.EligibleCount)" -InformationAction Continue
Write-Information "  Skipped:                 $($Plan.SkippedCount)" -InformationAction Continue
Write-Information "  Unresolved:              $($Plan.UnresolvedCount)" -InformationAction Continue
Write-Information "  Ring:                    $($Plan.Ring) ($($Plan.RingPercent)%)" -InformationAction Continue
Write-Information "  Ring Excluded:           $($Plan.RingExcludedCount)" -InformationAction Continue

if ($Plan.SelectionHints.Count -gt 0) {
    Write-Information "  Selection Hints:         $($Plan.SelectionHints -join ', ')" -InformationAction Continue
}

if ($Plan.UnresolvedPackageIds.Count -gt 0) {
    Write-Information "`nUnresolved Package IDs:" -InformationAction Continue
    $Plan.UnresolvedPackageIds | Select-Object -First 10 | ForEach-Object {
        Write-Information "  - $_" -InformationAction Continue
    }
}

if ($Plan.Warnings.Count -gt 0) {
    Write-Information "`nPlan Warnings:" -InformationAction Continue
    $Plan.Warnings | ForEach-Object { Write-Information "  - $_" -InformationAction Continue }
}

if ($Plan.Preflight.WarningCount -gt 0) {
    Write-Information "`nPreflight Warnings:" -InformationAction Continue
    $Plan.Preflight.Warnings | ForEach-Object { Write-Information "  - $_" -InformationAction Continue }
}

if ($Plan.Preflight.ErrorCount -gt 0) {
    Write-Information "`nPreflight Errors:" -InformationAction Continue
    $Plan.Preflight.Errors | ForEach-Object { Write-Information "  - $_" -InformationAction Continue }
}

$previewItems = @($Plan.Items | Select-Object -First 15)
if ($previewItems.Count -gt 0) {
    Write-Information "`nPlan Preview:" -InformationAction Continue
    Write-Information ("-" * 60) -InformationAction Continue
    foreach ($item in $previewItems) {
        $statusText = "SKIP"
        if ($item.Eligible) { $statusText = "ELIGIBLE" }
        Write-Information ("  [{0}] {1} ({2}) - {3}" -f $statusText, $item.Name, $item.PackageId, $item.Reason) -InformationAction Continue
    }
    if ($Plan.Items.Count -gt $previewItems.Count) {
        Write-Information "  ... and $($Plan.Items.Count - $previewItems.Count) more" -InformationAction Continue
    }
}

}

<#
.SYNOPSIS
    Executes a deployment plan, handling checkpoints and parallel execution.
.DESCRIPTION
    Runs the deployment operations for eligible applications, supporting checkpoint-based
    resume and parallel execution. Updates the application database after completion.
.PARAMETER PlanBundle
    The plan bundle containing the plan and eligible applications.
.PARAMETER CheckpointPath
    Optional path for checkpoint state persistence.
.PARAMETER ResumeFromCheckpoint
    Switch to resume from an existing checkpoint.
#>
function Get-ConsoleApplyMutexName {
    [CmdletBinding()]
    [OutputType([System.String])]
    param([Parameter(Mandatory)][string]$CheckpointPath)

$canonicalPath = [System.IO.Path]::GetFullPath($CheckpointPath).ToUpperInvariant()
$sha = [System.Security.Cryptography.SHA256]::Create()
try {
    $hash = [System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($canonicalPath))).Replace('-', '')
}
finally {
    $sha.Dispose()
}
return "Local\WinGetAppManager_ConsoleApply_$hash"

}

function Stop-ConsoleParallelApplyResources {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Jobs,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$ProbeTickets
    )

    # Invoke-ConsoleApplyPlan still owns the apply mutex while this runs. Reap every launched
    # job before resolving admissions so a sibling cannot outlive the serialized apply scope.
    foreach ($job in @($Jobs)) {
        if ($null -eq $job) { continue }
        try {
            if ($job.State -in @('NotStarted', 'Running')) {
                Stop-Job -Id $job.Id -ErrorAction Stop
            }
        }
        catch { Write-Debug "Could not stop parallel apply job $($job.Id): $($_.Exception.Message)" }
        try {
            Wait-Job -Id $job.Id -ErrorAction Stop | Out-Null
        }
        catch { Write-Debug "Could not await parallel apply job $($job.Id): $($_.Exception.Message)" }
        try {
            Remove-Job -Id $job.Id -Force -ErrorAction Stop
        }
        catch { Write-Debug "Could not remove parallel apply job $($job.Id): $($_.Exception.Message)" }
    }

    # Normal completion already resolves its ticket through Register-CircuitBreaker*. Check
    # the live registry here so cleanup never resolves the same outstanding ticket twice.
    $tickets = Get-CircuitBreakerProbeTickets
    foreach ($ticket in @($ProbeTickets | Select-Object -Unique)) {
        if ([string]::IsNullOrWhiteSpace($ticket) -or -not $tickets.Contains($ticket)) { continue }
        try {
            [void](Resolve-CircuitBreakerProbeTicket -ProbeTicket $ticket)
        }
        catch { Write-Debug "Could not resolve parallel apply probe ticket: $($_.Exception.Message)" }
    }
}

function Invoke-ConsoleApplyPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$PlanBundle,
        [string]$CheckpointPath,
        [switch]$ResumeFromCheckpoint
    )

$resolvedCheckpointPath = Resolve-ConsoleCheckpointPath -RequestedPath $CheckpointPath
$mutex = [System.Threading.Mutex]::new($false, (Get-ConsoleApplyMutexName -CheckpointPath $resolvedCheckpointPath))
$mutexAcquired = $false
try {
    try {
        $mutexAcquired = $mutex.WaitOne(0)
    }
    catch [System.Threading.AbandonedMutexException] {
        $mutexAcquired = $true
    }
    if (-not $mutexAcquired) {
        throw "Another console apply is already using checkpoint '$resolvedCheckpointPath' (named mutex)."
    }

    return Invoke-ConsoleApplyPlanCore -PlanBundle $PlanBundle -CheckpointPath $resolvedCheckpointPath -ResumeFromCheckpoint:$ResumeFromCheckpoint
}
finally {
    try {
        if ($mutexAcquired) { $mutex.ReleaseMutex() }
    }
    finally {
        $mutex.Dispose()
    }
}

}

function Invoke-ConsoleApplyPlanCore {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$PlanBundle,
        [string]$CheckpointPath,
        [switch]$ResumeFromCheckpoint
    )

$plan = $PlanBundle.Plan
$eligibleApps = @($PlanBundle.EligibleApplications)
$operationType = $plan.OperationType
$resolvedCheckpointPath = Resolve-ConsoleCheckpointPath -RequestedPath $CheckpointPath

$startedAt = [datetime]::UtcNow
$results = [System.Collections.Generic.List[object]]::new()
$successCount = 0
$failureCount = 0
$blockedByPreflight = $false
$resumedFromCheckpoint = $false
$skippedFromCheckpointCount = 0
$attemptedCount = 0
$parallelism = [Math]::Max(1, [Math]::Min(32, $ConsoleParallelism))
$operationContext = $null

if (Get-Command -Name Start-OperationContext -ErrorAction SilentlyContinue) {
    $operationContext = Start-OperationContext -OperationName "Console.Apply.$operationType" -Metadata @{ PlanId = $plan.PlanId; Parallelism = $parallelism }
}

$checkpointState = New-ConsoleCheckpointState -OperationType $operationType -PlanId $plan.PlanId
$successfulCheckpointPackages = @{}

if ($ResumeFromCheckpoint) {
    $checkpointState = Get-ConsoleCheckpointState -CheckpointPath $resolvedCheckpointPath -OperationType $operationType -PlanId $plan.PlanId -FailClosed
    $resumedFromCheckpoint = $true

    foreach ($checkpointResult in @($checkpointState.Results)) {
        # Only a fresh success that recorded the package's pre-operation state can be reused; an
        # entry without that fingerprint cannot prove it still applies, so the package runs again.
        if ($checkpointResult.Success -eq $true -and (Test-ConsoleCheckpointResultFresh -Result $checkpointResult) -and
            $checkpointResult.PSObject.Properties['TargetFingerprint']) {
            $successfulCheckpointPackages[$checkpointResult.PackageId] = [string]$checkpointResult.TargetFingerprint
        }
    }
}

# Fingerprint every eligible package before anything runs: the checkpoint records the state a
# success was achieved from, and the skip test below compares against the same snapshot.
$targetFingerprints = @{}
foreach ($app in $eligibleApps) {
    $targetFingerprints[$app.PackageId] = Get-ConsoleApplicationTargetFingerprint -OperationType $operationType -Application $app
}

$appsToExecute = [System.Collections.Generic.List[ApplicationInfo]]::new()
foreach ($app in $eligibleApps) {
    if ($successfulCheckpointPackages.ContainsKey($app.PackageId) -and
        $successfulCheckpointPackages[$app.PackageId] -ne $targetFingerprints[$app.PackageId]) {
        Write-LogMessage "Checkpoint success for $($app.PackageId) no longer matches its current state; it will run again." -Level Info
    }
    elseif ($successfulCheckpointPackages.ContainsKey($app.PackageId)) {
        $skippedFromCheckpointCount++
        $results.Add([PSCustomObject]@{
            Name                 = $app.Name
            PackageId            = $app.PackageId
            Success              = $true
            ExitCode             = 0
            DurationMs           = 0
            ErrorMessage         = ""
            SkippedFromCheckpoint = $true
        }) | Out-Null
        continue
    }

    $appsToExecute.Add($app)
}

$runPreflight = [PSCustomObject]@{
    OperationType       = $operationType
    ApplicationCount    = $appsToExecute.Count
    Passed              = $true
    RequiresElevation   = $false
    IsElevated          = Test-IsElevatedSession
    Errors              = @()
    Warnings            = @()
    SourceViolations    = @()
    AllowlistViolations = @()
    PinnedVersionViolations = @()
}

if ($appsToExecute.Count -gt 0) {
    $runPreflight = Test-DeploymentPreflight -Applications $appsToExecute.ToArray() -OperationType $operationType
}

$planErrors = [System.Collections.Generic.List[string]]::new()
foreach ($errorText in @($plan.Preflight.Errors)) {
    if (-not [string]::IsNullOrWhiteSpace([string]$errorText)) { $planErrors.Add([string]$errorText) }
}
foreach ($packageId in @($plan.UnresolvedPackageIds)) {
    $planErrors.Add("Unresolved package ID: $packageId")
}
if ($plan.Preflight -and -not $plan.Preflight.Passed -and $planErrors.Count -eq 0) {
    $planErrors.Add('Deployment plan preflight failed.')
}
if ($planErrors.Count -gt 0) {
    $blockedByPreflight = $true
    $runPreflight.Errors = @($runPreflight.Errors) + @($planErrors)
    $runPreflight.Passed = $false
}

if (-not $blockedByPreflight) {
    if ($appsToExecute.Count -gt 0) {
        if (-not (Confirm-DeploymentPreflight -PreflightResult $runPreflight -NonInteractive -ForceWarnings:$ConsoleForce)) {
            $blockedByPreflight = $true
        }
    } elseif ($skippedFromCheckpointCount -gt 0) {
        Write-LogMessage "Every eligible application already completed in the checkpoint; nothing left to apply." -Level Info
    } else {
        Write-LogMessage "Nothing to do: no application in the plan needs this operation." -Level Info
    }
}

if (-not $blockedByPreflight) {
    if ($appsToExecute.Count -gt 0) {
        Save-ConsoleCheckpointState -CheckpointState $checkpointState -CheckpointPath $resolvedCheckpointPath
    }

    if ($appsToExecute.Count -gt 0 -and $parallelism -le 1) {
        $index = 0
        $total = $appsToExecute.Count
        foreach ($app in $appsToExecute) {
            $index++
            Write-LogMessage "[$index/$total] $operationType $($app.Name) ($($app.PackageId))" -Level Info

            $operationArgs = Get-ApplicationOperationArguments -Application $app -OperationType $operationType
            $finalArgs = Get-WinGetArguments -BaseArgs $operationArgs -CommandName $operationType.ToLowerInvariant()
            $installTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetInstall' -FallbackSeconds 300

            $opStopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $result = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $installTimeout -RetryCount 1 -RetryDelaySeconds 2
            $opStopwatch.Stop()

            $didSucceed = [bool]$result.Success
            if ($didSucceed) {
                $successCount++
                Write-LogMessage "$operationType succeeded for $($app.PackageId)." -Level Success
                if (Get-Command -Name Add-ObservabilityMetric -ErrorAction SilentlyContinue) {
                    if ($operationType -eq 'Install') {
                        Add-ObservabilityMetric -MetricName 'InstallsSucceeded'
                    } else {
                        Add-ObservabilityMetric -MetricName 'UninstallsSucceeded'
                    }
                }
            } else {
                $failureCount++
                $errorText = $result.ErrorMessage
                Write-LogMessage "$operationType failed for $($app.PackageId): $errorText" -Level Error
                if (Get-Command -Name Add-ObservabilityMetric -ErrorAction SilentlyContinue) {
                    if ($operationType -eq 'Install') {
                        Add-ObservabilityMetric -MetricName 'InstallsFailed'
                    } else {
                        Add-ObservabilityMetric -MetricName 'UninstallsFailed'
                    }
                }
            }

            $attemptedCount++

            $checkpointEntry = New-ConsoleCheckpointEntry -Application $app -Success $didSucceed `
                -ExitCode $result.ExitCode -DurationMs $opStopwatch.ElapsedMilliseconds -ErrorMessage $result.ErrorMessage `
                -TargetFingerprint $targetFingerprints[$app.PackageId]

            $previousCheckpointResults = @($checkpointState.Results | Where-Object { $_.PackageId -ne $app.PackageId })
            $checkpointState.Results = @($previousCheckpointResults + $checkpointEntry)
            Save-ConsoleCheckpointState -CheckpointState $checkpointState -CheckpointPath $resolvedCheckpointPath

            $results.Add([PSCustomObject]@{
                Name                 = $app.Name
                PackageId            = $app.PackageId
                Success              = $didSucceed
                ExitCode             = $result.ExitCode
                DurationMs           = $opStopwatch.ElapsedMilliseconds
                ErrorMessage         = $result.ErrorMessage
                SkippedFromCheckpoint = $false
            }) | Out-Null
        }
    } elseif ($appsToExecute.Count -gt 0) {
        Write-LogMessage "Executing apply with parallelism $parallelism." -Level Info
        $parallelJobs = [System.Collections.Generic.List[object]]::new()
        $parallelProbeTickets = [System.Collections.Generic.List[string]]::new()
        try {
        $pending = [System.Collections.Generic.Queue[ApplicationInfo]]::new()
        foreach ($app in $appsToExecute) {
            $pending.Enqueue($app)
        }

        $jobScript = {
            param($ExePath, $ArgString, $TimeoutSeconds, $Name, $PackageId, $ProbeTicket)

            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            try {
                $psi = New-Object System.Diagnostics.ProcessStartInfo
                $psi.FileName = $ExePath
                $psi.Arguments = $ArgString
                $psi.UseShellExecute = $false
                $psi.RedirectStandardOutput = $true
                $psi.RedirectStandardError = $true
                $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
                $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
                $psi.CreateNoWindow = $true

                $proc = [System.Diagnostics.Process]::Start($psi)
                try {
                    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
                    $stderrTask = $proc.StandardError.ReadToEndAsync()

                    if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
                        # Kill the whole tree: a bare Kill() orphans child installers (e.g. msiexec).
                        # This runs in a bare Start-Job scriptblock, so Stop-ProcessTree is out of
                        # scope here -- reap the tree inline via taskkill /T, falling back to Kill().
                        try { Start-Process -FilePath 'taskkill.exe' -ArgumentList @('/PID', "$($proc.Id)", '/T', '/F') -NoNewWindow -Wait -ErrorAction Stop | Out-Null }
                        catch { try { $proc.Kill() } catch { $null = $_ } }
                        $sw.Stop()
                        return @{ Name = $Name; PackageId = $PackageId; Success = $false; ExitCode = -1; DurationMs = $sw.ElapsedMilliseconds; ErrorMessage = "Timed out after $TimeoutSeconds second(s)."; ProbeTicket = $ProbeTicket }
                    }

                    [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($stdoutTask, $stderrTask), 5000)
                    $stdout = ""
                    $stderr = ""
                    $streamErrors = [System.Collections.Generic.List[string]]::new()
                    if ($stdoutTask.IsCompleted -and -not $stdoutTask.IsFaulted -and -not $stdoutTask.IsCanceled) {
                        $stdout = $stdoutTask.Result
                    }
                    if ($stderrTask.IsCompleted -and -not $stderrTask.IsFaulted -and -not $stderrTask.IsCanceled) {
                        $stderr = $stderrTask.Result
                    }

                    $sw.Stop()
                    $exitCode = $proc.ExitCode
                    $errorMessage = ""
                    if ($exitCode -ne 0) {
                        $errorMessage = "$stderr"
                        if ([string]::IsNullOrWhiteSpace($errorMessage)) {
                            $errorMessage = "$stdout"
                        }
                    }
                    if ($streamErrors.Count -gt 0) {
                        if ([string]::IsNullOrWhiteSpace($errorMessage)) {
                            $errorMessage = ($streamErrors -join '; ')
                        } else {
                            $errorMessage += "; " + ($streamErrors -join '; ')
                        }
                    }

                    return @{ Name = $Name; PackageId = $PackageId; Success = ($exitCode -eq 0); ExitCode = $exitCode; DurationMs = $sw.ElapsedMilliseconds; ErrorMessage = $errorMessage; ProbeTicket = $ProbeTicket }
                }
                finally {
                    # Resource leak fix: Dispose process to release handles
                    if ($proc) { $proc.Dispose() }
                }
            }
            catch {
                $sw.Stop()
                return @{ Name = $Name; PackageId = $PackageId; Success = $false; ExitCode = -1; DurationMs = $sw.ElapsedMilliseconds; ErrorMessage = $_.Exception.Message; ProbeTicket = $ProbeTicket }
            }
        }

        # Same trusted resolver as every other winget call: an elevated apply must not launch
        # whichever winget.exe comes first on PATH.
        $wingetPath = Get-WinGetExecutablePath
        if ([string]::IsNullOrWhiteSpace($wingetPath)) {
            throw "A trusted WinGet executable was not found. Cannot execute parallel apply."
        }
        $installTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetInstall' -FallbackSeconds 300
        $appsByPackageId = @{}
        $remainingRetries = @{}
        foreach ($app in $appsToExecute) {
            $appsByPackageId[$app.PackageId] = $app
            $remainingRetries[$app.PackageId] = 1
        }
        $batchIndex = 0
        while ($pending.Count -gt 0) {
            $batchIndex++
            $activeJobs = [System.Collections.Generic.List[object]]::new()
            $jobApplications = @{}
            $jobProbeTickets = @{}
            $batchSize = [Math]::Min($parallelism, $pending.Count)

            for ($i = 0; $i -lt $batchSize; $i++) {
                $app = $pending.Dequeue()
                $operationArgs = Get-ApplicationOperationArguments -Application $app -OperationType $operationType
                $finalArgs = Get-WinGetArguments -BaseArgs $operationArgs -CommandName $operationType.ToLowerInvariant()
                $argString = ConvertTo-WinGetArgumentString -Arguments $finalArgs

                $admission = Test-CircuitBreaker
                if (-not $admission.CanExecute) {
                    $failureCount++
                    $message = "Circuit breaker is $($admission.State); $operationType was not started for $($app.PackageId)."
                    Write-LogMessage $message -Level Error
                    $results.Add([PSCustomObject]@{
                        Name = $app.Name; PackageId = $app.PackageId; Success = $false; ExitCode = -1
                        DurationMs = 0; ErrorMessage = $message; SkippedFromCheckpoint = $false
                    }) | Out-Null
                    continue
                }

                $probeTicket = [string]$admission.ProbeTicket
                if (-not [string]::IsNullOrWhiteSpace($probeTicket)) {
                    $parallelProbeTickets.Add($probeTicket)
                }
                Write-LogMessage "[batch $batchIndex] Queueing $operationType for $($app.PackageId)." -Level Info
                if (Get-Command -Name Add-ObservabilityMetric -ErrorAction SilentlyContinue) {
                    Add-ObservabilityMetric -MetricName 'CommandsExecuted'
                }
                $job = Start-Job -ScriptBlock $jobScript -ArgumentList $wingetPath, $argString, $installTimeout, $app.Name, $app.PackageId, $probeTicket
                $parallelJobs.Add($job)
                $activeJobs.Add($job) | Out-Null
                $jobApplications[$job.Id] = $app
                $jobProbeTickets[$job.Id] = $probeTicket
            }

            foreach ($job in $activeJobs) {
                $app = $jobApplications[$job.Id]
                $jobCompleted = Wait-Job -Id $job.Id -Timeout ($installTimeout + 5)
                if ($jobCompleted) {
                    $received = @(Receive-Job -Id $job.Id)
                    $result = $received | Where-Object {
                        $_ -and (($_ -is [System.Collections.IDictionary] -and $_.Contains('PackageId')) -or $_.PSObject.Properties['PackageId'])
                    } | Select-Object -Last 1
                }
                else {
                    Stop-Job -Id $job.Id -ErrorAction SilentlyContinue
                    $result = @{
                        Name = $app.Name
                        PackageId = $app.PackageId
                        Success = $false
                        ExitCode = -1
                        DurationMs = ($installTimeout + 5) * 1000
                        ErrorMessage = "Timed out after $installTimeout second(s)."
                        Retryable = $false
                    }
                }
                Remove-Job -Id $job.Id -Force -ErrorAction SilentlyContinue
                if (-not $result) {
                    $result = @{
                        Name = $app.Name
                        PackageId = $app.PackageId
                        Success = $false
                        ExitCode = -1
                        DurationMs = 0
                        ErrorMessage = 'Parallel job returned no result.'
                    }
                }

                $probeTicket = [string]$jobProbeTickets[$job.Id]
                $didSucceed = [bool]$result.Success
                if ($didSucceed) {
                    Register-CircuitBreakerSuccess -ProbeTicket $probeTicket
                }
                elseif (Test-WinGetServiceFailure -ExitCode $result.ExitCode -ErrorMessage $result.ErrorMessage) {
                    Register-CircuitBreakerFailure -Context "WinGetExitCode_$($result.ExitCode)" -ProbeTicket $probeTicket
                }
                else {
                    Register-CircuitBreakerSuccess -ProbeTicket $probeTicket
                }
                $parallelJobs.Remove($job) | Out-Null

                if (-not $didSucceed) {
                    $packageId = [string]$result.PackageId
                    $isTransient = Test-TransientWinGetFailure -ExitCode $result.ExitCode -ErrorMessage $result.ErrorMessage
                    if ($isTransient -and $result.Retryable -ne $false -and $remainingRetries[$packageId] -gt 0) {
                        $remainingRetries[$packageId]--
                        Write-LogMessage "$operationType failed transiently for $packageId; retrying." -Level Warning
                        Start-Sleep -Seconds 2
                        $pending.Enqueue($appsByPackageId[$packageId])
                        continue
                    }
                }
                if ($didSucceed) {
                    $successCount++
                    Write-LogMessage "$operationType succeeded for $($result.PackageId)." -Level Success
                    if (Get-Command -Name Add-ObservabilityMetric -ErrorAction SilentlyContinue) {
                        if ($operationType -eq 'Install') {
                            Add-ObservabilityMetric -MetricName 'InstallsSucceeded'
                        } else {
                            Add-ObservabilityMetric -MetricName 'UninstallsSucceeded'
                        }
                    }
                } else {
                    $failureCount++
                    Write-LogMessage "$operationType failed for $($result.PackageId): $($result.ErrorMessage)" -Level Error
                    if (Get-Command -Name Add-ObservabilityMetric -ErrorAction SilentlyContinue) {
                        if ($operationType -eq 'Install') {
                            Add-ObservabilityMetric -MetricName 'InstallsFailed'
                        } else {
                            Add-ObservabilityMetric -MetricName 'UninstallsFailed'
                        }
                    }
                }

                $attemptedCount++

                $checkpointEntry = New-ConsoleCheckpointEntry -Application $app -Success $didSucceed `
                    -ExitCode $result.ExitCode -DurationMs $result.DurationMs -ErrorMessage $result.ErrorMessage `
                    -TargetFingerprint $targetFingerprints[$app.PackageId]

                $previousCheckpointResults = @($checkpointState.Results | Where-Object { $_.PackageId -ne $result.PackageId })
                $checkpointState.Results = @($previousCheckpointResults + $checkpointEntry)
                Save-ConsoleCheckpointState -CheckpointState $checkpointState -CheckpointPath $resolvedCheckpointPath

                $results.Add([PSCustomObject]@{
                    Name                  = $result.Name
                    PackageId             = $result.PackageId
                    Success               = $didSucceed
                    ExitCode              = $result.ExitCode
                    DurationMs            = $result.DurationMs
                    ErrorMessage          = $result.ErrorMessage
                    SkippedFromCheckpoint = $false
                }) | Out-Null
            }
        }
        }
        catch {
            Stop-ConsoleParallelApplyResources -Jobs $parallelJobs -ProbeTickets $parallelProbeTickets
            throw
        }
    }

    if ($appsToExecute.Count -gt 0) {
        Update-ApplicationDatabase | Out-Null
    }
}

# Nothing eligible (e.g. -ConsoleUpdatesOnly when everything is current) means the requested state
# already holds, so it succeeds; NothingToDo lets automation tell it apart from applied work.
# Unresolved package IDs and failed searches are plan errors and set $blockedByPreflight above.
$applySucceeded = (-not $blockedByPreflight -and $failureCount -eq 0)
$nothingToDo = ($applySucceeded -and $attemptedCount -eq 0 -and $skippedFromCheckpointCount -eq 0)

if ($applySucceeded) {
    Remove-ConsoleCheckpointState -CheckpointPath $resolvedCheckpointPath
}

if ($operationContext -and (Get-Command -Name Complete-OperationContext -ErrorAction SilentlyContinue)) {
    Complete-OperationContext -Context $operationContext -Success:$applySucceeded -Metadata @{ Attempted = $attemptedCount; Succeeded = $successCount; Failed = $failureCount }
}

$completedAt = [datetime]::UtcNow

return [PSCustomObject]@{
    RunId                = [guid]::NewGuid().ToString()
    PlanId               = $plan.PlanId
    OperationType        = $operationType
    StartedAtUtc         = $startedAt.ToString('o')
    CompletedAtUtc       = $completedAt.ToString('o')
    MachineName          = $env:COMPUTERNAME
    UserName             = "$env:USERDOMAIN\$env:USERNAME"
    RequestedCount       = $plan.RequestedCount
    EligibleCount        = $plan.EligibleCount
    AttemptedCount       = $attemptedCount
    Parallelism          = $parallelism
    SuccessCount         = $successCount
    FailureCount         = $failureCount
    Success              = $applySucceeded
    NothingToDo          = $nothingToDo
    BlockedByPreflight   = $blockedByPreflight
    ResumedFromCheckpoint = $resumedFromCheckpoint
    CheckpointPath       = $resolvedCheckpointPath
    SkippedFromCheckpointCount = $skippedFromCheckpointCount
    UnresolvedPackageIds = @($plan.UnresolvedPackageIds)
    Ring                 = $plan.Ring
    RingPercent          = $plan.RingPercent
    RingExcluded         = @($plan.RingExcluded)
    SelectionHints       = @($plan.SelectionHints)
    Preflight            = ConvertTo-PreflightSummary -PreflightResult $runPreflight
    Results              = $results.ToArray()
}

}

<#
.SYNOPSIS
    Exports an artifact object to a JSON file.
.DESCRIPTION
    Resolves the output path and writes the artifact object as formatted JSON.
    Used for exporting plan reports and apply reports.
.PARAMETER Artifact
    The artifact object to export.
.PARAMETER ArtifactName
    The base name for the artifact file.
.PARAMETER OutputPath
    Optional output path; defaults to timestamped path in APPDATA reports directory.
#>
function Export-ConsoleArtifact {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Artifact,
        [Parameter(Mandatory)][string]$ArtifactName,
        [string]$OutputPath
    )

try {
    $resolvedPath = Resolve-ConsoleArtifactPath -RequestedPath $OutputPath -ArtifactName $ArtifactName
    $json = $Artifact | ConvertTo-Json -Depth 10
    Write-Utf8NoBomFile -Path $resolvedPath -Content $json
    Write-LogMessage "Wrote $ArtifactName artifact to: $resolvedPath" -Level Success
    return $resolvedPath
}
catch {
    Write-LogMessage "Failed to write $ArtifactName artifact: $($_.Exception.Message)" -Level Error
    return $null
}

}

<#
.SYNOPSIS
    Initializes the console context including prerequisites, settings, and database.
.DESCRIPTION
    Validates prerequisites, checks WinGet capabilities, loads application settings,
    and refreshes the application database. Returns false if initialization fails.
#>
function Initialize-ConsoleContext {
    [CmdletBinding()]
    param()

if (-not (Test-Prerequisites)) {
    return $false
}

Test-WinGetCapabilities | Out-Null

$settings = Get-ApplicationSettings
$Script:State.CategoryMappings = $settings.CategoryMappings
Initialize-CategoryPatterns -CategoryMappings $settings.CategoryMappings

Update-ApplicationDatabase | Out-Null
return $true

}

<#
.SYNOPSIS
    Initializes the lightweight console context for advanced WinGet tools.
.DESCRIPTION
    Validates WinGet availability and capability flags without refreshing the
    application database. Package author tools and DSC resource discovery should
    not pay the deployment inventory refresh cost.
#>
function Initialize-ConsoleToolContext {
    [CmdletBinding()]
    param()

if (-not (Test-Prerequisites)) {
    return $false
}

Test-WinGetCapabilities | Out-Null
return $true

}

<#
.SYNOPSIS
    Runs winget hash from console mode.
.DESCRIPTION
    Generates the installer SHA256 hash for package-author workflows. Optional
    MSIX mode asks WinGet to include the MSIX signature hash as well.
#>
function Invoke-ConsoleHashTool {
    [CmdletBinding()]
    param()

try {
    if ([string]::IsNullOrWhiteSpace($ConsoleToolPath)) {
        Write-LogMessage "Hash requires -ConsoleToolPath pointing to a local installer file." -Level Error
        return $false
    }

    $result = Get-WinGetInstallerHash -FilePath $ConsoleToolPath -Msix:$ConsoleMsix
    if ($result.Output) {
        Write-Information $result.Output -InformationAction Continue
    }

    if ($result.Success) {
        Write-LogMessage "Installer hash generated successfully." -Level Success
        return $true
    }

    Write-LogMessage "Installer hash failed: $($result.ErrorMessage)" -Level Error
    return $false
}
catch {
    Write-LogMessage "Installer hash failed: $($_.Exception.Message)" -Level Error
    return $false
}

}

<#
.SYNOPSIS
    Runs winget validate from console mode.
.DESCRIPTION
    Validates a local WinGet package manifest for package-author workflows.
#>
function Invoke-ConsoleValidateTool {
    [CmdletBinding()]
    param()

try {
    if ([string]::IsNullOrWhiteSpace($ConsoleToolPath)) {
        Write-LogMessage "Validate requires -ConsoleToolPath pointing to a manifest file or manifest directory." -Level Error
        return $false
    }

    $result = Test-WinGetManifest -ManifestPath $ConsoleToolPath -PassThru
    if ($result.Output) {
        Write-Information $result.Output -InformationAction Continue
    }

    if ($result.Success) {
        Write-LogMessage "Manifest validation succeeded." -Level Success
        return $true
    }

    if ($result.ErrorMessage) {
        Write-LogMessage "Manifest validation failed: $($result.ErrorMessage)" -Level Error
    }
    else {
        Write-LogMessage "Manifest validation failed." -Level Error
    }
    return $false
}
catch {
    Write-LogMessage "Manifest validation failed: $($_.Exception.Message)" -Level Error
    return $false
}

}

<#
.SYNOPSIS
    Runs winget dscv3 resource manifest export from console mode.
.DESCRIPTION
    Exports DSC v3 resource metadata for advanced configuration discovery only.
    This does not apply DSC state.
#>
function Invoke-ConsoleDscV3Tool {
    [CmdletBinding()]
    param()

try {
    $resource = if ([string]::IsNullOrWhiteSpace($ConsoleDscResource)) { 'package' } else { $ConsoleDscResource }
    $outputDirectory = $ConsoleDscOutputDirectory

    if (-not [string]::IsNullOrWhiteSpace($outputDirectory)) {
        $outputDirectory = Test-SafePathPolicy -Path $outputDirectory -AllowDirectory -AllowNonExisting
        if (-not (Test-Path -LiteralPath $outputDirectory -PathType Container)) {
            $null = [System.IO.Directory]::CreateDirectory($outputDirectory)
        }
    }

    $result = Export-WinGetDscV3Resource -Resource $resource -OutputDirectory $outputDirectory -PassThru
    if ($result.Output) {
        Write-Information $result.Output -InformationAction Continue
    }

    if ($result.Success) {
        $target = if ([string]::IsNullOrWhiteSpace($outputDirectory)) { 'stdout' } else { $outputDirectory }
        Write-LogMessage "DSC v3 resource manifest exported for '$resource' to $target." -Level Success
        return $true
    }

    if ($result.ErrorMessage) {
        Write-LogMessage "DSC v3 resource manifest export failed for '$resource': $($result.ErrorMessage)" -Level Error
    }
    else {
        Write-LogMessage "DSC v3 resource manifest export failed for '$resource'." -Level Error
    }
    return $false
}
catch {
    Write-LogMessage "DSC v3 resource manifest export failed: $($_.Exception.Message)" -Level Error
    return $false
}

}

function Test-ConsoleRequiredValue {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory)][string]$Description
    )

if (-not (Test-WinGetOptionValue -Value $Value -Description $Description)) {
    Write-LogMessage "$Description must be non-empty and cannot begin with a dash or contain unsafe characters." -Level Error
    return $false
}

return $true

}

function Write-ConsoleToolOutput {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Title,
        [AllowNull()]$Data
    )

Write-Information "`n$Title" -InformationAction Continue
Write-Information ("-" * 60) -InformationAction Continue

if ($null -eq $Data) {
    Write-Information "  (no output)" -InformationAction Continue
    return
}

$items = @($Data)
if ($items.Count -eq 0) {
    Write-Information "  (no rows)" -InformationAction Continue
    return
}

$json = $items | ConvertTo-Json -Depth 8
Write-Information $json -InformationAction Continue

}

<#
.SYNOPSIS
    Runs native winget source management from console mode.
.DESCRIPTION
    Exposes source list/add/edit/update/remove/reset/export without refreshing
    the deployment inventory. Source add/remove/reset may still require
    administrator privileges according to WinGet.
#>
function Invoke-ConsoleSourceTool {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

try {
    $subAction = if ([string]::IsNullOrWhiteSpace($ConsoleSubAction)) { 'List' } else { $ConsoleSubAction }

    switch ($subAction) {
        'List' {
            $sources = @(Get-WinGetSources -ThrowOnError)
            Write-ConsoleToolOutput -Title 'WinGet Sources' -Data $sources
            return $true
        }
        'Add' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleSourceName -Description 'ConsoleSourceName')) { return $false }
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleSourceArgument -Description 'ConsoleSourceArgument')) { return $false }

            $sourceParams = @{
                Name     = $ConsoleSourceName
                Argument = $ConsoleSourceArgument
            }
            if (-not [string]::IsNullOrWhiteSpace($ConsoleSourceType)) {
                $sourceParams['Type'] = $ConsoleSourceType
            }
            if (-not [string]::IsNullOrWhiteSpace($ConsoleSourceTrustLevel)) {
                $sourceParams['TrustLevel'] = $ConsoleSourceTrustLevel
            }
            if (-not [string]::IsNullOrWhiteSpace($ConsoleSourceHeader)) {
                $sourceParams['Header'] = $ConsoleSourceHeader
            }
            if ($null -ne $ConsoleSourceExplicit -and [bool]$ConsoleSourceExplicit) {
                $sourceParams['Explicit'] = $true
            }

            return (Add-WinGetSource @sourceParams)
        }
        'Edit' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleSourceName -Description 'ConsoleSourceName')) { return $false }
            if ($null -eq $ConsoleSourceExplicit -and [string]::IsNullOrWhiteSpace($ConsoleSourceHeader)) {
                Write-LogMessage 'Source edit requires -ConsoleSourceExplicit or -ConsoleSourceHeader.' -Level Error
                return $false
            }

            $editParams = @{ Name = $ConsoleSourceName }
            if ($null -ne $ConsoleSourceExplicit) {
                $editParams['Explicit'] = $ConsoleSourceExplicit
            }
            if (-not [string]::IsNullOrWhiteSpace($ConsoleSourceHeader)) {
                $editParams['Header'] = $ConsoleSourceHeader
            }

            return (Edit-WinGetSource @editParams)
        }
        'Update' {
            if ($null -ne $ConsoleSourceName -and $ConsoleSourceName -ne '' -and
                -not (Test-ConsoleRequiredValue -Value $ConsoleSourceName -Description 'ConsoleSourceName')) { return $false }
            return (Update-WinGetSource -Name $ConsoleSourceName)
        }
        'Remove' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleSourceName -Description 'ConsoleSourceName')) { return $false }
            return (Remove-WinGetSource -Name $ConsoleSourceName)
        }
        'Reset' {
            if ($null -ne $ConsoleSourceName -and $ConsoleSourceName -ne '' -and
                -not (Test-ConsoleRequiredValue -Value $ConsoleSourceName -Description 'ConsoleSourceName')) { return $false }
            return (Reset-WinGetSource -Name $ConsoleSourceName -Force:$ConsoleForce)
        }
        'Export' {
            if ($null -ne $ConsoleSourceName -and $ConsoleSourceName -ne '' -and
                -not (Test-ConsoleRequiredValue -Value $ConsoleSourceName -Description 'ConsoleSourceName')) { return $false }
            $result = Export-WinGetSource -Name $ConsoleSourceName
            if (-not $result.Success) { return $false }
            if ([string]::IsNullOrWhiteSpace([string]$result.Output)) {
                if (-not [string]::IsNullOrWhiteSpace($ConsoleSourceExportPath)) {
                    Write-LogMessage 'Source export returned no output; no file was written.' -Level Error
                    return $false
                }
                return $true
            }
            if ([string]::IsNullOrWhiteSpace($ConsoleSourceExportPath)) {
                Write-Information $result.Output -InformationAction Continue
            }
            else {
                $resolvedPath = Test-SafePathPolicy -Path $ConsoleSourceExportPath -AllowNonExisting
                $parentDirectory = [System.IO.Path]::GetDirectoryName($resolvedPath)
                if ($parentDirectory -and -not (Test-Path -LiteralPath $parentDirectory)) {
                    $null = [System.IO.Directory]::CreateDirectory($parentDirectory)
                }
                Write-Utf8NoBomFile -Path $resolvedPath -Content $result.Output
                Write-LogMessage "Source export written to: $resolvedPath" -Level Success
            }
            return $true
        }
        default {
            Write-LogMessage "Unsupported Source sub-action: $subAction" -Level Error
            return $false
        }
    }
}
catch {
    Write-LogMessage "Source action failed: $($_.Exception.Message)" -Level Error
    return $false
}

}

<#
.SYNOPSIS
    Runs native winget pin management from console mode.
.DESCRIPTION
    Exposes pin list/add/remove/reset as native WinGet upgrade constraints,
    separate from the application's local desired-version policy.
#>
function Invoke-ConsolePinTool {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

try {
    $subAction = if ([string]::IsNullOrWhiteSpace($ConsoleSubAction)) { 'List' } else { $ConsoleSubAction }

    switch ($subAction) {
        'List' {
            if ($null -ne $ConsolePinPackageId -and $ConsolePinPackageId -ne '' -and
                -not (Test-ConsoleRequiredValue -Value $ConsolePinPackageId -Description 'ConsolePinPackageId')) { return $false }
            if ($null -ne $ConsolePinSource -and $ConsolePinSource -ne '' -and
                -not (Test-ConsoleRequiredValue -Value $ConsolePinSource -Description 'ConsolePinSource')) { return $false }
            $pins = @(Get-WinGetPins -PackageId $ConsolePinPackageId -Source $ConsolePinSource -ThrowOnError)
            Write-ConsoleToolOutput -Title 'Native WinGet Pins' -Data $pins
            return $true
        }
        'Add' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsolePinPackageId -Description 'ConsolePinPackageId')) { return $false }
            if ($ConsolePinBlocking -and -not [string]::IsNullOrWhiteSpace($ConsolePinVersion)) {
                Write-LogMessage 'Pin add cannot combine -ConsolePinBlocking with -ConsolePinVersion gating.' -Level Error
                return $false
            }

            return (Add-WinGetPin -PackageId $ConsolePinPackageId -Version $ConsolePinVersion -Source $ConsolePinSource -Blocking:$ConsolePinBlocking -Installed:$ConsolePinInstalled -Force:$ConsoleForce)
        }
        'Remove' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsolePinPackageId -Description 'ConsolePinPackageId')) { return $false }
            return (Remove-WinGetPin -PackageId $ConsolePinPackageId -Source $ConsolePinSource -Installed:$ConsolePinInstalled)
        }
        'Reset' {
            if ($null -ne $ConsolePinSource -and $ConsolePinSource -ne '' -and
                -not (Test-ConsoleRequiredValue -Value $ConsolePinSource -Description 'ConsolePinSource')) { return $false }
            return (Reset-WinGetPins -Source $ConsolePinSource -Force:$ConsoleForce)
        }
        default {
            Write-LogMessage "Unsupported Pin sub-action: $subAction" -Level Error
            return $false
        }
    }
}
catch {
    Write-LogMessage "Pin action failed: $($_.Exception.Message)" -Level Error
    return $false
}

}

<#
.SYNOPSIS
    Runs winget settings entry points from console mode.
.DESCRIPTION
    Opens or exports user settings and delegates administrator set/reset to
    service wrappers that enforce elevated-session checks.
#>
function Invoke-ConsoleSettingsTool {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

try {
    $subAction = if ([string]::IsNullOrWhiteSpace($ConsoleSubAction) -or $ConsoleSubAction -eq 'List') { 'Export' } else { $ConsoleSubAction }

    switch ($subAction) {
        'Open' {
            $result = Open-WinGetUserSettings
            return [bool]$result.Success
        }
        'Export' {
            $result = Export-WinGetSettings
            if ($result.Output) {
                Write-Information $result.Output -InformationAction Continue
            }
            return [bool]$result.Success
        }
        'Set' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleSettingName -Description 'ConsoleSettingName')) { return $false }

            if ($ConsoleSettingState -eq 'Disable') {
                $result = Set-WinGetAdminSetting -Name $ConsoleSettingName -Disable
            }
            else {
                $result = Set-WinGetAdminSetting -Name $ConsoleSettingName -Enable
            }

            if (-not $result.Success -and $result.ErrorMessage) {
                Write-LogMessage "Administrator setting update failed: $($result.ErrorMessage)" -Level Error
            }
            return [bool]$result.Success
        }
        'Reset' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleSettingName -Description 'ConsoleSettingName')) { return $false }
            $result = Reset-WinGetAdminSetting -Name $ConsoleSettingName
            if (-not $result.Success -and $result.ErrorMessage) {
                Write-LogMessage "Administrator setting reset failed: $($result.ErrorMessage)" -Level Error
            }
            return [bool]$result.Success
        }
        default {
            Write-LogMessage "Unsupported Settings sub-action: $subAction" -Level Error
            return $false
        }
    }
}
catch {
    Write-LogMessage "Settings action failed: $($_.Exception.Message)" -Level Error
    return $false
}

}

<#
.SYNOPSIS
    Runs winget configure lifecycle actions from console mode.
.DESCRIPTION
    Exposes configure show/validate/test/apply/list/export/history. Applying or
    replaying history is only reached through explicit sub-actions.
#>
function Invoke-ConsoleConfigureTool {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

try {
    $subAction = if ([string]::IsNullOrWhiteSpace($ConsoleSubAction)) { 'List' } else { $ConsoleSubAction }

    switch ($subAction) {
        'List' {
            $rows = @(Get-WinGetConfigurationList -ThrowOnError)
            Write-ConsoleToolOutput -Title 'WinGet Configuration History' -Data $rows
            return $true
        }
        'Show' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleConfigurationPath -Description 'ConsoleConfigurationPath')) { return $false }
            $configuration = Get-WinGetConfiguration -FilePath $ConsoleConfigurationPath
            if ($configuration -and $configuration.ValidationStatus -ne 'Invalid') {
                Write-ConsoleToolOutput -Title 'WinGet Configuration' -Data $configuration
                return $true
            }
            if ($configuration -and $configuration.ValidationStatus -eq 'Invalid') {
                Write-LogMessage 'WinGet configuration validation is Invalid.' -Level Error
            }
            return $false
        }
        'Validate' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleConfigurationPath -Description 'ConsoleConfigurationPath')) { return $false }
            return (Test-WinGetConfiguration -FilePath $ConsoleConfigurationPath)
        }
        'Test' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleConfigurationPath -Description 'ConsoleConfigurationPath')) { return $false }
            return (Test-WinGetConfigurationState -FilePath $ConsoleConfigurationPath)
        }
        'Apply' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleConfigurationPath -Description 'ConsoleConfigurationPath')) { return $false }
            Write-LogMessage 'Applying a WinGet configuration. Review and trust the configuration file before running this action.' -Level Warning
            return (Invoke-WinGetConfiguration -FilePath $ConsoleConfigurationPath)
        }
        'Export' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleConfigurationOutputPath -Description 'ConsoleConfigurationOutputPath')) { return $false }
            $resolvedPath = Test-SafePathPolicy -Path $ConsoleConfigurationOutputPath -AllowNonExisting

            if ($null -ne $ConsoleConfigurationPackageId -and $ConsoleConfigurationPackageId -ne '') {
                if (-not (Test-ConsoleRequiredValue -Value $ConsoleConfigurationPackageId -Description 'ConsoleConfigurationPackageId')) { return $false }
                return (Export-WinGetConfiguration -OutputPath $resolvedPath -PackageId $ConsoleConfigurationPackageId)
            }

            if (($null -ne $ConsoleConfigurationModule -and $ConsoleConfigurationModule -ne '') -or
                ($null -ne $ConsoleConfigurationResource -and $ConsoleConfigurationResource -ne '')) {
                if (-not (Test-ConsoleRequiredValue -Value $ConsoleConfigurationModule -Description 'ConsoleConfigurationModule') -or
                    -not (Test-ConsoleRequiredValue -Value $ConsoleConfigurationResource -Description 'ConsoleConfigurationResource')) {
                    Write-LogMessage 'Configure export by resource requires both -ConsoleConfigurationModule and -ConsoleConfigurationResource.' -Level Error
                    return $false
                }
                return (Export-WinGetConfiguration -OutputPath $resolvedPath -Module $ConsoleConfigurationModule -Resource $ConsoleConfigurationResource)
            }

            return (Export-WinGetConfiguration -OutputPath $resolvedPath -All)
        }
        'History' {
            if (-not (Test-ConsoleRequiredValue -Value $ConsoleConfigurationHistoryId -Description 'ConsoleConfigurationHistoryId')) { return $false }
            Write-LogMessage 'Applying a WinGet configuration from history. Confirm the selected history item before running this action.' -Level Warning
            return (Invoke-WinGetConfigurationHistory -HistoryIdentifier $ConsoleConfigurationHistoryId)
        }
        default {
            Write-LogMessage "Unsupported Configure sub-action: $subAction" -Level Error
            return $false
        }
    }
}
catch {
    Write-LogMessage "Configure action failed: $($_.Exception.Message)" -Level Error
    return $false
}

}

<#
.SYNOPSIS
    Exports a deployment script from a JSON application list file.
.DESCRIPTION
    Reads application definitions from a JSON file and generates a PowerShell deployment
    script that can be run on target machines to replicate the same application set.
#>
function Invoke-ConsoleExportScript {
    [CmdletBinding()]
    param()

try {
    if ([string]::IsNullOrWhiteSpace($JsonFilePath)) {
        Write-LogMessage "ExportScript requires -JsonFilePath specifying the source application list." -Level Error
        return $false
    }

    $fromJson = Get-ConsoleApplicationsFromJson -InputFilePath $JsonFilePath
    if ($fromJson.Errors.Count -gt 0) {
        foreach ($err in $fromJson.Errors) {
            Write-LogMessage $err -Level Error
        }
        return $false
    }

    if ($fromJson.Applications.Count -eq 0) {
        Write-LogMessage "No applications found in the input JSON file." -Level Warning
        return $false
    }

    $listName = [System.IO.Path]::GetFileNameWithoutExtension($JsonFilePath)

    $exportPath = $ConsoleExportScriptPath
    if ([string]::IsNullOrWhiteSpace($exportPath)) {
        $parentDir = Split-Path -Path ([System.IO.Path]::GetFullPath($JsonFilePath)) -Parent
        $exportPath = Join-Path $parentDir "$listName-deploy.ps1"
    }

    $exportPath = Test-SafePathPolicy -Path $exportPath -AllowNonExisting

    # Format follows the requested output extension: .bat/.cmd -> full batch deployment file,
    # anything else (including the no-path default) -> PowerShell deployment script.
    $isBatch = $exportPath -match '\.(bat|cmd)$'
    if (-not $isBatch -and $exportPath -notmatch '\.ps1$') {
        $exportPath = "$exportPath.ps1"
    }
    $exportPath = Test-SafePathPolicy -Path $exportPath -AllowNonExisting
    $exportParent = [System.IO.Path]::GetDirectoryName($exportPath)
    if ($exportParent -and -not (Test-Path -LiteralPath $exportParent)) {
        $null = [System.IO.Directory]::CreateDirectory($exportParent)
    }

    $sortedApps = @($fromJson.Applications | Sort-Object Name, PackageId)

    if ($isBatch) {
        $scriptContent = New-DeploymentBatchContent -Applications $sortedApps -ListName $listName
        # Batch must be BOM-less (see Write-TextFileNoBom).
        Write-TextFileNoBom -Path $exportPath -Content $scriptContent
    }
    else {
        $scriptContent = New-DeploymentScriptContent -Applications $sortedApps -ListName $listName
        Set-Content -LiteralPath $exportPath -Value $scriptContent -Encoding UTF8
    }

    $kindLabel = if ($isBatch) { 'batch deployment file' } else { 'deployment script' }
    Write-LogMessage "Exported $kindLabel ($($sortedApps.Count) apps): $exportPath" -Level Success
    Write-Information "`nExported $kindLabel to: $exportPath" -InformationAction Continue
    Write-Information "Run it on target machines with:" -InformationAction Continue
    if ($isBatch) {
        Write-Information "  cmd /c `"$exportPath`"    (add /dryrun to preview without installing)" -InformationAction Continue
    }
    else {
        Write-Information "  powershell.exe -ExecutionPolicy Bypass -File `"$exportPath`"" -InformationAction Continue
    }
    return $true
}
catch {
    Write-LogMessage "Failed to export deployment script: $($_.Exception.Message)" -Level Error
    return $false
}

}

<#
.SYNOPSIS
    Main entry point for console mode operations.
.DESCRIPTION
    Routes to the appropriate console action. Tool and operations actions use a
    lightweight WinGet context; deployment actions build the target application set.
#>
function Invoke-ConsoleSbomTool {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param()

    # Get-InstalledApplication returns $null when discovery FAILED (an empty array means an empty
    # machine). Wrapping it in @() hides that: @($null).Count is 1, so a failed discovery used to
    # produce an SBOM with one phantom package and report success.
    $discovered = Get-InstalledApplication
    if ($null -eq $discovered) {
        Write-LogMessage "Could not read the installed applications from winget; no SBOM was written." -Level Error
        return $false
    }
    $apps = @($discovered)
    $sbomPath = Resolve-ConsoleArtifactPath -RequestedPath $ConsoleReportPath -ArtifactName "winget-sbom" -Extension (Get-ReportFileExtension -Format $ConsoleSbomFormat)
    $resultPath = Export-Report -Data $apps -Kind Inventory -Format $ConsoleSbomFormat -Path $sbomPath
    if (-not $resultPath) {
        return $false
    }
    Write-ConsoleToolOutput -Title "SBOM ($ConsoleSbomFormat)" -Data @{ Path = $resultPath; PackageCount = $apps.Count }
    return $true
}

function Invoke-ConsoleModeAction {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param()

try {
    if ($ConsoleRingPercent -lt 0 -or $ConsoleRingPercent -gt 100) {
        Write-LogMessage 'ConsoleRingPercent must be between 0 and 100 (0 means unset).' -Level Error
        return $false
    }
    if ($ConsoleRing -eq 'All' -and $ConsoleRingPercent -ne 0) {
        Write-LogMessage 'A nonzero ConsoleRingPercent cannot be combined with ConsoleRing All.' -Level Error
        return $false
    }

    Write-Information "`n=== WinGet Application Manager - Console Mode ===" -InformationAction Continue

    if ($ConsoleAction -in @("Hash", "Validate", "DscV3", "Source", "Pin", "Settings", "Configure")) {
        if (-not (Initialize-ConsoleToolContext)) {
            return $false
        }

        switch ($ConsoleAction) {
            "Hash"      { return (Invoke-ConsoleHashTool) }
            "Validate"  { return (Invoke-ConsoleValidateTool) }
            "DscV3"     { return (Invoke-ConsoleDscV3Tool) }
            "Source"    { return (Invoke-ConsoleSourceTool) }
            "Pin"       { return (Invoke-ConsolePinTool) }
            "Settings"  { return (Invoke-ConsoleSettingsTool) }
            "Configure" { return (Invoke-ConsoleConfigureTool) }
        }
    }

    if (-not (Initialize-ConsoleContext)) {
        return $false
    }

    if ($ConsoleAction -eq "Summary") {
        Write-ConsoleInventorySummary
        return $true
    }

    if ($ConsoleAction -eq "ExportScript") {
        return (Invoke-ConsoleExportScript)
    }

    if ($ConsoleAction -eq "Sbom") {
        return (Invoke-ConsoleSbomTool)
    }

    $targetSet = Get-ConsoleTargetApplications -OperationType $ConsoleOperation -PackageIds $ConsolePackageIds -SearchTerm $ConsoleSearchTerm -UpdatesOnly:$ConsoleUpdatesOnly -InputJsonPath $JsonFilePath
    if (-not (Test-ConsoleHasExplicitSelector -TargetSet $targetSet)) {
        Write-LogMessage "Console deployment requires explicit selectors. Use package IDs, search term, JSON input, or updates-only selection." -Level Error
        return $false
    }

    $targetSet = Select-ConsoleDeploymentRing -TargetSet $targetSet -Ring $ConsoleRing -RingPercentOverride $ConsoleRingPercent

    $planBundle = New-ConsoleDeploymentPlan -TargetSet $targetSet -OperationType $ConsoleOperation
    Write-ConsolePlanSummary -Plan $planBundle.Plan

    if ($ConsoleAction -eq "Plan") {
        if (-not [string]::IsNullOrWhiteSpace($ConsoleReportPath)) {
            $reportArtifact = [PSCustomObject]@{
                ArtifactType = "Plan"
                Plan         = $planBundle.Plan
            }
            $artifactPath = Export-ConsoleArtifact -Artifact $reportArtifact -ArtifactName "console-plan-report" -OutputPath $ConsoleReportPath
            if (-not $artifactPath) {
                return $false
            }
        }
        return [bool]$planBundle.Plan.Preflight.Passed
    }

    if ($ConsoleAction -eq "Report") {
        if ($ConsoleReportFormat -eq 'Json') {
            $reportArtifact = [PSCustomObject]@{
                ArtifactType = "Plan"
                Plan         = $planBundle.Plan
            }
            $artifactPath = Export-ConsoleArtifact -Artifact $reportArtifact -ArtifactName "console-plan-report" -OutputPath $ConsoleReportPath
        } else {
            $reportPath = Resolve-ConsoleArtifactPath -RequestedPath $ConsoleReportPath -ArtifactName "console-plan-report" -Extension (Get-ReportFileExtension -Format $ConsoleReportFormat)
            $artifactPath = Export-Report -Data $planBundle.Plan -Kind Plan -Format $ConsoleReportFormat -Path $reportPath
        }
        if (-not $artifactPath) {
            return $false
        }
        return [bool]$planBundle.Plan.Preflight.Passed
    }

    if ($ConsoleAction -eq "Apply") {
        $applyReport = Invoke-ConsoleApplyPlan -PlanBundle $planBundle -CheckpointPath $ConsoleCheckpointPath -ResumeFromCheckpoint:$ConsoleResume
        if ($ConsoleReportFormat -eq 'Json') {
            $artifactPath = Export-ConsoleArtifact -Artifact $applyReport -ArtifactName "console-apply-report" -OutputPath $ConsoleReportPath
        } else {
            $reportPath = Resolve-ConsoleArtifactPath -RequestedPath $ConsoleReportPath -ArtifactName "console-apply-report" -Extension (Get-ReportFileExtension -Format $ConsoleReportFormat)
            $artifactPath = Export-Report -Data $applyReport -Kind Apply -Format $ConsoleReportFormat -Path $reportPath
        }
        if (-not $artifactPath) {
            return $false
        }

        return [bool]$applyReport.Success
    }

    Write-LogMessage "Unsupported console action: $ConsoleAction" -Level Error
    return $false
}
catch {
    Write-Information "An error occurred in Console mode: $($_.Exception.Message)" -InformationAction Continue
    return $false
}

}

#endregion 14.5 Console Mode Rendering and Flow
