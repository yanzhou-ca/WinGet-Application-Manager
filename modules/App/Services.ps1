<#
.SYNOPSIS
    Validates a free-form WinGet option value before it becomes a command argument.
#>
function Test-WinGetOptionValue {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [AllowNull()][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory)][string]$Description
    )

    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }

    $trimmed = $Value.Trim()
    if ($trimmed.StartsWith('-')) { return $false }

    # Values are passed as individual ProcessStartInfo arguments, not through a shell. Reject
    # controls and bidi/line separators that can spoof logs or inject extra logical lines while
    # retaining URL punctuation, HTTP header syntax, Unicode names, and version ranges.
    foreach ($character in $Value.ToCharArray()) {
        $code = [int]$character
        if ([char]::IsControl($character) -or
            $code -eq 0x2028 -or $code -eq 0x2029 -or
            ($code -ge 0x202A -and $code -le 0x202E) -or
            ($code -ge 0x2066 -and $code -le 0x2069)) {
            return $false
        }
    }

    return $true
}

function Resolve-ApplicationInputPath {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$AllowDirectory,
        [switch]$AllowNonExisting
    )

    if (Get-Command -Name Test-SafePathPolicy -ErrorAction SilentlyContinue) {
        return Test-SafePathPolicy -Path $Path -AllowDirectory:$AllowDirectory -AllowNonExisting:$AllowNonExisting
    }

    throw "Security module not loaded: Test-SafePathPolicy is unavailable. Cannot validate path safely."
}

<#
.SYNOPSIS
    Retrieves all installed applications via WinGet.
.DESCRIPTION
    Returns a list of all installed applications by querying WinGet. Results are cached and
    cross-referenced with available updates to indicate which apps have pending updates.
