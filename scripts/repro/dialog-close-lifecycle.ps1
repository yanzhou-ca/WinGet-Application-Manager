<#
.SYNOPSIS
    Proves the scope mechanism behind the A-C3 dialog-close crash and its fix.
.DESCRIPTION
    The dialogs create their background job + poll timer inside an inner event-handler scriptblock
    (Add_Loaded / a $startX block invoked with &). Assignments there land in that scriptblock's own
    scope, so the dialog function's outer locals stay $null. Add_Closed (which runs while ShowDialog
    is still blocking, so it CAN see the function's variables) therefore reads $null and never stops
    the timer -- the orphaned tick then fires after the window closes and crashes the app when it
    touches disposed controls. The fix stores job/timer on $window.Tag (a shared object that any
    scope can mutate), so Add_Closed can stop them.

    Run: powershell.exe -STA -NoProfile -File scripts/repro/dialog-close-lifecycle.ps1
    Expected: broken pattern cannot see the timer (bug); Tag pattern can (fix).
#>
Add-Type -AssemblyName WindowsBase, PresentationFramework

function Test-BrokenPattern {
    # Mirrors the pre-fix dialogs: outer locals assigned inside an inner scriptblock.
    $refreshTimer = $null
    $startLoad = {
        # This creates a NEW local in the scriptblock scope; the outer $refreshTimer is untouched.
        $refreshTimer = New-Object System.Windows.Threading.DispatcherTimer
        $refreshTimer.Interval = [TimeSpan]::FromMilliseconds(50)
    }
    & $startLoad
    # Add_Closed analogue: can the outer scope see (and thus stop) the timer?
    return ($null -ne $refreshTimer)
}

function Test-FixedPattern {
    # Mirrors the fix: job/timer live on a shared $window.Tag object.
    $window = [PSCustomObject]@{ Tag = [PSCustomObject]@{ Timer = $null } }
    $startLoad = {
        $window.Tag.Timer = New-Object System.Windows.Threading.DispatcherTimer
        $window.Tag.Timer.Interval = [TimeSpan]::FromMilliseconds(50)
    }
    & $startLoad
    return ($null -ne $window.Tag.Timer)
}

$brokenSees = Test-BrokenPattern
$fixedSees  = Test-FixedPattern
Write-Host "broken pattern -> Add_Closed can see timer: $brokenSees (expected False -> demonstrates A-C3)"
Write-Host "Tag pattern    -> Add_Closed can see timer: $fixedSees (expected True -> demonstrates fix)"
if (-not $brokenSees -and $fixedSees) {
    Write-Host "RESULT: PASS (inner-scope assignment is lost; window.Tag is visible to cleanup)"
    exit 0
}
Write-Host "RESULT: UNEXPECTED"
exit 1
