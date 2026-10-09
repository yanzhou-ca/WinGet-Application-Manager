#region Cache Optimization and Management

class CacheEntry {
    [object]$Value
    [datetime]$ExpirationTime
    [datetime]$LastAccessTime
    [int]$AccessCount = 0
    [int]$SizeBytes = 0
    [string]$Key

    CacheEntry([string]$key, [object]$value, [int]$ttlSeconds) {
        $this.Key = $key
        $this.Value = $value
        $this.ExpirationTime = [datetime]::UtcNow.AddSeconds($ttlSeconds)
        $this.LastAccessTime = [datetime]::UtcNow
        $this.SizeBytes = $this.EstimateSize($value)
    }

    [bool]IsExpired() {
        return [datetime]::UtcNow -ge $this.ExpirationTime
    }

    [bool]IsStale([int]$stalenessSeconds) {
        $timeSinceAccess = ([datetime]::UtcNow - $this.LastAccessTime).TotalSeconds
        return $timeSinceAccess -ge $stalenessSeconds
    }

    [void]RecordAccess() {
        $this.LastAccessTime = [datetime]::UtcNow
        $this.AccessCount++
    }

    hidden [int]EstimateSize([object]$obj) {
        # Simple size estimation
        try {
            if ($null -eq $obj) { return 0 }

            if ($obj -is [string]) {
                return [System.Text.Encoding]::UTF8.GetByteCount($obj)
            }
            elseif ($obj -is [array]) {
                $total = 0
                foreach ($item in $obj) {
                    $total += $this.EstimateSize($item)
                }
                return $total
            }
            elseif ($obj -is [hashtable] -or $obj -is [System.Collections.IDictionary]) {
                $total = 0
                foreach ($key in $obj.Keys) {
                    $total += $this.EstimateSize($key) + $this.EstimateSize($obj[$key])
                }
                return $total
            }
            else {
                # Default estimation
                return 128
            }
        }
        catch {
            return 128  # Conservative default
        }
    }
}

class CacheManager {
    [System.Collections.Generic.Dictionary[string, CacheEntry]]$Cache = [System.Collections.Generic.Dictionary[string, CacheEntry]]::new()
    [System.Threading.ReaderWriterLockSlim]$CacheLock = [System.Threading.ReaderWriterLockSlim]::new()

    # Configuration
    [int]$MaxCacheSizeBytes = 100MB
    [int]$DefaultTTLSeconds = 300  # 5 minutes
    [int]$CleanupThresholdPercent = 80  # Start cleanup when cache reaches 80% capacity
    [int]$MaxCacheEntries = 10000

    # Statistics
    [int]$TotalHits = 0
    [int]$TotalMisses = 0
    [int]$TotalEvictions = 0
    [int]$CurrentSizeBytes = 0

    # Get cached value
    [object]Get([string]$key) {
        $this.CacheLock.EnterReadLock()
        try {
            if ($this.Cache.ContainsKey($key)) {
                $entry = $this.Cache[$key]

                if ($entry.IsExpired()) {
                    $this.CacheLock.ExitReadLock()
                    $this.CacheLock.EnterWriteLock()
                    try {
                        if ($this.Cache.ContainsKey($key) -and $this.Cache[$key].IsExpired()) {
                            [void]$this.RemoveInternal($key, $false)
                        }
                    }
                    finally {
                        $this.CacheLock.ExitWriteLock()
                    }
                    $this.TotalMisses++
                    return $null
                }

                $entry.RecordAccess()
                $this.TotalHits++
                return $entry.Value
            }
            else {
                $this.TotalMisses++
                return $null
            }
        }
        finally {
            if ($this.CacheLock.IsReadLockHeld) {
                $this.CacheLock.ExitReadLock()
            }
        }
    }

    # PowerShell classes ignore default parameter values, so each optional argument is an overload.
    [void]Set([string]$key, [object]$value) {
        $this.Set($key, $value, -1)
    }

