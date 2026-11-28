# Shared helpers for Pester 5 tests. Dot-source INSIDE a BeforeAll block (top-level code runs
# during Pester's discovery phase, where its functions are not visible to run-phase blocks):
#
#   BeforeAll {
#       . "$PSScriptRoot/../TestHelpers.ps1"
#       foreach ($m in @('Core/Types.ps1','Infra/Parser.ps1')) { . (Join-Path (Get-AppModuleRoot) $m) }
#   }
#
# IMPORTANT: dot-source the module files with a plain `foreach` in BeforeAll, NOT via a wrapper
# function. `. $file` inside a function defines the functions in that function's scope and they
# vanish on return; a `foreach` statement creates no scope, so the definitions land in BeforeAll's
# scope and are visible to the It blocks.

function Get-AppModuleRoot {
    # TestHelpers.ps1 lives in tests/, so its defining $PSScriptRoot is always the tests dir.
    return (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\modules')).Path
}

function New-FakeWingetExe {
    # Builds a tiny console program named winget.exe in $Directory so tests can run the real
    # generated scripts / process plumbing without touching the machine's winget.
    #   winget install --id <Id> ...   exits with the code mapped for <Id> in $env:FAKE_WINGET_CODES
    #                                  ("Id=code;Id=code"; unmapped ids exit 0)
    #   anything else (e.g. --version) prints a version string and exits 0
    # It is compiled by Windows PowerShell 5.1, because Add-Type -OutputAssembly does not exist on
    # PowerShell 7; the resulting exe runs from either host.
    param([Parameter(Mandatory)][string]$Directory)

    [void][System.IO.Directory]::CreateDirectory($Directory)
    $source = @'
using System;
public static class FakeWinget {
    public static int Main(string[] args) {
        string id = null;
        for (int i = 0; i < args.Length - 1; i++) { if (args[i] == "--id") { id = args[i + 1]; } }
        if (id == null) { Console.WriteLine("v1.0.0-fake"); return 0; }
        string map = Environment.GetEnvironmentVariable("FAKE_WINGET_CODES") ?? "";
        foreach (string pair in map.Split(';')) {
            int eq = pair.IndexOf('=');
            if (eq > 0 && pair.Substring(0, eq) == id) { return int.Parse(pair.Substring(eq + 1)); }
        }
        return 0;
    }
}
'@
    $sourcePath = Join-Path $Directory 'FakeWinget.cs'
    [System.IO.File]::WriteAllText($sourcePath, $source)
    $exePath = Join-Path $Directory 'winget.exe'
    $compile = Join-Path $Directory 'compile.ps1'
    [System.IO.File]::WriteAllText($compile, "Add-Type -TypeDefinition ([System.IO.File]::ReadAllText('$sourcePath')) -OutputAssembly '$exePath' -OutputType ConsoleApplication")
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $compile 2>&1 | Out-Null
    if (-not (Test-Path -LiteralPath $exePath)) {
        throw "Could not build the fake winget.exe in $Directory"
    }
    return $exePath
}

function Use-TempAppData {
    # Redirect state/cache directories into an isolated temp folder so tests never
    # touch real user data. Returns the temp root; caller removes it when done and calls
    # Restore-TempAppData so APPDATA / LOCALAPPDATA do not stay pointed at a deleted folder
    # (which made later telemetry writes fail with "Could not find a part of the path").
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("wgam-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    if ($null -eq $global:WgamSavedAppData) {
        $global:WgamSavedAppData = @{
            APPDATA = $env:APPDATA; LOCALAPPDATA = $env:LOCALAPPDATA
            TelemetryOptOut = $env:WINGETAPP_TELEMETRY_OPTOUT
        }
    }
    $env:APPDATA = $tmp
    $env:LOCALAPPDATA = $tmp
    # Write-LogMessage starts observability lazily at whatever APPDATA is current. Under a throw-away
    # profile that would leave the process-lifetime state writing events into a deleted folder.
    $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
    Reset-TestObservabilityState
    return $tmp
}

function Reset-TestObservabilityState {
    # Forget any event-log/summary path a previous test left behind (no-op before State is loaded).
    if ($Script:State -and $Script:State.Observability) {
        $Script:State.Observability.Initialized = $false
        $Script:State.Observability.EventLogPath = $null
        $Script:State.Observability.SummaryPath = $null
    }
}

function Restore-TempAppData {
    # Undo Use-TempAppData (safe to call when it was never used, or more than once).
    if ($null -ne $global:WgamSavedAppData) {
        $env:APPDATA = $global:WgamSavedAppData.APPDATA
        $env:LOCALAPPDATA = $global:WgamSavedAppData.LOCALAPPDATA
        if ($null -eq $global:WgamSavedAppData.TelemetryOptOut) {
            Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        }
        else {
            $env:WINGETAPP_TELEMETRY_OPTOUT = $global:WgamSavedAppData.TelemetryOptOut
        }
        $global:WgamSavedAppData = $null
        Reset-TestObservabilityState
    }
}
