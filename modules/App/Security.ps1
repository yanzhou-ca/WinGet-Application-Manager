<#
.SYNOPSIS
    Returns the default deployment policy with restrictive settings.

.DESCRIPTION
    Creates and returns a PSCustomObject representing the default deployment
    policy configuration. This policy denies by default and restricts sources
    to WinGet's built-in sources.
#>
function Get-DefaultDeploymentPolicy {
    [CmdletBinding()]
    param()

    $requireSignedPolicy = $false
    if ($env:WINGETAPP_REQUIRE_SIGNED_POLICY -match '^(?i:1|true|yes|on)$') {
        $requireSignedPolicy = $true
    }

    $trustedThumbprint = $null
    if (-not [string]::IsNullOrWhiteSpace($env:WINGETAPP_POLICY_SIGNER_THUMBPRINT)) {
        $trustedThumbprint = ($env:WINGETAPP_POLICY_SIGNER_THUMBPRINT -replace '\s', '').ToUpperInvariant()
    }

    return [PSCustomObject]@{
        AllowedSources                 = @('winget', 'msstore', 'winget-font')
        AllowedSourcePatterns          = @()
        PackageAllowlist               = @()
        PackageAllowlistPatterns       = @()
        PackageBlocklist               = @()
        PackageBlocklistPatterns       = @()
        RequireElevationForInstall     = $true
        RequireElevationForUninstall   = $true
        RequirePinnedVersionForInstall = $false
        PredefinedListsPath            = $null
        RequireSignedPolicyFile        = $requireSignedPolicy
        SignatureThumbprint            = $trustedThumbprint
        LeastPrivilegeMode             = 'Deny'
        AllowRepairFallback            = $false
        AllowPackageImport             = $true
        AllowConfigurationOperations   = $true
        EnforceAllowlistedPackages     = $true
        AllowlistedPackagePatterns     = @()
        PolicyLoadError                = ''
    }
}

<#
.SYNOPSIS
    Tests whether a source matches the allowed sources or patterns in a policy.

.DESCRIPTION
    Checks if the given source is permitted by comparing it against the
    allowed sources list and any regex or wildcard patterns. Supports both
    exact matching and pattern-based matching via regex: prefix or wildcards.

.PARAMETER Source
    The source string to test against the policy.

.PARAMETER AllowedSources
    An array of allowed source names to check against directly.

.PARAMETER AllowedPatterns
    An array of regex or wildcard patterns to match the source against.
#>
function Test-SourcePolicyMatch {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][AllowNull()][string]$Source,
        [string[]]$AllowedSources,
        [string[]]$AllowedPatterns
    )

    # An unknown source can never satisfy an allowlist. Returning $false (rather than failing
    # parameter binding) lets callers report a policy violation instead of crashing.
    if ([string]::IsNullOrWhiteSpace($Source)) {
        return $false
    }

    $normalizedSource = $Source.Trim().ToLowerInvariant()
    if ($AllowedSources -contains $normalizedSource) {
        return $true
    }

    if ($AllowedPatterns -and $AllowedPatterns.Count -gt 0) {
        foreach ($pattern in $AllowedPatterns) {
            if ($pattern.StartsWith('regex:', [System.StringComparison]::OrdinalIgnoreCase)) {
                $regex = $pattern.Substring(6)
                try {
                    # Anchor: an allowlist entry must match the WHOLE source, else 'regex:corp'
                    # admits 'evilcorp' by substring (fail-open bypass, I6).
                    if ($normalizedSource -match "^(?:$regex)$") {
                        return $true
                    }
                }
                catch {
                    Write-Debug "Invalid regex pattern: $regex"
                }
            }
            else {
                $regex = ConvertTo-Regex -Pattern $pattern
                if ($normalizedSource -match $regex) {
                    return $true
                }
            }
        }
    }

    return $false
}

<#
.SYNOPSIS
    Tests whether a package ID matches the configured patterns.

.DESCRIPTION
    Determines if a package identifier matches any of the provided patterns.
    Supports exact matching, wildcard patterns (* and ?), and regex patterns
    with the "regex:" prefix. Returns $true on first match, $false otherwise.

.PARAMETER PackageId
    The package identifier string to test against patterns.

.PARAMETER Patterns
    An array of pattern strings to match against (wildcards, regex:, or exact).
