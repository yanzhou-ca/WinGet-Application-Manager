Describe 'Console mode output and failure signalling' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1','App/Database.ps1','Infra/Reporting.ps1','Console/Mode.ps1')) {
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
    Ring = 'All'; RingPercent = 100; RingExcludedCount = 0; SelectionHints = @('json'); Warnings = @('PLANWARNING')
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
            $shown | Should -Match 'PLANWARNING'
            $shown | Should -Match 'ERRORTEXT-needs-admin'
            $shown | Should -Match 'REASONTEXT'
        }
    }

    Context 'Deployment plan and apply success semantics' {
        It 'fails preflight when JSON or package resolution produced errors or unresolved IDs' {
            Mock Test-IsElevatedSession { $true }
            $targetSet = [PSCustomObject]@{
                Applications = @()
                UnresolvedPackageIds = @('Missing.App')
                Errors = @('JSON input file not found')
                Warnings = @()
                SelectionHints = @('json')
                Ring = 'All'
                RingPercent = 100
                RingExcluded = @()
            }

            $bundle = New-ConsoleDeploymentPlan -TargetSet $targetSet -OperationType Install

            $bundle.Plan.Preflight.Passed | Should -BeFalse
            ($bundle.Plan.Preflight.Errors -join ' ') | Should -Match 'JSON input file not found'
            ($bundle.Plan.Preflight.Errors -join ' ') | Should -Match 'Missing\.App'
        }

        It 'does not execute a partially resolved plan' {
            $app = [ApplicationInfo]::new('Good', 'Good.App')
            $app.Source = 'winget'
            $plan = [PSCustomObject]@{
                OperationType = 'Install'
                PlanId = 'partial-plan'
                RequestedCount = 2
                EligibleCount = 1
                UnresolvedPackageIds = @('Missing.App')
                Preflight = [PSCustomObject]@{ Passed = $false }
            }
            $bundle = [PSCustomObject]@{ Plan = $plan; EligibleApplications = @($app) }
            Mock Test-IsElevatedSession { $true }
            Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @(); Warnings = @(); RequiresElevation = $false; IsElevated = $true; SourceViolations = @(); AllowlistViolations = @(); PinnedVersionViolations = @() } }
            Mock Confirm-DeploymentPreflight { $true }
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }
            Mock Update-ApplicationDatabase {}
            Mock Write-LogMessage {}

            $report = Invoke-ConsoleApplyPlan -PlanBundle $bundle -CheckpointPath (Join-Path $script:tmp 'partial-checkpoint.json')

            $report.BlockedByPreflight | Should -BeTrue
            $report.AttemptedCount | Should -Be 0
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'reports an apply with nothing eligible as a successful no-op' {
            $plan = [PSCustomObject]@{
                OperationType = 'Install'
                PlanId = 'empty-plan'
                RequestedCount = 1
                EligibleCount = 0
                UnresolvedPackageIds = @()
                Preflight = [PSCustomObject]@{ Passed = $true }
            }
            $bundle = [PSCustomObject]@{ Plan = $plan; EligibleApplications = @() }
            Mock Test-IsElevatedSession { $true }
            Mock Write-LogMessage {}

            $report = Invoke-ConsoleApplyPlan -PlanBundle $bundle -CheckpointPath (Join-Path $script:tmp 'empty-checkpoint.json')

            # Everything requested is already in the desired state (e.g. -ConsoleUpdatesOnly with no
            # updates): that is success, flagged so automation can tell it apart from real work.
            $report.AttemptedCount | Should -Be 0
            $report.PSObject.Properties['Success'] | Should -Not -BeNullOrEmpty
            $report.Success | Should -BeTrue
            $report.NothingToDo | Should -BeTrue
        }

        It 'still fails an apply whose requested package could not be resolved' {
            $plan = [PSCustomObject]@{
                OperationType = 'Install'
                PlanId = 'unresolved-plan'
                RequestedCount = 1
                EligibleCount = 0
                UnresolvedPackageIds = @('Missing.App')
                Preflight = [PSCustomObject]@{ Passed = $true }
            }
            $bundle = [PSCustomObject]@{ Plan = $plan; EligibleApplications = @() }
            Mock Test-IsElevatedSession { $true }
            Mock Write-LogMessage {}

            $report = Invoke-ConsoleApplyPlan -PlanBundle $bundle -CheckpointPath (Join-Path $script:tmp 'unresolved-checkpoint.json')

            $report.Success | Should -BeFalse
            $report.BlockedByPreflight | Should -BeTrue
            $report.NothingToDo | Should -BeFalse
        }
    }

    Context 'Console artifact persistence' {
        It 'returns null when writing the artifact fails' {
            Mock Write-Utf8NoBomFile { throw 'Simulated disk full' }
            Mock Write-LogMessage {}

            $result = Export-ConsoleArtifact -Artifact @{ Value = 'x' } -ArtifactName 'test-artifact' -OutputPath (Join-Path $script:tmp 'artifact.json')

            $result | Should -BeNullOrEmpty
        }
    }

    Context 'Console list query failures' {
        BeforeEach {
            $ConsoleSubAction = 'List'
            Mock Invoke-WinGetQuery { [PSCustomObject]@{ Success = $false; Rows = @(); ErrorMessage = 'offline'; NoResults = $false } }
            Mock Write-LogMessage {}
        }

        It 'returns false when source listing fails' {
            Invoke-ConsoleSourceTool | Should -BeFalse
        }

        It 'returns false when pin listing fails' {
            Invoke-ConsolePinTool | Should -BeFalse
        }

        It 'returns false when configuration listing fails' {
            Invoke-ConsoleConfigureTool | Should -BeFalse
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