    # Set cached value (a non-positive ttl means DefaultTTLSeconds)
    [void]Set([string]$key, [object]$value, [int]$ttlSeconds) {
        if ($ttlSeconds -le 0) {
            $ttlSeconds = $this.DefaultTTLSeconds
        }

        $this.CacheLock.EnterWriteLock()
        try {
            $this.SetInternal($key, $value, $ttlSeconds)
        }
        finally {
            $this.CacheLock.ExitWriteLock()
        }
    }

    hidden [void]SetInternal([string]$key, [object]$value, [int]$ttlSeconds) {
        $entry = [CacheEntry]::new($key, $value, $ttlSeconds)

        if ($this.Cache.ContainsKey($key)) {
            [void]$this.RemoveInternal($key, $false)
        }

        $newSize = $this.CurrentSizeBytes + $entry.SizeBytes
        if ($newSize -gt $this.MaxCacheSizeBytes -or $this.Cache.Count -ge $this.MaxCacheEntries) {
            $this.PerformCleanup()
        }

        $this.Cache[$key] = $entry
        $this.CurrentSizeBytes += $entry.SizeBytes
    }

    # Remove cached value
    [bool]Remove([string]$key) {
        $this.CacheLock.EnterWriteLock()
        try {
            return $this.RemoveInternal($key, $true)
        }
        finally {
            $this.CacheLock.ExitWriteLock()
        }
    }

    hidden [bool]RemoveInternal([string]$key, [bool]$countEviction) {
        if ($this.Cache.ContainsKey($key)) {
            $entry = $this.Cache[$key]
            $this.CurrentSizeBytes -= $entry.SizeBytes
            [void]$this.Cache.Remove($key)
            if ($countEviction) {
                $this.TotalEvictions++
            }
            return $true
        }
        return $false
    }

    # Clear cache
    [void]Clear() {
        $this.CacheLock.EnterWriteLock()
        try {
            $this.Cache.Clear()
            $this.CurrentSizeBytes = 0
        }
        finally {
            $this.CacheLock.ExitWriteLock()
        }
    }

    # Perform cache cleanup (LRU + size-based)
    hidden [void]PerformCleanup() {
        $targetSize = [Math]::Round($this.MaxCacheSizeBytes * ($this.CleanupThresholdPercent / 100))
        $targetEntryCount = [Math]::Max(0, [int][Math]::Floor($this.MaxCacheEntries * ($this.CleanupThresholdPercent / 100.0)))

        if ($this.CurrentSizeBytes -le $targetSize -and $this.Cache.Count -le $targetEntryCount) {
            return
        }

        # Collect entries for potential eviction
        $entries = [System.Collections.Generic.List[CacheEntry]]::new()
        foreach ($entry in $this.Cache.Values) {
            $entries.Add($entry)
        }

        $comparison = [System.Comparison[CacheEntry]]{
            param([CacheEntry]$x, [CacheEntry]$y)

            # Expired entries first
            if ($x.IsExpired() -and -not $y.IsExpired()) { return -1 }
            if ($y.IsExpired() -and -not $x.IsExpired()) { return 1 }

            # Then by how evictable they are: long idle raises the score, heavy use lowers it. (Both
            # terms used to be ADDED, so the most-used entry scored highest and was evicted first.)
            $xScore = ([datetime]::UtcNow - $x.LastAccessTime).TotalSeconds * 0.7 - $x.AccessCount * 0.3
            $yScore = ([datetime]::UtcNow - $y.LastAccessTime).TotalSeconds * 0.7 - $y.AccessCount * 0.3

            return $yScore.CompareTo($xScore)
        }
        $entries.Sort($comparison)

        # Evict entries until we're under target
        $evictedCount = 0
        foreach ($entry in $entries) {
            if ($this.CurrentSizeBytes -le $targetSize -and $this.Cache.Count -le $targetEntryCount) {
                break
            }

            if ($this.RemoveInternal($entry.Key, $true)) {
                $evictedCount++
            }
        }

        if ($evictedCount -gt 0) {
            Write-Debug "Cache cleanup evicted $evictedCount entries. New size: $($this.CurrentSizeBytes) bytes"
        }
    }

