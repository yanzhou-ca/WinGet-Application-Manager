<#
.SYNOPSIS
    Returns the root path for the package cache directory.
.DESCRIPTION
    Gets or creates the per-user application cache directory where cached
    installer files are stored.
#>
function Get-PackageCacheRoot {
    [CmdletBinding()]
    [OutputType([System.String])]
    param()

    $configuredRoot = $env:WINGETAPP_PACKAGE_CACHE_ROOT
    if ([string]::IsNullOrWhiteSpace($configuredRoot)) {
        $baseRoot = if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
            $env:LOCALAPPDATA
        }
        else {
            [System.IO.Path]::GetTempPath()
        }
        $configuredRoot = Join-Path $baseRoot 'PowerShellAppManager\PackageCache'
    }

    $cacheRoot = [System.IO.Path]::GetFullPath($configuredRoot)
    # Use .NET directly: New-Item has no -LiteralPath on Windows PowerShell 5.1 (added in PS 6+),
    # and its parameter-binding error is not suppressed by -ErrorAction SilentlyContinue.
    $null = [System.IO.Directory]::CreateDirectory($cacheRoot)
    return $cacheRoot
}

<#
.SYNOPSIS
    Returns the path to the cache index JSON file.
#>
function Get-CacheIndexPath {
    [CmdletBinding()]
    param()

    return Join-Path (Get-PackageCacheRoot) "cache-index.json"
}

function Test-CachePathSegment {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$Value,
        [Parameter(Mandatory)][string]$Name
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        throw "$Name cannot be empty."
    }
    if ($Value -match '[\\/:*?"<>|\x00-\x1F]' -or $Value -match '(^|[\\/])\.\.([\\/]|$)' -or $Value -eq '.' -or $Value -eq '..') {
        throw "$Name contains characters that are unsafe for cache paths: $Value"
    }
    return $true
}

function Resolve-CacheChildPath {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Child
    )

    if ([string]::IsNullOrWhiteSpace($Child)) {
        throw "Cache child path cannot be empty."
    }

    $rootFull = [System.IO.Path]::GetFullPath($Root)
    if (-not $rootFull.EndsWith([System.IO.Path]::DirectorySeparatorChar) -and
        -not $rootFull.EndsWith([System.IO.Path]::AltDirectorySeparatorChar)) {
        $rootFull += [System.IO.Path]::DirectorySeparatorChar
    }

    $candidateFull = [System.IO.Path]::GetFullPath((Join-Path $rootFull $Child))
    if (-not $candidateFull.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Cache path escapes the cache root: $Child"
    }

    $probe = $candidateFull
    while ($probe -and $probe.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        if ((Test-Path -LiteralPath $probe) -and
            ((Get-Item -LiteralPath $probe -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Cache path contains a reparse point: $probe"
        }
        $parent = Split-Path -Path $probe -Parent
        if ($parent -eq $probe) { break }
        $probe = $parent
    }

    return $candidateFull
}

<#
.SYNOPSIS
    Recursively converts ConvertFrom-Json PSCustomObjects into hashtables so cache-index
    entries support dynamic key assignment ($index.Entries[$id] = ...). Leaves scalars/arrays
    as-is. Required because dynamic member-add throws on a PSCustomObject (C1): a fresh index
    starts as a hashtable and works, but after one save+reload the round-tripped entries are
    PSCustomObjects and every subsequent add throws "The property '<id>' cannot be found".
#>
function ConvertTo-CacheHashtable {
    [CmdletBinding()]
    param($InputObject)

    if ($null -eq $InputObject) { return @{} }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $ht = @{}
        foreach ($k in @($InputObject.Keys)) { $ht[[string]$k] = ConvertTo-CacheHashtable $InputObject[$k] }
        return $ht
    }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $ht = @{}
        foreach ($p in $InputObject.PSObject.Properties) { $ht[$p.Name] = ConvertTo-CacheHashtable $p.Value }
        return $ht
    }
    return $InputObject
}

