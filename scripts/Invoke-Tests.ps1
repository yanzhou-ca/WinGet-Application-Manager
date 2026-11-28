<#
.SYNOPSIS
    Runs the Pester test suite, refusing to run on a Pester older than 5.

.DESCRIPTION
    Windows ships Pester 3.4. Running `Invoke-Pester` against it loads that version, and every test
    fails with "'-Be' is not a valid Should operator" before reaching any real assertion. This wrapper
    picks the newest installed Pester 5+ (or stops with the install command) and runs the suite.

.PARAMETER Path
    Test file or folder. Defaults to the repository's tests folder.

.PARAMETER Verbosity
    Pester output verbosity.

.EXAMPLE
    .\scripts\Invoke-Tests.ps1
    .\scripts\Invoke-Tests.ps1 -Path tests\unit\ArgumentValidation.Tests.ps1 -Verbosity Detailed
#>
[CmdletBinding()]
param(
    [string]$Path,
    [ValidateSet('None', 'Minimal', 'Normal', 'Detailed', 'Diagnostic')][string]$Verbosity = 'Normal'
)

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
if ([string]::IsNullOrWhiteSpace($Path)) { $Path = Join-Path $repoRoot 'tests' }

$pester = Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version -ge [version]'5.0.0' } | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pester) {
    Write-Error ("Pester 5 or newer is required (found: {0}). Install it with:`n  Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -Force -SkipPublisherCheck" -f
        ((Get-Module -ListAvailable -Name Pester | ForEach-Object { $_.Version }) -join ', '))
    exit 1
}
Import-Module $pester.Path -Force

$config = New-PesterConfiguration
$config.Run.Path = (Resolve-Path -LiteralPath $Path).Path
$config.Run.PassThru = $true
$config.Output.Verbosity = $Verbosity

$result = Invoke-Pester -Configuration $config
if ($result.TotalCount -eq 0 -or $result.PassedCount -eq 0 -or $result.FailedCount -gt 0 -or $result.FailedContainersCount -gt 0) { exit 1 }
exit 0
