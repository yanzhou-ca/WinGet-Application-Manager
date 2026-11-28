if (-not ('WinGetAppCacheNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public static class WinGetAppCacheNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct BY_HANDLE_FILE_INFORMATION {
        public uint FileAttributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME CreationTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastAccessTime;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWriteTime;
        public uint VolumeSerialNumber;
        public uint FileSizeHigh;
        public uint FileSizeLow;
        public uint NumberOfLinks;
        public uint FileIndexHigh;
        public uint FileIndexLow;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern SafeFileHandle CreateFile(
        string fileName, uint desiredAccess, uint shareMode, IntPtr securityAttributes,
        uint creationDisposition, uint flagsAndAttributes, IntPtr templateFile);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool GetFileInformationByHandle(
        IntPtr file, out BY_HANDLE_FILE_INFORMATION information);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern uint GetFinalPathNameByHandle(
        IntPtr file, StringBuilder path, uint pathLength, uint flags);

    [StructLayout(LayoutKind.Sequential)]
    public struct FILE_DISPOSITION_INFO {
        public bool DeleteFile;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern uint GetFileAttributes(string fileName);

    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool SetFileInformationByHandle(
        IntPtr file, int fileInformationClass,
        ref FILE_DISPOSITION_INFO fileInformation, uint bufferSize);

    public static int GetLastWin32Error() {
        return Marshal.GetLastWin32Error();
    }
}
'@
}

function Get-NormalizedCacheRoot {
    [CmdletBinding()]
    [OutputType([System.String])]
    param([Parameter(Mandatory)][string]$Root)

    return [System.IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
}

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

    $cacheRoot = Get-NormalizedCacheRoot -Root $configuredRoot
    # Use .NET directly: New-Item has no -LiteralPath on Windows PowerShell 5.1 (added in PS 6+),
    # and its parameter-binding error is not suppressed by -ErrorAction SilentlyContinue.
    $null = [System.IO.Directory]::CreateDirectory($cacheRoot)
    $rootInfo = New-Object System.IO.DirectoryInfo($cacheRoot)
    if ($rootInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "Package cache root '$cacheRoot' is a reparse point which is not allowed."
    }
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

function Get-CacheHandleFinalPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)]$Handle)

    $builder = [System.Text.StringBuilder]::new(4096)
    $length = [WinGetAppCacheNative]::GetFinalPathNameByHandle($Handle.DangerousGetHandle(), $builder, $builder.Capacity, 0)
    if ($length -eq 0) {
        throw "Unable to resolve cache handle: $([System.ComponentModel.Win32Exception]::new([WinGetAppCacheNative]::GetLastWin32Error()).Message)"
    }
    $finalPath = $builder.ToString(0, [int]$length)
    if ($finalPath.StartsWith('\\?\UNC\', [System.StringComparison]::Ordinal)) {
        $finalPath = '\\' + $finalPath.Substring(8)
    }
    elseif ($finalPath.StartsWith('\\?\', [System.StringComparison]::Ordinal)) {
        $finalPath = $finalPath.Substring(4)
    }
    return [System.IO.Path]::GetFullPath($finalPath)
}

function Assert-CacheOpenedHandle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Handle,
        [Parameter(Mandatory)][string]$Root,
        [switch]$AllowRoot,
        [switch]$AllowReparsePoint
    )

    $information = New-Object WinGetAppCacheNative+BY_HANDLE_FILE_INFORMATION
    if (-not [WinGetAppCacheNative]::GetFileInformationByHandle($Handle.DangerousGetHandle(), [ref]$information)) {
        throw "Unable to inspect cache handle: $([System.ComponentModel.Win32Exception]::new([WinGetAppCacheNative]::GetLastWin32Error()).Message)"
    }
    if (-not $AllowReparsePoint -and ($information.FileAttributes -band 0x400) -ne 0) {
        throw 'Cache destination is a reparse point which is not allowed.'
    }

    $rootFull = Get-NormalizedCacheRoot -Root $Root
    $rootPrefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar
    $finalPath = Get-CacheHandleFinalPath -Handle $Handle
    $insideRoot = $finalPath.Equals($rootFull, [System.StringComparison]::OrdinalIgnoreCase) -or
        $finalPath.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
    if (-not $insideRoot -or (-not $AllowRoot -and $finalPath.Equals($rootFull, [System.StringComparison]::OrdinalIgnoreCase))) {
        throw "Cache handle resolved outside the cache root: $finalPath"
    }
    return $finalPath
}

function Open-CacheDirectoryHandle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Root,
        [switch]$Create,
        [switch]$AllowRoot,
        [switch]$DeleteOnClose,
        [switch]$AllowReparsePoint
    )

    # The parent directory handle is already held without delete/rename sharing. Create the
    # child entry under that locked parent, then open and validate the child itself.
    if ($Create) { [void][System.IO.Directory]::CreateDirectory($Path) }

    # FILE_READ_ATTRIBUTES | FILE_LIST_DIRECTORY, sharing read/write with the downloader but
    # never FILE_SHARE_DELETE. This exclusively protects the directory entry from deletion,
    # rename, or junction replacement while still permitting child writes and enumeration.
    $access = [uint32]0x81
    if ($DeleteOnClose) { $access = $access -bor [uint32]0x10000 } # DELETE
    $flags = 0x00200000 -bor 0x02000000 # OPEN_REPARSE_POINT | BACKUP_SEMANTICS
    $handle = [WinGetAppCacheNative]::CreateFile($Path, $access, 0x3, [IntPtr]::Zero, 3, $flags, [IntPtr]::Zero)
    $errorCode = [WinGetAppCacheNative]::GetLastWin32Error()
    if ($handle.IsInvalid) {
        $handle.Dispose()
        throw ([System.ComponentModel.Win32Exception]::new($errorCode, "Unable to open cache directory '$Path'."))
    }

    try {
        $information = New-Object WinGetAppCacheNative+BY_HANDLE_FILE_INFORMATION
        if (-not [WinGetAppCacheNative]::GetFileInformationByHandle($Handle.DangerousGetHandle(), [ref]$information)) {
            throw "Unable to inspect cache directory '$Path'."
        }
        if (($information.FileAttributes -band 0x10) -eq 0) {
            throw "Cache destination is not a directory: $Path"
        }
        $finalPath = Assert-CacheOpenedHandle -Handle $handle -Root $Root -AllowRoot:$AllowRoot -AllowReparsePoint:$AllowReparsePoint
        return [PSCustomObject]@{
            Handle = $handle
            FinalPath = $finalPath
            IsReparsePoint = (($information.FileAttributes -band 0x400) -ne 0)
        }
    }
    catch {
        $handle.Dispose()
        throw
    }
}