<#
.SYNOPSIS
    Returns the cache index containing all cached package entries.
.DESCRIPTION
    Reads the cache-index.json file from the cache root directory.
    Returns a PSCustomObject with Version, Entries hashtable, and UpdatedAtUtc.
#>
function Get-CacheIndex {
    [CmdletBinding()]
    param()

    $indexPath = Get-CacheIndexPath
    if (-not (Test-Path $indexPath)) {
        return [PSCustomObject]@{
            Version  = 1
            Entries  = @{}
            UpdatedAtUtc = $null
        }
    }

    try {
        $content = Get-Content -LiteralPath $indexPath -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($content)) {
            return [PSCustomObject]@{ Version = 1; Entries = @{}; UpdatedAtUtc = $null }
        }
        $parsed = $content | ConvertFrom-Json
        return [PSCustomObject]@{
            Version  = [int]$parsed.Version
            Entries  = ConvertTo-CacheHashtable $parsed.Entries
            UpdatedAtUtc = $parsed.UpdatedAtUtc
        }
    }
    catch {
        Write-LogMessage "Failed to read cache index: $($_.Exception.Message)" -Level Warning
        return [PSCustomObject]@{ Version = 1; Entries = @{}; UpdatedAtUtc = $null }
    }
}

<#
.SYNOPSIS
    Saves the cache index to disk.
.PARAMETER Index
    The cache index object with UpdatedAtUtc to persist.
#>
function Save-CacheIndex {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Index)

    $indexPath = Get-CacheIndexPath
    $Index.UpdatedAtUtc = [datetime]::UtcNow.ToString('o')

    try {
        $tempPath = "$indexPath.$PID.tmp"
        $json = $Index | ConvertTo-Json -Depth 8
        Set-Content -LiteralPath $tempPath -Value $json -Encoding UTF8
        Move-Item -LiteralPath $tempPath -Destination $indexPath -Force
        Write-Debug "Cache index saved: $indexPath"
    }
    catch {
        Write-LogMessage "Failed to save cache index: $($_.Exception.Message)" -Level Warning
    }
}

function Test-CachedInstallerIntegrity {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$InstallerPath,
        [Parameter(Mandatory)]$VersionEntry
    )

    if (-not (Test-Path $InstallerPath)) {
        return $false
    }

    # Read SHA256 type-agnostically: version entries are hashtables after Get-CacheIndex
    # normalization (C1), but callers may still pass a PSCustomObject.
    $expectedHash = ''
    if ($VersionEntry -is [System.Collections.IDictionary]) {
        if ($VersionEntry.Contains('SHA256')) { $expectedHash = [string]$VersionEntry['SHA256'] }
    }
    elseif ($VersionEntry -and $VersionEntry.PSObject.Properties['SHA256']) {
        $expectedHash = [string]$VersionEntry.SHA256
    }
    if ([string]::IsNullOrWhiteSpace($expectedHash)) {
        # Fail closed (M4): an entry with no recorded hash cannot be verified, so it must not be
        # treated as trusted -- otherwise a truncated/hand-edited index entry bypasses integrity.
        Write-LogMessage "Cached installer has no recorded SHA256; treating as untrusted: $InstallerPath" -Level Warning
        return $false
    }

    $actualHash = (Get-FileHash -LiteralPath $InstallerPath -Algorithm SHA256).Hash
    if (-not $actualHash.Equals($expectedHash, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-LogMessage "Cached installer hash mismatch: $InstallerPath" -Level Warning
        return $false
    }

    return $true
}

<#
.SYNOPSIS
    Returns the path to a cached installer file for a package.
.DESCRIPTION
    Looks up the cache index to find the installer path for a specific package
    and version. If no version is specified, returns the latest available cached version.
.PARAMETER PackageId
    The package identifier to look up.
.PARAMETER Version
    Optional specific version to retrieve. Defaults to latest cached version.
