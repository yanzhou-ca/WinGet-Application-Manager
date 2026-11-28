<#
.SYNOPSIS
    Monitors the WinGet Application Manager GUI process for resource leaks.
.DESCRIPTION
    Launches the app (if not already running), samples memory, handle, GDI and
    USER object counts at a fixed interval for a fixed duration, writes a CSV,
    then closes only the app instance it started and writes a JSON summary.
.PARAMETER DurationMinutes
    Total monitoring duration. Default 120.
.PARAMETER IntervalSeconds
    Sampling interval. Default 60.
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 1440)][int]$DurationMinutes = 120,
    [ValidateRange(1, 3600)][int]$IntervalSeconds = 60
)

function Get-AppProcess {
    Get-Process -Name @('pwsh', 'powershell') -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowTitle -like '*WinGet Application Manager*' } |
        Select-Object -First 1
}

function Stop-AppProcessInstance {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Diagnostics.Process]$Process)

    try {
        if ($Process.HasExited) { return }
        $null = $Process.CloseMainWindow()
        if ($Process.WaitForExit(3000)) { return }
    }
    catch {
        Write-Debug "Graceful close failed for PID $($Process.Id): $($_.Exception.Message)"
    }
    try { Stop-Process -Id $Process.Id -Force -ErrorAction Stop }
    catch { Write-Debug "Force stop failed for PID $($Process.Id): $($_.Exception.Message)" }
}

function Invoke-AppResourceMonitor {
    [CmdletBinding()]
    param(
        [ValidateRange(1, 1440)][int]$DurationMinutes = 120,
        [ValidateRange(1, 3600)][int]$IntervalSeconds = 60
    )

    $workspace = Split-Path -Parent $PSScriptRoot
    $outDir = $PSScriptRoot
    $csvPath = Join-Path $outDir 'resource-monitor.csv'
    $summaryPath = Join-Path $outDir 'resource-monitor-summary.json'
    $startedByUs = $false
    $proc = $null

    try {
        if (-not ('Win32U32' -as [type])) {
            Add-Type -Name U32 -Namespace W32 -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern int GetGuiResources(System.IntPtr h, int t);'
        }

        $proc = Get-AppProcess
        if (-not $proc) {
            $env:PATH = "$env:LOCALAPPDATA\Microsoft\WindowsApps;$env:PATH"
            $entry = Join-Path $workspace 'winget-gui-manager.ps1'
            $pwshExe = $null
            foreach ($candidate in @(
                    $(if ($env:ProgramFiles) { Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe' }),
                    'C:\Program Files\PowerShell\7\pwsh.exe',
                    $(try { (Get-Command pwsh -ErrorAction Stop).Source } catch { $null })
                )) {
                if ($candidate -and (Test-Path -LiteralPath $candidate)) { $pwshExe = $candidate; break }
            }
            if (-not $pwshExe) { throw 'Could not locate pwsh.exe for launching the app.' }

            $proc = Start-Process -FilePath $pwshExe -ArgumentList @('-NoProfile', '-File', "`"$entry`"", '-UIMode', 'GUI') -PassThru
            $startedByUs = $true
            $deadline = (Get-Date).AddSeconds(60)
            do {
                Start-Sleep -Seconds 1
                $proc.Refresh()
            } until ($proc.MainWindowTitle -like '*WinGet Application Manager*' -or $proc.HasExited -or (Get-Date) -gt $deadline)
        }

        if (-not $proc -or $proc.HasExited -or $proc.MainWindowTitle -notlike '*WinGet Application Manager*') {
            throw 'Application window did not appear within 60 seconds.'
        }

        'Timestamp,WorkingSetMB,PrivateMemoryMB,HandleCount,GdiObjects,UserObjects,ThreadCount' |
            Set-Content -Path $csvPath -Encoding UTF8

        $endTime = (Get-Date).AddMinutes($DurationMinutes)
        while ((Get-Date) -lt $endTime) {
            $proc.Refresh()
            if ($proc.HasExited) {
                $note = if ($startedByUs) { 'Process exited during monitoring.' } else { 'Pre-existing window closed during monitoring.' }
                "$((Get-Date).ToString('o')),,,,,, # $note" | Add-Content -Path $csvPath -Encoding UTF8
                break
            }

            $gdi = [W32.U32]::GetGuiResources($proc.Handle, 0)
            $user = [W32.U32]::GetGuiResources($proc.Handle, 1)
            $line = '{0},{1:N1},{2:N1},{3},{4},{5},{6}' -f `
                (Get-Date).ToString('o'), `
                ($proc.WorkingSet64 / 1MB), `
                ($proc.PrivateMemorySize64 / 1MB), `
                $proc.HandleCount, $gdi, $user, $proc.Threads.Count
            Add-Content -Path $csvPath -Value $line -Encoding UTF8
            Start-Sleep -Seconds $IntervalSeconds
        }

        $rows = Import-Csv -Path $csvPath | Where-Object { $_.WorkingSetMB }
        $samples = @($rows)
        $summary = [ordered]@{
            StartedUtc      = [datetime]::UtcNow.ToString('o')
            DurationMinutes = $DurationMinutes
            IntervalSeconds = $IntervalSeconds
            SampleCount     = $samples.Count
            AppExitedEarly  = ($samples.Count -lt [math]::Floor($DurationMinutes * 60 / $IntervalSeconds) - 1)
        }

        if ($samples.Count -ge 2) {
            $metrics = @('WorkingSetMB', 'PrivateMemoryMB', 'HandleCount', 'GdiObjects', 'UserObjects', 'ThreadCount')
            foreach ($m in $metrics) {
                $values = @($samples | ForEach-Object { [double]$_.$m })
                $summary[$m] = [ordered]@{
                    First     = $values[0]
                    Last      = $values[$values.Count - 1]
                    Min       = ($values | Measure-Object -Minimum).Minimum
                    Max       = ($values | Measure-Object -Maximum).Maximum
                    DeltaAbs  = $values[$values.Count - 1] - $values[0]
                }
            }
        }

        $summary | ConvertTo-Json -Depth 4 | Set-Content -Path $summaryPath -Encoding UTF8
        return $true
    }
    catch {
        @{ error = $_.Exception.Message } | ConvertTo-Json | Set-Content -Path $summaryPath -Encoding UTF8
        return $false
    }
    finally {
        if ($startedByUs -and $proc) { Stop-AppProcessInstance -Process $proc }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not (Invoke-AppResourceMonitor -DurationMinutes $DurationMinutes -IntervalSeconds $IntervalSeconds)) { exit 1 }
}