#>
function Get-InstalledApplication {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param()

    try {
        if (-not (Test-CacheExpired) -and $Script:State.AllApplications.Count -gt 0) {
            Write-Debug "Returning cached installed apps."
            $cached = @($Script:State.AllApplications.Values | Where-Object { $_.IsInstalled })
            $safeUserName = ([Environment]::UserName -replace '[^A-Za-z0-9_.-]', '_')
            $sessionId = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
            $cacheMutexName = "Local\WinGetAppManager_${safeUserName}_${sessionId}_CacheUpdate"
            $cacheMutex = [System.Threading.Mutex]::new($false, $cacheMutexName)
            $cacheMutexAcquired = $false
            try {
                $cacheMutexAcquired = $cacheMutex.WaitOne([TimeSpan]::FromMilliseconds(1000))
                if ($cacheMutexAcquired) {
                    if (-not $Script:State._CachedUpdateCandidates -or
                        $Script:State._CachedUpdateCandidates.Timestamp -lt (Get-Date).AddMinutes(-5)) {
                        Write-Debug "Updating cached update candidates..."
                        $updateCandidates = Get-AvailableUpdates
                        $Script:State._CachedUpdateCandidates = @{
                            Data = $updateCandidates
                            Timestamp = Get-Date
                        }
                    } else {
                        $updateCandidates = $Script:State._CachedUpdateCandidates.Data
                    }
                } else {
                    # Mutex timeout - use existing cache or empty
                    $updateCandidates = if ($Script:State._CachedUpdateCandidates) {
                        $Script:State._CachedUpdateCandidates.Data
                    } else { $null }
                }
            }
            finally {
                if ($cacheMutexAcquired) {
                    $cacheMutex.ReleaseMutex()
                }
                if ($cacheMutex) { $cacheMutex.Dispose() }
            }

            if ($null -ne $updateCandidates) {
                $setCachedAppProperty = {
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

                foreach ($app in $cached) {
                    if ($updateCandidates.ContainsKey($app.PackageId)) {
                        & $setCachedAppProperty -Application $app -PropertyName 'HasUpdate' -Value $true
                        & $setCachedAppProperty -Application $app -PropertyName 'AvailableVersion' -Value $updateCandidates[$app.PackageId]
                        & $setCachedAppProperty -Application $app -PropertyName 'StateLabel' -Value 'Update Available'
                    }
                    else {
                        & $setCachedAppProperty -Application $app -PropertyName 'HasUpdate' -Value $false
                        & $setCachedAppProperty -Application $app -PropertyName 'AvailableVersion' -Value $app.CurrentVersion
                        & $setCachedAppProperty -Application $app -PropertyName 'StateLabel' -Value 'Installed'
                    }
                }
            }
            return $cached
        }

        $applications = [System.Collections.Generic.List[ApplicationInfo]]::new()

        Write-Debug "Getting all installed apps..."
        Write-LogMessage "Discovering installed applications (this may take a moment)..." -Level Info
        $query = Invoke-WinGetQuery -BaseArgs @('list') -CommandName 'list' -TimeoutKey 'WinGetList' -RetryCount 2

        if ($query.Success) {
            $parsedApps = $query.Rows
            Write-Debug "Found $($parsedApps.Count) total installed apps"

            foreach ($pApp in $parsedApps) {
                try {
                    if ([string]::IsNullOrWhiteSpace($pApp.Name) -or [string]::IsNullOrWhiteSpace($pApp.Id)) {
                        continue
                    }

                    $app = New-ApplicationInfoFromParsedRow -ParsedApp $pApp -MarkAsInstalled $true
                    if ($app) { $applications.Add($app) }
                }
                catch {
                    Write-Debug "Failed to process app '$($pApp.Name)': $($_.Exception.Message)"
                }
            }
        }
        else {
            # Discovery FAILED (winget error/timeout). Return $null to SIGNAL failure -- an empty
            # array would be indistinguishable from a genuinely empty machine and would let the
            # database merge wipe all installed apps (I3). Callers coerce $null as appropriate.
            Write-LogMessage "Failed to list installed applications. Error: $($query.ErrorMessage)" -Level Error
            return $null
        }

        Write-LogMessage "Discovered $($applications.Count) installed applications." -Level Success
        return $applications.ToArray()
    }
    catch {
        Write-LogMessage "Error during application discovery: $($_.Exception.Message)" -Level Error
        return $null
    }

}

<#
.SYNOPSIS
    Gets available application updates from WinGet.
.DESCRIPTION
    Queries WinGet for applications that have upgrades available. Returns a hashtable
    mapping package IDs to their available version strings.
#>
function Get-AvailableUpdates {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param()

    try {
        $query = Invoke-WinGetQuery -BaseArgs @('list', '--upgrade-available') -CommandName 'list' -TimeoutKey 'WinGetList' -RetryCount 2

        if (-not $query.Success) {
            if ($query.NoResults) {
                Write-LogMessage "No application updates available." -Level Info
                return @{}
            }
            Write-LogMessage "Failed to check for updates." -Level Error
            return $null
        }

        $parsedUpdates = $query.Rows
        $updates = @{}

        foreach ($pUpdate in $parsedUpdates) {
            if ($pUpdate.PSObject.Properties['Id'] -and $pUpdate.Id -and
                $pUpdate.PSObject.Properties['Available'] -and $pUpdate.Available) {

                $packageId = $pUpdate.Id.Trim()

                $source = "unknown"
                if ($pUpdate.PSObject.Properties['Source'] -and $pUpdate.Source) {
                    $source = $pUpdate.Source.Trim().ToLower()
                }

                if (-not (Test-ValidWinGetPackage -PackageId $packageId -Source $source)) {
                    Write-Debug "Skipping invalid update package: $packageId from $source"
                    continue
                }

                if (-not [string]::IsNullOrWhiteSpace($packageId)) {
                    $updates[$packageId] = $pUpdate.Available.Trim()
                    Write-Debug "Update available for $packageId : $($pUpdate.Available) (source: $source)"
                }
            }
        }

        if ($updates.Count -gt 0) {
            Write-LogMessage "Found $($updates.Count) available updates." -Level Info
        }
        else {
            Write-LogMessage "No application updates available." -Level Info
        }

        return $updates
    }
    catch {
        Write-LogMessage "Error checking for updates: $($_.Exception.Message)" -Level Error
        return $null
    }

}

<#
.SYNOPSIS
    Searches for applications in WinGet repositories.
.DESCRIPTION
    Performs a WinGet search query and returns matching applications as ApplicationInfo objects.
    Supports pagination via the Offset and MaxResults parameters.
.PARAMETER SearchTerm
    The search query string to match against package names and IDs.
.PARAMETER Offset
    The number of results to skip before returning results (for pagination).
.PARAMETER MaxResults
    The maximum number of results to return from the search.
#>
function Search-WinGetApplications {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param(
        [Parameter(Mandatory)][string]$SearchTerm,
        [int]$Offset = 0,
        [int]$MaxResults = 500
    )

    try {
        if (-not (Test-WinGetOptionValue -Value $SearchTerm -Description 'Search term')) {
            Write-LogMessage "Search term must be non-empty and cannot begin with a dash." -Level Error
            return $null
        }

        Write-LogMessage "Searching for '$SearchTerm' via WinGet..." -Level Info

        # Limit search results to prevent UI slowdown with very large result sets.
        # Value can be overridden through env var WINGETAPP_SEARCH_MAX_RESULTS.
        $maxResultsEnv = [Environment]::GetEnvironmentVariable('WINGETAPP_SEARCH_MAX_RESULTS')
        if (-not [string]::IsNullOrWhiteSpace($maxResultsEnv)) {
            $tmpMax = 0
            if ([int]::TryParse($maxResultsEnv, [ref]$tmpMax) -and $tmpMax -gt 0) {
                if ($tmpMax -gt 2000) { $tmpMax = 2000 }
                $maxResults = $tmpMax
            }
        }

        if ($Offset -lt 0) { $Offset = 0 }
        if ($MaxResults -lt 1) { $MaxResults = 1 }

        $countLimit = [Math]::Min([Math]::Max($Offset + $MaxResults, $MaxResults), 2000)
        $searchArgs = @('search', '--query', $SearchTerm, '--count', [string]$countLimit)
        $query = Invoke-WinGetQuery -BaseArgs $searchArgs -CommandName 'search' -TimeoutKey 'WinGetSearch' -RetryCount 1

        if (-not $query.Success) {
            if ($query.NoResults) {
                Write-LogMessage "No applications found matching '$SearchTerm'." -Level Info
                # Unary comma preserves an explicit empty array in Windows PowerShell; plain @()
                # is emitted as zero pipeline objects and assignment observes $null.
                return ,@()
            }
            Write-LogMessage "Search failed: $($query.ErrorMessage)" -Level Error
            return $null
        }

        $parsedApps = @($query.Rows)
        $applications = [System.Collections.Generic.List[ApplicationInfo]]::new()

        $totalResults = $parsedApps.Count
        $hasMoreResults = ($Offset + $MaxResults) -lt $totalResults

        # If offset exceeds total, return empty with metadata
        if ($Offset -ge $totalResults) {
            Write-LogMessage "Search pagination: offset $Offset exceeds total results $totalResults." -Level Info
            return ,@()
        }

        $pagedApps = @($parsedApps | Select-Object -Skip $Offset -First $MaxResults)
        $resultCount = 0

        foreach ($pApp in $pagedApps) {
            try {
                if ([string]::IsNullOrWhiteSpace($pApp.Name) -or [string]::IsNullOrWhiteSpace($pApp.Id)) {
                    continue
                }

                $app = New-ApplicationInfoFromParsedRow -ParsedApp $pApp -MarkAsInstalled $false
                if (-not $app) { continue }

                $packageId = $app.PackageId
                $appName = $app.Name

                # Cross-reference with installed apps database
                $installedApp = $null
                if ($Script:State.AllApplications.ContainsKey($packageId)) {
                    $installedApp = $Script:State.AllApplications[$packageId]
                }

                if ($installedApp) {
                    $app.IsInstalled = $true
                    $app.CurrentVersion = $installedApp.CurrentVersion
                    $app.Publisher = $installedApp.Publisher
                    $app.IsInMyList = $installedApp.IsInMyList

                    if ($app.AvailableVersion -ne "Unknown" -and
                        $app.CurrentVersion -ne "Unknown" -and
                        $app.AvailableVersion -ne $app.CurrentVersion) {
                        $app.HasUpdate = $true
                    }
                    # Running inside a background job -- objects are live here (before serialization).
                    $app.UpdateComputedProperties()
                }

                $applications.Add($app)
                $resultCount++
                Write-Debug "Added search result: $appName ($packageId) from $($app.Source)"
            }
            catch {
                Write-Debug "Error processing search result '$($pApp.Name)': $($_.Exception.Message)"
            }
        }

        if ($hasMoreResults) {
            Write-LogMessage "Showing $MaxResults result(s) starting at offset $Offset of $($parsedApps.Count) total results." -Level Info
        }

        Write-LogMessage "Found $($applications.Count) search results for '$SearchTerm'." -Level Success
        if ($applications.Count -eq 0) {
            return ,@()
        }
        return $applications.ToArray()
    }
    catch {
        Write-LogMessage "Error searching applications: $($_.Exception.Message)" -Level Error
        return $null
    }

}

<#
.SYNOPSIS
    Filters applications eligible for install or uninstall operations.
.DESCRIPTION
    Takes a list of applications and filters them based on the operation type. For Install,
    returns apps that are not installed or have updates available. For Uninstall, returns
    only currently installed apps.
.PARAMETER Applications
    The array of ApplicationInfo objects to filter.
.PARAMETER OperationType
    The type of operation: either "Install" or "Uninstall".
#>
function Get-EligibleApplicationsForOperation {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param(
        [Parameter(Mandatory)][ApplicationInfo[]]$Applications,
        [Parameter(Mandatory)][ValidateSet("Install", "Uninstall")][string]$OperationType
    )

    switch ($OperationType) {
        "Install" { return @($Applications | Where-Object { -not $_.IsInstalled -or $_.HasUpdate }) }
        "Uninstall" { return @($Applications | Where-Object { $_.IsInstalled }) }
    }

    return @()

}

<#
.SYNOPSIS
    Builds WinGet command arguments for an application operation.
.DESCRIPTION
    Constructs the appropriate WinGet CLI arguments for installing or uninstalling an application.
    Handles upgrade scenarios when an installed app has an available update.
.PARAMETER Application
    The ApplicationInfo object representing the target application.
.PARAMETER OperationType
    The operation to perform: "Install" or "Uninstall".
#>
function Get-ApplicationOperationArguments {
    [CmdletBinding()]
    param(
        # [object] not [ApplicationInfo]: bulk operations marshal apps across a runspace boundary as
        # plain property bags, and PowerShell classes are per-runspace types (A-C2). Only properties
        # are read (PackageId, IsInstalled, HasUpdate, DesiredVersion), so a bag binds fine.
        [Parameter(Mandatory)][object]$Application,
        [Parameter(Mandatory)][ValidateSet("Install", "Uninstall")][string]$OperationType
    )

    if (-not (Test-WinGetOptionValue -Value ([string]$Application.PackageId) -Description 'Package ID')) {
        throw 'Package ID must be non-empty and cannot begin with a dash.'
    }

    $operationArgs = [System.Collections.Generic.List[string]]::new()

    $isUpgrade = $Application.IsInstalled -and $Application.HasUpdate
    if ($OperationType -eq 'Install' -and $isUpgrade) {
        $operationArgs.Add('upgrade')
    } else {
        $operationArgs.Add($OperationType.ToLower())
    }

    $operationArgs.Add('--id')
    $operationArgs.Add($Application.PackageId)
    $operationArgs.Add('--exact')

    $source = [string]$Application.Source
    $sourceIsKnown = -not ([string]::IsNullOrWhiteSpace($source) -or
        $source.Trim().Equals('unknown', [System.StringComparison]::OrdinalIgnoreCase))
    # Installs pin an unknown source to winget so policy-approved sources are always explicit.
    # An uninstall must not: apps that winget lists without a source (plain ARP / MSIX entries)
    # cannot be found under --source winget, so forcing it would make them impossible to remove.
    if (-not $sourceIsKnown -and $OperationType -eq 'Install') {
        $source = 'winget'
        $sourceIsKnown = $true
    }
    if ($sourceIsKnown) {
        if (-not (Test-WinGetOptionValue -Value $source -Description 'Source')) {
            throw 'Source cannot begin with a dash.'
        }
        $operationArgs.Add('--source')
        $operationArgs.Add($source.Trim())
    }

    if ($OperationType -eq 'Install') {
        foreach ($versionProperty in @('DesiredVersion', 'PinnedVersion')) {
            if ($Application.PSObject.Properties[$versionProperty] -and
                -not [string]::IsNullOrEmpty([string]$Application.$versionProperty) -and
                -not (Test-WinGetOptionValue -Value ([string]$Application.$versionProperty) -Description $versionProperty)) {
                throw "$versionProperty cannot begin with a dash or contain unsafe characters."
            }
        }

        $versionToUse = $null
        $registryPinFound = $false
        # The registry wins even when a bulk bag carries a stale PinnedVersion or DesiredVersion.
        # Worker runspaces normally have an empty registry, so their carried pin remains the fallback.
        if ($Script:State -and $Script:State.PinRegistry) {
            foreach ($pinKey in @($Script:State.PinRegistry.Keys)) {
                if ([string]$pinKey -eq [string]$Application.PackageId) {
                    $registryPinFound = $true
                    $versionToUse = [string]$Script:State.PinRegistry[$pinKey]
                    break
                }
            }
        }
        if (-not $registryPinFound) {
            if ($Application.PSObject.Properties['PinnedVersion'] -and -not [string]::IsNullOrWhiteSpace([string]$Application.PinnedVersion)) {
                $versionToUse = ([string]$Application.PinnedVersion).Trim()
            }
            elseif (Get-Command -Name Get-PinnedVersion -ErrorAction SilentlyContinue) {
                $versionToUse = Get-PinnedVersion -PackageId $Application.PackageId
            }
            if ([string]::IsNullOrWhiteSpace($versionToUse) -and -not [string]::IsNullOrWhiteSpace([string]$Application.DesiredVersion)) {
                $versionToUse = ([string]$Application.DesiredVersion).Trim()
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($versionToUse)) {
            if (-not (Test-WinGetOptionValue -Value $versionToUse -Description 'Version')) {
                throw 'Version cannot begin with a dash or contain unsafe characters.'
            }
            $operationArgs.Add('--version')
            $operationArgs.Add($versionToUse.Trim())
        }
    }

    $operationArgs.Add('--silent')
    $operationArgs.Add('--disable-interactivity')
    return $operationArgs.ToArray()

}

<#
.SYNOPSIS
    Executes an install or uninstall operation for an application.
.DESCRIPTION
    Invokes WinGet to perform the specified operation on an application. A repair retry is
    only attempted when deployment policy explicitly allows repair fallback.
.PARAMETER Application
    The ApplicationInfo object representing the target application.
.PARAMETER OperationType
    The operation to perform: "Install" or "Uninstall".
.PARAMETER RetryCount
    The number of times to retry the operation on failure.
.PARAMETER ProgressState
    A hashtable for tracking operation progress.
#>
function Invoke-ApplicationOperation {
    [CmdletBinding()]
    param(
        # [object] not [ApplicationInfo]: see Get-ApplicationOperationArguments -- bulk ops pass a
        # cross-runspace property bag (A-C2). Only properties are read here.
        [Parameter(Mandatory)][object]$Application,
        [Parameter(Mandatory)][ValidateSet('Install', 'Uninstall')][string]$OperationType,
        [int]$RetryCount = 1,
        [hashtable]$ProgressState
    )

    $baseArgs = Get-ApplicationOperationArguments -Application $Application -OperationType $OperationType
    $commandName = $OperationType.ToLower()
    $finalArgs = Get-WinGetArguments -BaseArgs $baseArgs -CommandName $commandName
    $installTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetInstall' -FallbackSeconds 300

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $result = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $installTimeout -RetryCount $RetryCount -RetryDelaySeconds 2 -ProgressState $ProgressState
    $stopwatch.Stop()
    $resultOperation = $OperationType

    $allowRepairFallback = $false
    if (Get-Command -Name Get-DeploymentPolicy -ErrorAction SilentlyContinue) {
        try {
            $policy = Get-DeploymentPolicy
            $allowRepairFallback = [bool]$policy.AllowRepairFallback
        }
        catch {
            Write-Debug "Unable to read repair fallback policy: $($_.Exception.Message)"
        }
    }

    if ((-not $result.Success) -and ($OperationType -eq 'Install') -and $allowRepairFallback) {
        Write-LogMessage ('Install failed for ' + $Application.Name + ' - attempting repair as fallback...') -Level Warning
        $repairResult = Invoke-ApplicationRepair -Application $Application

        if ($repairResult.Success) {
            $retryArgs = $finalArgs
            $performedOperation = $OperationType

            if ($Application.HasUpdate -and $Application.IsInstalled) {
                Write-Debug 'Using upgrade command after repair'
                $performedOperation = 'Upgrade'
                $resultOperation = 'Upgrade'
            }

            $stopwatch.Restart()
            $retryResult = Invoke-WinGetCommand -Arguments $retryArgs -TimeoutSeconds $installTimeout -RetryCount 0 -ProgressState $ProgressState
            $stopwatch.Stop()

            $result = $retryResult
            if ($retryResult.Success) {
                Write-LogMessage ('Repair succeeded - ' + $Application.Name + ' is now installed.') -Level Success
                return [PSCustomObject]@{
                    Name         = $Application.Name
                    PackageId    = $Application.PackageId
                    Operation    = $performedOperation
                    Success      = $true
                    ExitCode     = 0
                    DurationMs   = $stopwatch.ElapsedMilliseconds
                    ErrorMessage = ''
                    Repaired     = $true
                }
            }
        }
    }

    return [PSCustomObject]@{
        Name         = $Application.Name
        PackageId    = $Application.PackageId
        Operation    = $resultOperation
        Success      = [bool]$result.Success
        ExitCode     = $result.ExitCode
        DurationMs   = $stopwatch.ElapsedMilliseconds
        ErrorMessage = $result.ErrorMessage
    }
}

<#
.SYNOPSIS
    Gets detailed information for a specific application package.
.DESCRIPTION
    Retrieves comprehensive details about a WinGet package including version, publisher,
    description, homepage, license, and installer information.
.PARAMETER PackageId
    The unique package identifier.
.PARAMETER Version
    Optional specific version to retrieve details for.
.PARAMETER Source
    Optional WinGet source to query.
#>
function Get-ApplicationDetails {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string]$Version,
        [string]$Source
    )

    try {
        if (-not (Test-WinGetOptionValue -Value $PackageId -Description 'Package ID')) {
            throw 'Package ID cannot begin with a dash or contain unsafe characters.'
        }
        if (-not [string]::IsNullOrEmpty($Version) -and
            -not (Test-WinGetOptionValue -Value $Version -Description 'Version')) {
            throw 'Version cannot begin with a dash or contain unsafe characters.'
        }
        if (-not [string]::IsNullOrEmpty($Source) -and
            -not (Test-WinGetOptionValue -Value $Source -Description 'Source')) {
            throw 'Source cannot begin with a dash or contain unsafe characters.'
        }

        Write-Debug "Getting details for package: $PackageId"
        $wingetArgs = @('show', '--id', $PackageId, '--exact')

        if (-not [string]::IsNullOrWhiteSpace($Version)) {
            $wingetArgs += @('--version', $Version)
        }

        if (-not [string]::IsNullOrWhiteSpace($Source)) {
            $wingetArgs += @('--source', $Source)
        }

        $finalArgs = Get-WinGetArguments -BaseArgs $wingetArgs -CommandName 'show'
        $timeoutSeconds = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetSearch' -FallbackSeconds 90
        $query = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $timeoutSeconds -RetryCount 1

        if (-not $query.Success) {
            Write-LogMessage "Failed to get details for '$PackageId': $($query.ErrorMessage)" -Level Error
            return $null
        }

        $details = [ApplicationDetails]::new($PackageId)
        $rows = ConvertFrom-WinGetKeyValueOutput -RawText $query.Output

        foreach ($row in $rows) {
            $normalizedKey = if ($row.PSObject.Properties['Key']) { $row.Key.Trim() } elseif ($row.PSObject.Properties['Property']) { $row.Property.Trim() } else { continue }
            $normalizedValue = if ($row.PSObject.Properties['Value']) { $row.Value.Trim() } elseif ($row.PSObject.Properties['Data']) { $row.Data.Trim() } else { continue }

            switch -Regex ($normalizedKey) {
                '^Name$|^Found$|^Installer$' {
                    if ([string]::IsNullOrWhiteSpace($details.Name) -and $normalizedValue.Length -lt 200) {
                        $details.Name = $normalizedValue
                    }
                }
                '^Version$|^Package Version$' {
                    if ([string]::IsNullOrWhiteSpace($details.Version)) {
                        $details.Version = $normalizedValue
                    }
                }
                '^Publisher$|^Published By$' {
                    if ([string]::IsNullOrWhiteSpace($details.Publisher)) {
                        $details.Publisher = $normalizedValue
                    }
                }
                '^Publisher Url$|^Publisher URL$' {
                    if ([string]::IsNullOrWhiteSpace($details.PublisherUrl)) {
                        $details.PublisherUrl = $normalizedValue
                    }
                }
                '^Description$|^Notes$' {
                    if ([string]::IsNullOrWhiteSpace($details.Description)) {
                        $details.Description = $normalizedValue
                    }
                }
                '^Homepage$|^Url$|^Website$' {
                    if ([string]::IsNullOrWhiteSpace($details.Homepage)) {
                        $details.Homepage = $normalizedValue
                    }
                }
                '^License$|^Licence$' {
                    if ([string]::IsNullOrWhiteSpace($details.License)) {
                        $details.License = $normalizedValue
                    }
                }
                '^License Url$|^License URL$' {
                    if ([string]::IsNullOrWhiteSpace($details.LicenseUrl)) {
                        $details.LicenseUrl = $normalizedValue
                    }
                }
                '^Privacy Url$|^Privacy URL$' {
                    if ([string]::IsNullOrWhiteSpace($details.PrivacyUrl)) {
                        $details.PrivacyUrl = $normalizedValue
                    }
                }
                '^Moniker$|^App Moniker$' {
                    if ([string]::IsNullOrWhiteSpace($details.Moniker)) {
                        $details.Moniker = $normalizedValue
                    }
                }
                '^Installer Type$|^Type$' {
                    if ([string]::IsNullOrWhiteSpace($details.InstallerType)) {
                        $details.InstallerType = $normalizedValue
                    }
                }
                '^Installer Url$|^Download Url$|^Installer URL$' {
                    if ([string]::IsNullOrWhiteSpace($details.InstallerUrl)) {
                        $details.InstallerUrl = $normalizedValue
                    }
                }
                '^Installer Sha256$|^Sha256$' {
                    if ([string]::IsNullOrWhiteSpace($details.InstallerSha256)) {
                        $details.InstallerSha256 = $normalizedValue
                    }
                }
                '^Release Date$|^Published$|^Released$' {
                    if ($details.ReleaseDate -eq [datetime]::MinValue) {
                        $releaseDate = [datetime]::MinValue
                        if ([datetime]::TryParse($normalizedValue, [ref]$releaseDate)) {
                            $details.ReleaseDate = $releaseDate
                        }
                    }
                }
                '^Dependencies$|^Requires$' {
                    if ($details.Dependencies.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($normalizedValue)) {
                        $details.Dependencies = $normalizedValue -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
                    }
                }
                '^Available Versions$|^Versions$' {
                    if ($details.AvailableVersions.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($normalizedValue)) {
                        $details.AvailableVersions = $normalizedValue -split ',' | ForEach-Object { $_.Trim() } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
                    }
                }
                '^Source$' {
                    if ([string]::IsNullOrWhiteSpace($details.Source)) {
                        $details.Source = $normalizedValue
                    }
                }
                '^Offline Distribution Supported$|^Offline$|^Portable$' {
                    $details.OfflineDistributionSupported = $normalizedValue -match 'Yes|True|Supported'
                }
            }
        }

        Write-Debug "Retrieved details for '$PackageId': Version=$($details.Version), Publisher=$($details.Publisher)"
        return $details

    }
    catch {
        Write-LogMessage "Error getting application details: $($_.Exception.Message)" -Level Error
        return $null
    }
}