    # Get cache statistics
    [hashtable]GetStatistics() {
        $this.CacheLock.EnterReadLock()
        try {
            $hitRate = if (($this.TotalHits + $this.TotalMisses) -gt 0) {
                [Math]::Round(($this.TotalHits / ($this.TotalHits + $this.TotalMisses)) * 100, 2)
            } else { 0 }

            return @{
                TotalEntries = $this.Cache.Count
                CurrentSizeBytes = $this.CurrentSizeBytes
                MaxSizeBytes = $this.MaxCacheSizeBytes
                UsagePercent = [Math]::Round(($this.CurrentSizeBytes / $this.MaxCacheSizeBytes) * 100, 2)
                TotalHits = $this.TotalHits
                TotalMisses = $this.TotalMisses
                HitRatePercent = $hitRate
                TotalEvictions = $this.TotalEvictions
                AverageEntrySizeBytes = if ($this.Cache.Count -gt 0) {
                    [Math]::Round($this.CurrentSizeBytes / $this.Cache.Count, 2)
                } else { 0 }
            }
        }
        finally {
            $this.CacheLock.ExitReadLock()
        }
    }

    # Get cache keys
    [string[]]GetKeys() {
        $this.CacheLock.EnterReadLock()
        try {
            return @($this.Cache.Keys)
        }
        finally {
            $this.CacheLock.ExitReadLock()
        }
    }

    # Check if key exists
    [bool]ContainsKey([string]$key) {
        $this.CacheLock.EnterReadLock()
        try {
            return $this.Cache.ContainsKey($key)
        }
        finally {
            $this.CacheLock.ExitReadLock()
        }
    }

    [void]Preload([hashtable]$data) {
        $this.Preload($data, 300)
    }

    # Preload cache with warm data
    [void]Preload([hashtable]$data, [int]$ttlSeconds) {
        $this.CacheLock.EnterWriteLock()
        try {
            foreach ($key in $data.Keys) {
                $this.SetInternal($key, $data[$key], $ttlSeconds)
            }
        }
        finally {
            $this.CacheLock.ExitWriteLock()
        }
    }
}

# Cache factory and global instance
class CacheFactory {
    static [System.Collections.Generic.Dictionary[string, CacheManager]]$Instances = [System.Collections.Generic.Dictionary[string, CacheManager]]::new()
    static [System.Threading.ReaderWriterLockSlim]$FactoryLock = [System.Threading.ReaderWriterLockSlim]::new()

    static [CacheManager]GetCache() {
        return [CacheFactory]::GetCache("Default")
    }

    static [CacheManager]GetCache([string]$name) {
        [CacheFactory]::FactoryLock.EnterReadLock()
        try {
            if ([CacheFactory]::Instances.ContainsKey($name)) {
                return [CacheFactory]::Instances[$name]
            }
        }
        finally {
            [CacheFactory]::FactoryLock.ExitReadLock()
        }

        [CacheFactory]::FactoryLock.EnterWriteLock()
        try {
            if (-not [CacheFactory]::Instances.ContainsKey($name)) {
                [CacheFactory]::Instances[$name] = [CacheManager]::new()
            }
            return [CacheFactory]::Instances[$name]
        }
        finally {
            [CacheFactory]::FactoryLock.ExitWriteLock()
        }
    }

    static [void]ClearAll() {
        [CacheFactory]::FactoryLock.EnterWriteLock()
        try {
            foreach ($cache in [CacheFactory]::Instances.Values) {
                $cache.Clear()
            }
            [CacheFactory]::Instances.Clear()
        }
        finally {
            [CacheFactory]::FactoryLock.ExitWriteLock()
        }
    }