function Open-CacheDirectoryTree {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$Child
    )

    $rootFull = Get-NormalizedCacheRoot -Root $Root
    $handles = [System.Collections.ArrayList]::new()
    try {
        $rootDirectory = Open-CacheDirectoryHandle -Path $rootFull -Root $rootFull -AllowRoot
        $null = $handles.Add($rootDirectory.Handle)
        if (-not $rootDirectory.FinalPath.Equals($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Package cache root changed while it was being opened: $($rootDirectory.FinalPath)"
        }
        $current = $rootDirectory.FinalPath
        foreach ($segment in @([regex]::Split($Child, '[\\/]+') | Where-Object { $_ })) {
            $null = Test-CachePathSegment -Value $segment -Name 'Cache directory'
            $candidate = Join-Path $current $segment
            $directory = Open-CacheDirectoryHandle -Path $candidate -Root $rootFull -Create
            $null = $handles.Add($directory.Handle)
            $current = $directory.FinalPath
        }
        return [PSCustomObject]@{ Handles = $handles; Path = $current; Root = $rootFull }
    }
    catch {
        foreach ($handle in $handles) { $handle.Dispose() }
        throw
    }
}

function Open-CacheFileHandle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Root,
        [uint32]$DesiredAccess = 0x80000000,
        [uint32]$ShareMode = 0x1,
        [uint32]$CreationDisposition = 3,
        [switch]$OpenReparsePoint
    )

    $flags = 0
    if ($OpenReparsePoint) { $flags = 0x00200000 } # OPEN_REPARSE_POINT
    $handle = [WinGetAppCacheNative]::CreateFile(
        $Path, $DesiredAccess, $ShareMode, [IntPtr]::Zero,
        $CreationDisposition, $flags, [IntPtr]::Zero)
    $errorCode = [WinGetAppCacheNative]::GetLastWin32Error()
    if ($handle.IsInvalid) {
        $handle.Dispose()
        throw ([System.ComponentModel.Win32Exception]::new($errorCode, "Unable to open cache file '$Path'."))
    }

    try {
        $finalPath = Assert-CacheOpenedHandle -Handle $handle -Root $Root
        return [PSCustomObject]@{ Handle = $handle; FinalPath = $finalPath }
    }
    catch {
        $handle.Dispose()
        throw
    }
}

function Set-CacheHandleDeleteOnClose {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Handle)

    $disposition = New-Object WinGetAppCacheNative+FILE_DISPOSITION_INFO
    $disposition.DeleteFile = $true
    # FILE_DISPOSITION_INFO (class 4) marks the exact opened object for deletion when its
    # last handle closes. No path lookup occurs after validation.
    if (-not [WinGetAppCacheNative]::SetFileInformationByHandle($Handle.DangerousGetHandle(), 4, [ref]$disposition, 4)) {
        $errorCode = [WinGetAppCacheNative]::GetLastWin32Error()
        throw ([System.ComponentModel.Win32Exception]::new($errorCode, "Unable to mark cache handle for deletion (Win32 $errorCode)."))
    }
}

function Remove-CacheFileThroughHandle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Path
    )

    $resolved = Resolve-CacheChildPath -Root $Root -Child $Path
    if (-not (Test-Path -LiteralPath $resolved)) { return }

    # DELETE | FILE_READ_ATTRIBUTES, sharing read/write/delete with existing openers so the
    # actual object is preserved and can be marked delete-on-close through this handle.
    $opened = Open-CacheFileHandle -Path $resolved -Root $Root -DesiredAccess 0x10080 -ShareMode 0x7 -OpenReparsePoint
    try { $null = Set-CacheHandleDeleteOnClose -Handle $opened.Handle }
    finally { $opened.Handle.Dispose() }
    if (-not (Wait-CachePathGone -Path $resolved)) { throw "Cache file did not disappear after delete-on-close: $resolved" }
}

function Wait-CachePathGone {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $deadline = [datetime]::UtcNow.AddSeconds(5)
    do {
        $attributes = [WinGetAppCacheNative]::GetFileAttributes($Path)
        if ($attributes -eq [uint32]::MaxValue) {
            $errorCode = [WinGetAppCacheNative]::GetLastWin32Error()
            if ($errorCode -in @(2, 3)) { return $true }
        }
        if ([datetime]::UtcNow -ge $deadline) { return $false }
        Start-Sleep -Milliseconds 10
    } while ($true)
}

