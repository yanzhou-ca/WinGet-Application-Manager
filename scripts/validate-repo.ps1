# WinGet Application Manager - Repository Validation Script
# This script performs comprehensive validation of the repository structure,
# syntax checking, and test execution.

[CmdletBinding()]
param(
    [switch]$SkipTests,
    [switch]$SkipFormatCheck,
    [string]$TestResultOutputPath
)

$ErrorActionPreference = 'Stop'
$script:ExitCode = 0

# Every path below is relative to the repository root, whatever the caller's working directory is.
Set-Location -LiteralPath (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$script:DetailedOutput = [bool]($PSBoundParameters.ContainsKey('Verbose') -and $PSBoundParameters['Verbose'])

if ([string]::IsNullOrWhiteSpace($TestResultOutputPath)) {
    $testResultFileName = "winget-app-manager-test-results-$PID-$(Get-Date -Format 'yyyyMMdd-HHmmss').xml"
    $TestResultOutputPath = Join-Path ([System.IO.Path]::GetTempPath()) $testResultFileName
}

function Write-Section {
    param([string]$Message)
    $line = "=".PadRight(60, "=")
    Write-Host ""
    Write-Host $line -ForegroundColor Cyan
    Write-Host "  $Message" -ForegroundColor Cyan
    Write-Host $line -ForegroundColor Cyan
}

function Write-Success {
    param([string]$Message)
    Write-Host "[PASS] $Message" -ForegroundColor Green
}

function Write-Failure {
    param([string]$Message)
    Write-Host "[FAIL] $Message" -ForegroundColor Red
    $script:ExitCode = 1
}

function Write-WarningMsg {
    param([string]$Message)
    Write-Host "[WARN] $Message" -ForegroundColor Yellow
}

function Test-FileExists {
    param([string]$Path, [string]$Description)
    if (Test-Path $Path) {
        Write-Success "$Description exists"
        return $true
    } else {
        Write-Failure "$Description not found: $Path"
        return $false
    }
}

Write-Section "Repository Structure Validation"

Write-Host "Validating directory structure..."
$requiredDirs = @(
    'modules/Core',
    'modules/Infra',
    'modules/App',
    'modules/UI',
    'modules/Console',
    'modules/Observability',
    'modules/Bootstrap',
    'tests/unit',
    'tests/integration',
    'tests/parser',
    'tests/security'
)

$dirFailures = 0
foreach ($dir in $requiredDirs) {
    if (Test-Path $dir) {
        Write-Success "Directory exists: $dir"
    } else {
        Write-Failure "Missing directory: $dir"
        $dirFailures++
    }
}

if ($dirFailures -gt 0) {
    Write-Failure "$dirFailures directory validation(s) failed"
}

Write-Section "Critical Files Validation"

$criticalFiles = @(
    'winget-gui-manager.ps1',
    'LICENSE',
    'README.md',
    'CONTRIBUTING.md',
    'PSScriptAnalyzerSettings.psd1',
    'modules/Core/Types.ps1',
    'modules/Core/State.ps1',
    'modules/Core/StateManagement.ps1',
    'modules/Core/Utilities.ps1',
    'modules/Core/Config.ps1',
    'modules/App/Services.ps1',
    'modules/App/Database.ps1',
    'modules/App/Security.ps1',
    'modules/Infra/WinGet.ps1',
    'modules/Infra/Parser.ps1',
    'modules/Infra/Persistence.ps1',
    'modules/Console/Mode.ps1',
    'modules/Observability/Observability.ps1',
    'modules/Bootstrap/Bootstrap.ps1',
    'modules/Bootstrap/EntryPoints.ps1'
)

$fileFailures = 0
foreach ($file in $criticalFiles) {
    if (-not (Test-FileExists -Path $file -Description "Critical file: $file")) {
        $fileFailures++
    }
}

if ($fileFailures -gt 0) {
    Write-Failure "$fileFailures file validation(s) failed"
}

Write-Section "PowerShell Syntax Validation"

Write-Host "Checking PowerShell script syntax..."
$typePreludeFiles = @(
    'modules/Core/Types.ps1',
    'modules/Core/StateManagement.ps1'
)
foreach ($typePreludeFile in $typePreludeFiles) {
    if (Test-Path $typePreludeFile) {
        try {
            . (Resolve-Path $typePreludeFile)
        }
        catch {
            Write-WarningMsg "Unable to preload type definitions from ${typePreludeFile}: $($_.Exception.Message)"
        }
    }
}

$scriptFiles = Get-ChildItem -Path . -Filter "*.ps1" -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch 'tests[\\/]' }

$parseErrors = 0
foreach ($file in $scriptFiles) {
    try {
        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors) | Out-Null
        if ($errors.Count -gt 0) {
            Write-Failure "Syntax errors in $($file.FullName):"
            foreach ($err in $errors) {
                Write-Host "  Line $($err.Extent.StartLineNumber): $($err.Message)" -ForegroundColor Red
            }
            $parseErrors++
        } else {
            Write-Success "Parsed: $($file.Name)"
        }
    }
    catch {
        Write-Failure "Failed to parse $($file.FullName): $($_.Exception.Message)"
        $parseErrors++
    }
}