<#
.SYNOPSIS
    Gets available versions for a specific package.
.DESCRIPTION
    Returns a list of all available versions for a given package ID from WinGet.
.PARAMETER PackageId
    The unique package identifier.
.PARAMETER Source
    Optional WinGet source to query.
#>
function Get-ApplicationVersions {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string]$Source
    )

    try {
        if (-not (Test-WinGetOptionValue -Value $PackageId -Description 'Package ID')) {
            throw 'Package ID cannot begin with a dash or contain unsafe characters.'
        }
        if (-not [string]::IsNullOrEmpty($Source) -and
            -not (Test-WinGetOptionValue -Value $Source -Description 'Source')) {
            throw 'Source cannot begin with a dash or contain unsafe characters.'
        }

        $wingetArgs = @('show', '--id', $PackageId, '--exact', '--versions')

        if (-not [string]::IsNullOrWhiteSpace($Source)) {
            $wingetArgs += @('--source', $Source)
        }

        $query = Invoke-WinGetQuery -BaseArgs $wingetArgs -CommandName 'show' -TimeoutKey 'WinGetSearch' -RetryCount 1

        if (-not $query.Success) {
            Write-LogMessage "Failed to get versions for '$PackageId': $($query.ErrorMessage)" -Level Error
            return @()
        }

        $versions = @()
        foreach ($row in $query.Rows) {
            $value = if ($row.PSObject.Properties['Value']) { $row.Value.Trim() }
                     elseif ($row.PSObject.Properties['Data']) { $row.Data.Trim() }
                     elseif ($row.PSObject.Properties['Version']) { $row.Version.Trim() }
                     else { continue }

            if (-not [string]::IsNullOrWhiteSpace($value) -and $value -notmatch 'Found|Available|Name') {
                $versions += $value
            }
        }

        return $versions

    }
    catch {
        Write-LogMessage "Error getting application versions: $($_.Exception.Message)" -Level Error
        return @()
    }
}

<#
.SYNOPSIS
    Lists all configured WinGet package sources.
.DESCRIPTION
    Returns an array of WinGetSource objects representing all configured package sources
    in the WinGet repository.
#>
function Get-WinGetSources {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param([switch]$ThrowOnError)

    try {
        Write-Debug "Listing WinGet sources"
        $query = Invoke-WinGetQuery -BaseArgs @('source', 'list') -CommandName 'source' -TimeoutKey 'WinGetList' -RetryCount 1

        if (-not $query.Success) {
            $errMsg = "Failed to list sources: $($query.ErrorMessage)"
            Write-LogMessage -Message $errMsg -Level Error
            if ($ThrowOnError) { throw $errMsg }
            return @()
        }

        $sources = [System.Collections.Generic.List[WinGetSource]]::new()

        foreach ($row in $query.Rows) {
            try {
                $source = [WinGetSource]::new('')

                if ($row.PSObject.Properties['Name']) { $source.Name = $row.Name.Trim() }
                elseif ($row.PSObject.Properties['Property']) { $source.Name = $row.Property.Trim() }
                else { continue }

                if ($row.PSObject.Properties['Argument']) { $source.Argument = $row.Argument.Trim() }
                if ($row.PSObject.Properties['Explicit']) {
                    $source.Explicit = $row.Explicit -eq 'true' -or $row.Explicit -eq 'True'
                }
                if ($row.PSObject.Properties['Type']) { $source.Type = $row.Type.Trim() }

                if ($source.Name) {
                    $sources.Add($source)
                    Write-Debug "Found source: $($source.Name)"
                }
            }
            catch {
                Write-Debug "Error parsing source row: $($_.Exception.Message)"
            }
        }

        Write-LogMessage "Found $($sources.Count) WinGet sources" -Level Info
        return $sources.ToArray()

    }
    catch {
        Write-LogMessage "Error listing WinGet sources: $($_.Exception.Message)" -Level Error
        if ($ThrowOnError) { throw }
        return @()
    }
}

<#
.SYNOPSIS
    Updates WinGet package sources.
.DESCRIPTION
    Triggers a source update operation in WinGet. If a source name is provided, only that
    source is updated; otherwise all sources are updated.
.PARAMETER Name
    Optional name of a specific source to update.
#>
function Update-WinGetSource {
    [CmdletBinding()]
    param(
        [string]$Name
    )

    try {
        if ($null -ne $Name -and $Name -ne '' -and
            -not (Test-WinGetOptionValue -Value $Name -Description 'Source name')) {
            throw 'Source name cannot be blank or begin with a dash.'
        }
        $wingetArgs = if ([string]::IsNullOrWhiteSpace($Name)) {
            @('source', 'update')
        } else {
            @('source', 'update', '--name', $Name.Trim())
        }

        $sourceDesc = if ($Name) { " ($Name)" } else { "" }
        Write-LogMessage "Updating WinGet source$sourceDesc..." -Level Info
        $result = Invoke-WinGetCommand -Arguments (Get-WinGetArguments -BaseArgs $wingetArgs -CommandName 'source') -TimeoutSeconds 120 -RetryCount 1 -RetryDelaySeconds 2

        if ($result.Success) {
            Write-LogMessage "Source update completed successfully" -Level Success
        } else {
            Write-LogMessage "Source update failed: $($result.ErrorMessage)" -Level Error
        }

        return $result.Success

    }
    catch {
        Write-LogMessage "Error updating WinGet source: $($_.Exception.Message)" -Level Error
        return $false
    }
}

<#
.SYNOPSIS
    Gets detailed information about a specific WinGet source.
.DESCRIPTION
    Retrieves detailed properties for a named package source including type, argument,
    data, identifier, trust level, and update timestamp.
.PARAMETER Name
    The name of the source to retrieve details for.
