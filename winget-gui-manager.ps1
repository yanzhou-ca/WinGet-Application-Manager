#region 1 Parameters and Configuration

[Diagnostics.CodeAnalysis.SuppressMessageAttribute(
    'PSReviewUnusedParameter',
    '',
    Justification = 'Entry script parameters are consumed by dot-sourced bootstrap and console modules through script scope.'
)]
[CmdletBinding()]
param(
[Parameter(HelpMessage = "Interface mode: GUI for graphical interface, Console for CLI output.")]
[ValidateSet("GUI", "Console")]
[string]$UIMode = "GUI",

[Parameter(HelpMessage = "Path to JSON file containing application list to open on start.")]
[string]$JsonFilePath,

[Parameter(HelpMessage = "Include system-discovered applications in main list.")]
[bool]$ShowDiscoveredApps = $true,

[Parameter(HelpMessage = "Enable verbose debug output for troubleshooting.")]
[switch]$DebugMode,

[Parameter(HelpMessage = "Console action: Summary, Plan, Apply, Report, ExportScript, Sbom, Hash, Validate, DscV3, Source, Pin, Settings, or Configure.")]
[ValidateSet("Summary", "Plan", "Apply", "Report", "ExportScript", "Sbom", "Hash", "Validate", "DscV3", "Source", "Pin", "Settings", "Configure")]
[string]$ConsoleAction = "Summary",

[Parameter(HelpMessage = "Console sub-action for Source, Pin, Settings, or Configure actions.")]
[ValidateSet("List", "Add", "Edit", "Update", "Remove", "Reset", "Export", "Open", "Set", "Show", "Validate", "Test", "Apply", "History")]
[string]$ConsoleSubAction = "List",

[Parameter(HelpMessage = "Console operation type for plan/apply.")]
[ValidateSet("Install", "Uninstall")]
[string]$ConsoleOperation = "Install",

[Parameter(HelpMessage = "Package IDs for non-interactive console plan/apply.")]
[string[]]$ConsolePackageIds = @(),

[Parameter(HelpMessage = "Search term used by console plan/apply when package IDs are not provided.")]
[string]$ConsoleSearchTerm = "",

[Parameter(HelpMessage = "Use only applications that currently have updates in console plan/apply.")]
[switch]$ConsoleUpdatesOnly,

[Parameter(HelpMessage = "Parallel worker count for console apply (1 = sequential).")]
[ValidateRange(1, 32)]
[int]$ConsoleParallelism = 1,

[Parameter(HelpMessage = "Optional output path for console plan/report/apply JSON artifact.")]
[string]$ConsoleReportPath,

[Parameter(HelpMessage = "Report format for console Report/Apply artifacts: Json (default), Csv, Html, or Markdown.")]
[ValidateSet('Json', 'Csv', 'Html', 'Markdown')]
[string]$ConsoleReportFormat = 'Json',

[Parameter(HelpMessage = "SBOM format for ConsoleAction Sbom: Spdx (default) or CycloneDx.")]
[ValidateSet('Spdx', 'CycloneDx')]
[string]$ConsoleSbomFormat = 'Spdx',

[Parameter(HelpMessage = "Output path for exported deployment script (ExportScript action).")]
[string]$ConsoleExportScriptPath,

[Parameter(HelpMessage = "Input path for ConsoleAction Hash or Validate.")]
[string]$ConsoleToolPath,

[Parameter(HelpMessage = "Include MSIX signature hash output for ConsoleAction Hash.")]
[switch]$ConsoleMsix,

[Parameter(HelpMessage = "DSC v3 resource to export for ConsoleAction DscV3.")]
[ValidateSet('package', 'source', 'user-settings-file', 'admin-settings')]
[string]$ConsoleDscResource = 'package',

[Parameter(HelpMessage = "Output directory for ConsoleAction DscV3 resource manifests.")]
[string]$ConsoleDscOutputDirectory,

[Parameter(HelpMessage = "Source name for ConsoleAction Source.")]
[string]$ConsoleSourceName,

[Parameter(HelpMessage = "Source URL or UNC argument for ConsoleAction Source Add.")]
[string]$ConsoleSourceArgument,

[Parameter(HelpMessage = "Source type for ConsoleAction Source Add.")]
[string]$ConsoleSourceType,

[Parameter(HelpMessage = "Source trust level for ConsoleAction Source Add.")]
[string]$ConsoleSourceTrustLevel,

[Parameter(HelpMessage = "Source HTTP header for ConsoleAction Source Add/Edit.")]
[string]$ConsoleSourceHeader,

[Parameter(HelpMessage = "Explicit source state for ConsoleAction Source Edit, or true for Source Add.")]
[Nullable[bool]]$ConsoleSourceExplicit = $null,

[Parameter(HelpMessage = "Output file for ConsoleAction Source Export.")]
[string]$ConsoleSourceExportPath,

[Parameter(HelpMessage = "Package ID for ConsoleAction Pin.")]
[string]$ConsolePinPackageId,

[Parameter(HelpMessage = "Version or wildcard version range for ConsoleAction Pin Add.")]
[string]$ConsolePinVersion,

[Parameter(HelpMessage = "Source filter for ConsoleAction Pin.")]
[string]$ConsolePinSource,

[Parameter(HelpMessage = "Create a blocking native WinGet pin for ConsoleAction Pin Add.")]
[switch]$ConsolePinBlocking,

[Parameter(HelpMessage = "Target the installed version for ConsoleAction Pin Add/Remove.")]
[switch]$ConsolePinInstalled,

[Parameter(HelpMessage = "Administrator setting name for ConsoleAction Settings Set/Reset.")]
[string]$ConsoleSettingName,

[Parameter(HelpMessage = "Administrator setting state for ConsoleAction Settings Set.")]
[ValidateSet("Enable", "Disable")]
[string]$ConsoleSettingState = "Enable",

[Parameter(HelpMessage = "Configuration file path for ConsoleAction Configure Show/Validate/Test/Apply.")]
[string]$ConsoleConfigurationPath,

[Parameter(HelpMessage = "Output file for ConsoleAction Configure Export.")]
[string]$ConsoleConfigurationOutputPath,

[Parameter(HelpMessage = "History identifier for ConsoleAction Configure History.")]
[string]$ConsoleConfigurationHistoryId,

[Parameter(HelpMessage = "Package ID for ConsoleAction Configure Export.")]
[string]$ConsoleConfigurationPackageId,

[Parameter(HelpMessage = "Module name for ConsoleAction Configure Export.")]
[string]$ConsoleConfigurationModule,

[Parameter(HelpMessage = "Resource name for ConsoleAction Configure Export.")]
[string]$ConsoleConfigurationResource,

[Parameter(HelpMessage = "Deployment ring selection for console plan/apply.")]
[ValidateSet("All", "Pilot", "Stage", "Broad")]
[string]$ConsoleRing = "All",

[Parameter(HelpMessage = "Override ring percentage for console selection (0 = unset, 1-100).")]
[ValidateRange(0, 100)]
[int]$ConsoleRingPercent = 0,

[Parameter(HelpMessage = "Optional checkpoint path for console apply resume workflow.")]
[string]$ConsoleCheckpointPath,

[Parameter(HelpMessage = "Resume console apply using an existing checkpoint file.")]
[switch]$ConsoleResume,

[Parameter(HelpMessage = "Allow console apply to continue when preflight returns warnings.")]
[switch]$ConsoleForce
)