#>
function Get-CachedInstallerPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string]$Version = ""
    )

    $cacheRoot = Get-PackageCacheRoot
    $index = Get-CacheIndex
    $packageEntry = $index.Entries.$PackageId

    if (-not $packageEntry) {
        return $null
    }

    if (-not [string]::IsNullOrWhiteSpace($Version)) {
        $versionEntry = $packageEntry.Versions.$Version
        if ($versionEntry) {
            try {
                $installerPath = Resolve-CacheChildPath -Root $cacheRoot -Child $versionEntry.InstallerPath
                if (Test-CachedInstallerIntegrity -InstallerPath $installerPath -VersionEntry $versionEntry) {
                    return $installerPath
                }
            }
            catch {
                Write-LogMessage "Ignoring unsafe cache entry for ${PackageId}: $($_.Exception.Message)" -Level Warning
            }
        }
        return $null
    }

    $latestVersion = $packageEntry.LatestVersion
    if (-not [string]::IsNullOrWhiteSpace($latestVersion) -and $packageEntry.Versions.$latestVersion) {
        $versionEntry = $packageEntry.Versions.$latestVersion
        try {
            $installerPath = Resolve-CacheChildPath -Root $cacheRoot -Child $versionEntry.InstallerPath
            if (Test-CachedInstallerIntegrity -InstallerPath $installerPath -VersionEntry $versionEntry) {
                return $installerPath
            }
        }
        catch {
            Write-LogMessage "Ignoring unsafe cache entry for ${PackageId}: $($_.Exception.Message)" -Level Warning
        }
    }

    # Fallback across all cached versions. Enumerate hashtable keys directly (Entries/Versions are
    # normalized to hashtables by Get-CacheIndex) and, critically, run the SAME integrity check as
    # the latest-version path -- the previous Test-Path-only check returned tampered installers (C2).
    $versionNames = if ($packageEntry.Versions -is [System.Collections.IDictionary]) {
        @($packageEntry.Versions.Keys)
    } else {
        @($packageEntry.Versions.PSObject.Properties.Name)
    }
    foreach ($ver in $versionNames) {
        $versionEntry = $packageEntry.Versions.$ver
        try {
            $installerPath = Resolve-CacheChildPath -Root $cacheRoot -Child $versionEntry.InstallerPath
            if (Test-CachedInstallerIntegrity -InstallerPath $installerPath -VersionEntry $versionEntry) {
                return $installerPath
            }
        }
        catch {
            Write-LogMessage "Ignoring unsafe cache entry for ${PackageId}: $($_.Exception.Message)" -Level Warning
        }
    }

    return $null
}

<#
.SYNOPSIS
    Tests whether a cached installer is available for a package.
.PARAMETER PackageId
    The package identifier to check.
.PARAMETER Version
    Optional specific version to check. Defaults to any cached version.
#>
function Test-CachedInstallerAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string]$Version = ""
    )

    return $null -ne (Get-CachedInstallerPath -PackageId $PackageId -Version $Version)
}

<#
.SYNOPSIS
    Downloads and caches an installer for a package.
.DESCRIPTION
    Uses winget to download an installer for the specified application and stores
    it in the offline cache. Updates the cache index with the installer metadata.
.PARAMETER Application
    The ApplicationInfo object for the package to cache.
.PARAMETER Version
    Optional specific version to cache. Defaults to AvailableVersion.
.PARAMETER NoWait
    If specified, returns immediately and downloads asynchronously in a background job.