#>
function Get-WinGetSourceDetails {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name
    )

    try {
        if (-not (Test-WinGetOptionValue -Value $Name -Description 'Source name')) {
            throw 'Source name cannot begin with a dash or contain unsafe characters.'
        }
        $wingetArgs = @('source', 'list', '--name', $Name)
        $query = Invoke-WinGetQuery -BaseArgs $wingetArgs -CommandName 'source' -TimeoutKey 'WinGetList' -RetryCount 1

        if (-not $query.Success) {
            Write-LogMessage "Failed to get source details for '$Name': $($query.ErrorMessage)" -Level Error
            return $null
        }

        $source = [WinGetSource]::new($Name)

        foreach ($row in $query.Rows) {
            $key = if ($row.PSObject.Properties['Field']) { $row.Field.Trim() }
                    elseif ($row.PSObject.Properties['Property']) { $row.Property.Trim() }
                    else { continue }
            $value = if ($row.PSObject.Properties['Value']) { $row.Value.Trim() }
                      elseif ($row.PSObject.Properties['Data']) { $row.Data.Trim() }
                      else { continue }

            switch ($key) {
                'Name' { $source.Name = $value }
                'Type' { $source.Type = $value }
                'Argument' { $source.Argument = $value }
                'Data' { $source.Data = $value }
                'Identifier' { $source.Identifier = $value }
                'Trust Level' { $source.TrustLevel = $value }
                'Explicit' { $source.Explicit = $value -eq 'True' }
                'Updated' {
                    $parsedDate = [datetime]::MinValue
                    if ([datetime]::TryParse($value, [ref]$parsedDate)) { $source.Updated = $parsedDate }
                }
            }
        }

        return $source

    }
    catch {
        Write-LogMessage "Error getting source details: $($_.Exception.Message)" -Level Error
        return $null
    }
}

<#
.SYNOPSIS
    Downloads an application's installer to a local directory.
.DESCRIPTION
    Retrieves the installer for a specified application using WinGet download command.
    Supports specifying version, architecture, scope, installer type, and destination.
.PARAMETER Application
    The ApplicationInfo object representing the target application.
.PARAMETER Destination
    Optional destination directory for the downloaded installer.
.PARAMETER Version
    Optional specific version to download.
.PARAMETER Architecture
    Optional target architecture (e.g., x64, x86).
.PARAMETER Scope
    Optional installation scope (user or machine).
.PARAMETER InstallerType
    Optional preferred installer type.
.PARAMETER SkipLicense
    Switch to skip license acceptance during download.
#>
function Save-ApplicationInstaller {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ApplicationInfo]$Application,
        [string]$Destination,
        [string]$Version,
        [string]$Architecture,
        [string]$Scope,
        [string]$InstallerType,
        [switch]$SkipLicense
    )

    try {
        $optionValues = [ordered]@{
            'Package ID'    = [string]$Application.PackageId
            Version         = $Version
            Architecture    = $Architecture
            Scope           = $Scope
            InstallerType   = $InstallerType
            Destination     = $Destination
        }
        foreach ($optionName in $optionValues.Keys) {
            $optionValue = [string]$optionValues[$optionName]
            if (-not [string]::IsNullOrEmpty($optionValue) -and
                -not (Test-WinGetOptionValue -Value $optionValue -Description $optionName)) {
                throw "$optionName cannot begin with a dash or contain unsafe characters."
            }
        }

        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('download')
        $wingetArgs.Add('--id')
        $wingetArgs.Add($Application.PackageId)

        if (-not [string]::IsNullOrWhiteSpace($Version)) {
            $wingetArgs.Add('--version')
            $wingetArgs.Add($Version)
        }

        if (-not [string]::IsNullOrWhiteSpace($Architecture)) {
            $wingetArgs.Add('--architecture')
            $wingetArgs.Add($Architecture)
        }

        if (-not [string]::IsNullOrWhiteSpace($Scope)) {
            $wingetArgs.Add('--scope')
            $wingetArgs.Add($Scope)
        }

        if (-not [string]::IsNullOrWhiteSpace($InstallerType)) {
            $wingetArgs.Add('--installer-type')
            $wingetArgs.Add($InstallerType)
        }

        if ($SkipLicense) {
            $wingetArgs.Add('--skip-license')
        }

        if (-not [string]::IsNullOrWhiteSpace($Destination)) {
            $wingetArgs.Add('--download-directory')
            $wingetArgs.Add($Destination)
        }

        Write-LogMessage "Downloading installer for $($Application.Name)..." -Level Info

        $finalArgs = Get-WinGetArguments -BaseArgs $wingetArgs.ToArray() -CommandName 'download'
        $downloadTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetDownload' -FallbackSeconds 900
        $result = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $downloadTimeout -RetryCount 1 -RetryDelaySeconds 2

        if ($result.Success) {
            Write-LogMessage "Download completed for $($Application.Name)" -Level Success

            $downloadPath = $Destination
            if ([string]::IsNullOrWhiteSpace($downloadPath)) {
                $downloadPath = [Environment]::GetFolderPath('UserProfile') + '\Downloads'
            }

            return [PSCustomObject]@{
                PackageId = $Application.PackageId
                Name = $Application.Name
                Success = $true
                ExitCode = $result.ExitCode
                Destination = $downloadPath
                Output = $result.Output
                ErrorMessage = ""
            }
        } else {
            Write-LogMessage "Download failed for $($Application.Name): $($result.ErrorMessage)" -Level Error
            return [PSCustomObject]@{
                PackageId = $Application.PackageId
                Name = $Application.Name
                Success = $false
                ExitCode = $result.ExitCode
                Destination = $null
                Output = $null
                ErrorMessage = $result.ErrorMessage
            }
        }

    }
    catch {
        Write-LogMessage "Error downloading installer: $($_.Exception.Message)" -Level Error
        return [PSCustomObject]@{
            PackageId = $Application.PackageId
            Name = $Application.Name
            Success = $false
            ExitCode = -1
            Destination = $null
            Output = $null
            ErrorMessage = $_.Exception.Message
        }
    }
}

<#
.SYNOPSIS
    Exports installed packages to WinGet's native JSON format.
.DESCRIPTION
    Creates a JSON export file containing all installed packages in WinGet's native
    format. The export can be used for backup or migration purposes.
.PARAMETER FilePath
    The output path for the export file.
.PARAMETER IncludeVersions
    Switch to include specific versions in the export.
.PARAMETER Source
    Optional specific source to export from.
#>
function Export-WinGetNativeFormat {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [switch]$IncludeVersions,
        [string]$Source
    )

    try {
        if (Get-Command Test-SafePathPolicy -ErrorAction SilentlyContinue) {
            $FilePath = Test-SafePathPolicy -Path $FilePath -AllowNonExisting
        }
        if (-not [string]::IsNullOrWhiteSpace($Source) -and
            -not (Test-WinGetOptionValue -Value $Source -Description 'Source')) {
            throw 'Source cannot begin with a dash or contain unsafe characters.'
        }

        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('export')
        $wingetArgs.Add('--output')
        $wingetArgs.Add($FilePath)

        if ($IncludeVersions) {
            $wingetArgs.Add('--include-versions')
        }

        if (-not [string]::IsNullOrWhiteSpace($Source)) {
            $wingetArgs.Add('--source')
            $wingetArgs.Add($Source)
        }

        Write-LogMessage "Exporting installed packages to native Winget format..." -Level Info
        $finalArgs = Get-WinGetArguments -BaseArgs $wingetArgs.ToArray() -CommandName 'export'
        $exportTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetList' -FallbackSeconds 180
        $result = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $exportTimeout -RetryCount 1 -RetryDelaySeconds 2

        if ($result.Success) {
            Write-LogMessage "Export completed successfully to '$FilePath'" -Level Success
        } else {
            Write-LogMessage "Export failed: $($result.ErrorMessage)" -Level Error
        }

        return $result.Success

    }
    catch {
        Write-LogMessage "Error exporting packages: $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Get-WinGetImportPackageCount {
    [CmdletBinding()]
    [OutputType([System.Int32])]
    param([Parameter(Mandatory)][string]$FilePath)

    try {
        $content = Get-Content -LiteralPath $FilePath -Raw -Encoding UTF8 -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($content)) {
            return 0
        }

        $manifest = $content | ConvertFrom-Json -ErrorAction Stop
        $count = 0

        if ($manifest.PSObject.Properties['Sources'] -and $null -ne $manifest.Sources) {
            foreach ($source in @($manifest.Sources)) {
                if ($source.PSObject.Properties['Packages'] -and $null -ne $source.Packages) {
                    $count += @($source.Packages).Count
                }
            }
        }
        elseif ($manifest.PSObject.Properties['Packages'] -and $null -ne $manifest.Packages) {
            $count += @($manifest.Packages).Count
        }

        return $count
    }
    catch {
        Write-Debug "Unable to count packages in WinGet import file '$FilePath': $($_.Exception.Message)"
        return 0
    }
}

<#
.SYNOPSIS
    Imports packages from a WinGet export file.
.DESCRIPTION
    Installs multiple packages from a previously exported WinGet JSON file.
.PARAMETER FilePath
    The path to the import file containing package specifications.
#>
function Get-WinGetConfiguredSourceDetails {
    <#
    .SYNOPSIS
        Returns the configured WinGet sources keyed by name (case-insensitive).
    .DESCRIPTION
        Parses "winget source export", which prints one JSON object per configured source with the
        Arg/Identifier/Name/Type values that an import file's SourceDetails must carry. Throws when
        the export fails so an import is never attempted with guessed source identities.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Generic.Dictionary[string, object]])]
    param()

    $export = Export-WinGetSource
    if (-not $export -or -not $export.Success) {
        $reason = if ($export -and $export.ErrorMessage) { $export.ErrorMessage } else { 'no output' }
        throw "Unable to read the configured WinGet sources: $reason"
    }

    $details = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($line in ([string]$export.Output -split "\r?\n")) {
        $trimmed = $line.Trim()
        if (-not $trimmed.StartsWith('{')) { continue }
        try { $entry = $trimmed | ConvertFrom-Json -ErrorAction Stop }
        catch { continue }
        $values = @{}
        foreach ($field in @('Name', 'Arg', 'Identifier', 'Type')) {
            $property = $entry.PSObject.Properties[$field]
            if (-not $property -or $property.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($property.Value)) {
                $values = $null
                break
            }
            $values[$field] = $property.Value.Trim()
        }
        if ($null -eq $values) { continue }
        $details[$values.Name] = [PSCustomObject]@{
            Name       = $values.Name
            Argument   = $values.Arg
            Identifier = $values.Identifier
            Type       = $values.Type
        }
    }
    return , $details
}