#>
function Test-PackagePolicyMatch {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string[]]$Patterns
    )

    if (-not $Patterns -or $Patterns.Count -eq 0) {
        return $false
    }

    $normalizedId = $PackageId.Trim()
    foreach ($pattern in $Patterns) {
        if ($pattern.StartsWith('regex:', [System.StringComparison]::OrdinalIgnoreCase)) {
            $regex = $pattern.Substring(6)
            try {
                # Anchor: an allowlist entry must match the WHOLE id, else 'regex:Microsoft\..+'
                # admits 'Contoso.Microsoft.Evil' by substring (fail-open bypass, I6).
                if ($normalizedId -match "^(?:$regex)$") {
                    return $true
                }
            }
            catch {
                Write-Debug "Invalid regex pattern: $regex"
            }
        }
        elseif ($pattern -match '[\*\?]') {
            $regex = ConvertTo-Regex -Pattern $pattern
            if ($normalizedId -match $regex) {
                return $true
            }
        }
        elseif ($normalizedId -eq $pattern) {
            return $true
        }
    }

    return $false
}

<#
.SYNOPSIS
    Converts a wildcard pattern string to a regex pattern.

.DESCRIPTION
    Escapes the input pattern and converts wildcard characters (? -> ., * -> .*)
    into proper regex equivalents for use in matching operations.

.PARAMETER Pattern
    The wildcard pattern string to convert to regex.
#>
function ConvertTo-Regex {
    [CmdletBinding()]
    [OutputType([System.String])]
    param([string]$Pattern)
    $regex = [regex]::Escape($Pattern) -replace '\\\?', '.' -replace '\\\*', '.*'
    return "^$regex$"
}

<#
.SYNOPSIS
    Validates a path against security policy constraints.

.DESCRIPTION
    Ensures the path is within an allowed base directory, does not contain
    traversal sequences, and optionally checks for reparse points (symlinks,
    junctions). Throws if the path violates any security constraints.

.PARAMETER Path
    The file or directory path to validate.

.PARAMETER AllowNonExisting
    Switch to permit paths that do not currently exist on the filesystem.

.PARAMETER AllowReparsePoints
    Switch to allow paths that are symbolic links or junctions.

.PARAMETER AllowDirectory
    Switch to allow directory paths in addition to file paths.

.PARAMETER BaseDirectory
    Optional base directory to validate against. Defaults to user profile locations.