#>
function Save-PackageInstallerToCache {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ApplicationInfo]$Application,
        [string]$Version = "",
        [switch]$NoWait
    )

    $packageId = $Application.PackageId
    $targetVersion = if ([string]::IsNullOrWhiteSpace($Version)) { $Application.AvailableVersion } else { $Version }

    if (-not (Test-ValidWinGetPackage -PackageId $packageId -Source $Application.Source)) {
        throw "Invalid WinGet package ID for cache download: $packageId"
    }

    if ([string]::IsNullOrWhiteSpace($targetVersion)) {
        Write-LogMessage "Cannot cache '$packageId': version not specified and AvailableVersion is empty." -Level Warning
        return $null
    }

    $null = Test-CachePathSegment -Value $packageId -Name 'PackageId'
    $null = Test-CachePathSegment -Value $targetVersion -Name 'Version'

    $cacheRoot = Get-PackageCacheRoot
    $packageDir = Resolve-CacheChildPath -Root $cacheRoot -Child (Join-Path $packageId $targetVersion)
    # New-Item has no -LiteralPath on Windows PowerShell 5.1; create the directory via .NET.
    $null = [System.IO.Directory]::CreateDirectory($packageDir)

    $downloadArgs = @('download', '--id', $packageId, '--exact',
                      '--download-directory', $packageDir,
                      '--accept-source-agreements', '--accept-package-agreements')

    if ($targetVersion) {
        $downloadArgs += @('--version', $targetVersion)
    }

    if (-not [string]::IsNullOrWhiteSpace($Application.Source) -and $Application.Source -ne 'winget') {
        $downloadArgs += @('--source', $Application.Source)
    }

    $finalArgs = Get-WinGetArguments -BaseArgs $downloadArgs -CommandName 'download'
    $downloadTimeout = Get-CommandTimeoutSeconds -TimeoutKey 'WinGetDownload' -FallbackSeconds 900

    Write-LogMessage "Caching installer for $packageId v$targetVersion..." -Level Info

    if ($NoWait) {
        return Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $downloadTimeout -NoWait
    }

    $result = Invoke-WinGetCommand -Arguments $finalArgs -TimeoutSeconds $downloadTimeout -RetryCount 1 -RetryDelaySeconds 2
    if (-not $result.Success) {
        Write-LogMessage ("Cache download for ${packageId} failed with exit code $($result.ExitCode): $($result.ErrorMessage)") -Level Warning
        return $null
    }

    $downloadedFile = Get-ChildItem -LiteralPath $packageDir -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    if (-not $downloadedFile) {
        Write-LogMessage ("Cache download for ${packageId}: no installer file found in ${packageDir}.") -Level Warning
        return $null
    }

    $downloadedFileHash = (Get-FileHash -LiteralPath $downloadedFile.FullName -Algorithm SHA256).Hash
    $relativePath = Join-Path (Join-Path $packageId $targetVersion) $downloadedFile.Name

    $index = Get-CacheIndex
    if (-not $index.Entries) { $index.Entries = @{} }
    if (-not $index.Entries.$packageId) {
        $index.Entries.$packageId = [PSCustomObject]@{
            PackageId     = $packageId
            LatestVersion = $targetVersion
            Source       = if ($Application.Source) { $Application.Source } else { "winget" }
            DownloadedAtUtc = [datetime]::UtcNow.ToString('o')
            Versions     = @{}
        }
    }
    $index.Entries.$packageId.Versions.$targetVersion = [PSCustomObject]@{
        InstallerPath = $relativePath -replace '\\', '/'
        FileName      = $downloadedFile.Name
        SizeBytes     = $downloadedFile.Length
        SHA256        = $downloadedFileHash
        DownloadedAtUtc = [datetime]::UtcNow.ToString('o')
    }
    $index.Entries.$packageId.LatestVersion = $targetVersion
    $index.Entries.$packageId.Source = if ($Application.Source) { $Application.Source } else { "winget" }
    Save-CacheIndex -Index $index

    Write-LogMessage "Cached installer for $packageId v$targetVersion ($($downloadedFile.Name))." -Level Success
    return Join-Path $packageDir $downloadedFile.Name
}

<#
.SYNOPSIS
    Removes a cached installer entry from the cache.
.DESCRIPTION
    Removes the cache entry and optionally the cached installer files for a package.
    If no version is specified, removes all cached versions.
.PARAMETER PackageId
    The package identifier whose cache entry to remove.
.PARAMETER Version
    Optional specific version to remove. If omitted, removes all versions.