function Import-WinGetPackages {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath
    )

    $tempImportPath = $null
    $packageCount = 0
    try {
        $FilePath = Resolve-ApplicationInputPath -Path $FilePath -AllowNonExisting
        if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
            Write-LogMessage "Import file not found: '$FilePath'" -Level Error
            return [PSCustomObject]@{
                Success = $false
                ExitCode = -1
                InstalledCount = 0
                FailedCount = 0
                Output = ''
                ErrorMessage = "File not found"
            }
        }

        # Take one snapshot and never reopen the user's path. Everything validated below, including
        # the file handed to winget, is derived from these bytes.
        $importBytes = [System.IO.File]::ReadAllBytes($FilePath)
        $importContent = [System.Text.UTF8Encoding]::new($false, $true).GetString($importBytes).TrimStart([char]0xFEFF)
        $importManifest = $importContent | ConvertFrom-Json -ErrorAction Stop
        $importApplications = [System.Collections.Generic.List[ApplicationInfo]]::new()
        $importErrors = [System.Collections.Generic.List[string]]::new()
        $sourceGroups = @()

        function Resolve-ImportField {
            param(
                [object]$Object,
                [string]$Alias,
                [string]$Canonical,
                [string]$Label,
                [string]$Default = ''
            )
            $aliasProperty = $Object.PSObject.Properties[$Alias]
            $canonicalProperty = $null
            if ($Canonical) {
                $canonicalObject = $Object
                $propertyPath = $Canonical.Split('.')
                for ($pathIndex = 0; $pathIndex -lt $propertyPath.Count - 1; $pathIndex++) {
                    $pathProperty = $canonicalObject.PSObject.Properties[$propertyPath[$pathIndex]]
                    if (-not $pathProperty) { $canonicalObject = $null; break }
                    $canonicalObject = $pathProperty.Value
                }
                if ($null -ne $canonicalObject) {
                    $canonicalProperty = $canonicalObject.PSObject.Properties[$propertyPath[-1]]
                }
            }
            $aliasValue = $null
            $canonicalValue = $null
            if ($aliasProperty) {
                if ($aliasProperty.Value -isnot [string]) {
                    [void]$importErrors.Add("Invalid $Label in import file: expected a string.")
                    return $null
                }
                $aliasValue = $aliasProperty.Value.Trim()
            }
            if ($canonicalProperty) {
                if ($canonicalProperty.Value -isnot [string]) {
                    [void]$importErrors.Add("Invalid $Label in import file: expected a string.")
                    return $null
                }
                $canonicalValue = $canonicalProperty.Value.Trim()
            }
            if ($null -ne $aliasValue -and $null -ne $canonicalValue -and
                -not $aliasValue.Equals($canonicalValue, [System.StringComparison]::OrdinalIgnoreCase)) {
                [void]$importErrors.Add("Conflicting $Label alias and canonical values in import file: '$aliasValue' and '$canonicalValue'.")
                return $null
            }
            if ($null -ne $canonicalValue) { return $canonicalValue }
            if ($null -ne $aliasValue) { return $aliasValue }
            return $Default
        }

        if ($null -eq $importManifest -or $importManifest -isnot [System.Management.Automation.PSCustomObject]) {
            throw 'Import file must contain a JSON object.'
        }
        $hasSources = $importManifest.PSObject.Properties['Sources'] -and $null -ne $importManifest.Sources
        $hasPackages = $importManifest.PSObject.Properties['Packages'] -and $null -ne $importManifest.Packages
        if ($hasSources -and $hasPackages) {
            [void]$importErrors.Add('Import file cannot contain both Sources and Packages schemas.')
        }
        elseif ($hasSources) {
            if ($importManifest.Sources -isnot [System.Collections.IList]) {
                [void]$importErrors.Add('Import Sources must be an array.')
            }
            else {
                $sourceGroups = @($importManifest.Sources)
            }
        }
        elseif ($hasPackages) {
            if ($importManifest.Packages -isnot [System.Collections.IList]) {
                [void]$importErrors.Add('Import Packages must be an array.')
            }
            else {
                $sourceGroups = @([PSCustomObject]@{ Packages = $importManifest.Packages })
            }
        }
        else {
            [void]$importErrors.Add('Import file must contain a Sources or Packages array.')
        }

        foreach ($group in $sourceGroups) {
            if ($null -eq $group -or $group -isnot [System.Management.Automation.PSCustomObject]) {
                [void]$importErrors.Add('Each import source group must be an object.')
                continue
            }
            $groupPackages = $group.PSObject.Properties['Packages']
            if (-not $groupPackages -or $null -eq $group.Packages -or $group.Packages -isnot [System.Collections.IList]) {
                [void]$importErrors.Add('Each import source group must contain a Packages array.')
                continue
            }
            $packageCount += @($group.Packages).Count

            $groupSource = 'winget'
            $groupSourceExplicit = $false
            $sourceDetailsProperty = $group.PSObject.Properties['SourceDetails']
            if ($sourceDetailsProperty) {
                if ($null -eq $group.SourceDetails -or $group.SourceDetails -isnot [System.Management.Automation.PSCustomObject]) {
                    [void]$importErrors.Add('SourceDetails must be an object.')
                    continue
                }
                if ($group.SourceDetails.PSObject.Properties['Name']) { $groupSourceExplicit = $true }
            }
            if ($group.PSObject.Properties['Source']) { $groupSourceExplicit = $true }
            if ($sourceDetailsProperty -and -not $group.SourceDetails.PSObject.Properties['Name'] -and -not $group.PSObject.Properties['Source']) {
                [void]$importErrors.Add('Canonical SourceDetails.Name is required when SourceDetails is present.')
                continue
            }
            $groupSource = Resolve-ImportField -Object $group -Alias 'Source' -Canonical 'SourceDetails.Name' -Label 'source' -Default 'winget'
            if ($null -eq $groupSource) { continue }
            if ($groupSource -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\z') {
                [void]$importErrors.Add("Invalid source in import file: '$groupSource'.")
                continue
            }

            foreach ($package in @($group.Packages)) {
                if ($null -eq $package -or $package -isnot [System.Management.Automation.PSCustomObject]) {
                    [void]$importErrors.Add('Each import package must be an object.')
                    continue
                }
                $packageId = Resolve-ImportField -Object $package -Alias 'PackageId' -Canonical 'PackageIdentifier' -Label 'package identifier'
                if ($null -eq $packageId) { continue }
                if (-not (Test-ValidWinGetPackage -PackageId $packageId -Source $groupSource)) {
                    [void]$importErrors.Add("Invalid package ID in import file: '$packageId'.")
                    continue
                }

                $packageSource = Resolve-ImportField -Object $package -Alias 'Source' -Label 'source' -Default $groupSource
                if ($null -eq $packageSource) { continue }
                if ($groupSourceExplicit -and $package.PSObject.Properties['Source'] -and
                    -not $packageSource.Equals($groupSource, [System.StringComparison]::OrdinalIgnoreCase)) {
                    [void]$importErrors.Add("Conflicting source values in import file: '$groupSource' and '$packageSource'.")
                    continue
                }
                if ($packageSource -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\z') {
                    [void]$importErrors.Add("Invalid source in import file: '$packageSource'.")
                    continue
                }

                $version = ''
                if ($package.PSObject.Properties['Version']) {
                    if ($package.Version -isnot [string] -or
                        $package.Version -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*\z') {
                        [void]$importErrors.Add("Invalid version in import file for package '$packageId'.")
                        continue
                    }
                    $version = $package.Version.Trim()
                }

                $app = [ApplicationInfo]::new($packageId, $packageId)
                $app.Source = $packageSource
                $app.DesiredVersion = $version
                $importApplications.Add($app)
            }
        }

        $operationPreflight = Test-DeploymentOperationPreflight -OperationType Import
        $packagePreflight = $null
        if ($importApplications.Count -gt 0) {
            $packagePreflight = Test-DeploymentPreflight -Applications $importApplications.ToArray() -OperationType Install
        }
        $preflightErrors = @($operationPreflight.Errors) + @($importErrors)
        if ($packagePreflight) { $preflightErrors += @($packagePreflight.Errors) }
        if (-not $operationPreflight.Passed -or $preflightErrors.Count -gt 0) {
            $message = $preflightErrors -join ' '
            Write-LogMessage "Import blocked by deployment policy: $message" -Level Error
            return [PSCustomObject]@{
                Success = $false
                ExitCode = -1
                InstalledCount = 0
                FailedCount = $packageCount
                Output = ''
                ErrorMessage = $message
            }
        }

        # Emit only canonical schema 2.0 fields, grouped by source. No alias or unvalidated field
        # from the input can reach winget.
        $packagesBySource = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $sourceOrder = [System.Collections.Generic.List[string]]::new()
        foreach ($app in $importApplications) {
            if (-not $packagesBySource.ContainsKey($app.Source)) {
                $packagesBySource[$app.Source] = [System.Collections.Generic.List[object]]::new()
                $sourceOrder.Add($app.Source)
            }
            $canonicalPackage = [ordered]@{ PackageIdentifier = $app.PackageId }
            $canonicalVersion = [string]$app.DesiredVersion
            if ($Script:State -and $Script:State.PinRegistry) {
                foreach ($pinKey in @($Script:State.PinRegistry.Keys)) {
                    if ([string]$pinKey -eq [string]$app.PackageId) {
                        $registryVersion = [string]$Script:State.PinRegistry[$pinKey]
                        if (-not [string]::IsNullOrWhiteSpace($registryVersion)) {
                            $canonicalVersion = $registryVersion.Trim()
                        }
                        break
                    }
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($canonicalVersion)) {
                $canonicalPackage['Version'] = $canonicalVersion
            }
            $packagesBySource[$app.Source].Add($canonicalPackage)
        }
        if ($sourceOrder.Count -eq 0) {
            throw 'Import file contains no packages to import.'
        }

        # winget validates the import file against packages.schema.2.0 (which requires $schema and
        # SourceDetails Argument/Identifier/Name/Type) and matches sources by Identifier. Take those
        # details from the sources configured on this machine, never from the input file.
        $configuredSources = Get-WinGetConfiguredSourceDetails
        $missingSources = @($sourceOrder | Where-Object { -not $configuredSources.ContainsKey($_) })
        if ($missingSources.Count -gt 0) {
            $message = "Import requires WinGet source(s) that are not configured on this machine: $($missingSources -join ', ')."
            Write-LogMessage $message -Level Error
            return [PSCustomObject]@{
                Success = $false
                ExitCode = -1
                InstalledCount = 0
                FailedCount = $packageCount
                Output = ''
                ErrorMessage = $message
            }
        }

        $canonicalSources = foreach ($sourceName in $sourceOrder) {
            $details = $configuredSources[$sourceName]
            [ordered]@{
                Packages = @($packagesBySource[$sourceName].ToArray())
                SourceDetails = [ordered]@{
                    Argument   = $details.Argument
                    Identifier = $details.Identifier
                    Name       = $details.Name
                    Type       = $details.Type
                }
            }
        }
        $canonicalManifest = [ordered]@{
            '$schema' = 'https://aka.ms/winget-packages.schema.2.0.json'
            CreationDate = [datetime]::UtcNow.ToString('o')
            Sources = @($canonicalSources)
        }
        $canonicalBytes = [System.Text.Encoding]::UTF8.GetBytes(($canonicalManifest | ConvertTo-Json -Depth 5))

        $tempImportPath = [System.IO.Path]::Combine(
            [System.IO.Path]::GetTempPath(), 'wgam-import-' + [guid]::NewGuid().ToString('N') + '.json')
        $importStream = [System.IO.FileStream]::new(
            $tempImportPath, [System.IO.FileMode]::CreateNew,
            [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $importStream.Write($canonicalBytes, 0, $canonicalBytes.Length)
        }
        finally {
            $importStream.Dispose()
        }

        $wingetArgs = @('import', '--import-file', $tempImportPath)
        Write-LogMessage "Importing validated package snapshot from '$FilePath'..." -Level Info
        $finalArgs = Get-WinGetArguments -BaseArgs $wingetArgs -CommandName 'import'
        $importTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetImport' -FallbackSeconds 3600
        $result = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $importTimeout -RetryCount 1 -RetryDelaySeconds 5

        if ($result.Success) {
            Write-LogMessage "Import completed successfully" -Level Success
        } else {
            Write-LogMessage "Import failed: $($result.ErrorMessage)" -Level Error
        }

        return [PSCustomObject]@{
            Success = $result.Success
            ExitCode = $result.ExitCode
            InstalledCount = if ($result.Success) { $packageCount } else { 0 }
            FailedCount = if ($result.Success) { 0 } else { $packageCount }
            Output = $result.Output
            ErrorMessage = $result.ErrorMessage
        }
    }
    catch {
        Write-LogMessage "Error importing packages: $($_.Exception.Message)" -Level Error
        return [PSCustomObject]@{
            Success = $false
            ExitCode = -1
            InstalledCount = 0
            FailedCount = $packageCount
            Output = ''
            ErrorMessage = $_.Exception.Message
        }
    }
    finally {
        if ($tempImportPath -and (Test-Path -LiteralPath $tempImportPath)) {
            Remove-Item -LiteralPath $tempImportPath -Force -ErrorAction SilentlyContinue
        }
    }
}



