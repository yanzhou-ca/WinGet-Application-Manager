<#
.SYNOPSIS
    Proves the DispatcherTimer scoping behaviour that A-C1 depends on.
.DESCRIPTION
    A DispatcherTimer tick scriptblock does NOT see the enclosing function's locals once that
    function has returned (they resolve to $null), but it DOES see state carried on $this.Tag.
    Start-BulkOperation's completion tick was written the first way and so never ran; the fix
    re-hydrates the tick's locals from $this.Tag. This repro demonstrates both halves.

    Run: powershell.exe -STA -NoProfile -File scripts/repro/bulk-timer-context.ps1
    Expected: "closure local saw: <null/empty>" and "tag value saw: 42".
#>
Add-Type -AssemblyName WindowsBase, PresentationFramework
$script:closureResult = 'UNSET'
$script:tagResult = 'UNSET'

function Start-Demo {
    $enclosingLocal = 42   # analogous to $asyncResult/$runspaceInfo in Start-BulkOperation

    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(50)
    $timer.Tag = [PSCustomObject]@{ Value = $enclosingLocal }
    $timer.Add_Tick({
        # Reads the enclosing local directly (the A-C1 bug): $null after Start-Demo returned.
        $script:closureResult = "$enclosingLocal"
        # Reads via $this.Tag (the fix): the value survives.
        $ctx = $this.Tag
        $script:tagResult = "$($ctx.Value)"
        $this.Stop()
        [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown()
    })
    $timer.Start()
}

Start-Demo
[System.Windows.Threading.Dispatcher]::Run()

Write-Host "closure local saw: '$script:closureResult' (expected empty -> demonstrates A-C1 bug)"
Write-Host "tag value saw:     '$script:tagResult' (expected 42 -> demonstrates the fix)"
if ($script:closureResult -eq '' -and $script:tagResult -eq '42') {
    Write-Host "RESULT: PASS (closure loses context, .Tag preserves it)"
    exit 0
}
Write-Host "RESULT: UNEXPECTED"
exit 1