function Remove-CacheDirectoryIfEmpty {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Path
    )

    $resolved = Resolve-CacheChildPath -Root $Root -Child $Path
    if (-not (Test-Path -LiteralPath $resolved)) { return $false }
    $directory = Open-CacheDirectoryHandle -Path $resolved -Root $Root -DeleteOnClose -AllowReparsePoint
    $deleteRequested = $false
    try {
        # PowerShell can retain file-system enumerator wrappers until finalization; release them
        # before marking this exact directory handle delete-on-close.
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
        $null = Set-CacheHandleDeleteOnClose -Handle $directory.Handle
        $deleteRequested = $true
    }
    catch [System.ComponentModel.Win32Exception] {
        if ($_.Exception.NativeErrorCode -eq 145) { return $false }
        throw
    }
    finally { $directory.Handle.Dispose() }
    if ($deleteRequested -and -not (Wait-CachePathGone -Path $directory.FinalPath)) {
        throw "Cache directory did not disappear after delete-on-close: $($directory.FinalPath)"
    }
    return $true
}

function Get-CacheFileFingerprint {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Path
    )

    $resolved = Resolve-CacheChildPath -Root $Root -Child $Path
    $stream = [System.IO.FileStream]::new($resolved, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $null = Assert-CacheOpenedHandle -Handle $stream.SafeFileHandle -Root $Root
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try { $hash = [BitConverter]::ToString($sha256.ComputeHash($stream)).Replace('-', '') }
        finally { $sha256.Dispose() }
        return [PSCustomObject]@{ SHA256 = $hash; Length = $stream.Length; Path = $resolved }
    }
    finally { $stream.Dispose() }
}

function Get-CacheFileLength {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Path
    )

    $resolved = Resolve-CacheChildPath -Root $Root -Child $Path
    $stream = [System.IO.FileStream]::new($resolved, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $null = Assert-CacheOpenedHandle -Handle $stream.SafeFileHandle -Root $Root
        return $stream.Length
    }
    finally { $stream.Dispose() }
}

function Read-CacheLeaf {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Path
    )

    $resolved = Resolve-CacheChildPath -Root $Root -Child $Path
    $stream = [System.IO.FileStream]::new($resolved, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        $null = Assert-CacheOpenedHandle -Handle $stream.SafeFileHandle -Root $Root
        $buffer = [System.IO.MemoryStream]::new()
        try { $stream.CopyTo($buffer); $bytes = $buffer.ToArray() }
        finally { $buffer.Dispose() }
        return [PSCustomObject]@{ Bytes = $bytes; Text = [System.Text.Encoding]::UTF8.GetString($bytes) }
    }
    finally { $stream.Dispose() }
}

function New-CacheRandomToken {
    $bytes = [byte[]]::new(32)
    $random = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $random.GetBytes($bytes) }
    finally { $random.Dispose() }
    return [BitConverter]::ToString($bytes).Replace('-', '')
}