<#
.SYNOPSIS
    Reads and validates a WinGet configuration file.
.DESCRIPTION
    Loads a YAML configuration file and validates it against WinGet's configuration
    schema. Returns a WinGetConfiguration object with validation status.
.PARAMETER FilePath
    The path to the configuration YAML file.
#>
function Get-WinGetConfiguration {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath
    )

    try {
        $resolvedPath = Resolve-ApplicationInputPath -Path $FilePath

        $config = [WinGetConfiguration]::new($resolvedPath)

        $wingetArgs = @('configure', 'show', '--file', $resolvedPath)
        $result = Invoke-WinGetCommand -Arguments (Get-WinGetArguments -BaseArgs $wingetArgs -CommandName 'configure') -TimeoutSeconds 60 -RetryCount 1 -RetryDelaySeconds 2

        if ($result.Success) {
            $config.ValidationStatus = 'Valid'
            $summary = ($result.Output -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 5) -join ' '
            if ($summary.Length -gt 500) {
                $summary = $summary.Substring(0, 500)
            }
            $config.Description = $summary
        } else {
            $config.ValidationStatus = 'Invalid'
        }

        return $config

    }
    catch {
        Write-LogMessage "Error reading configuration: $($_.Exception.Message)" -Level Error
        return $null
    }
}

<#
.SYNOPSIS
    Validates a WinGet configuration file.
.DESCRIPTION
    Checks whether a YAML configuration file is valid according to WinGet's
    configuration schema without actually applying it.
.PARAMETER FilePath
    The path to the configuration YAML file to validate.
#>
function Test-WinGetConfiguration {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath
    )

    try {
        $resolvedPath = Resolve-ApplicationInputPath -Path $FilePath

        $wingetArgs = @('configure', 'validate', '--file', $resolvedPath)
        $result = Invoke-WinGetCommand -Arguments (Get-WinGetArguments -BaseArgs $wingetArgs -CommandName 'configure') -TimeoutSeconds 60 -RetryCount 1 -RetryDelaySeconds 2

        if ($result.Success) {
            Write-LogMessage "Configuration validation passed" -Level Success
        } else {
            Write-LogMessage "Configuration validation failed: $($result.ErrorMessage)" -Level Warning
        }

        return $result.Success

    }
    catch {
        Write-LogMessage "Error validating configuration: $($_.Exception.Message)" -Level Error
        return $false
    }
}

<#
.SYNOPSIS
    Applies a WinGet configuration file.
.DESCRIPTION
    Executes a WinGet configuration file to set up the system according to
    the defined configuration manifest.
.PARAMETER FilePath
    The path to the configuration YAML file to apply.
#>
function Invoke-WinGetConfiguration {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath
    )

    try {
        $preflight = Test-DeploymentOperationPreflight -OperationType Configure
        if (-not $preflight.Passed) {
            $message = $preflight.Errors -join ' '
            Write-LogMessage "Configuration apply blocked by deployment policy: $message" -Level Error
            return $false
        }

        $resolvedPath = Resolve-ApplicationInputPath -Path $FilePath

        $wingetArgs = @('configure', '--file', $resolvedPath)
        Write-LogMessage "Applying WinGet configuration from '$resolvedPath'..." -Level Info
        $finalArgs = Get-WinGetArguments -BaseArgs $wingetArgs -CommandName 'configure'
        $configTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetConfigure' -FallbackSeconds 600
        $result = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $configTimeout -RetryCount 1 -RetryDelaySeconds 5

        if ($result.Success) {
            Write-LogMessage "Configuration applied successfully" -Level Success
        } else {
            Write-LogMessage "Configuration application failed: $($result.ErrorMessage)" -Level Error
        }

        return $result.Success

    }
    catch {
        Write-LogMessage "Error applying configuration: $($_.Exception.Message)" -Level Error
        return $false
    }
}

<#
.SYNOPSIS
    Lists all available WinGet experimental features.
.DESCRIPTION
    Retrieves the current status of all experimental features in WinGet,
    indicating which features are enabled or disabled.
#>
function Get-WinGetFeatures {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param()

    try {
        $wingetArgs = @('features')
        $query = Invoke-WinGetQuery -BaseArgs $wingetArgs -CommandName 'features' -TimeoutKey 'WinGetList' -RetryCount 1

        if (-not $query.Success) {
            Write-LogMessage "Failed to get features: $($query.ErrorMessage)" -Level Error
            return @()
        }

        $features = [System.Collections.Generic.List[WinGetFeature]]::new()

        foreach ($row in $query.Rows) {
            try {
                $name = if ($row.PSObject.Properties['Feature']) { $row.Feature.Trim() }
                        elseif ($row.PSObject.Properties['Name']) { $row.Name.Trim() }
                        else { continue }

                $state = if ($row.PSObject.Properties['State']) { $row.State.Trim() }
                          elseif ($row.PSObject.Properties['Status']) { $row.Status.Trim() }
                          else { 'Disabled' }

                $feature = [WinGetFeature]::new($name)
                $feature.IsEnabled = $state -eq 'Enabled'

                $features.Add($feature)
            }
            catch {
                Write-Debug "Error parsing feature row: $($_.Exception.Message)"
            }
        }

        return $features.ToArray()

    }
    catch {
        Write-LogMessage "Error getting WinGet features: $($_.Exception.Message)" -Level Error
        return @()
    }
}

function Invoke-WinGetServiceCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$BaseArgs,
        [Parameter(Mandatory)][string]$CommandName,
        [string]$TimeoutKey = 'WinGetList',
        [int]$FallbackSeconds = 120,
        [int]$RetryCount = 1,
        [int]$RetryDelaySeconds = 2
    )

    try {
        $timeoutSeconds = Get-CommandTimeoutSeconds -TimeoutKey $TimeoutKey -FallbackSeconds $FallbackSeconds
        $finalArgs = Get-WinGetArguments -BaseArgs $BaseArgs -CommandName $CommandName
        $result = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $timeoutSeconds -RetryCount $RetryCount -RetryDelaySeconds $RetryDelaySeconds
        return $result
    }
    catch {
        Write-LogMessage "WinGet command '$CommandName' failed before completion: $($_.Exception.Message)" -Level Error
        return [PSCustomObject]@{
            Success      = $false
            ExitCode     = -1
            Output       = ''
            ErrorMessage = $_.Exception.Message
        }
    }
}

