# Handle Leak Investigation — WinGet Application Manager

**Date:** 2026-08-04  
**Evidence:** Handle count rose from 892 → 1,047 over ~2 h idle (slope ≈ 86 handles/hour). GDI/USER objects flat. App did not exit early.

---

## Findings Summary

| Finding | Severity | File / Lines | Idle Impact | Notes |
|---------|----------|-------------|-------------|-------|
| **DispatcherTimer `.Dispose()` calls** | 🔴 High (now fixed) | `BackgroundRefresh.ps1`, `Search.ps1`, `CacheDialog.ps1`, `ExportDialog.ps1`, `ToolsWindow.ps1`, `DetailsDialog.ps1`, `BulkOperations.ps1` | Startup | Original finding recommended calling `.Dispose()` on `DispatcherTimer` objects after `.Stop()`. **This is invalid on .NET Framework 4.5+** — `System.Windows.Threading.DispatcherTimer` derives from `DispatcherObject`, not `IDisposable`. The `.Dispose()` method was only added in .NET 5+. Calling it throws `MethodInvocationException` at runtime (the `BackgroundRefresh` background tick was throwing this on every startup). The 11 sites have been reverted; `.Stop()` alone is sufficient — it removes the timer from the dispatcher's queue and releases the kernel handle. The timer variable goes out of scope when the outer function returns and GC collects the event registration. |
| **PerformanceCounters never disposed** | 🟡 Medium | `Monitoring.ps1:278–294` | One-time, not continuous | `ResourceMonitor` constructor creates `System.Diagnostics.PerformanceCounter` objects. `StopSampling()` disposes the `System.Threading.Timer` but **never disposes the counters**. If monitoring is started/stopped repeatedly, counters accumulate. |
| **Timer replacement without disposal** | 🟢 Low (now fixed) | `Monitoring.ps1:296–309` | One-time, not continuous | `StartSampling()` now calls `$this.StopSampling()` first, preventing the orphaned-timer scenario. |
| **DispatcherTimers stopped but not disposed** | ℹ️ N/A | Multiple handlers | None | Originally listed as a 🟡 Medium handle-leak risk. After correction: `.Stop()` releases the dispatcher queue entry; GC reclaims the rest. No explicit dispose exists or is needed on .NET Framework. |
| **Log mutexes** | 🟢 Clean | `Utilities.ps1:71–254` | None | `Write-LogMessage` creates and correctly disposes a `Mutex` per call. No leak. |
| **State-save timer** | 🟢 Clean | `StateStore.ps1:106–140` | None | `$Script:StateSaveTimer` is a single reused `DispatcherTimer`. Correctly stopped on shutdown in `Bootstrap.ps1:76–78`. |
| **Background jobs / runspaces** | 🟢 Clean | `BackgroundRefresh.ps1`, `Search.ps1`, `BulkOperations.ps1` | None | Jobs are `Remove-Job -Force`'d; runspaces are `.Dispose()`'d; timers are `.Stop()`'d. Per-operation cleanup looks correct. |
| **Auto-save / cache-monitor timers** | 🟢 Not active | `IncrementalState.ps1`, `CacheOptimizer.ps1` | None | `StartAutoSave` and `Start-CacheMonitor` are defined but **not called during normal GUI startup**, so they cannot explain the idle leak. |

---

## Correlation with Idle Growth (~86 handles/hour)

**No smoking gun was found** for a continuous ~86 handles/hour leak during pure idle. The codebase does **not** contain:
- A periodic auto-refresh timer
- A file-system watcher
- A recurring background job or runspace pool
- A polling loop (`while ($true)`) running on the UI thread

The growth pattern (linear, steady, only kernel handles) suggests one of two things:

1. **WPF / .NET Framework internal behavior** — The WPF dispatcher and PowerShell's event-loop integration can create/retain kernel handles (events, wait handles, timer queue entries) as part of normal operation. Under some conditions these can accumulate if event registrations or timer callbacks are not fully released.

2. **An orphaned timer/event registration from a one-shot operation** — The startup background refresh (`Start-ApplicationDatabaseBackgroundRefresh`) or an early UI update may have left behind a timer or event subscription that continues to tick or hold references, creating new handles indirectly.

Because GDI and USER objects stayed perfectly flat (25 and 42–43 respectively), the leak is **strictly in kernel object space** — most likely Event, Semaphore, or Thread handles rather than Window/GDI handles.

---

## Recommended Fixes (in priority order)

### 1. ~~Dispose `reEnableTimer` in DetailsDialog.ps1~~ — INVALID, reverted
The original recommendation called `$reEnableTimer.Dispose()` after `.Stop()`. **`.Dispose()` does not exist on `System.Windows.Threading.DispatcherTimer` in .NET Framework 4.5+.** Calling it throws `MethodInvocationException`. The recommended "fix" was itself the bug. The 11 `.Dispose()` calls added across the codebase have been reverted to `.Stop()` only. See top-of-doc finding for details.

### 2. Dispose PerformanceCounters in ResourceMonitor
**File:** `modules/Core/Monitoring.ps1`  
**Lines:** 311–316

```powershell
[void]StopSampling() {
    if ($this.SamplingTimer) {
        $this.SamplingTimer.Dispose()
        $this.SamplingTimer = $null
    }
    # Dispose performance counters to release registry/event handles
    foreach ($counter in $this.Counters) {
        if ($counter) { $counter.Dispose() }
    }
    $this.Counters = @()
}
```

Also guard against duplicate timer creation in `StartSampling()`:

```powershell
[void]StartSampling([int]$intervalSeconds = 1) {
    $this.StopSampling()   # <-- add this to prevent orphaned timer
    $this.SamplingTimer = [System.Threading.Timer]::new(...)
}
```

### 3. ~~Dispose all DispatcherTimers after stopping~~ — INVALID, reverted
The original recommendation was based on the same false premise as Fix #1. No action required: `.Stop()` is sufficient on .NET Framework; the `DispatcherTimer` does not implement `IDisposable` until .NET 5+. The 11 affected sites (listed in the top-of-doc finding) have been reverted to `.Stop()` only.

---

## Next Step

**Run a handle-type snapshot comparison** to identify which kernel handle type is growing:

1. Install Sysinternals `handle.exe` (or use Process Explorer → Find Handles).
2. Take a baseline snapshot after app startup + 5 min idle.
3. Wait another 30–60 min idle.
4. Take a second snapshot.
5. Diff the two snapshots, grouped by handle type (Event, Semaphore, Thread, Mutex, File, Key/Registry, etc.).

This will immediately narrow the search to the specific object category and likely point directly at the offending code path (timer events, registry keys, thread pools, etc.).