#>
function Remove-CacheEntry {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string]$Version = ""
    )

    $cacheRoot = Get-PackageCacheRoot
    $index = Get-CacheIndex

    # Get-CacheIndex normalizes Entries and Versions to hashtables, so they are enumerated and edited
    # with the dictionary API. Reading .PSObject.Properties off a hashtable lists its own members
    # (Count, Keys, IsReadOnly, ...) and .Remove() on that collection never touches the data.
    if (-not $index.Entries.ContainsKey($PackageId)) {
        Write-Debug "Cache entry not found for $PackageId."
        return $false
    }

    if ([string]::IsNullOrWhiteSpace($Version)) {
        $null = Test-CachePathSegment -Value $PackageId -Name 'PackageId'
        $packagePath = Resolve-CacheChildPath -Root $cacheRoot -Child $PackageId
        if (Test-Path -LiteralPath $packagePath) {
            Remove-Item -LiteralPath $packagePath -Recurse -Force -ErrorAction SilentlyContinue
        }
        [void]$index.Entries.Remove($PackageId)
        Write-LogMessage "Removed all cached versions for $PackageId." -Level Info
    }
    else {
        $packageEntry = $index.Entries[$PackageId]
        if (-not ($packageEntry.Versions -is [System.Collections.IDictionary]) -or -not $packageEntry.Versions.ContainsKey($Version)) {
            return $false
        }
        $versionEntry = $packageEntry.Versions[$Version]
        $installerPath = Resolve-CacheChildPath -Root $cacheRoot -Child $versionEntry.InstallerPath
        if (Test-Path -LiteralPath $installerPath) {
            Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
        }
        [void]$packageEntry.Versions.Remove($Version)
        if ($packageEntry.LatestVersion -eq $Version) {
            $remaining = @($packageEntry.Versions.Keys | Sort-Object { try { [version]$_ } catch { $_ } })
            $packageEntry.LatestVersion = if ($remaining.Count -gt 0) { [string]$remaining[-1] } else { "" }
        }
        Write-LogMessage "Removed cached version $Version for $PackageId." -Level Info
    }

    Save-CacheIndex -Index $index
    return $true
}

<#
.SYNOPSIS
    Returns cache statistics including package count and total size.
#>
function Get-CacheStatistics {
    [CmdletBinding()]
    param()

    $cacheRoot = Get-PackageCacheRoot
    $index = Get-CacheIndex
    # Entries/Versions are hashtables (see Get-CacheIndex): enumerate them as dictionaries.
    $entries = @($index.Entries.GetEnumerator())
    $totalSize = 0
    $versionCount = 0

    foreach ($entry in $entries) {
        $packageEntry = $entry.Value
        if (-not ($packageEntry.Versions -is [System.Collections.IDictionary])) { continue }
        foreach ($verEntry in $packageEntry.Versions.GetEnumerator()) {
            $versionCount++
            $versionData = $verEntry.Value
            try {
                $installerPath = Resolve-CacheChildPath -Root $cacheRoot -Child $versionData.InstallerPath
                if (Test-Path -LiteralPath $installerPath) {
                    $file = Get-Item -LiteralPath $installerPath -ErrorAction SilentlyContinue
                    if ($file) { $totalSize += $file.Length }
                }
            }
            catch {
                Write-LogMessage "Ignoring unsafe cache statistics entry: $($_.Exception.Message)" -Level Warning
            }
        }
    }

    return [PSCustomObject]@{
        PackageCount  = $entries.Count
        VersionCount  = $versionCount
        TotalSizeBytes = $totalSize
        TotalSizeMB   = [math]::Round($totalSize / 1MB, 2)
        CacheRoot     = $cacheRoot
        IndexPath     = Get-CacheIndexPath
    }
}

<#
.SYNOPSIS
    Opens the Project Offline Installer Cache dialog.
.DESCRIPTION
    Displays cached installers stored in the per-user offline cache managed by
    Save-PackageInstallerToCache.
    Use Show-CacheDialog in UI/Handlers/CacheDialog.ps1 for the installers winget itself has
    downloaded (%TEMP%\WinGet, see Get-WinGetInstallerCacheRoot).