function Add-WinGetSource {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Argument,
        [string]$Type,
        [ValidateSet('none', 'trusted')][string]$TrustLevel,
        [string]$Header,
        [switch]$Explicit
    )

    try {
        if (-not (Test-WinGetOptionValue -Value $Name -Description 'Source name')) { throw 'Source name must be non-empty and cannot begin with a dash or contain unsafe characters.' }
        if (-not (Test-WinGetOptionValue -Value $Argument -Description 'Source argument')) { throw 'Source argument must be non-empty and cannot begin with a dash or contain unsafe characters.' }
        if (-not [string]::IsNullOrEmpty($Type) -and
            -not (Test-WinGetOptionValue -Value $Type -Description 'Source type')) {
            throw 'Source type cannot begin with a dash or contain unsafe characters.'
        }
        if (-not [string]::IsNullOrEmpty($Header) -and
            -not (Test-WinGetOptionValue -Value $Header -Description 'Source header')) {
            throw 'Source header cannot begin with a dash or contain unsafe characters.'
        }

        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('source')
        $wingetArgs.Add('add')
        $wingetArgs.Add('--name')
        $wingetArgs.Add($Name.Trim())
        $wingetArgs.Add('--arg')
        $wingetArgs.Add($Argument.Trim())

        if (-not [string]::IsNullOrWhiteSpace($Type)) {
            $wingetArgs.Add('--type')
            $wingetArgs.Add($Type.Trim())
        }
        if (-not [string]::IsNullOrWhiteSpace($TrustLevel)) {
            $wingetArgs.Add('--trust-level')
            $wingetArgs.Add($TrustLevel.Trim())
        }
        if (-not [string]::IsNullOrWhiteSpace($Header)) {
            $wingetArgs.Add('--header')
            $wingetArgs.Add($Header.Trim())
        }
        if ($Explicit) {
            $wingetArgs.Add('--explicit')
        }

        $result = Invoke-WinGetServiceCommand -BaseArgs $wingetArgs.ToArray() -CommandName 'source' -TimeoutKey 'WinGetList' -FallbackSeconds 180
        if ($result.Success) {
            Write-LogMessage "Source '$Name' added successfully." -Level Success
        } else {
            Write-LogMessage "Failed to add source '$Name': $($result.ErrorMessage)" -Level Error
        }
        return [bool]$result.Success
    }
    catch {
        Write-LogMessage "Error adding WinGet source '$Name': $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Edit-WinGetSource {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Nullable[bool]]$Explicit,
        [string]$Header
    )

    try {
        if (-not (Test-WinGetOptionValue -Value $Name -Description 'Source name')) { throw 'Source name must be non-empty and cannot begin with a dash or contain unsafe characters.' }
        if (-not [string]::IsNullOrEmpty($Header) -and
            -not (Test-WinGetOptionValue -Value $Header -Description 'Source header')) {
            throw 'Source header cannot begin with a dash or contain unsafe characters.'
        }

        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('source')
        $wingetArgs.Add('edit')
        $wingetArgs.Add('--name')
        $wingetArgs.Add($Name.Trim())

        if ($null -ne $Explicit) {
            $wingetArgs.Add('--explicit')
            $wingetArgs.Add($Explicit.Value.ToString().ToLowerInvariant())
        }
        if (-not [string]::IsNullOrWhiteSpace($Header)) {
            $wingetArgs.Add('--header')
            $wingetArgs.Add($Header.Trim())
        }

        $result = Invoke-WinGetServiceCommand -BaseArgs $wingetArgs.ToArray() -CommandName 'source' -TimeoutKey 'WinGetList' -FallbackSeconds 120
        return [bool]$result.Success
    }
    catch {
        Write-LogMessage "Error editing WinGet source '$Name': $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Remove-WinGetSource {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param([Parameter(Mandatory)][string]$Name)

    try {
        if (-not (Test-WinGetOptionValue -Value $Name -Description 'Source name')) { throw 'Source name must be non-empty and cannot begin with a dash.' }
        $result = Invoke-WinGetServiceCommand -BaseArgs @('source', 'remove', '--name', $Name.Trim()) -CommandName 'source' -TimeoutKey 'WinGetList' -FallbackSeconds 120
        return [bool]$result.Success
    }
    catch {
        Write-LogMessage "Error removing WinGet source '$Name': $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Reset-WinGetSource {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [string]$Name,
        [switch]$Force
    )

    try {
        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('source')
        $wingetArgs.Add('reset')
        if ($null -ne $Name -and $Name -ne '') {
            if (-not (Test-WinGetOptionValue -Value $Name -Description 'Source name')) { throw 'Source name cannot begin with a dash or contain unsafe characters.' }
            $wingetArgs.Add('--name')
            $wingetArgs.Add($Name.Trim())
        }
        if ($Force) {
            $wingetArgs.Add('--force')
        }

        $result = Invoke-WinGetServiceCommand -BaseArgs $wingetArgs.ToArray() -CommandName 'source' -TimeoutKey 'WinGetList' -FallbackSeconds 180
        return [bool]$result.Success
    }
    catch {
        Write-LogMessage "Error resetting WinGet sources: $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Export-WinGetSource {
    [CmdletBinding()]
    param([string]$Name)

    try {
        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('source')
        $wingetArgs.Add('export')
        if ($null -ne $Name -and $Name -ne '') {
            if (-not (Test-WinGetOptionValue -Value $Name -Description 'Source name')) { throw 'Source name cannot begin with a dash or contain unsafe characters.' }
            $wingetArgs.Add('--name')
            $wingetArgs.Add($Name.Trim())
        }

        return Invoke-WinGetServiceCommand -BaseArgs $wingetArgs.ToArray() -CommandName 'source' -TimeoutKey 'WinGetList' -FallbackSeconds 120
    }
    catch {
        Write-LogMessage "Error exporting WinGet source '$Name': $($_.Exception.Message)" -Level Error
        return [PSCustomObject]@{ Success = $false; ErrorMessage = $_.Exception.Message; Output = '' }
    }
}

function Get-WinGetPins {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param(
        [string]$PackageId,
        [string]$Source,
        [switch]$ThrowOnError
    )

    if ($null -ne $PackageId -and $PackageId -ne '' -and
        -not (Test-WinGetOptionValue -Value $PackageId -Description 'Package ID')) {
        throw 'Package ID cannot begin with a dash or contain unsafe characters.'
    }
    if ($null -ne $Source -and $Source -ne '' -and
        -not (Test-WinGetOptionValue -Value $Source -Description 'Source')) {
        throw 'Source cannot begin with a dash or contain unsafe characters.'
    }

    $wingetArgs = [System.Collections.Generic.List[string]]::new()
    $wingetArgs.Add('pin')
    $wingetArgs.Add('list')
    if (-not [string]::IsNullOrWhiteSpace($PackageId)) {
        $wingetArgs.Add('--id')
        $wingetArgs.Add($PackageId.Trim())
        $wingetArgs.Add('--exact')
    }
    if (-not [string]::IsNullOrWhiteSpace($Source)) {
        $wingetArgs.Add('--source')
        $wingetArgs.Add($Source.Trim())
    }

    $query = Invoke-WinGetQuery -BaseArgs $wingetArgs.ToArray() -CommandName 'pin' -TimeoutKey 'WinGetList' -RetryCount 1
    if (-not $query.Success) {
        $message = "Failed to list WinGet pins: $($query.ErrorMessage)"
        Write-LogMessage $message -Level Error
        if ($ThrowOnError) { throw $message }
        return @()
    }
    return @($query.Rows)
}

function Add-WinGetPin {
    [CmdletBinding(DefaultParameterSetName = 'ById')]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'ById')][string]$PackageId,
        [string]$Version,
        [string]$Source,
        [switch]$Blocking,
        [switch]$Installed,
        [switch]$Force
    )

    try {
        if (-not (Test-WinGetOptionValue -Value $PackageId -Description 'Package ID')) { throw 'Package ID must be non-empty and cannot begin with a dash.' }

        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('pin')
        $wingetArgs.Add('add')
        $wingetArgs.Add('--id')
        $wingetArgs.Add($PackageId.Trim())
        $wingetArgs.Add('--exact')

        if (-not [string]::IsNullOrEmpty($Version)) {
            if (-not (Test-WinGetOptionValue -Value $Version -Description 'Pin version')) {
                throw 'Pin version cannot begin with a dash or contain unsafe characters.'
            }
            $wingetArgs.Add('--version')
            $wingetArgs.Add($Version.Trim())
        }
        if ($null -ne $Source -and $Source -ne '') {
            if (-not (Test-WinGetOptionValue -Value $Source -Description 'Source')) { throw 'Source cannot begin with a dash or contain unsafe characters.' }
            $wingetArgs.Add('--source')
            $wingetArgs.Add($Source.Trim())
        }
        if ($Blocking) { $wingetArgs.Add('--blocking') }
        if ($Installed) { $wingetArgs.Add('--installed') }
        if ($Force) { $wingetArgs.Add('--force') }

        $result = Invoke-WinGetServiceCommand -BaseArgs $wingetArgs.ToArray() -CommandName 'pin' -TimeoutKey 'WinGetInstall' -FallbackSeconds 120
        if ($result.Success) {
            Write-LogMessage "Native WinGet pin added for $PackageId." -Level Success
        } else {
            Write-LogMessage "Failed to add native WinGet pin for ${PackageId}: $($result.ErrorMessage)" -Level Error
        }
        return [bool]$result.Success
    }
    catch {
        Write-LogMessage "Error adding native WinGet pin for '$PackageId': $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Remove-WinGetPin {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string]$Source,
        [switch]$Installed
    )

    try {
        if (-not (Test-WinGetOptionValue -Value $PackageId -Description 'Package ID')) { throw 'Package ID must be non-empty and cannot begin with a dash.' }

        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('pin')
        $wingetArgs.Add('remove')
        $wingetArgs.Add('--id')
        $wingetArgs.Add($PackageId.Trim())
        $wingetArgs.Add('--exact')
        if ($null -ne $Source -and $Source -ne '') {
            if (-not (Test-WinGetOptionValue -Value $Source -Description 'Source')) { throw 'Source cannot begin with a dash or contain unsafe characters.' }
            $wingetArgs.Add('--source')
            $wingetArgs.Add($Source.Trim())
        }
        if ($Installed) { $wingetArgs.Add('--installed') }

        $result = Invoke-WinGetServiceCommand -BaseArgs $wingetArgs.ToArray() -CommandName 'pin' -TimeoutKey 'WinGetInstall' -FallbackSeconds 120
        return [bool]$result.Success
    }
    catch {
        Write-LogMessage "Error removing native WinGet pin for '$PackageId': $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Reset-WinGetPins {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [string]$Source,
        [switch]$Force
    )

    try {
        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('pin')
        $wingetArgs.Add('reset')
        if ($null -ne $Source -and $Source -ne '') {
            if (-not (Test-WinGetOptionValue -Value $Source -Description 'Source')) { throw 'Source cannot begin with a dash or contain unsafe characters.' }
            $wingetArgs.Add('--source')
            $wingetArgs.Add($Source.Trim())
        }
        if ($Force) { $wingetArgs.Add('--force') }

        $result = Invoke-WinGetServiceCommand -BaseArgs $wingetArgs.ToArray() -CommandName 'pin' -TimeoutKey 'WinGetInstall' -FallbackSeconds 120
        return [bool]$result.Success
    }
    catch {
        Write-LogMessage "Error resetting native WinGet pins: $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Open-WinGetUserSettings {
    [CmdletBinding()]
    param()

    return Invoke-WinGetServiceCommand -BaseArgs @('settings') -CommandName 'settings' -TimeoutKey 'WinGetList' -FallbackSeconds 60
}

function Export-WinGetSettings {
    [CmdletBinding()]
    param()

    return Invoke-WinGetServiceCommand -BaseArgs @('settings', 'export') -CommandName 'settings' -TimeoutKey 'WinGetList' -FallbackSeconds 60
}

function Set-WinGetAdminSetting {
    [CmdletBinding(DefaultParameterSetName = 'Enable')]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(ParameterSetName = 'Enable')][switch]$Enable,
        [Parameter(ParameterSetName = 'Disable')][switch]$Disable
    )

    if (-not (Test-IsElevatedSession)) {
        return [PSCustomObject]@{
            Success      = $false
            ExitCode     = -1
            Output       = ''
            ErrorMessage = 'Changing WinGet administrator settings requires an elevated administrator session.'
        }
    }

    if (-not (Test-WinGetOptionValue -Value $Name -Description 'Administrator setting name')) {
        return [PSCustomObject]@{
            Success      = $false
            ExitCode     = -1
            Output       = ''
            ErrorMessage = 'Administrator setting name cannot be empty, begin with a dash, or contain unsafe characters.'
        }
    }

    $enableRequested = ($PSCmdlet.ParameterSetName -eq 'Enable') -or $Enable
    $stateSwitch = if ($Disable -and -not $enableRequested) { '--disable' } else { '--enable' }
    return Invoke-WinGetServiceCommand -BaseArgs @('settings', 'set', $Name.Trim(), $stateSwitch) -CommandName 'settings' -TimeoutKey 'WinGetList' -FallbackSeconds 60
}

function Reset-WinGetAdminSetting {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    if (-not (Test-IsElevatedSession)) {
        return [PSCustomObject]@{
            Success      = $false
            ExitCode     = -1
            Output       = ''
            ErrorMessage = 'Resetting WinGet administrator settings requires an elevated administrator session.'
        }
    }

    if (-not (Test-WinGetOptionValue -Value $Name -Description 'Administrator setting name')) {
        return [PSCustomObject]@{
            Success      = $false
            ExitCode     = -1
            Output       = ''
            ErrorMessage = 'Administrator setting name cannot be empty, begin with a dash, or contain unsafe characters.'
        }
    }

    return Invoke-WinGetServiceCommand -BaseArgs @('settings', 'reset', $Name.Trim()) -CommandName 'settings' -TimeoutKey 'WinGetList' -FallbackSeconds 60
}

function Get-WinGetConfigurationList {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param([switch]$ThrowOnError)

    $query = Invoke-WinGetQuery -BaseArgs @('configure', 'list') -CommandName 'configure' -TimeoutKey 'WinGetList' -RetryCount 1
    if (-not $query.Success) {
        $message = "Failed to list WinGet configuration history: $($query.ErrorMessage)"
        Write-LogMessage $message -Level Error
        if ($ThrowOnError) { throw $message }
        return @()
    }
    return @($query.Rows)
}