$script:ApplicationEntryPath = $PSCommandPath
# Kept so an elevated restart (Request-Elevation) can pass the same options on.
$script:ApplicationBoundParameters = $PSBoundParameters

#endregion 1 Parameters and Configuration

#region 2 Prerequisites and Assembly Loading

if ($UIMode -eq 'GUI') {
    try {
        Write-Debug "Loading required GUI assemblies..."
        $requiredAssemblies = @('PresentationFramework', 'PresentationCore', 'WindowsBase', 'System.Windows.Forms')
        foreach ($asm in $requiredAssemblies) {
            if (-not ([System.AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq $asm })) {
                Add-Type -AssemblyName $asm
                Write-Debug "Loaded assembly: $asm"
            } else {
                Write-Debug "Assembly already loaded: $asm"
            }
        }

        try {
            if (-not ([System.AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { $_.GetName().Name -eq 'System.Drawing' })) {
                Add-Type -AssemblyName System.Drawing
            }
            Write-Debug "System.Drawing assembly loaded successfully."
        }
        catch {
            Write-Warning "System.Drawing assembly unavailable - some advanced features may be disabled."
            Write-Debug "System.Drawing load failed: $($_.Exception.Message)"
        }

        Write-Debug "GUI assemblies loaded successfully."
    }
    catch {
        $assemblyError = "Failed to load required GUI assemblies. Ensure .NET Framework 4.5+ is installed.`nDetails: $($_.Exception.Message)"
        Write-Error $assemblyError
        Write-Debug "Assembly loading failed with stack trace: $($_.ScriptStackTrace)"
        try {
            [System.Windows.Forms.MessageBox]::Show($assemblyError, "WinGet Application Manager - Fatal Error", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        } catch {
            Write-Debug "Neither WPF nor WinForms MessageBox available for error display."
        }
        exit 1
    }
}
else {
    Write-Debug "Console mode selected. Skipping GUI assembly preload."
}

#endregion 2 Prerequisites and Assembly Loading

#region 3-14 Module Bootstrap

$moduleRoot = Join-Path $PSScriptRoot "modules"
$script:ModuleRootAbsolute = (Resolve-Path -LiteralPath $moduleRoot).Path.TrimEnd('\')
$requiredModules = @(
    "Core/Types.ps1",
    "Core/State.ps1",
    "Observability/Observability.ps1",
    "Core/Utilities.ps1",
    "Core/Config.ps1",
    "Core/IncrementalState.ps1",
    "Core/CacheOptimizer.ps1",
    "Core/Monitoring.ps1",
    "Infra/Parser.ps1",
    "Infra/WinGet.ps1",
    "Infra/CacheManager.ps1",
    "Infra/StateStore.ps1",
    "Infra/DependencyResolver.ps1",
    "Infra/RepairEngine.ps1",
    "App/Services.ps1",
    "App/Database.ps1",
    "App/Security.ps1",
    "Infra/Persistence.ps1",
    "Infra/Reporting.ps1",
    "Console/Mode.ps1",
    "Bootstrap/Bootstrap.ps1",
    "Bootstrap/EntryPoints.ps1"
)

$uiModules = @(
    "UI/Resources.ps1",
    "UI/Presenters.ps1",
    "UI/Components.ps1",
    "UI/Handlers.ps1"
)

$loadUiModules = ($UIMode -eq 'GUI') -or ($MyInvocation.InvocationName -eq '.')
if ($loadUiModules) {
    $requiredModules += $uiModules
}

function Test-ModuleIntegrity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ModuleRoot,
        [string]$HashManifestPath = ''
    )

    if ([string]::IsNullOrWhiteSpace($HashManifestPath) -or -not (Test-Path -LiteralPath $HashManifestPath)) {
        # Silently skipping when the manifest is absent is a supply-chain risk: an attacker who
        # can replace module files can also delete the manifest to bypass verification. Make the
        # skip visible (Write-Warning, not Write-Debug) and let operators enforce fail-closed via
        # WINGETAPP_REQUIRE_INTEGRITY=1. Note: this runs before any module is dot-sourced, so
        # Write-LogMessage is not yet available -- Write-Warning is the correct channel here.
        $requireIntegrity = [Environment]::GetEnvironmentVariable('WINGETAPP_REQUIRE_INTEGRITY')
        $message = "No hash manifest found at '$HashManifestPath'; module integrity could NOT be verified."
        if ($requireIntegrity -in @('1', 'true', 'True', 'yes', 'Yes')) {
            throw "$message Integrity enforcement is enabled (WINGETAPP_REQUIRE_INTEGRITY); refusing to start. Generate a manifest with scripts/Generate-HashManifest.ps1."
        }
        Write-Warning "$message Set WINGETAPP_REQUIRE_INTEGRITY=1 to enforce, and run scripts/Generate-HashManifest.ps1 to create the manifest."
        return $true
    }

    try {
        $manifestContent = Get-Content -LiteralPath $HashManifestPath -Raw -ErrorAction Stop
        $manifest = $manifestContent | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        # An unreadable manifest is the same supply-chain risk as a missing one: an attacker who
        # can replace module files can also corrupt the manifest by a single byte. Honour
        # WINGETAPP_REQUIRE_INTEGRITY here too, otherwise fail-closed enforcement is trivially
        # bypassed and tampered modules load with the setting explicitly enabled.
        $requireIntegrity = [Environment]::GetEnvironmentVariable('WINGETAPP_REQUIRE_INTEGRITY')
        $message = "Failed to read hash manifest '$HashManifestPath': $($_.Exception.Message)."
        if ($requireIntegrity -in @('1', 'true', 'True', 'yes', 'Yes')) {
            throw "$message Integrity enforcement is enabled (WINGETAPP_REQUIRE_INTEGRITY); refusing to start. Regenerate it with scripts/Generate-HashManifest.ps1."
        }
        $message = "$message Skipping integrity check."
        if (Get-Command -Name Write-LogMessage -ErrorAction SilentlyContinue) {
            Write-LogMessage $message -Level Warning
        }
        else {
            Write-Warning $message
        }
        return $true
    }

    if (-not $manifest.PSObject.Properties['Files'] -or -not $manifest.Files) {
        # Same reasoning: an empty Files array verifies nothing, so treat it as unverifiable
        # rather than as a silent pass. Write-Debug alone left this invisible to operators.
        $requireIntegrity = [Environment]::GetEnvironmentVariable('WINGETAPP_REQUIRE_INTEGRITY')
        $message = "Hash manifest '$HashManifestPath' contains no file entries; module integrity could NOT be verified."
        if ($requireIntegrity -in @('1', 'true', 'True', 'yes', 'Yes')) {
            throw "$message Integrity enforcement is enabled (WINGETAPP_REQUIRE_INTEGRITY); refusing to start."
        }
        Write-Warning "$message Regenerate it with scripts/Generate-HashManifest.ps1."
        return $true
    }

    $violations = [System.Collections.Generic.List[string]]::new()
    $coverageViolations = [System.Collections.Generic.List[string]]::new()
    $checkedCount = 0
    $manifestPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $diskPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $rootFull = [System.IO.Path]::GetFullPath($ModuleRoot).TrimEnd('\')
    $rootPrefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar

    $diskFiles = @(Get-ChildItem -LiteralPath $rootFull -Recurse -File -ErrorAction Stop |
        Where-Object { $_.Extension -in @('.ps1', '.psm1', '.json') -and $_.Name -notlike '._*' })
    foreach ($file in $diskFiles) {
        $relative = $file.FullName.Substring($rootFull.Length + 1).Replace('\', '/')
        [void]$diskPaths.Add($relative)
    }

    $entryIndex = 0
    foreach ($entry in @($manifest.Files)) {
        if ($null -eq $entry -or -not $entry.PSObject.Properties['Path'] -or
            -not $entry.PSObject.Properties['Hash'] -or -not $entry.PSObject.Properties['Size']) {
            [void]$coverageViolations.Add("Malformed manifest entry at index $entryIndex (Path, Hash and Size are required).")
            $entryIndex++
            continue
        }

        $relativePath = ([string]$entry.Path).Replace('\', '/')
        if ([string]::IsNullOrWhiteSpace($relativePath) -or
            [System.IO.Path]::IsPathRooted($relativePath) -or
            $relativePath -match '(^|/)\.\.(/|$)') {
            [void]$coverageViolations.Add("Unsafe manifest path at index ${entryIndex}: '$($entry.Path)'.")
            $entryIndex++
            continue
        }

        if (-not $manifestPaths.Add($relativePath)) {
            [void]$coverageViolations.Add("Duplicate manifest path: $relativePath")
            $entryIndex++
            continue
        }

        $fullPath = [System.IO.Path]::GetFullPath((Join-Path $rootFull ($relativePath.Replace('/', '\'))))
        if (-not $fullPath.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            [void]$coverageViolations.Add("Manifest path escapes the module root: $relativePath")
            $entryIndex++
            continue
        }

        $hashText = [string]$entry.Hash
        $parsedSize = [long]0
        if ($hashText -notmatch '^[0-9A-Fa-f]{64}$' -or
            -not [long]::TryParse([string]$entry.Size, [ref]$parsedSize) -or $parsedSize -lt 0) {
            [void]$coverageViolations.Add("Invalid hash or size in manifest entry: $relativePath")
            $entryIndex++
            continue
        }

        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            if ($entry.PSObject.Properties['Required'] -and $entry.Required -eq $true) {
                [void]$violations.Add("Missing required file: $relativePath")
            }
            else {
                [void]$coverageViolations.Add("Manifest file is missing: $relativePath")
            }
        }
        else {
            $checkedCount++
            $file = Get-Item -LiteralPath $fullPath -ErrorAction Stop
            if ($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                [void]$violations.Add("Module file is a reparse point: $relativePath")
                $entryIndex++
                continue
            }
            $actualHash = (Get-FileHash -LiteralPath $fullPath -Algorithm SHA256 -ErrorAction Stop).Hash
            if ($actualHash -ne $hashText) {
                $expectedPrefix = $hashText.Substring(0, 16)
                $actualPrefix = if ($actualHash.Length -ge 16) { $actualHash.Substring(0, 16) } else { $actualHash }
                [void]$violations.Add("Hash mismatch: $relativePath [expected: $expectedPrefix... actual: $actualPrefix...]")
            }
            if ($parsedSize -ne $file.Length) {
                [void]$violations.Add("Size mismatch: $relativePath [expected: $parsedSize actual: $($file.Length)]")
            }
        }
        $entryIndex++
    }

    foreach ($relativePath in $diskPaths) {
        if (-not $manifestPaths.Contains($relativePath)) {
            [void]$coverageViolations.Add("Module file is missing from manifest: $relativePath")
        }
    }

    Write-Debug "Integrity check: $checkedCount files verified, $($violations.Count) integrity violations, $($coverageViolations.Count) coverage violations."

    if ($violations.Count -gt 0) {
        $violationText = $violations -join "`n"
        if (Get-Command -Name Write-LogMessage -ErrorAction SilentlyContinue) {
            Write-LogMessage "Module integrity check failed:`n$violationText" -Level Error
        }
        throw "Module integrity check failed. Application cannot start.`n$violationText"
    }

    if ($coverageViolations.Count -gt 0) {
        $violationText = $coverageViolations -join "`n"
        $requireIntegrity = [Environment]::GetEnvironmentVariable('WINGETAPP_REQUIRE_INTEGRITY')
        if ($requireIntegrity -in @('1', 'true', 'True', 'yes', 'Yes')) {
            throw "Module integrity coverage check failed. Application cannot start.`n$violationText"
        }
        Write-Warning "Module integrity coverage is incomplete:`n$violationText"
    }

    return $true
}

# Always verify module integrity before dot-sourcing any module. Top-level code in a
# dot-sourced module runs immediately, so post-load integrity checks are too late.
$hashManifestPath = [Environment]::GetEnvironmentVariable('WINGETAPP_HASH_MANIFEST')
if ([string]::IsNullOrWhiteSpace($hashManifestPath)) {
    $hashManifestPath = Join-Path $PSScriptRoot "manifest.json"
}
$null = Test-ModuleIntegrity -ModuleRoot $moduleRoot -HashManifestPath $hashManifestPath

foreach ($moduleFile in $requiredModules) {
    $modulePath = Join-Path $moduleRoot $moduleFile
    if (-not (Test-Path -LiteralPath $modulePath -PathType Leaf)) {
        throw "Required module file missing: $modulePath"
    }
    . $modulePath
}

$script:ModuleRootAbsolute = (Resolve-Path -LiteralPath $moduleRoot).Path.TrimEnd('\')

#endregion 3-14 Module Bootstrap

#region 15 Script Execution Logic

if (($MyInvocation.InvocationName -ne '.') -and ($MyInvocation.MyCommand.CommandType -eq 'ExternalScript')) {

if ($DebugMode) { $DebugPreference = 'Continue' }

try {
    $success = Start-ApplicationManager

    $exitCode = 1
    if ($success) { $exitCode = 0 }
    exit $exitCode
}
catch {
    Write-Error "A fatal error occurred during application execution: $($_.Exception.Message)"
    if ($DebugMode) { Write-Debug "Stack trace: $($_.ScriptStackTrace)" }
    exit 1
}

}
else {
if ($DebugMode) { $DebugPreference = 'Continue' }

Write-Host @"

+-----------------------------------------------------------+
|      WinGet Application Manager Functions are now loaded   |
+-----------------------------------------------------------+

You can now use the functions in this session.

To launch the application, run:
Start-ApplicationManager

Available Parameters:
-UIMode <string>        : "GUI" (default) or "Console"
-JsonFilePath <string>  : Path to a JSON file to load on startup
-ShowDiscoveredApps <bool> : Set to `$false to hide apps not in your lists
-DebugMode              : Enable verbose debug output
-ConsoleAction <string> : Summary | Plan | Apply | Report | ExportScript | Hash | Validate | DscV3 | Source | Pin | Settings | Configure
-ConsoleSubAction <string> : List | Add | Edit | Update | Remove | Reset | Export | Open | Set | Show | Validate | Test | Apply | History
-ConsoleOperation <string> : Install | Uninstall
-ConsolePackageIds <string[]> : Package IDs for non-interactive runs
-ConsoleSearchTerm <string> : Search query for non-interactive runs
-ConsoleUpdatesOnly     : Target update-eligible apps only
-ConsoleParallelism <int> : Parallel worker count for apply
-ConsoleReportPath <string> : Output JSON path for console artifacts
-ConsoleExportScriptPath <string> : Output path for deployment script export
-ConsoleToolPath <string> : Installer or manifest path for Hash/Validate
-ConsoleMsix             : Include MSIX signature hash for Hash
-ConsoleDscResource <string> : package | source | user-settings-file | admin-settings
-ConsoleDscOutputDirectory <string> : Output directory for DscV3 manifests
-ConsoleSourceName <string> : Source name for Source actions
-ConsolePinPackageId <string> : Package ID for Pin actions
-ConsoleSettingName <string> : Administrator setting name for Settings actions
-ConsoleConfigurationPath <string> : Configuration file path for Configure actions
-ConsoleRing <string>   : All | Pilot | Stage | Broad
-ConsoleRingPercent <int> : Override ring percentage selector
-ConsoleCheckpointPath <string> : Checkpoint file path for apply resume
-ConsoleResume          : Resume apply mode from checkpoint state
-ConsoleForce           : Allow apply to continue on preflight warnings

Example:
Start-ApplicationManager -JsonFilePath "C:\my-apps.json" -DebugMode

"@ -ForegroundColor Cyan
}

#endregion 15 Script Execution Logic