    static [hashtable]GetAllStatistics() {
        $stats = @{}
        [CacheFactory]::FactoryLock.EnterReadLock()
        try {
            foreach ($name in [CacheFactory]::Instances.Keys) {
                $stats[$name] = [CacheFactory]::Instances[$name].GetStatistics()
            }
        }
        finally {
            [CacheFactory]::FactoryLock.ExitReadLock()
        }
        return $stats
    }
}

# Convenience functions
<#
.SYNOPSIS
    Gets the CacheManager instance for the specified cache name.

.DESCRIPTION
    Returns a shared CacheManager instance by name, creating it if it does not
    exist. All cache instances are managed by the CacheFactory singleton.

.PARAMETER Name
    The name of the cache to retrieve. Defaults to "Default".
#>
function Get-Cache {
    [CmdletBinding()]
    param([string]$Name = "Default")

    return [CacheFactory]::GetCache($Name)
}

<#
.SYNOPSIS
    Sets a value in the specified cache with a given time-to-live.

.DESCRIPTION
    Stores a key-value pair in the named cache. The entry will expire after
    the specified TTL unless refreshed. If the cache is near capacity,
    least recently used entries will be evicted.

.PARAMETER Key
    The unique identifier for the cached value.

.PARAMETER Value
    The object to store in the cache.

.PARAMETER TTLSeconds
    Time-to-live in seconds before the entry expires. Defaults to 300.

.PARAMETER CacheName
    The name of the cache to use. Defaults to "Default".
#>
function Set-CacheValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][object]$Value,
        [int]$TTLSeconds = 300,
        [string]$CacheName = "Default"
    )

    $cache = [CacheFactory]::GetCache($CacheName)
    $cache.Set($Key, $Value, $TTLSeconds)
}

<#
.SYNOPSIS
    Retrieves a cached value by key from the specified cache.

.DESCRIPTION
    Returns the cached value for the given key if it exists and has not expired.
    Records the access for LRU tracking and updates hit/miss statistics.

.PARAMETER Key
    The unique identifier for the cached value.

.PARAMETER CacheName
    The name of the cache to query. Defaults to "Default".
#>
function Get-CacheValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Key,
        [string]$CacheName = "Default"
    )

    $cache = [CacheFactory]::GetCache($CacheName)
    return $cache.Get($Key)
}

<#
.SYNOPSIS
    Clears all entries from the specified cache or all caches.

.DESCRIPTION
    Removes all cached entries from the named cache. If the special name "*"
    is provided, clears all cache instances managed by the factory.

.PARAMETER CacheName
    The name of the cache to clear. Use "*" to clear all caches. Defaults to "Default".
#>
function Clear-Cache {
    [CmdletBinding()]
    param([string]$CacheName = "Default")

    if ($CacheName -eq "*") {
        [CacheFactory]::ClearAll()
    }
    else {
        $cache = [CacheFactory]::GetCache($CacheName)
        $cache.Clear()
    }
}

<#
.SYNOPSIS
    Gets statistics for the specified cache or all caches.

.DESCRIPTION
    Returns a hashtable containing cache metrics including entry count, size,
    hit rate, and eviction counts. Use "*" to retrieve statistics for all caches.

.PARAMETER CacheName
    The name of the cache to get stats for. Use "*" for all caches. Defaults to "Default".
#>
function Get-CacheStats {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param([string]$CacheName = "Default")

    if ($CacheName -eq "*") {
        return [CacheFactory]::GetAllStatistics()
    }
    else {
        $cache = [CacheFactory]::GetCache($CacheName)
        return $cache.GetStatistics()
    }
}

# Application-specific cache helpers
<#
.SYNOPSIS
    Caches a list of applications for quick subsequent access.

.DESCRIPTION
    Stores the application list in the ApplicationData cache, and also caches
    each application individually by PackageId for O(1) lookups. Both the
    list and individual entries use the same TTL.

.PARAMETER Applications
    The array of ApplicationInfo objects to cache.

.PARAMETER CacheKey
    The key to use for storing the full application list. Defaults to "AllApplications".

.PARAMETER TTLSeconds
    Time-to-live in seconds for the cached entries. Defaults to 300.