function Test-WinGetConfigurationState {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param([Parameter(Mandatory)][string]$FilePath)

    try {
        $resolvedPath = Resolve-ApplicationInputPath -Path $FilePath
        if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
            Write-LogMessage "Configuration file not found: '$resolvedPath'" -Level Error
            return $false
        }

        $result = Invoke-WinGetServiceCommand -BaseArgs @('configure', 'test', '--file', $resolvedPath) -CommandName 'configure' -TimeoutKey 'WinGetList' -FallbackSeconds 300
        return [bool]$result.Success
    }
    catch {
        Write-LogMessage "Configuration test failed: $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Export-WinGetConfiguration {
    [CmdletBinding(DefaultParameterSetName = 'All')]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$OutputPath,
        [Parameter(ParameterSetName = 'All')][switch]$All,
        [Parameter(ParameterSetName = 'Package')][string]$PackageId,
        [Parameter(ParameterSetName = 'Resource')][string]$Module,
        [Parameter(ParameterSetName = 'Resource')][string]$Resource
    )

    try {
        $resolvedOutputPath = [System.IO.Path]::GetFullPath($OutputPath)
        # Apply the same safe-path policy used by the other export paths (reparse points,
        # traversal, allowed base directories) before handing the path to winget.
        if (Get-Command Test-SafePathPolicy -ErrorAction SilentlyContinue) {
            $resolvedOutputPath = Test-SafePathPolicy -Path $resolvedOutputPath -AllowNonExisting
        }
        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('configure')
        $wingetArgs.Add('export')
        $wingetArgs.Add('--output')
        $wingetArgs.Add($resolvedOutputPath)

        $exportAllResources = ($PSCmdlet.ParameterSetName -eq 'All') -or $All

        if ($PSCmdlet.ParameterSetName -eq 'Package') {
            if (-not (Test-WinGetOptionValue -Value $PackageId -Description 'Package ID')) { throw 'Package ID must be non-empty and cannot begin with a dash.' }
            $wingetArgs.Add('--package-id')
            $wingetArgs.Add($PackageId.Trim())
        }
        elseif ($PSCmdlet.ParameterSetName -eq 'Resource') {
            if ([string]::IsNullOrWhiteSpace($Module) -or [string]::IsNullOrWhiteSpace($Resource)) {
                throw 'Module and resource are required for resource export.'
            }
            if (-not (Test-WinGetOptionValue -Value $Module -Description 'Configuration module') -or
                -not (Test-WinGetOptionValue -Value $Resource -Description 'Configuration resource')) {
                throw 'Configuration module and resource cannot begin with a dash or contain unsafe characters.'
            }
            $wingetArgs.Add('--module')
            $wingetArgs.Add($Module.Trim())
            $wingetArgs.Add('--resource')
            $wingetArgs.Add($Resource.Trim())
        }
        elseif ($exportAllResources) {
            $wingetArgs.Add('--all')
        }

        $result = Invoke-WinGetServiceCommand -BaseArgs $wingetArgs.ToArray() -CommandName 'configure' -TimeoutKey 'WinGetList' -FallbackSeconds 300
        return [bool]$result.Success
    }
    catch {
        Write-LogMessage "Error exporting WinGet configuration: $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Invoke-WinGetConfigurationHistory {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param([Parameter(Mandatory)][string]$HistoryIdentifier)

    if (-not (Test-WinGetOptionValue -Value $HistoryIdentifier -Description 'Configuration history identifier')) {
        Write-LogMessage 'Configuration history identifier must be non-empty and cannot begin with a dash.' -Level Error
        return $false
    }

    $preflight = Test-DeploymentOperationPreflight -OperationType ConfigureHistory
    if (-not $preflight.Passed) {
        Write-LogMessage ("Configuration history blocked by deployment policy: " + ($preflight.Errors -join ' ')) -Level Error
        return $false
    }

    $result = Invoke-WinGetServiceCommand -BaseArgs @('configure', '--history', $HistoryIdentifier.Trim()) -CommandName 'configure' -TimeoutKey 'WinGetInstall' -FallbackSeconds 600 -RetryDelaySeconds 5
    return [bool]$result.Success
}

function Get-WinGetInstallerHash {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [switch]$Msix
    )

    try {
        $resolvedPath = Resolve-ApplicationInputPath -Path $FilePath
    }
    catch {
        return [PSCustomObject]@{
            Success      = $false
            ExitCode     = -1
            Output       = ''
            ErrorMessage = $_.Exception.Message
        }
    }
    $wingetArgs = [System.Collections.Generic.List[string]]::new()
    $wingetArgs.Add('hash')
    $wingetArgs.Add('--file')
    $wingetArgs.Add($resolvedPath)
    if ($Msix) {
        $wingetArgs.Add('--msix')
    }

    return Invoke-WinGetServiceCommand -BaseArgs $wingetArgs.ToArray() -CommandName 'hash' -TimeoutKey 'WinGetList' -FallbackSeconds 120
}

function Test-WinGetManifest {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$ManifestPath,
        [switch]$PassThru
    )

    try {
        $resolvedPath = Resolve-ApplicationInputPath -Path $ManifestPath -AllowDirectory
    }
    catch {
        Write-LogMessage "Manifest path not found or not allowed: '$ManifestPath'" -Level Error
        $missingResult = [PSCustomObject]@{
            Success      = $false
            ExitCode     = -1
            Output       = ''
            ErrorMessage = $_.Exception.Message
        }
        if ($PassThru) {
            return $missingResult
        }
        return $false
    }

    $result = Invoke-WinGetServiceCommand -BaseArgs @('validate', '--manifest', $resolvedPath) -CommandName 'validate' -TimeoutKey 'WinGetList' -FallbackSeconds 120
    if ($PassThru) {
        return $result
    }
    return [bool]$result.Success
}

function Export-WinGetDscV3Resource {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][ValidateSet('package', 'source', 'user-settings-file', 'admin-settings')][string]$Resource,
        [string]$OutputDirectory,
        [switch]$PassThru
    )

    try {
        $wingetArgs = [System.Collections.Generic.List[string]]::new()
        $wingetArgs.Add('dscv3')
        $wingetArgs.Add($Resource)
        $wingetArgs.Add('--manifest')
        if (-not [string]::IsNullOrWhiteSpace($OutputDirectory)) {
            $wingetArgs.Add('--output')
            $wingetArgs.Add((Resolve-ApplicationInputPath -Path $OutputDirectory -AllowDirectory -AllowNonExisting))
        }

        $result = Invoke-WinGetServiceCommand -BaseArgs $wingetArgs.ToArray() -CommandName 'dscv3' -TimeoutKey 'WinGetList' -FallbackSeconds 120
        if ($PassThru) {
            return $result
        }
        return [bool]$result.Success
    }
    catch {
        Write-LogMessage "Error exporting WinGet DSC v3 resource '$Resource': $($_.Exception.Message)" -Level Error
        if ($PassThru) {
            return [PSCustomObject]@{
                Success      = $false
                ExitCode     = -1
                Output       = ''
                ErrorMessage = $_.Exception.Message
            }
        }
        return $false
    }
}



<#
.SYNOPSIS
    Gets the folder winget downloads installers into before running them.
.DESCRIPTION
    This is %TEMP%\WinGet. It is deliberately NOT %LOCALAPPDATA%\Microsoft\WinGet\Packages: that
    folder holds the installed payload of portable packages (the installed applications
    themselves), so treating it as a "cache" and deleting it uninstalls software.
#>
function Get-WinGetInstallerCacheRoot {
    [CmdletBinding()]
    [OutputType([System.String])]
    param()

    $temp = [System.IO.Path]::GetTempPath().TrimEnd([char]'\', [char]'/')
    return (Join-Path $temp 'WinGet')
}

<#
.SYNOPSIS
    Removes the children of a directory without ever following links.
.DESCRIPTION
    Junctions and symbolic links are removed as links (their targets are left alone), which
    Remove-Item -Recurse does not guarantee on Windows PowerShell 5.1. Read-only files are
    cleared first. Returns the number of entries that could not be removed.
#>
function Remove-DirectoryContentsSafely {
    [CmdletBinding()]
    [OutputType([System.Int32])]
    param([Parameter(Mandatory)][string]$Path)

    $failed = 0
    $directory = New-Object System.IO.DirectoryInfo($Path)
    foreach ($child in @($directory.EnumerateFileSystemInfos())) {
        $isLink = (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
        try {
            if ($child -is [System.IO.DirectoryInfo]) {
                if (-not $isLink) {
                    $failed += (Remove-DirectoryContentsSafely -Path $child.FullName)
                }
                $child.Delete()
            }
            else {
                if ($child.IsReadOnly) { $child.IsReadOnly = $false }
                $child.Delete()
            }
        }
        catch {
            $failed++
            Write-Debug "Could not remove '$($child.FullName)': $($_.Exception.Message)"
        }
    }
    return $failed
}

<#
.SYNOPSIS
    Gets a list of cached application installers.
.DESCRIPTION
    Returns information about all installers winget has downloaded (%TEMP%\WinGet),
    including file names, paths, sizes, and modification dates.
#>
function Get-CachedInstallers {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param()

    try {
        $cacheDir = Get-WinGetInstallerCacheRoot

        if (-not (Test-Path -LiteralPath $cacheDir)) {
            return @()
        }

        $installers = [System.Collections.Generic.List[object]]::new()
        $files = Get-ChildItem -LiteralPath $cacheDir -Recurse -Include *.exe, *.msi, *.msix, *.appx, *.zip -ErrorAction SilentlyContinue

        foreach ($file in $files) {
            [void]$installers.Add([PSCustomObject]@{
                Name = $file.Name
                FullPath = $file.FullName
                SizeBytes = $file.Length
                SizeMB = [Math]::Round($file.Length / 1MB, 2)
                LastModified = $file.LastWriteTime
            })
        }

        return $installers.ToArray() | Sort-Object LastModified -Descending

    }
    catch {
        Write-LogMessage "Error getting cached installers: $($_.Exception.Message)" -Level Error
        return @()
    }
}

<#
.SYNOPSIS
    Clears the WinGet installer cache.
.DESCRIPTION
    Removes the installers winget downloaded into %TEMP%\WinGet. Installed packages
    (%LOCALAPPDATA%\Microsoft\WinGet\Packages) are never touched. Prompts for confirmation
    unless the Force switch is used. Returns $false, and says so, when anything could not be
    removed (for example an installer that is still running).
.PARAMETER Force
    Switch to skip confirmation prompt.
#>
function Clear-InstallerCache {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [switch]$Force
    )

    try {
        $cacheDir = Get-WinGetInstallerCacheRoot

        if (-not (Test-Path -LiteralPath $cacheDir)) {
            Write-LogMessage "Cache directory does not exist" -Level Info
            return $true
        }

        if (Get-Command Test-SafePathPolicy -ErrorAction SilentlyContinue) {
            $cacheDir = Test-SafePathPolicy -Path $cacheDir -AllowDirectory
        } else {
            $cacheDir = [System.IO.Path]::GetFullPath($cacheDir)
        }

        # Defence in depth: this function recursively deletes, so it only ever runs on a folder
        # that is literally named "WinGet" and is not itself a link.
        $cacheInfo = New-Object System.IO.DirectoryInfo($cacheDir)
        if ($cacheInfo.Name -ne 'WinGet' -or ($cacheInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Refusing to clear '$cacheDir': it is not the winget installer download folder."
        }

        if (-not $Force) {
            $confirmation = Read-Host "Are you sure you want to clear the installer cache? This will delete the downloaded installers in $($cacheDir) (Y/N)"
            if ($confirmation -ne 'Y') {
                Write-LogMessage "Cache clear cancelled" -Level Info
                return $false
            }
        }

        Write-LogMessage "Clearing installer cache..." -Level Info
        $failedCount = Remove-DirectoryContentsSafely -Path $cacheDir
        if ($failedCount -gt 0) {
            Write-LogMessage "Installer cache only partly cleared: $failedCount item(s) could not be removed (they may be in use)." -Level Warning
            return $false
        }
        Write-LogMessage "Cache cleared successfully" -Level Success
        return $true

    }
    catch {
        Write-LogMessage "Error clearing cache: $($_.Exception.Message)" -Level Error
        return $false
    }
}

<#
.SYNOPSIS
    Calculates the total size of the installer cache.
.DESCRIPTION
    Returns the total disk space used by cached installers in megabytes.
#>
function Get-CacheSize {
    [CmdletBinding()]
    [OutputType([System.Double])]
    param()

    try {
        $cacheDir = Get-WinGetInstallerCacheRoot

        if (-not (Test-Path -LiteralPath $cacheDir)) {
            return 0
        }

        $size = (Get-ChildItem -LiteralPath $cacheDir -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        return [Math]::Round(([double]$size) / 1MB, 2)

    }
    catch {
        Write-Debug "Error calculating cache size: $($_.Exception.Message)"
        return 0
    }
}

#endregion 8 WinGet Operations
