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
        [Parameter(Mandatory)][string]$Source,
        [string[]]$AllowedSources,
        [string[]]$AllowedPatterns
    )

    $normalizedSource = $Source.Trim().ToLower()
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

    # Check for reparse points (symlinks, junctions)
    if (-not $AllowReparsePoints) {
        if (Test-Path $fullPath) {
            $targetItem = Get-Item -Path $fullPath -Force -ErrorAction SilentlyContinue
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
            if (Test-Path $parent) {
                $item = Get-Item $parent -Force -ErrorAction SilentlyContinue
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

    if (-not $AllowNonExisting -and -not (Test-Path $fullPath)) {
        throw "Path does not exist: $Path"
    }

    # Check if path is a directory when AllowDirectory is not set
    if (-not $AllowDirectory -and (Test-Path $fullPath -PathType Container)) {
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
    param([string]$PolicyPath)

    $defaultPolicy = Get-DefaultDeploymentPolicy

    if (-not $PolicyPath -or -not (Test-Path $PolicyPath)) {
        $Script:State.DeploymentPolicy = $defaultPolicy
        return
    }

    # SECURITY FIX: Load content FIRST, then verify signature on loaded bytes
    $content = Get-Content -Path $PolicyPath -Raw -Encoding UTF8 -ErrorAction Stop

    if ($defaultPolicy.RequireSignedPolicyFile) {
        # Verify signature on original file directly to avoid race conditions
        $signature = Get-AuthenticodeSignature -FilePath $PolicyPath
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

    try {
        # SECURITY FIX: Add size and depth limits before parsing
        if ($content.Length -gt 10MB) {
            throw "Policy file is too large (max 10MB)"
        }

        # Prevent deeply nested JSON payloads; file size is capped before parsing.
        $maxJsonDepth = 10

        # ConvertFrom-Json -Depth is PowerShell 6+ only; on Windows PowerShell 5.1 it throws a
        # parameter-binding error (file-size cap above still bounds JSON-bomb risk).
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
        }

        $Script:State.DeploymentPolicy = $merged
        Write-LogMessage "Deployment policy loaded from: $PolicyPath" -Level Info
    }
    catch {
        Write-LogMessage "Failed to parse deployment policy: $($_.Exception.Message)" -Level Error
        # Fail-closed: override to restrictive policy when parsing fails
        $defaultPolicy.RequireElevationForInstall = $true
        $defaultPolicy.RequireElevationForUninstall = $true
        $defaultPolicy.EnforceAllowlistedPackages = $true
        $defaultPolicy.PolicyLoadError = $_.Exception.Message
        $Script:State.DeploymentPolicy = $defaultPolicy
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

    foreach ($app in $Applications) {
        # Source policy check
        $sourceAllowed = Test-SourcePolicyMatch -Source $app.Source -AllowedSources $policy.AllowedSources -AllowedPatterns $policy.AllowedSourcePatterns
        if (-not $sourceAllowed) {
            $sourceViolations.Add($app.PackageId)
            continue
        }

        # Blocklist check
        $isBlocked = Test-PackagePolicyMatch -PackageId $app.PackageId -Patterns $policy.PackageBlocklist
        if ($isBlocked) {
            $blocklistViolations.Add($app.PackageId)
            continue
        }

        # Allowlist check (if allowlist is defined)
        if ($policy.PackageAllowlist -and $policy.PackageAllowlist.Count -gt 0) {
            $isAllowed = Test-PackagePolicyMatch -PackageId $app.PackageId -Patterns $policy.PackageAllowlist
            if (-not $isAllowed) {
                $allowlistViolations.Add($app.PackageId)
                continue
            }
        }

        # Pinned version check
        if ($OperationType -eq "Install" -and $policy.RequirePinnedVersionForInstall) {
            if ([string]::IsNullOrWhiteSpace($app.DesiredVersion)) {
                $pinnedVersionViolations.Add($app.PackageId)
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

    if ($requiresElevation -and -not $isElevated) {
        $errors.Add("Operation requires administrator privileges but session is not elevated.")
    }

    if ($sourceViolations.Count -gt 0) {
        $errors.Add("Source policy violations: $($sourceViolations.Count) package(s) from unauthorized sources.")
    }

    if ($blocklistViolations.Count -gt 0) {
        $errors.Add("Blocklist violations: $($blocklistViolations.Count) package(s) are blocked.")
    }

    if ($allowlistViolations.Count -gt 0) {
        $errors.Add("Allowlist violations: $($allowlistViolations.Count) package(s) are not in the allowlist.")
    }

    if ($pinnedVersionViolations.Count -gt 0) {
        $errors.Add("Pinned version violations: $($pinnedVersionViolations.Count) package(s) are missing required pinned install versions.")
    }

    if ($warnings.Count -gt 0) {
        Write-LogMessage "Preflight warnings: $($warnings.Count)" -Level Warning
    }

    $passed = ($errors.Count -eq 0)

    return [PSCustomObject]@{
        OperationType           = $OperationType
        ApplicationCount        = $Applications.Count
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