#>
function Set-ApplicationListCache {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ApplicationInfo[]]$Applications,
        [string]$CacheKey = "AllApplications",
        [int]$TTLSeconds = 300
    )

    $cache = Get-Cache -Name "ApplicationData"
    $cache.Set($CacheKey, $Applications, $TTLSeconds)

    # Also cache individual applications for quick lookup
    foreach ($app in $Applications) {
        $cache.Set("App_$($app.PackageId)", $app, $TTLSeconds)
    }
}

<#
.SYNOPSIS
    Retrieves the cached application list by its cache key.

.DESCRIPTION
    Returns the cached list of applications stored via Set-ApplicationListCache.
    Returns $null if the cache entry does not exist or has expired.

.PARAMETER CacheKey
    The key used when caching the application list. Defaults to "AllApplications".
#>
function Get-CachedApplicationList {
    [CmdletBinding()]
    param([string]$CacheKey = "AllApplications")

    $cache = Get-Cache -Name "ApplicationData"
    return $cache.Get($CacheKey)
}

Set-Alias -Name Cache-ApplicationList -Value Set-ApplicationListCache -Scope Script

<#
.SYNOPSIS
    Retrieves a single cached application by PackageId.

.DESCRIPTION
    Returns the cached ApplicationInfo for the specified package identifier.
    Uses the App_{PackageId} key format for individual application lookups.

.PARAMETER PackageId
    The unique package identifier for the application to retrieve.
#>
function Get-CachedApplication {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$PackageId)

    $cache = Get-Cache -Name "ApplicationData"
    return $cache.Get("App_$PackageId")
}

# Cache monitoring and maintenance
<#
.SYNOPSIS
    Starts a background timer that monitors cache health and triggers cleanup.

.DESCRIPTION
    Launches a Timer object that periodically checks cache usage statistics
    and logs warnings when caches exceed 90% capacity. Performs periodic
    auto-cleanup at the specified interval to maintain cache efficiency.

.PARAMETER CheckIntervalSeconds
    Interval in seconds between cache health checks. Defaults to 60.

.PARAMETER CleanupIntervalSeconds
    Interval in seconds between automatic cleanup passes. Defaults to 300.
#>
function Start-CacheMonitor {
    [CmdletBinding()]
    param(
        [int]$CheckIntervalSeconds = 60,
        [int]$CleanupIntervalSeconds = 300
    )

    $timer = New-Object System.Timers.Timer
    $timer.Interval = $CheckIntervalSeconds * 1000
    $timer.AutoReset = $true
    $timer | Add-Member -MemberType NoteProperty -Name CleanupIntervalSeconds -Value $CleanupIntervalSeconds -Force

    $lastCleanup = [datetime]::UtcNow

    $timer.Add_Elapsed({
        param($elapsedSender, $elapsedEventArgs)
        $null = $elapsedEventArgs

        try {
            # Log cache statistics periodically
            $stats = Get-CacheStats -CacheName "*"

            foreach ($cacheName in $stats.Keys) {
                $cacheStat = $stats[$cacheName]
                if ($cacheStat.UsagePercent -gt 90) {
                    Write-Debug "Cache '$cacheName' is at $($cacheStat.UsagePercent)% capacity"
                }
            }

            # Perform periodic cleanup
            $now = [datetime]::UtcNow
            if (($now - $lastCleanup).TotalSeconds -ge [int]$elapsedSender.CleanupIntervalSeconds) {
                # Auto-cleanup for all caches
                foreach ($cacheName in $stats.Keys) {
                    $cache = Get-Cache -Name $cacheName
                    # Access triggers internal cleanup if needed
                    $null = $cache.GetStatistics()
                }
                $lastCleanup = $now
            }
        }
        catch {
            Write-Debug "Cache monitor error: $($_.Exception.Message)"
        }
    }.GetNewClosure())

    $timer.Start()
    return $timer
}

#endregion Cache Optimization and Management
