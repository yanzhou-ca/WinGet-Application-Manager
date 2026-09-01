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
    return (Resolve-Path (Join-Path $PSScriptRoot '..\modules')).Path
}

function Use-TempAppData {
    # Redirect state/cache directories into an isolated temp folder so tests never
    # touch real user data. Returns the temp root; caller removes it when done.
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("wgam-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $env:APPDATA = $tmp
    $env:LOCALAPPDATA = $tmp
    return $tmp
}