if ($parseErrors -gt 0) {
    Write-Failure "$parseErrors file(s) had syntax errors"
} else {
    Write-Success "All scripts parsed successfully"
}

Write-Section "ASCII Source Check"

$asciiScript = Join-Path $PSScriptRoot 'Test-AsciiSource.ps1'
if (Test-Path -LiteralPath $asciiScript) {
    $asciiViolations = @(& $asciiScript -Path (Join-Path $PSScriptRoot '..') -PassThru)
    if ($asciiViolations.Count -gt 0) {
        Write-Failure "$($asciiViolations.Count) non-ASCII occurrence(s) found in PowerShell sources:"
        foreach ($violation in $asciiViolations) {
            Write-Host "  $($violation.File):$($violation.Line): $($violation.Text)" -ForegroundColor Red
        }
        $script:ExitCode = 1
    }
    else {
        Write-Success "All PowerShell sources are pure ASCII"
    }
}
else {
    Write-WarningMsg "ASCII source checker not found at $asciiScript"
}

if (-not $SkipFormatCheck) {
    Write-Section "Script Analyzer Checks"

    try {
        Import-Module PSScriptAnalyzer -ErrorAction Stop
        Write-Host "Running PSScriptAnalyzer..."

        $saResults = @(Invoke-ScriptAnalyzer -Path . -Recurse -Settings .\PSScriptAnalyzerSettings.psd1 -ErrorAction Stop)
        $saErrors = @($saResults | Where-Object { $_.Severity -eq 'Error' })

        if ($saResults.Count -gt 0) {
            Write-WarningMsg "Script Analyzer found $($saResults.Count) issue(s) ($($saErrors.Count) of Error severity)"
            if ($script:DetailedOutput) {
                foreach ($result in $saResults) {
                    Write-Host "  $($result.Severity): $($result.Message) ($($result.ScriptName):$($result.Line))" -ForegroundColor Yellow
                }
            }
        } else {
            Write-Success "No Script Analyzer issues found"
        }

        $blockingRules = @(
            'PSAvoidUsingInvokeExpression', 'PSAvoidUsingPlainTextForPassword',
            'PSAvoidUsingUsernameAndPasswordParams', 'PSAvoidUsingConvertToSecureStringWithPlainText',
            'PSAvoidUsingComputerNameHardcoded', 'PSAvoidUsingDeprecatedExtensionMethods'
        )
        $blockingWarnings = @($saResults | Where-Object {
            $_.Severity -ne 'Error' -and $_.RuleName -in $blockingRules
        })
        if ($saErrors.Count -gt 0 -or $blockingWarnings.Count -gt 0) {
            Write-Failure "$($saErrors.Count) Error finding(s) and $($blockingWarnings.Count) security/dangerous warning(s) must be resolved"
        }
    }
    catch {
        Write-Failure "PSScriptAnalyzer failed: $($_.Exception.Message)"
    }
}

if (-not $SkipTests) {
    Write-Section "Test Suite Execution"

    # Windows ships Pester 3.4, whose Should syntax cannot run these tests at all; a machine without
    # Pester 5+ must fail validation, not "pass" without having run a single test.
    $pesterModule = Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version -ge [version]'5.0.0' } | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $pesterModule) {
        Write-Failure "Pester 5 or newer is required to run the tests (Windows ships 3.4). Install it with: Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -Force -SkipPublisherCheck"
    }
    else {
        try {
            Import-Module $pesterModule.Path -Force -ErrorAction Stop

            $config = New-PesterConfiguration
            $config.Run.Path = "$PWD/tests"
            $config.Run.PassThru = $true
            $config.Output.Verbosity = if ($script:DetailedOutput) { 'Detailed' } else { 'Normal' }
            $config.TestResult.Enabled = $true
            $config.TestResult.OutputPath = $TestResultOutputPath
            $config.TestResult.OutputFormat = 'NUnitXml'

            Write-Host "Running Pester tests..."
            Write-Host "Writing Pester results to: $TestResultOutputPath"
            $result = Invoke-Pester -Configuration $config

            if ($result.TotalCount -eq 0 -or $result.PassedCount -eq 0) {
                Write-Failure 'No tests passed; an empty or fully skipped suite cannot validate the repository.'
            }
            elseif ($result.FailedCount -gt 0 -or $result.FailedContainersCount -gt 0) {
                Write-Failure "Tests failed: $($result.FailedCount) of $($result.TotalCount) (failed containers: $($result.FailedContainersCount))"
            } else {
                Write-Success "All $($result.TotalCount) tests passed"
            }
        }
        catch {
            Write-Failure "The Pester run failed: $($_.Exception.Message)"
        }
    }
}

Write-Section "Validation Summary"

if ($script:ExitCode -eq 0) {
    Write-Host ""
    Write-Host "All validations passed successfully!" -ForegroundColor Green
    Write-Host ""
} else {
    Write-Host ""
    Write-Host "Validation completed with failures. Please review the output above." -ForegroundColor Red
    Write-Host ""
}

exit $script:ExitCode
