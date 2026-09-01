# WinGet Application Manager — Resource Leak Verdict

**Monitoring run:** 2026-08-04 18:31–20:30 (120 min, 60 s interval)  
**App exited early:** No  
**Warm-up discarded:** First 2 samples  
**Analysis samples:** 118 (≈ 1.95 h after warm-up)

---

## Per-Metric Summary

| Metric          | First  | Last   | Min    | Max    | Delta  | Slope / hour | Verdict        |
|-----------------|--------|--------|--------|--------|--------|--------------|----------------|
| WorkingSetMB    | 372.2  | 363.5  | 362.7  | 372.7  | –8.7   | –1.03 MB     | Flat / noisy   |
| PrivateMemoryMB | 232.3  | 232.9  | 232.2  | 232.9  | +0.6   | +0.29 MB     | Flat / noisy   |
| HandleCount     | 892    | 1047   | 882    | 1047   | +155   | **+86.4**    | **↑ Leak**     |
| GdiObjects      | 25     | 25     | 25     | 25     | 0      | 0.0            | Stable         |
| UserObjects     | 43     | 42     | 42     | 44     | –1     | –0.25          | Stable         |
| ThreadCount     | 40     | 38     | 35     | 40     | –2     | –0.36          | Stable         |

**Thresholds applied:**
- WorkingSet / PrivateMemory growth > 50 MB/h → leak
- HandleCount growth > 50/h → leak
- GDI / USER objects any upward trend → leak

---

## Overall Verdict

**🔴 Leak suspected — HandleCount**

Handle count rose from 892 to 1,047 over the monitoring window, with a linear slope of roughly **86 handles/hour**. All other metrics remained flat or declined slightly, and the app remained running for the full 2-hour window. No GDI or USER object growth was observed.

---

## Suppressed UI Exceptions

Searched the 5 newest log files in `%TEMP%\WinGetAppManager\`.  
**Result:** None found.

---

## Recommended Next Step

Run a handle-type snapshot comparison (e.g., `!handle` in WinDbg or Process Explorer → Find Handles) at baseline and again after an extended idle soak to identify which handle type (Event, Semaphore, Thread, File, Registry, etc.) is being left open.