#>
function Show-OfflineInstallerCacheDialog {
    [CmdletBinding()]
    param()

    $cacheStats = Get-CacheStatistics
    $index = Get-CacheIndex
    $entries = @($index.Entries.GetEnumerator() | Sort-Object Key)

    if ($entries.Count -eq 0) {
        [System.Windows.MessageBox]::Show(
            "No cached installers. Use 'Download & Cache' on any package to build your offline cache.",
            "Package Cache",
            "OK",
            "Information"
        )
        return
    }

    $dialog = New-Object System.Windows.Window
    $dialog.Title = "Package Cache - $($cacheStats.PackageCount) packages ($($cacheStats.TotalSizeMB) MB)"
    $dialog.Width = 550
    $dialog.Height = 450
    $dialog.WindowStartupLocation = "CenterOwner"
    $dialog.ShowInTaskbar = $false

    $grid = New-Object System.Windows.Controls.Grid
    $grid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "30" }))
    $grid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "*" }))
    $grid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "40" }))

    $header = New-Object System.Windows.Controls.Label
    $header.Content = "Cached Packages (select to remove):"
    $header.FontWeight = "Bold"
    $header.Margin = "5,5,0,0"
    [System.Windows.Controls.Grid]::SetRow($header, 0)
    $grid.Children.Add($header)

    $listBox = New-Object System.Windows.Controls.ListBox
    $listBox.Margin = "5,5,5,5"
    [System.Windows.Controls.Grid]::SetRow($listBox, 1)

    foreach ($entry in $entries) {
        $packageId = $entry.Key
        $packageData = $entry.Value
        $versions = @($packageData.Versions.Keys) -join ', '
        $displayText = "$packageId ($($packageData.Source)) - v$($packageData.LatestVersion) [$versions]"
        $item = New-Object System.Windows.Controls.ListBoxItem
        $item.Content = $displayText
        $item.Tag = $packageId
        $listBox.Items.Add($item) | Out-Null
    }

    $grid.Children.Add($listBox)

    $buttonPanel = New-Object System.Windows.Controls.StackPanel
    $buttonPanel.Orientation = "Horizontal"
    $buttonPanel.HorizontalAlignment = "Right"
    $buttonPanel.Margin = "5,5,5,5"
    [System.Windows.Controls.Grid]::SetRow($buttonPanel, 2)

    $removeBtn = New-Object System.Windows.Controls.Button
    $removeBtn.Content = "Remove Selected"
    $removeBtn.Width = 120
    $removeBtn.IsEnabled = $false
    $removeBtn.Margin = "0,0,10,0"

    $closeBtn = New-Object System.Windows.Controls.Button
    $closeBtn.Content = "Close"
    $closeBtn.Width = 80

    $listBox.Add_SelectionChanged({
        $removeBtn.IsEnabled = ($null -ne $listBox.SelectedItem)
    })

    $removeBtn.Add_Click({
        $selectedItem = $listBox.SelectedItem
        if ($selectedItem) {
            $result = [System.Windows.MessageBox]::Show(
                "Remove all cached versions of '$($selectedItem.Tag)'?",
                "Confirm Remove",
                "YesNo",
                "Question"
            )
            if ($result -eq "Yes") {
                Remove-CacheEntry -PackageId $selectedItem.Tag
                $listBox.Items.Remove($selectedItem)
                $dialog.Title = "Package Cache - $((Get-CacheStatistics).PackageCount) packages"
            }
        }
    })

    $closeBtn.Add_Click({ $dialog.Close() })
    $buttonPanel.Children.Add($removeBtn) | Out-Null
    $buttonPanel.Children.Add($closeBtn) | Out-Null
    $grid.Children.Add($buttonPanel)

    $dialog.Content = $grid
    $dialog.ShowDialog() | Out-Null
}

#endregion 11 Download Cache Management