function Write-CacheAtomicFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][byte[]]$Bytes
    )

    $rootFull = Get-NormalizedCacheRoot -Root $Root
    $null = Resolve-CacheChildPath -Root $rootFull -Child $RelativePath
    $parentRelative = Split-Path -Path $RelativePath -Parent
    $directoryTree = Open-CacheDirectoryTree -Root $rootFull -Child $parentRelative
    try {
        # Use the opened parent's final path and keep it pinned while the final file handle is
        # open. The file is never truncated until that exact object has been verified in-root.
        $destination = Join-Path $directoryTree.Path (Split-Path -Path $RelativePath -Leaf)
        $opened = Open-CacheFileHandle -Path $destination -Root $rootFull `
            -DesiredAccess 0x40010080 -ShareMode 0x1 -CreationDisposition 4 -OpenReparsePoint
        try {
            $stream = [System.IO.FileStream]::new($opened.Handle, [System.IO.FileAccess]::Write)
            try {
                $null = Assert-CacheOpenedHandle -Handle $opened.Handle -Root $rootFull
                $information = New-Object WinGetAppCacheNative+BY_HANDLE_FILE_INFORMATION
                if (-not [WinGetAppCacheNative]::GetFileInformationByHandle($opened.Handle.DangerousGetHandle(), [ref]$information)) {
                    throw "Unable to inspect cache file before writing: $([System.ComponentModel.Win32Exception]::new([WinGetAppCacheNative]::GetLastWin32Error()).Message)"
                }
                if ($information.NumberOfLinks -ne 1) {
                    throw "Refusing to overwrite a cache file with multiple hard links: $destination"
                }
                $stream.SetLength(0)
                $stream.Position = 0
                $stream.Write($Bytes, 0, $Bytes.Length)
                $stream.Flush($true)
            }
            finally { $stream.Dispose() }
        }
        finally { $opened.Handle.Dispose() }
    }
    finally {
        foreach ($handle in $directoryTree.Handles) { $handle.Dispose() }
    }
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

    $rootFull = Get-NormalizedCacheRoot -Root $Root
    $rootPrefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar
    $candidateFull = if ([System.IO.Path]::IsPathRooted($Child)) {
        [System.IO.Path]::GetFullPath($Child)
    }
    else {
        [System.IO.Path]::GetFullPath((Join-Path $rootFull $Child))
    }
    if (-not $candidateFull.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Cache path escapes the cache root: $Child"
    }

    $probe = $candidateFull
    while ($probe) {
        if ((Test-Path -LiteralPath $probe) -and
            ((Get-Item -LiteralPath $probe -Force).Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Cache path contains a reparse point: $probe"
        }
        if ($probe.Equals($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) { break }
        $parent = Split-Path -Path $probe -Parent
        if (-not $parent -or $parent -eq $probe) { break }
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
function New-CacheEmptyIndex {
    return [PSCustomObject]@{ Version = 1; Entries = @{}; UpdatedAtUtc = $null; QuarantinedVersions = @() }
}

function Invoke-CacheIndexTransaction {
    [CmdletBinding()]
    param([Parameter(Mandatory)][scriptblock]$Operation)

    $root = Get-PackageCacheRoot
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try { $key = [BitConverter]::ToString($sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($root.ToUpperInvariant()))).Replace('-', '') }
    finally { $sha256.Dispose() }
    $mutex = [System.Threading.Mutex]::new($false, "WinGetAppManagerCacheIndex_$key")
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne([TimeSpan]::FromSeconds(30)) }
        catch [System.Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { throw "Timed out waiting for the cache index lock: $root" }
        return & $Operation -CacheRoot $root -IndexPath (Join-Path $root 'cache-index.json')
    }
    finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Merge-CacheIndexEntry {
    param($Current, $Incoming)

    if ($Incoming -is [System.Collections.IDictionary]) {
        if (-not ($Current -is [System.Collections.IDictionary])) { $Current = @{} }
        foreach ($key in @($Incoming.Keys)) {
            if ($Current.Contains($key) -and $Current[$key] -is [System.Collections.IDictionary] -and $Incoming[$key] -is [System.Collections.IDictionary]) {
                $Current[$key] = Merge-CacheIndexEntry -Current $Current[$key] -Incoming $Incoming[$key]
            }
            else { $Current[$key] = $Incoming[$key] }
        }
        return $Current
    }
    return $Incoming
}

function New-CacheIntegrityBlob {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$IndexPath,
        [Parameter(Mandatory)][string]$ContentHash
    )

    Add-Type -AssemblyName System.Security
    $payload = [ordered]@{
        Version = 1
        Root = Get-NormalizedCacheRoot -Root $Root
        IndexPath = Get-NormalizedCacheRoot -Root $IndexPath
        ContentHash = $ContentHash
    } | ConvertTo-Json -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
    $entropy = [System.Text.Encoding]::UTF8.GetBytes('WinGetAppManager.CacheIndex.Integrity.v1')
    return [System.Security.Cryptography.ProtectedData]::Protect(
        $bytes, $entropy, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
}

function Test-CacheIntegrityBytes {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$IndexPath,
        [Parameter(Mandatory)][byte[]]$IntegrityBytes,
        [Parameter(Mandatory)][string]$ContentHash
    )

    try {
        Add-Type -AssemblyName System.Security
        $entropy = [System.Text.Encoding]::UTF8.GetBytes('WinGetAppManager.CacheIndex.Integrity.v1')
        $plaintext = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $IntegrityBytes, $entropy, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
        $payload = [System.Text.Encoding]::UTF8.GetString($plaintext) | ConvertFrom-Json
        return [int]$payload.Version -eq 1 -and
            [string]::Equals([string]$payload.Root, (Get-NormalizedCacheRoot -Root $Root), [System.StringComparison]::OrdinalIgnoreCase) -and
            [string]::Equals([string]$payload.IndexPath, (Get-NormalizedCacheRoot -Root $IndexPath), [System.StringComparison]::OrdinalIgnoreCase) -and
            [string]::Equals([string]$payload.ContentHash, $ContentHash, [System.StringComparison]::OrdinalIgnoreCase)
    }
    catch { return $false }
}

function Test-CacheIntegritySidecar {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$IndexPath,
        [Parameter(Mandatory)][string]$ContentHash
    )

    try {
        $sidecar = Read-CacheLeaf -Root $Root -Path "$IndexPath.integrity"
        return Test-CacheIntegrityBytes -Root $Root -IndexPath $IndexPath -IntegrityBytes $sidecar.Bytes -ContentHash $ContentHash
    }
    catch { return $false }
}

function Save-CacheVerifiedBackup {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$IndexPath
    )

    # Never replace a known-good backup with an unverified live snapshot (for example while
    # recovering from tampering). A partial backup pair is rejected by its MAC on recovery.
    try {
        $indexData = Read-CacheLeaf -Root $Root -Path $IndexPath
        $integrityData = Read-CacheLeaf -Root $Root -Path "$IndexPath.integrity"
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try { $contentHash = [BitConverter]::ToString($sha256.ComputeHash($indexData.Bytes)).Replace('-', '') }
        finally { $sha256.Dispose() }
        if (-not (Test-CacheIntegrityBytes -Root $Root -IndexPath $IndexPath -IntegrityBytes $integrityData.Bytes -ContentHash $contentHash)) {
            return
        }
    }
    catch { return }

    Write-CacheAtomicFile -Root $Root -RelativePath ((Split-Path -Path $IndexPath -Leaf) + '.bak') -Bytes $indexData.Bytes
    Write-CacheAtomicFile -Root $Root -RelativePath ((Split-Path -Path $IndexPath -Leaf) + '.integrity.bak') -Bytes $integrityData.Bytes
}

function Read-CacheVerifiedBackup {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$IndexPath
    )

    try {
        $backupPath = "$IndexPath.bak"
        $indexData = Read-CacheLeaf -Root $Root -Path $backupPath
        $integrityData = Read-CacheLeaf -Root $Root -Path "$IndexPath.integrity.bak"
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try { $contentHash = [BitConverter]::ToString($sha256.ComputeHash($indexData.Bytes)).Replace('-', '') }
        finally { $sha256.Dispose() }
        if (-not (Test-CacheIntegrityBytes -Root $Root -IndexPath $IndexPath -IntegrityBytes $integrityData.Bytes -ContentHash $contentHash)) {
            return $null
        }
        return [PSCustomObject]@{ Bytes = $indexData.Bytes; Text = $indexData.Text }
    }
    catch { return $null }
}

function Move-CacheFileToQuarantine {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$QuarantinePath
    )

    if (-not (Test-Path -LiteralPath $Path)) { return }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.PSIsContainer) {
        Write-LogMessage "Refusing to quarantine a cache directory as an index file: $Path" -Level Warning
        return
    }
    [System.IO.File]::Move($Path, $QuarantinePath)
}

function Move-CacheIndexToQuarantine {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$IndexPath
    )

    $token = New-CacheRandomToken
    try { Move-CacheFileToQuarantine -Path $IndexPath -QuarantinePath (Join-Path $Root "cache-index.quarantine-$token.json") }
    catch { Write-LogMessage "Failed to quarantine cache index: $($_.Exception.Message)" -Level Warning }
    try { Move-CacheFileToQuarantine -Path "$IndexPath.integrity" -QuarantinePath (Join-Path $Root "cache-index.integrity.quarantine-$token") }
    catch { Write-LogMessage "Failed to quarantine cache index integrity sidecar: $($_.Exception.Message)" -Level Warning }
}

function Get-CacheRecordedVersionHashes {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$IndexText
    )

    $hashes = @{}
    $versions = [System.Collections.ArrayList]::new()
    try {
        $jsonText = $IndexText.TrimStart([char]0xFEFF)
        $parsed = ConvertTo-CacheHashtable ($jsonText | ConvertFrom-Json)
        if (-not ($parsed.Entries -is [System.Collections.IDictionary])) {
            return [PSCustomObject]@{ Hashes = $hashes; Versions = @($versions) }
        }
        foreach ($packageKey in @($parsed.Entries.Keys)) {
            $packageId = [string]$packageKey
            $package = $parsed.Entries[$packageKey]
            if (-not ($package.Versions -is [System.Collections.IDictionary])) { continue }
            foreach ($versionKey in @($package.Versions.Keys)) {
                $versionName = [string]$versionKey
                $version = $package.Versions[$versionKey]
                $expectedHash = [string]$version.SHA256
                if ($expectedHash -notmatch '^[0-9A-Fa-f]{64}$') { continue }
                $null = $versions.Add([PSCustomObject]@{
                    PackageId = $packageId
                    Version = $versionName
                    InstallerPath = [string]$version.InstallerPath
                    SHA256 = $expectedHash.ToUpperInvariant()
                })
                try {
                    $null = Test-CachePathSegment -Value $packageId -Name 'PackageId'
                    $null = Test-CachePathSegment -Value $versionName -Name 'Version'
                    $hashes["$packageId/$versionName"] = $expectedHash.ToUpperInvariant()
                }
                catch { Write-Debug "Recorded cache version has an unsafe identity: $packageId/$versionName" }
            }
        }
    }
    catch { Write-Debug "Unable to read legacy cache hash candidates: $($_.Exception.Message)" }
    return [PSCustomObject]@{ Hashes = $hashes; Versions = @($versions) }
}

function Get-CacheCandidateHashMap {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$IndexText
    )

    return (Get-CacheRecordedVersionHashes -Root $Root -IndexText $IndexText).Hashes
}

function Restore-CacheIndexFromDisk {
    param(
        [Parameter(Mandatory)][string]$Root,
        [hashtable]$CandidateHashes = @{}
    )

    $entries = @{}
    $rootDirectory = Open-CacheDirectoryHandle -Path $Root -Root $Root -AllowRoot
    try {
        foreach ($packagePath in [System.IO.Directory]::EnumerateDirectories($rootDirectory.FinalPath)) {
            $packageId = Split-Path -Path $packagePath -Leaf
            $packageHandle = $null
            try {
                $null = Test-CachePathSegment -Value $packageId -Name 'PackageId'
                $packageDirectory = Open-CacheDirectoryHandle -Path $packagePath -Root $Root
                $packageHandle = $packageDirectory.Handle
                $versions = @{}
                foreach ($versionPath in [System.IO.Directory]::EnumerateDirectories($packageDirectory.FinalPath)) {
                    $versionName = Split-Path -Path $versionPath -Leaf
                    $versionHandle = $null
                    try {
                        $null = Test-CachePathSegment -Value $versionName -Name 'Version'
                        $versionDirectory = Open-CacheDirectoryHandle -Path $versionPath -Root $Root
                        $versionHandle = $versionDirectory.Handle
                        $versionKey = "$packageId/$versionName"
                        $expectedHash = if ($CandidateHashes.ContainsKey($versionKey)) { [string]$CandidateHashes[$versionKey] } else { '' }
                        foreach ($filePath in [System.IO.Directory]::EnumerateFiles($versionDirectory.FinalPath)) {
                            try {
                                $null = Test-CachePathSegment -Value (Split-Path -Path $filePath -Leaf) -Name 'Installer file'
                                $fingerprint = Get-CacheFileFingerprint -Root $Root -Path $filePath
                                $relativePath = (Join-Path (Join-Path $packageId $versionName) (Split-Path -Path $filePath -Leaf)) -replace '\\', '/'
                                if ($expectedHash -and
                                    -not $fingerprint.SHA256.Equals($expectedHash, [System.StringComparison]::OrdinalIgnoreCase)) {
                                    Write-Debug "Skipping cache file that does not match its recorded version hash: $filePath"
                                    continue
                                }
                                $versions[$versionName] = @{
                                    InstallerPath = $relativePath
                                    FileName = Split-Path -Path $filePath -Leaf
                                    SizeBytes = $fingerprint.Length
                                    SHA256 = $fingerprint.SHA256
                                    DownloadedAtUtc = [datetime]::SpecifyKind([System.IO.File]::GetLastWriteTimeUtc($filePath), [System.DateTimeKind]::Utc).ToString('o')
                                }
                                break # One cached installer per package/version directory.
                            }
                            catch { Write-Debug "Skipping unverifiable cache file '$filePath': $($_.Exception.Message)" }
                        }
                    }
                    catch { Write-Debug "Skipping unsafe cache version '$versionPath': $($_.Exception.Message)" }
                    finally { if ($versionHandle) { $versionHandle.Dispose() } }
                }
                if ($versions.Count -gt 0) {
                    $latest = @($versions.Keys | Sort-Object { try { [version]$_ } catch { [string]$_ } }) | Select-Object -Last 1
                    $entries[$packageId] = @{
                        PackageId = $packageId
                        LatestVersion = [string]$latest
                        Source = 'winget'
                        DownloadedAtUtc = [datetime]::UtcNow.ToString('o')
                        Versions = $versions
                    }
                }
            }
            catch { Write-Debug "Skipping unsafe cache package '$packagePath': $($_.Exception.Message)" }
            finally { if ($packageHandle) { $packageHandle.Dispose() } }
        }
    }
    finally { $rootDirectory.Handle.Dispose() }
    return [PSCustomObject]@{ Version = 1; Entries = $entries; UpdatedAtUtc = $null; QuarantinedVersions = @() }
}

function Read-CacheIndexSnapshot {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$IndexPath
    )

    $Root = Get-NormalizedCacheRoot -Root $Root
    $IndexPath = Get-NormalizedCacheRoot -Root $IndexPath
    $recorded = $null
    try {
        $indexExists = Test-Path -LiteralPath $IndexPath
        $integrityPath = "$IndexPath.integrity"
        $integrityExists = Test-Path -LiteralPath $integrityPath
        if (-not $indexExists) {
            if ($integrityExists) {
                throw 'Cache integrity sidecar exists without an index.'
            }
            $rebuilt = Restore-CacheIndexFromDisk -Root $Root
            if ($rebuilt.Entries.Count -gt 0 -or @($rebuilt.QuarantinedVersions).Count -gt 0) {
                Write-CacheIndexSnapshot -Root $Root -IndexPath $IndexPath -Index $rebuilt
            }
            return $rebuilt
        }

        # A legacy index without its MAC is only a hint. Rebuild exclusively from regular,
        # non-reparse files under PackageId/Version and authenticate that new snapshot. When a
        # version records a hash, only a file matching that version hash can be selected.
        if (-not $integrityExists) {
            $candidateHashes = @{}
            try {
                $legacyData = Read-CacheLeaf -Root $Root -Path $IndexPath
                $recorded = Get-CacheRecordedVersionHashes -Root $Root -IndexText $legacyData.Text
                $candidateHashes = $recorded.Hashes
            }
            catch { Write-Debug "Legacy cache index could not be read for hash candidates: $($_.Exception.Message)" }
            $rebuilt = Restore-CacheIndexFromDisk -Root $Root -CandidateHashes $candidateHashes
            Write-CacheIndexSnapshot -Root $Root -IndexPath $IndexPath -Index $rebuilt
            return $rebuilt
        }

        $indexData = Read-CacheLeaf -Root $Root -Path $IndexPath
        $recorded = Get-CacheRecordedVersionHashes -Root $Root -IndexText $indexData.Text
        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try { $contentHash = [BitConverter]::ToString($sha256.ComputeHash($indexData.Bytes)).Replace('-', '') }
        finally { $sha256.Dispose() }
        if (-not (Test-CacheIntegritySidecar -Root $Root -IndexPath $IndexPath -ContentHash $contentHash)) {
            throw 'Cache index integrity verification failed.'
        }
        if ([string]::IsNullOrWhiteSpace($indexData.Text)) { throw 'Cache index is empty.' }
        $parsed = $indexData.Text | ConvertFrom-Json
        if ([int]$parsed.Version -ne 1) { throw "Unsupported cache index version: $($parsed.Version)" }
        $entries = ConvertTo-CacheHashtable $parsed.Entries
        if (-not ($entries -is [System.Collections.IDictionary])) { throw 'Cache index Entries is not a table.' }
        $quarantined = if ($parsed.PSObject.Properties['QuarantinedVersions']) { @($parsed.QuarantinedVersions) } else { @() }
        return [PSCustomObject]@{
            Version = 1
            Entries = $entries
            UpdatedAtUtc = $parsed.UpdatedAtUtc
            QuarantinedVersions = $quarantined
        }
    }
    catch {
        Write-LogMessage "Failed to verify cache index; quarantining it: $($_.Exception.Message)" -Level Warning
        Move-CacheIndexToQuarantine -Root $Root -IndexPath $IndexPath

        # A truncated crash may leave no parseable records. Fall back to the last verified pair
        # for expected hashes, then independently re-read and hash every installer on disk.
        if (-not $recorded -or @($recorded.Versions).Count -eq 0) {
            $backup = Read-CacheVerifiedBackup -Root $Root -IndexPath $IndexPath
            if ($backup) { $recorded = Get-CacheRecordedVersionHashes -Root $Root -IndexText $backup.Text }
        }
        $candidateHashes = if ($recorded) { $recorded.Hashes } else { @{} }
        $rebuilt = Restore-CacheIndexFromDisk -Root $Root -CandidateHashes $candidateHashes
        $quarantined = [System.Collections.ArrayList]::new()
        if ($recorded) {
            foreach ($version in @($recorded.Versions)) {
                $verified = $false
                if ($rebuilt.Entries.ContainsKey($version.PackageId)) {
                    $package = $rebuilt.Entries[$version.PackageId]
                    $verified = $package.Versions -is [System.Collections.IDictionary] -and
                        $package.Versions.ContainsKey($version.Version)
                }
                if (-not $verified) {
                    $null = $quarantined.Add([PSCustomObject]@{
                        PackageId = $version.PackageId
                        Version = $version.Version
                        InstallerPath = $version.InstallerPath
                        SHA256 = $version.SHA256
                        Reason = 'Installer could not be verified against its recorded hash.'
                    })
                }
            }
        }
        $rebuilt.QuarantinedVersions = @($quarantined)
        Write-CacheIndexSnapshot -Root $Root -IndexPath $IndexPath -Index $rebuilt
        return $rebuilt
    }
}

function Write-CacheIndexSnapshot {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$IndexPath,
        [Parameter(Mandatory)]$Index
    )

    $Root = Get-NormalizedCacheRoot -Root $Root
    $IndexPath = Get-NormalizedCacheRoot -Root $IndexPath
    Save-CacheVerifiedBackup -Root $Root -IndexPath $IndexPath
    $Index.UpdatedAtUtc = [datetime]::UtcNow.ToString('o')
    $json = $Index | ConvertTo-Json -Depth 16
    $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($json)
    Write-CacheAtomicFile -Root $Root -RelativePath 'cache-index.json' -Bytes $bytes
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try { $contentHash = [BitConverter]::ToString($sha256.ComputeHash($bytes)).Replace('-', '') }
    finally { $sha256.Dispose() }
    $integrity = New-CacheIntegrityBlob -Root $Root -IndexPath $IndexPath -ContentHash $contentHash
    Write-CacheAtomicFile -Root $Root -RelativePath 'cache-index.json.integrity' -Bytes $integrity
}

<#
.SYNOPSIS
    Returns the authenticated cache index containing all cached package entries.
#>
function Get-CacheIndex {
    [CmdletBinding()]
    param()

    return Invoke-CacheIndexTransaction {
        param($CacheRoot, $IndexPath)
        Read-CacheIndexSnapshot -Root $CacheRoot -IndexPath $IndexPath
    }
}

<#
.SYNOPSIS
    Atomically merges and saves the cache index under a cross-process lock.
.PARAMETER Index
    The cache index object with entries to add or update.
#>
function Save-CacheIndex {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Index)

    try {
        $incoming = ConvertTo-CacheHashtable $Index
        if (-not ($incoming -is [System.Collections.IDictionary])) { throw 'Cache index must be an object.' }
        $null = Invoke-CacheIndexTransaction {
            param($CacheRoot, $IndexPath)
            $current = ConvertTo-CacheHashtable (Read-CacheIndexSnapshot -Root $CacheRoot -IndexPath $IndexPath)
            $quarantined = if ($current.Contains('QuarantinedVersions')) { @($current.QuarantinedVersions) } else { @() }
            if ($quarantined.Count -gt 0) {
                throw 'Cache index has quarantined versions; new saves are blocked until they are verified or removed.'
            }
            $merged = Merge-CacheIndexEntry -Current $current -Incoming $incoming
            if (-not ($merged.Entries -is [System.Collections.IDictionary])) { $merged.Entries = @{} }
            $merged.Version = 1
            $merged.QuarantinedVersions = @()
            Write-CacheIndexSnapshot -Root $CacheRoot -IndexPath $IndexPath -Index ([PSCustomObject]$merged)
        }
        Write-Debug "Cache index saved: $(Get-CacheIndexPath)"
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

    try {
        $fingerprint = Get-CacheFileFingerprint -Root (Get-PackageCacheRoot) -Path $InstallerPath
        $actualHash = $fingerprint.SHA256
    }
    catch {
        Write-LogMessage "Unable to verify cached installer path: $($_.Exception.Message)" -Level Warning
        return $false
    }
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
    $packageRelative = Join-Path $packageId $targetVersion
    $packageDir = Resolve-CacheChildPath -Root $cacheRoot -Child $packageRelative
    $directoryLock = $null
    if (-not $NoWait) {
        $directoryLock = Open-CacheDirectoryTree -Root $cacheRoot -Child $packageRelative
        $packageDir = $directoryLock.Path
    }

    try {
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
            $moduleRoot = Split-Path -Parent $PSScriptRoot
            $job = Start-Job -ScriptBlock {
                param($ModuleRoot, $AppName, $PackageId, $Source, $TargetVersion)
                foreach ($module in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','Infra/CacheManager.ps1')) {
                    . (Join-Path $ModuleRoot $module)
                }
                $app = [ApplicationInfo]::new($AppName, $PackageId)
                $app.Source = $Source
                $app.AvailableVersion = $TargetVersion
                return Save-PackageInstallerToCache -Application $app -Version $TargetVersion
            } -ArgumentList $moduleRoot, $Application.Name, $packageId, $Application.Source, $targetVersion
            if ($Script:State.ActiveJobs) { $Script:State.ActiveJobs[$job.Id] = $job }
            return $job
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

        $fingerprint = Get-CacheFileFingerprint -Root $cacheRoot -Path $downloadedFile.FullName
        $downloadedFileName = Split-Path -Path $fingerprint.Path -Leaf
        $relativePath = Join-Path (Join-Path $packageId $targetVersion) $downloadedFileName

        try {
            $null = Invoke-CacheIndexTransaction {
                param($CacheRoot, $IndexPath)
                $index = Read-CacheIndexSnapshot -Root $CacheRoot -IndexPath $IndexPath
                if (-not $index.Entries) { $index.Entries = @{} }
                if (-not $index.Entries.$packageId) {
                    $index.Entries.$packageId = [PSCustomObject]@{
                        PackageId = $packageId
                        LatestVersion = $targetVersion
                        Source = if ($Application.Source) { $Application.Source } else { 'winget' }
                        DownloadedAtUtc = [datetime]::UtcNow.ToString('o')
                        Versions = @{}
                    }
                }
                $index.Entries.$packageId.Versions.$targetVersion = [PSCustomObject]@{
                    InstallerPath = $relativePath -replace '\\', '/'
                    FileName = $downloadedFileName
                    SizeBytes = $fingerprint.Length
                    SHA256 = $fingerprint.SHA256
                    DownloadedAtUtc = [datetime]::UtcNow.ToString('o')
                }
                $index.Entries.$packageId.LatestVersion = $targetVersion
                $index.Entries.$packageId.Source = if ($Application.Source) { $Application.Source } else { 'winget' }
                Write-CacheIndexSnapshot -Root $CacheRoot -IndexPath $IndexPath -Index $index
            }
        }
        catch {
            Write-LogMessage "Failed to index cached installer: $($_.Exception.Message)" -Level Warning
            return $null
        }

        Write-LogMessage "Cached installer for $packageId v$targetVersion ($downloadedFileName)." -Level Success
        return $fingerprint.Path
    }
    finally {
        if ($directoryLock) {
            foreach ($handle in $directoryLock.Handles) { $handle.Dispose() }
        }
    }
}

function Remove-CacheDirectoryTreeSafe {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Path
    )

    $resolved = Resolve-CacheChildPath -Root $Root -Child $Path
    if (-not (Test-Path -LiteralPath $resolved)) { return }
    $directory = Open-CacheDirectoryHandle -Path $resolved -Root $Root -DeleteOnClose
    $deleteRequested = $false
    try {
        $childDirectories = @([System.IO.Directory]::GetDirectories($directory.FinalPath))
        $childFiles = @([System.IO.Directory]::GetFiles($directory.FinalPath))
        foreach ($child in $childDirectories) {
            $attributes = [System.IO.File]::GetAttributes($child)
            if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                # Open the link itself, validate that object, and delete only that link handle.
                $link = Open-CacheDirectoryHandle -Path $child -Root $Root -DeleteOnClose -AllowReparsePoint
                try { $null = Set-CacheHandleDeleteOnClose -Handle $link.Handle }
                finally { $link.Handle.Dispose() }
                if (-not (Wait-CachePathGone -Path $child)) { throw "Cache junction did not disappear after delete-on-close: $child" }
            }
            else {
                $null = Remove-CacheDirectoryTreeSafe -Root $Root -Path $child
            }
        }
        foreach ($file in $childFiles) {
            Remove-CacheFileThroughHandle -Root $Root -Path $file
        }
        # Child handles are closed; release retained enumerator wrappers before Windows evaluates
        # whether this exact directory is empty and marks it delete-on-close.
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
        $null = Set-CacheHandleDeleteOnClose -Handle $directory.Handle
        $deleteRequested = $true
    }
    finally { $directory.Handle.Dispose() }
    if ($deleteRequested -and -not (Wait-CachePathGone -Path $directory.FinalPath)) {
        throw "Cache directory did not disappear after delete-on-close: $($directory.FinalPath)"
    }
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

    $entryPackageId = $PackageId
    $entryVersion = $Version
    return Invoke-CacheIndexTransaction {
        param($CacheRoot, $IndexPath)
        $index = Read-CacheIndexSnapshot -Root $CacheRoot -IndexPath $IndexPath

        # Entries/Versions are normalized hashtables; edit and persist them in the same transaction.
        if (-not $index.Entries.ContainsKey($entryPackageId)) {
            Write-Debug "Cache entry not found for $entryPackageId."
            return $false
        }

        if ([string]::IsNullOrWhiteSpace($entryVersion)) {
            $null = Test-CachePathSegment -Value $entryPackageId -Name 'PackageId'
            $packagePath = Resolve-CacheChildPath -Root $CacheRoot -Child $entryPackageId
            Remove-CacheDirectoryTreeSafe -Root $CacheRoot -Path $packagePath
            [void]$index.Entries.Remove($entryPackageId)
            Write-LogMessage "Removed all cached versions for $entryPackageId." -Level Info
        }
        else {
            $packageEntry = $index.Entries[$entryPackageId]
            if (-not ($packageEntry.Versions -is [System.Collections.IDictionary]) -or -not $packageEntry.Versions.ContainsKey($entryVersion)) {
                return $false
            }
            $versionEntry = $packageEntry.Versions[$entryVersion]
            $installerPath = Resolve-CacheChildPath -Root $CacheRoot -Child $versionEntry.InstallerPath
            Remove-CacheFileThroughHandle -Root $CacheRoot -Path $installerPath
            $versionPath = Join-Path $entryPackageId $entryVersion
            $null = Remove-CacheDirectoryIfEmpty -Root $CacheRoot -Path $versionPath
            $null = Remove-CacheDirectoryIfEmpty -Root $CacheRoot -Path $entryPackageId
            [void]$packageEntry.Versions.Remove($entryVersion)
            if ($packageEntry.LatestVersion -eq $entryVersion) {
                $remaining = @($packageEntry.Versions.Keys | Sort-Object { try { [version]$_ } catch { $_ } })
                $packageEntry.LatestVersion = if ($remaining.Count -gt 0) { [string]$remaining[-1] } else { "" }
            }
            Write-LogMessage "Removed cached version $entryVersion for $entryPackageId." -Level Info
        }

        Write-CacheIndexSnapshot -Root $CacheRoot -IndexPath $IndexPath -Index $index
        return $true
    }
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
                    $totalSize += Get-CacheFileLength -Root $cacheRoot -Path $installerPath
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
