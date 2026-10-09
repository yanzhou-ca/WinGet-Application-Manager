# Memoize whether "--output json" is supported, so we don't try (and fail) on every call.
# This also prevents the failed JSON probe from incrementing the circuit breaker on each query.
if ($null -eq $Script:WinGetJsonOutputSupported) {
    $Script:WinGetJsonOutputSupported = $null   # $null = unknown; $true/$false = tested
}
if ($null -eq $Script:WinGetJsonOutputSupportByCommand) {
    $Script:WinGetJsonOutputSupportByCommand = @{}
}

<#
.SYNOPSIS
    Parses WinGet JSON output into normalized package records.

.DESCRIPTION
    Converts raw JSON text from WinGet commands into a consistent array of package objects
    with standardized field names. Handles multiple WinGet version output formats including
    Sources wrapper (WinGet 1.6+), Data array, and Packages array.

.PARAMETER RawText
    The raw JSON text output from WinGet command.
#>
function ConvertFrom-WinGetJson {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$RawText)

    if ([string]::IsNullOrWhiteSpace($RawText)) {
        return , @()
    }

    try {
        $parsed = $RawText | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        return , @()
    }

    $records = @()
    if ($parsed -is [array]) {
        $records = @($parsed)
    }
    elseif ($parsed.PSObject.Properties['Sources']) {
        # WinGet 1.6+ wraps results: { "Sources": [ { "SourceName": "...", "Packages": [...] } ] }
        $sourceList = @($parsed.Sources)
        $allPkgs = [System.Collections.Generic.List[PSObject]]::new()
        foreach ($src in $sourceList) {
            if ($src -and $src.PSObject.Properties['Packages']) {
                $srcName = if ($src.PSObject.Properties['SourceName'] -and $src.SourceName) { $src.SourceName } else { "unknown" }
                foreach ($pkg in @($src.Packages)) {
                    if ($pkg) {
                        # Stamp SourceName onto each package entry so field extraction below can read it
                        if (-not $pkg.PSObject.Properties['Source']) {
                            $pkg | Add-Member -MemberType NoteProperty -Name 'Source' -Value $srcName -Force
                        }
                        $allPkgs.Add($pkg) | Out-Null
                    }
                }
            }
        }
        $records = $allPkgs.ToArray()
    }
    elseif ($parsed.PSObject.Properties['Data']) {
        $records = @($parsed.Data)
    }
    elseif ($parsed.PSObject.Properties['Packages']) {
        $records = @($parsed.Packages)
    }
    else {
        $records = @($parsed)
    }

    $normalized = [System.Collections.Generic.List[PSObject]]::new()

    foreach ($record in $records) {
        if (-not $record) {
            continue
        }

        $name = $null
        foreach ($candidate in @('Name', 'PackageName')) {
            if ($record.PSObject.Properties[$candidate] -and $record.$candidate) {
                $name = [string]$record.$candidate
                break
            }
        }

        $packageId = $null
        foreach ($candidate in @('Id', 'PackageIdentifier', 'PackageId')) {
            if ($record.PSObject.Properties[$candidate] -and $record.$candidate) {
                $packageId = [string]$record.$candidate
                break
            }
        }

        if ([string]::IsNullOrWhiteSpace($name) -or [string]::IsNullOrWhiteSpace($packageId)) {
            continue
        }

        $version = ""
        foreach ($candidate in @('Version', 'InstalledVersion')) {
            if ($record.PSObject.Properties[$candidate] -and $record.$candidate) {
                $version = [string]$record.$candidate
                break
            }
        }

        $available = ""
        foreach ($candidate in @('Available', 'AvailableVersion', 'LatestVersion')) {
            if ($record.PSObject.Properties[$candidate] -and $record.$candidate) {
                $available = [string]$record.$candidate
                break
            }
        }

        $source = "unknown"
        foreach ($candidate in @('Source', 'SourceName')) {
            if ($record.PSObject.Properties[$candidate] -and $record.$candidate) {
                $source = [string]$record.$candidate
                break
            }
        }

        $normalized.Add([PSCustomObject]@{
                Name      = $name.Trim()
                Id        = $packageId.Trim()
                Version   = $version
                Available = $available
                Source    = $source.Trim().ToLower()
            }) | Out-Null
    }

    return , $normalized.ToArray()

}

<#
.SYNOPSIS
    Parses WinGet command output into package records.

.DESCRIPTION
    Attempts to parse output from WinGet commands by first trying JSON parsing, then falling
    back to table parsing. Returns an array of normalized package objects.

.PARAMETER RawText
    The raw text output from a WinGet command.
#>
function ConvertFrom-WinGetOutput {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param([Parameter(Mandatory)][string]$RawText)

    $jsonRows = ConvertFrom-WinGetJson -RawText $RawText
    if ($jsonRows.Count -gt 0) {
        return , $jsonRows
    }

    return , (ConvertFrom-WinGetTable -RawText $RawText)

}

<#
.SYNOPSIS
    Executes a WinGet query command with automatic JSON fallback.

