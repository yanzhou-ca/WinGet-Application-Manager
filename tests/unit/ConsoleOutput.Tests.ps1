Describe 'Console mode output and failure signalling' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','App/Services.ps1','Infra/Reporting.ps1','Console/Mode.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData
    }
    AfterAll {
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }

    Context 'Write-ConsolePlanSummary' {
        It 'shows why a plan failed: every detail line is visible, not only the headings' {
            # Information-stream lines are only displayed when -InformationAction Continue is set (or the
            # preference says so). Run a fresh host with default preferences and read what it printed.
            $modules = @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Console/Mode.ps1') |
                ForEach-Object { "'" + (Join-Path (Get-AppModuleRoot) $_) + "'" }
            $child = @"
`$env:WINGETAPP_TELEMETRY_OPTOUT = '1'
foreach (`$m in @($($modules -join ','))) { . `$m }
`$plan = [PSCustomObject]@{
    PlanId = 'unit-plan'; OperationType = 'Install'; RequestedCount = 2; EligibleCount = 0; SkippedCount = 1; UnresolvedCount = 1
    Ring = 'All'; RingPercent = 100; RingExcludedCount = 0; SelectionHints = @('json')
    UnresolvedPackageIds = @('Missing.Package')
    Preflight = [PSCustomObject]@{
        WarningCount = 1; Warnings = @('WARNTEXT-one'); ErrorCount = 1; Errors = @('ERRORTEXT-needs-admin')
    }
    Items = @([PSCustomObject]@{ Eligible = `$false; Name = 'Blocked App'; PackageId = 'Blocked.App'; Reason = 'REASONTEXT' })
}
Write-ConsolePlanSummary -Plan `$plan
"@
            $file = Join-Path $script:tmp 'plan-summary.ps1'
            [System.IO.File]::WriteAllText($file, $child)
            $exe = (Get-Process -Id $PID).Path
            $shown = (& $exe -NoProfile -ExecutionPolicy Bypass -File $file 2>&1 | Out-String)

            $shown | Should -Match 'Console Deployment Plan'
            $shown | Should -Match 'Missing\.Package'
            $shown | Should -Match 'WARNTEXT-one'
            $shown | Should -Match 'ERRORTEXT-needs-admin'
            $shown | Should -Match 'REASONTEXT'
        }
    }

    Context 'Invoke-ConsoleSbomTool' {
        It 'fails instead of writing an SBOM with a phantom package when discovery failed' {
            # Get-InstalledApplication signals failure with $null; @($null).Count is 1, not 0.
            Mock Get-InstalledApplication { $null }
            Mock Export-Report { 'should-not-be-called' }
            Mock Write-LogMessage {}
            $ConsoleSbomFormat = 'Spdx'
            $ConsoleReportPath = Join-Path $script:tmp 'sbom.json'

            Invoke-ConsoleSbomTool | Should -BeFalse
            Should -Invoke Export-Report -Times 0 -Exactly
        }

        It 'still writes the SBOM when discovery succeeds' {
            $app = [PSCustomObject]@{ Name = 'Git'; PackageId = 'Git.Git'; CurrentVersion = '2.55'; Publisher = 'Git'; Source = 'winget' }
            Mock Get-InstalledApplication { , @($app) }
            Mock Export-Report { $Path }
            Mock Write-LogMessage {}
            Mock Write-ConsoleToolOutput {}
            $ConsoleSbomFormat = 'Spdx'
            $ConsoleReportPath = Join-Path $script:tmp 'sbom-ok.json'

            Invoke-ConsoleSbomTool | Should -BeTrue
            Should -Invoke Export-Report -Times 1 -Exactly
        }
    }
}