#>
function Test-SafePathPolicy {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$AllowNonExisting,
        [switch]$AllowReparsePoints,
        [switch]$AllowDirectory,
        [string]$BaseDirectory
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        throw "Path cannot be empty"
    }

    # Check for directory traversal sequences on original path BEFORE normalization
    if ($Path -match '\.\.[\\/]' -or $Path -match '[\\/]\.\.') {
        throw "Path contains directory traversal sequences"
    }

    function Test-PathWithinBaseDirectory {
        param(
            [Parameter(Mandatory)][string]$CandidatePath,
            [Parameter(Mandatory)][string]$BasePath
        )

        $candidateFullPath = [System.IO.Path]::GetFullPath($CandidatePath)
        $baseFullPath = [System.IO.Path]::GetFullPath($BasePath)

        if ($candidateFullPath.Equals($baseFullPath, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }

        if (-not $baseFullPath.EndsWith([System.IO.Path]::DirectorySeparatorChar) -and
            -not $baseFullPath.EndsWith([System.IO.Path]::AltDirectorySeparatorChar)) {
            $baseFullPath = $baseFullPath + [System.IO.Path]::DirectorySeparatorChar
        }

        return $candidateFullPath.StartsWith($baseFullPath, [System.StringComparison]::OrdinalIgnoreCase)
    }

    # Normalize paths first to eliminate path equivalents
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    # Use user profile as default base instead of CWD
    $baseDir = if ($BaseDirectory) {
        [System.IO.Path]::GetFullPath($BaseDirectory)
    } else {
        # NOTE: $env:TEMP is intentionally NOT a candidate base. On single-user systems the
        # per-user temp folder lives under %LOCALAPPDATA%\Temp (already covered below). On
        # multi-user / RDP hosts $env:TEMP can resolve to a world-writable location such as
        # C:\Windows\Temp; treating that as a safe base would allow a low-privileged user to
        # plant a symlink there and have a privileged user's read/write follow it.
        $candidateBases = @(
            $env:USERPROFILE,
            [Environment]::GetFolderPath('MyDocuments'),
            $env:APPDATA,
            $env:LOCALAPPDATA
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        # Find the first base that is a parent of the target path
        $resolvedBase = $null
        foreach ($cb in $candidateBases) {
            $cbFull = [System.IO.Path]::GetFullPath($cb)
            if (Test-PathWithinBaseDirectory -CandidatePath $fullPath -BasePath $cbFull) {
                $resolvedBase = $cbFull
                break
            }
        }
        if ($resolvedBase) {
            $resolvedBase
        }
        else {
            throw "Path '$Path' is outside allowed user and application directories"
        }
    }

    # Check for path traversal by verifying the resolved path is under base
    if (-not (Test-PathWithinBaseDirectory -CandidatePath $fullPath -BasePath $baseDir)) {
        throw "Path '$Path' is outside the allowed base directory"
    }

    # Check for reparse points (symlinks, junctions). Every filesystem probe here is -LiteralPath:
    # with -Path, "[" and "]" are wildcard syntax, so a name such as "list [2026].json" was reported as
    # missing and a junction named "[link]" was never seen (its parent walk saw "no such directory").
    if (-not $AllowReparsePoints) {
        if (Test-Path -LiteralPath $fullPath) {
            $targetItem = Get-Item -LiteralPath $fullPath -Force -ErrorAction SilentlyContinue
            if ($targetItem -and ($targetItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                throw "Path '$Path' is a reparse point which is not allowed"
            }
        }
        $parent = Split-Path -Path $fullPath -Parent
        while ($parent) {
            # Walk EVERY ancestor up to the root, checking the ones that exist. Do not stop at the
            # first non-existent level (I5): for -AllowNonExisting artifact paths the immediate
            # parent may not exist yet while an existing junction sits higher up -- stopping early
            # left that junction uninspected, so a write could escape the allowed base.
            if (Test-Path -LiteralPath $parent) {
                $item = Get-Item -LiteralPath $parent -Force -ErrorAction SilentlyContinue
                if ($item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                    throw "Path '$Path' contains a reparse point which is not allowed"
                }
            }
            $nextParent = Split-Path -Path $parent -Parent
            # At a filesystem root, Split-Path returns the root unchanged (e.g. 'C:\' -> 'C:\').
            # Break explicitly to avoid an infinite loop (which would hang the UI thread).
            if ($nextParent -eq $parent) { break }
            $parent = $nextParent
        }
    }

    if (-not $AllowNonExisting -and -not (Test-Path -LiteralPath $fullPath)) {
        throw "Path does not exist: $Path"
    }

    # Check if path is a directory when AllowDirectory is not set
    if (-not $AllowDirectory -and (Test-Path -LiteralPath $fullPath -PathType Container)) {
        throw "Path is a directory, not a file: $Path"
    }

    return $fullPath
}

<#
.SYNOPSIS
    Gets the currently loaded deployment policy.

.DESCRIPTION
    Returns the active deployment policy from script state, or falls back to
    the default deployment policy if no custom policy has been loaded.
#>
function Get-DeploymentPolicy {
    [CmdletBinding()]
    param()

    if ($Script:State.DeploymentPolicy) {
        return $Script:State.DeploymentPolicy
    }
    return Get-DefaultDeploymentPolicy
}

<#
.SYNOPSIS
    Imports a deployment policy from a JSON file.

.DESCRIPTION
    Loads a deployment policy from the specified JSON file path. Validates
    signature if RequireSignedPolicyFile is enabled, merges with defaults,
    and stores the result in script state. On failure, applies a restrictive
    fallback policy.

.PARAMETER PolicyPath
    The path to the JSON policy file to import.
#>
function Import-DeploymentPolicy {
    [CmdletBinding()]
    param(
        [string]$PolicyPath,
        # The caller explicitly asked for this file: a missing file is an error, not "use the defaults".
        [switch]$Required
    )

    # Any failure while loading leaves a policy that Test-DeploymentPreflight refuses (PolicyLoadError is set).
    # Previously the "restrictive" overrides were never consulted, so a corrupt policy file silently
    # produced the open default policy.
    function Set-DeploymentPolicyLoadFailure {
        param([string]$Reason)
        Write-LogMessage "Deployment policy could not be loaded: $Reason" -Level Error
        $failed = Get-DefaultDeploymentPolicy
        $failed.RequireElevationForInstall = $true
        $failed.RequireElevationForUninstall = $true
        $failed.EnforceAllowlistedPackages = $true
        $failed.PolicyLoadError = $Reason
        $Script:State.DeploymentPolicy = $failed
    }

    $defaultPolicy = Get-DefaultDeploymentPolicy

    if ([string]::IsNullOrWhiteSpace($PolicyPath)) {
        if ($Required) {
            Set-DeploymentPolicyLoadFailure -Reason 'No policy file path was given.'
        }
        else {
            $Script:State.DeploymentPolicy = $defaultPolicy
        }
        return
    }

    if (-not (Test-Path -LiteralPath $PolicyPath -PathType Leaf)) {
        if ($Required) {
            Set-DeploymentPolicyLoadFailure -Reason "Policy file not found: $PolicyPath"
        }
        else {
            $Script:State.DeploymentPolicy = $defaultPolicy
        }
        return
    }

    $policySnapshotPath = $null
    try {
        if ($defaultPolicy.RequireSignedPolicyFile -and
            -not [System.IO.Path]::GetExtension($PolicyPath).Equals('.ps1', [System.StringComparison]::OrdinalIgnoreCase)) {
            $sourceExtension = [System.IO.Path]::GetExtension($PolicyPath)
            if ([string]::IsNullOrEmpty($sourceExtension)) { $sourceExtension = '(none)' }
            throw "Signed deployment policies require a .ps1 container containing JSON; '$sourceExtension' input is not supported for Authenticode signing."
        }

        # Read one bounded byte snapshot. The metadata check is only an early rejection; the stream
        # read remains authoritative if the path grows or is replaced after that check.
        $maxPolicySize = 10MB
        $policyFile = Get-Item -LiteralPath $PolicyPath -ErrorAction Stop
        if ($policyFile -isnot [System.IO.FileInfo]) {
            throw "Policy path is not a file: $PolicyPath"
        }
        if ($policyFile.Length -gt $maxPolicySize) {
            throw "Policy file is too large (max 10MB)"
        }

        $readBuffer = [byte[]]::new($maxPolicySize + 1)
        $totalRead = 0
        $policyStream = [System.IO.FileStream]::new(
            $PolicyPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
            ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
        try {
            while ($totalRead -lt $readBuffer.Length) {
                $read = $policyStream.Read($readBuffer, $totalRead, $readBuffer.Length - $totalRead)
                if ($read -eq 0) { break }
                $totalRead += $read
            }
        }
        finally {
            $policyStream.Dispose()
        }
        if ($totalRead -gt $maxPolicySize) {
            throw "Policy file is too large (max 10MB)"
        }
        $policyBytes = [byte[]]::new($totalRead)
        [Array]::Copy($readBuffer, $policyBytes, $totalRead)
        $content = [System.Text.UTF8Encoding]::new($false, $true).GetString($policyBytes).TrimStart([char]0xFEFF)

        # Authenticode appends a commented signature block to a signed .ps1. Verify the complete
        # captured file above, but parse only the JSON prefix from those same captured bytes. The
        # policy container is never dot-sourced or executed.
        if ([System.IO.Path]::GetExtension($PolicyPath).Equals('.ps1', [System.StringComparison]::OrdinalIgnoreCase)) {
            $signatureMarker = '# SIG # Begin signature block'
            $signatureStart = $content.LastIndexOf($signatureMarker, [System.StringComparison]::Ordinal)
            if ($signatureStart -ge 0) {
                $lineStart = $content.LastIndexOf("`n", $signatureStart, [System.StringComparison]::Ordinal) + 1
                $signatureEnd = $content.IndexOf('# SIG # End signature block', $signatureStart, [System.StringComparison]::Ordinal)
                if ($lineStart -ne $signatureStart -or $signatureEnd -lt 0) {
                    throw 'Deployment policy has an invalid Authenticode signature block.'
                }
                $content = $content.Substring(0, $signatureStart)
            }
        }

        if ($defaultPolicy.RequireSignedPolicyFile) {
            # Verify a random .ps1 snapshot containing the exact bytes that were read. Windows
            # PowerShell 5.1 cannot Authenticode-sign a .json container.
            $policySnapshotPath = [System.IO.Path]::Combine(
                [System.IO.Path]::GetTempPath(), 'wgam-policy-' + [guid]::NewGuid().ToString('N') + '.ps1')
            $snapshotStream = [System.IO.FileStream]::new(
                $policySnapshotPath, [System.IO.FileMode]::CreateNew,
                [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            try {
                $snapshotStream.Write($policyBytes, 0, $policyBytes.Length)
            }
            finally {
                $snapshotStream.Dispose()
            }

            $signature = Get-AuthenticodeSignature -LiteralPath $policySnapshotPath
            if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
                throw "Deployment policy signature is '$($signature.Status)'. A valid signature is required."
            }
            # Optional: verify signer certificate thumbprint
            if ($defaultPolicy.SignatureThumbprint) {
                $actualThumbprint = if ($signature.SignerCertificate) { ($signature.SignerCertificate.Thumbprint -replace '\s', '').ToUpperInvariant() } else { '' }
                if ($actualThumbprint -ne $defaultPolicy.SignatureThumbprint) {
                    throw "Policy file signed by untrusted certificate."
                }
            }
        }

        # Prevent deeply nested JSON payloads; the byte-size cap above is enforced before parsing.
        $maxJsonDepth = 10

        # ConvertFrom-Json -Depth is PowerShell 6+ only; on Windows PowerShell 5.1 it throws a
        # parameter-binding error (the byte-size cap still bounds JSON-bomb risk there).
        $policyData = if ($PSVersionTable.PSVersion.Major -ge 6) {
            $content | ConvertFrom-Json -Depth $maxJsonDepth
        } else {
            $content | ConvertFrom-Json
        }
        $merged = Get-DefaultDeploymentPolicy

        foreach ($prop in $policyData.PSObject.Properties) {
            if ($merged.PSObject.Properties[$prop.Name]) {
                $merged.$($prop.Name) = $prop.Value
            }
            else {
                # A typo such as "AllowedSourcez" would otherwise leave the real setting at its default.
                Write-LogMessage "Deployment policy: unknown setting '$($prop.Name)' was ignored." -Level Warning
            }
        }

        $Script:State.DeploymentPolicy = $merged
        Write-LogMessage "Deployment policy loaded from: $PolicyPath" -Level Info
    }
    catch {
        Set-DeploymentPolicyLoadFailure -Reason $_.Exception.Message
    }
    finally {
        if ($policySnapshotPath -and (Test-Path -LiteralPath $policySnapshotPath)) {
            Remove-Item -LiteralPath $policySnapshotPath -Force -ErrorAction SilentlyContinue
        }
    }
}

<#
.SYNOPSIS
    Loads the deployment policy named by the WINGETAPP_DEPLOYMENT_POLICY environment variable.
.DESCRIPTION
    Startup hook. When the variable is not set the built-in policy stays in effect. When it is set,
    the file must load: a missing or invalid file produces a fail-closed policy (see PolicyLoadError)
    rather than silently falling back to the open default.
#>
function Initialize-DeploymentPolicyFromEnvironment {
    [CmdletBinding()]
    param()

    $policyPath = $env:WINGETAPP_DEPLOYMENT_POLICY
    if ([string]::IsNullOrWhiteSpace($policyPath)) {
        return
    }

    Import-DeploymentPolicy -PolicyPath $policyPath -Required
}

<#
.SYNOPSIS
    Returns a plain copy of the pin registry that can be passed to a background job.
#>
function Get-PinRegistrySnapshot {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param()

    $snapshot = @{}
    if ($Script:State -and $null -ne $Script:State.PinRegistry) {
        foreach ($key in @($Script:State.PinRegistry.Keys)) { $snapshot[[string]$key] = [string]$Script:State.PinRegistry[$key] }
    }
    return $snapshot
}

<#
.SYNOPSIS
    Rebuilds the deployment policy and pin registry inside a background job.
.DESCRIPTION
    Start-Job runs in a separate process whose state starts empty, so policy checks there would
    silently use the built-in default policy and an empty PinRegistry. Re-load the policy from the
    same environment variable the main process used (re-verifying any signature) and seed the pins
    the caller captured with Get-PinRegistrySnapshot.
#>
function Initialize-BackgroundJobDeploymentContext {
    [CmdletBinding()]
    param([AllowNull()][System.Collections.IDictionary]$PinRegistry)

    Initialize-DeploymentPolicyFromEnvironment
    if ($PinRegistry -and $Script:State -and $null -ne $Script:State.PinRegistry) {
        foreach ($key in @($PinRegistry.Keys)) {
            $Script:State.PinRegistry[[string]$key] = [string]$PinRegistry[$key]
        }
    }
}

<#
.SYNOPSIS
    Evaluates deployment policy compliance for a set of applications.

.DESCRIPTION
    Checks each application against source allowlists, blocklists, package
    allowlists, pinned version requirements, and elevation constraints.
    Returns a result object with pass/fail status and detailed violation lists.

.PARAMETER Applications
    The array of ApplicationInfo objects to evaluate.

.PARAMETER OperationType
    The type of operation to check. Valid values are Install and Uninstall.
#>
function Test-DeploymentPreflight {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Applications,
        [Parameter(Mandatory)][ValidateSet("Install", "Uninstall")][string]$OperationType
    )

    $policy = Get-DeploymentPolicy
    $errors = [System.Collections.ArrayList]::new()
    $warnings = [System.Collections.ArrayList]::new()
    $sourceViolations = [System.Collections.ArrayList]::new()
    $allowlistViolations = [System.Collections.ArrayList]::new()
    $blocklistViolations = [System.Collections.ArrayList]::new()
    $pinnedVersionViolations = [System.Collections.ArrayList]::new()
    $requiresElevation = $false
    $isElevated = Test-IsElevatedSession

    # Read a list-valued policy field that older or hand-built policy objects may not define.
    $policyList = {
        param([string[]]$Names)
        $items = [System.Collections.Generic.List[string]]::new()
        foreach ($name in $Names) {
            if ($policy.PSObject.Properties[$name]) {
                foreach ($entry in @($policy.$name)) {
                    if (-not [string]::IsNullOrWhiteSpace([string]$entry)) { [void]$items.Add([string]$entry) }
                }
            }
        }
        return , $items.ToArray()
    }
    # Every list the policy declares counts: the *Patterns variants and AllowlistedPackagePatterns used to
    # be read from the file and then never consulted.
    $blocklist = & $policyList @('PackageBlocklist', 'PackageBlocklistPatterns')
    $allowlistNames = @('PackageAllowlist', 'PackageAllowlistPatterns')
    if ($policy.PSObject.Properties['EnforceAllowlistedPackages'] -and $policy.EnforceAllowlistedPackages) {
        $allowlistNames += 'AllowlistedPackagePatterns'
    }
    $allowlist = & $policyList $allowlistNames

    # A policy that failed to load must not be mistaken for "no restrictions".
    if ($policy.PSObject.Properties['PolicyLoadError'] -and -not [string]::IsNullOrWhiteSpace([string]$policy.PolicyLoadError)) {
        [void]$errors.Add("Deployment policy could not be loaded ($($policy.PolicyLoadError)); refusing to proceed without it.")
    }

    foreach ($app in $Applications) {
        # Source policy check. Lists saved without a source, console JSON input and search rows can
        # all arrive with an empty Source; with no --source winget resolves the id from its default
        # source, so that is what the policy is evaluated against (a strict policy that does not
        # allow 'winget' still rejects them).
        $appSource = [string]$app.Source
        if ([string]::IsNullOrWhiteSpace($appSource) -or $appSource.Trim().Equals('unknown', [System.StringComparison]::OrdinalIgnoreCase)) {
            $appSource = 'winget'
        }
        $sourceAllowed = Test-SourcePolicyMatch -Source $appSource -AllowedSources $policy.AllowedSources -AllowedPatterns $policy.AllowedSourcePatterns
        if (-not $sourceAllowed) {
            [void]$sourceViolations.Add($app.PackageId)
            continue
        }

        # Blocklist check
        $isBlocked = Test-PackagePolicyMatch -PackageId $app.PackageId -Patterns $blocklist
        if ($isBlocked) {
            [void]$blocklistViolations.Add($app.PackageId)
            continue
        }

        # Allowlist check (if allowlist is defined)
        if ($allowlist.Count -gt 0) {
            $isAllowed = Test-PackagePolicyMatch -PackageId $app.PackageId -Patterns $allowlist
            if (-not $isAllowed) {
                [void]$allowlistViolations.Add($app.PackageId)
                continue
            }
        }

        # PinRegistry is authoritative whenever a pin exists, independently of the policy switch.
        # Compare identities explicitly so case-sensitive dictionary adapters cannot hide a real pin,
        # then reject every non-blank requested/carried version that differs from that pin.
        if ($OperationType -eq "Install") {
            $pinFound = $false
            $pinnedVersion = $null
            if ($Script:State -and $Script:State.PinRegistry) {
                foreach ($pinKey in @($Script:State.PinRegistry.Keys)) {
                    if ([string]$pinKey -eq [string]$app.PackageId) {
                        $pinFound = $true
                        $pinnedVersion = [string]$Script:State.PinRegistry[$pinKey]
                        break
                    }
                }
            }

            $normalizedPin = if ($null -ne $pinnedVersion) { $pinnedVersion.Trim() } else { '' }
            $pinViolation = $pinFound -and [string]::IsNullOrWhiteSpace($normalizedPin)
            if ($pinFound -and -not $pinViolation) {
                foreach ($versionPropertyName in @('DesiredVersion', 'PinnedVersion', 'Version')) {
                    $versionProperty = $app.PSObject.Properties[$versionPropertyName]
                    if (-not $versionProperty -or [string]::IsNullOrWhiteSpace([string]$versionProperty.Value)) { continue }
                    $requestedVersion = ([string]$versionProperty.Value).Trim()
                    if (-not $requestedVersion.Equals($normalizedPin, [System.StringComparison]::Ordinal)) {
                        $pinViolation = $true
                        break
                    }
                }
            }
            elseif (-not $pinFound -and $policy.RequirePinnedVersionForInstall) {
                $pinViolation = $true
            }

            if ($pinViolation) {
                [void]$pinnedVersionViolations.Add($app.PackageId)
            }
        }

        # Elevation requirement check
        if ($OperationType -eq "Install" -and $policy.RequireElevationForInstall) {
            $requiresElevation = $true
        }
        elseif ($OperationType -eq "Uninstall" -and $policy.RequireElevationForUninstall) {
            $requiresElevation = $true
        }
    }

    # ArrayList.Add() returns the new index; without [void] each call leaks an [int] into the
    # function's output and callers received [Int32, Int32, ..., PSCustomObject] instead of the result.
    if ($requiresElevation -and -not $isElevated) {
        [void]$errors.Add("Operation requires administrator privileges but session is not elevated.")
    }

    if ($sourceViolations.Count -gt 0) {
        [void]$errors.Add("Source policy violations: $($sourceViolations.Count) package(s) from unauthorized sources.")
    }

    if ($blocklistViolations.Count -gt 0) {
        [void]$errors.Add("Blocklist violations: $($blocklistViolations.Count) package(s) are blocked.")
    }

    if ($allowlistViolations.Count -gt 0) {
        [void]$errors.Add("Allowlist violations: $($allowlistViolations.Count) package(s) are not in the allowlist.")
    }

    if ($pinnedVersionViolations.Count -gt 0) {
        [void]$errors.Add("Pinned version violations: $($pinnedVersionViolations.Count) package(s) are missing a required pin or request a version that conflicts with PinRegistry.")
    }

    if ($warnings.Count -gt 0) {
        Write-LogMessage "Preflight warnings: $($warnings.Count)" -Level Warning
    }

    $passed = ($errors.Count -eq 0)

    return [PSCustomObject]@{
        OperationType           = $OperationType
        ApplicationCount        = @($Applications).Count
        RequiresElevation       = $requiresElevation
        IsElevated              = $isElevated
        Passed                  = $passed
        Errors                  = @($errors)
        Warnings                = @($warnings)
        SourceViolations        = @($sourceViolations)
        AllowlistViolations     = @($allowlistViolations)
        BlocklistViolations     = @($blocklistViolations)
        PinnedVersionViolations = @($pinnedVersionViolations)
        PrivilegeImpact         = if ($requiresElevation -and -not $isElevated) { "ElevationRequired" } else { "UserScope" }
    }
}

function Test-DeploymentOperationPreflight {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Import', 'Configure', 'ConfigureHistory')][string]$OperationType
    )

    $policy = Get-DeploymentPolicy
    $errors = [System.Collections.Generic.List[string]]::new()
    $isElevated = Test-IsElevatedSession

    if ($policy.PSObject.Properties['PolicyLoadError'] -and -not [string]::IsNullOrWhiteSpace([string]$policy.PolicyLoadError)) {
        $errors.Add("Deployment policy could not be loaded ($($policy.PolicyLoadError)); refusing to proceed without it.")
    }

    if ($OperationType -eq 'Import') {
        $allowed = if ($policy.PSObject.Properties['AllowPackageImport']) { [bool]$policy.AllowPackageImport } else { $true }
        if (-not $allowed) { $errors.Add('Package import is disabled by deployment policy.') }
    }
    else {
        $allowed = if ($policy.PSObject.Properties['AllowConfigurationOperations']) { [bool]$policy.AllowConfigurationOperations } else { $true }
        if (-not $allowed) { $errors.Add('Configuration operations are disabled by deployment policy.') }
    }

    if ($policy.RequireElevationForInstall -and -not $isElevated) {
        $errors.Add('Operation requires administrator privileges but session is not elevated.')
    }

    return [PSCustomObject]@{
        OperationType     = $OperationType
        ApplicationCount  = 0
        RequiresElevation = [bool]$policy.RequireElevationForInstall
        IsElevated        = $isElevated
        Passed            = ($errors.Count -eq 0)
        Errors            = $errors.ToArray()
        Warnings          = @()
        PrivilegeImpact   = if ($policy.RequireElevationForInstall -and -not $isElevated) { 'ElevationRequired' } else { 'UserScope' }
    }
}

<#
.SYNOPSIS
    Confirms or prompts based on a preflight result in interactive sessions.

.DESCRIPTION
    Reviews a preflight result and writes log messages for any errors or warnings.
    Returns $false if the preflight failed or if warnings exist in non-interactive
    mode without the ForceWarnings flag. Used for user confirmation workflows.

.PARAMETER PreflightResult
    The result object from Test-DeploymentPreflight.

.PARAMETER NonInteractive
    Switch to block on warnings rather than prompting.

.PARAMETER ForceWarnings
    Switch to suppress warning messages and continue despite warnings.
#>
function Confirm-DeploymentPreflight {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        $PreflightResult,
        [switch]$NonInteractive,
        [switch]$ForceWarnings
    )

    if (-not $PreflightResult.Passed) {
        Write-LogMessage "Preflight check failed:" -Level Error
        foreach ($err in $PreflightResult.Errors) {
            Write-LogMessage "  - $err" -Level Error
        }
        return $false
    }

    if ($PreflightResult.Warnings.Count -gt 0 -and -not $ForceWarnings) {
        Write-LogMessage "Preflight warnings detected:" -Level Warning
        foreach ($warn in $PreflightResult.Warnings) {
            Write-LogMessage "  - $warn" -Level Warning
        }

        if ($NonInteractive) {
            Write-LogMessage "Non-interactive mode: deployment blocked due to warnings. Use -Force to override." -Level Warning
            return $false
        }
    }

    return $true
}

<#
.SYNOPSIS
    Tests whether the current PowerShell session is running with elevation.

.DESCRIPTION
    Checks the current Windows identity for Administrator role membership
    to determine if the session has elevated privileges for install/uninstall.
#>
function Test-IsElevatedSession {
    [CmdletBinding()]
    param()

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]$identity
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

<#
.SYNOPSIS
    Validates an array of category configuration objects.

.DESCRIPTION
    Checks each category object for valid naming conventions: names must
    start with an alphanumeric character and contain only letters, numbers,
    spaces, and hyphens. Returns a validation result with any errors found.

.PARAMETER Categories
    An array of category objects with Name properties to validate.
#>
function Test-CategoryConfiguration {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][array]$Categories
    )

    $errors = [System.Collections.Generic.List[string]]::new()

    foreach ($cat in $Categories) {
        $name = $cat.Name
        if ([string]::IsNullOrWhiteSpace($name)) {
            $errors.Add("Category name cannot be empty.")
            continue
        }
        # Must start with alphanumeric
        if ($name -notmatch '^[a-zA-Z0-9]') {
            $errors.Add("Category name '$name' must start with an alphanumeric character.")
            continue
        }
        # Only allow letters, numbers, spaces, and hyphens
        if ($name -notmatch '^[a-zA-Z0-9][a-zA-Z0-9\s\-]*$') {
            $errors.Add("Category name '$name' contains invalid characters. Only letters, numbers, spaces, and hyphens are allowed.")
        }
    }

    return [PSCustomObject]@{
        IsValid = ($errors.Count -eq 0)
        Errors  = @($errors)
    }
}

#endregion 6 Security and Policy