.DESCRIPTION
    Invokes a WinGet command with the specified arguments, attempting JSON output first for
    reliable parsing. Falls back to table parsing if JSON is unsupported. Includes retry logic
    and circuit breaker handling.

.PARAMETER BaseArgs
    The base arguments to pass to WinGet (e.g., 'list', 'search').

.PARAMETER CommandName
    The WinGet command name being executed (e.g., 'list', 'install', 'upgrade').

.PARAMETER TimeoutKey
    The timeout configuration key to look up from settings.

.PARAMETER RetryCount
    Number of times to retry on failure (default: 1).
#>
function Invoke-WinGetQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$BaseArgs,
        [Parameter(Mandatory)][string]$CommandName,
        [string]$TimeoutKey = "WinGetList",
        [int]$RetryCount = 1
    )

    $timeoutSeconds = Get-CommandTimeoutSeconds -TimeoutKey $TimeoutKey -FallbackSeconds 120

    $jsonCapabilityKey = if ($BaseArgs.Count -gt 0) {
        ([string]$BaseArgs[0]).Trim().ToLowerInvariant()
    }
    else {
        $CommandName.Trim().ToLowerInvariant()
    }
    $jsonSupportForCommand = if ($Script:WinGetJsonOutputSupportByCommand.ContainsKey($jsonCapabilityKey)) {
        $Script:WinGetJsonOutputSupportByCommand[$jsonCapabilityKey]
    }
    else {
        $null
    }

    # Only attempt the JSON probe for this command if we haven't already determined it's unsupported.
    # A failed "--output json" probe (argument not recognized) must NOT count against
    # the circuit breaker -- it is an expected, permanent capability gap, not a transient
    # connectivity failure.
    if ($jsonSupportForCommand -ne $false) {
        $jsonArgs = @($BaseArgs)
        if ($jsonArgs -notcontains '--output') {
            $jsonArgs += @('--output', 'json')
        }
        $finalJsonArgs = Get-WinGetArguments -BaseArgs $jsonArgs -CommandName $CommandName

        $jsonResult = Invoke-WinGetCommand -Arguments $finalJsonArgs -TimeoutSeconds $timeoutSeconds -RetryCount 0 -RetryDelaySeconds 1 -SkipCircuitBreaker
        if ($jsonResult.Success) {
            $rows = ConvertFrom-WinGetJson -RawText $jsonResult.Output
            if ($rows.Count -gt 0) {
                $Script:WinGetJsonOutputSupported = $true
                $Script:WinGetJsonOutputSupportByCommand[$jsonCapabilityKey] = $true
                return [PSCustomObject]@{
                    Success      = $true
                    Rows         = $rows
                    Parser       = "json"
                    ErrorMessage = ""
                    ExitCode     = 0
                    NoResults    = $false
                }
            }
        }
        else {
            # Check if this is "argument not recognized" (unsupported flag) vs a real failure.
            $isUnsupported = $jsonResult.ErrorMessage -match 'not recognized|unrecognized|unknown.*argument|invalid.*argument' -or
                             $jsonResult.ExitCode -eq -1978335230
            if ($isUnsupported) {
                $Script:WinGetJsonOutputSupportByCommand[$jsonCapabilityKey] = $false
                Write-Debug "JSON output not supported by WinGet command '$jsonCapabilityKey'; switching that command to table-only mode."
            }
            else {
                $Script:WinGetJsonOutputSupportByCommand[$jsonCapabilityKey] = $false
                Write-LogMessage "JSON probe failed for '$jsonCapabilityKey' (exit $($jsonResult.ExitCode)); marking unsupported to avoid repeated probes." -Level Warning
            }
        }
    }

    $finalArgs = Get-WinGetArguments -BaseArgs $BaseArgs -CommandName $CommandName
    $fallbackResult = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $timeoutSeconds -RetryCount $RetryCount -RetryDelaySeconds 1
    if (-not $fallbackResult.Success) {
        # 0x8A150014 NO_APPLICATIONS_FOUND is how winget says "nothing matched" ("No package found
        # matching input criteria.", "No installed package found...", "No applicable update
        # found."). The exit code is language independent; the English text is only a fallback for
        # callers that do not carry an exit code.
        $noResults = ($fallbackResult.ExitCode -eq -1978335212) -or
                     ([string]$fallbackResult.ErrorMessage -match 'No (installed )?package found matching input criteria|No applicable update found')
        return [PSCustomObject]@{
            Success      = $false
            Rows         = @()
            Parser       = "none"
            ErrorMessage = $fallbackResult.ErrorMessage
            ExitCode     = $fallbackResult.ExitCode
            NoResults    = [bool]$noResults
        }
    }

    $rows = ConvertFrom-WinGetOutput -RawText $fallbackResult.Output
    return [PSCustomObject]@{
        Success      = $true
        Rows         = $rows
        Parser       = "table"
        ErrorMessage = ""
        ExitCode     = 0
        NoResults    = $false
    }

}

#endregion 7.5 WinGet Output Parsing and Normalization
