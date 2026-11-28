Describe 'RemediationConsole selection artifacts and path policy' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        $script:moduleRoot = Get-AppModuleRoot
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1','App/Database.ps1','Infra/Reporting.ps1','Console/Mode.ps1')) {
            . (Join-Path $script:moduleRoot $m)
        }
        $script:entryPath = Join-Path $script:moduleRoot '..\winget-gui-manager.ps1'
        $script:hostExe = (Get-Process -Id $PID).Path
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData
        $script:fakeWinget = New-FakeWingetExe -Directory (Join-Path $script:tmp 'fake-winget')
        $script:savedPath = $env:PATH
        $env:PATH = (Join-Path $script:tmp 'fake-winget') + ';' + $env:PATH
    }
    AfterAll {
        $env:PATH = $script:savedPath
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }
    BeforeEach {
        $Script:State.AllApplications.Clear()
        $ConsoleAction = 'Plan'
        $ConsoleOperation = 'Install'
        $ConsolePackageIds = @()
        $ConsoleSearchTerm = ''
        $ConsoleUpdatesOnly = $false
        $ConsoleInputJsonPath = ''
        $JsonFilePath = ''
        $ConsoleRing = 'All'
        $ConsoleRingPercent = 0
        $ConsoleReportPath = ''
        $ConsoleReportFormat = 'Json'
        Mock Write-LogMessage {}
        Mock Test-IsElevatedSession { $true }
        Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @(); Warnings = @(); RequiresElevation = $false; IsElevated = $true; SourceViolations = @(); AllowlistViolations = @(); PinnedVersionViolations = @() } }
        Mock Confirm-DeploymentPreflight { $true }
    }

    Context 'search failure signalling' {
        It 'returns null rather than a successful empty result when the query fails' {
            Mock Invoke-WinGetQuery { [PSCustomObject]@{ Success = $false; NoResults = $false; Rows = @(); ErrorMessage = 'offline' } }

            $result = Search-WinGetApplications -SearchTerm 'anything'

            @($result).Count | Should -Be 1
            $result | Should -BeNullOrEmpty
        }

        It 'returns null when search execution throws' {
            Mock Invoke-WinGetQuery { throw 'search crashed' }

            $result = Search-WinGetApplications -SearchTerm 'anything'

            @($result).Count | Should -Be 1
            $result | Should -BeNullOrEmpty
        }

        It 'preserves a genuine no-results response as an explicit empty array' {
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $false; ExitCode = -1978335212; Output = ''; ErrorMessage = 'localized no-match text' } }

            $result = Search-WinGetApplications -SearchTerm 'anything'

            $null -eq $result | Should -BeFalse
            $result -is [System.Array] | Should -BeTrue
            @($result).Count | Should -Be 0

            $target = Get-ConsoleTargetApplications -OperationType Install -SearchTerm 'anything'
            @($target.Applications).Count | Should -Be 0
            @($target.Errors).Count | Should -Be 0
        }

        It 'preserves a successful query with zero parsed rows as an explicit empty array' {
            Mock Invoke-WinGetQuery { [PSCustomObject]@{ Success = $true; NoResults = $false; Rows = @(); ErrorMessage = '' } }

            $result = Search-WinGetApplications -SearchTerm 'anything'

            $null -eq $result | Should -BeFalse
            $result -is [System.Array] | Should -BeTrue
            @($result).Count | Should -Be 0
        }

        it 'preserves an empty pagination result as an explicit empty array' {
            Mock Invoke-WinGetQuery { [PSCustomObject]@{ Success = $true; NoResults = $false; Rows = @(); ErrorMessage = '' } }

            $result = Search-WinGetApplications -SearchTerm 'anything' -Offset 10

            $null -eq $result | Should -BeFalse
            $result -is [System.Array] | Should -BeTrue
            @($result).Count | Should -Be 0
        }

        It 'turns a failed <Selector> search into a resolution error' -ForEach @(
            @{ Selector = 'search-term' },
            @{ Selector = 'package-id' }
        ) {
            Mock Search-WinGetApplications { $null }
            if ($Selector -eq 'search-term') {
                $target = Get-ConsoleTargetApplications -OperationType Install -SearchTerm 'anything'
            } else {
                $target = Get-ConsoleTargetApplications -OperationType Install -PackageIds @('Missing.App')
            }

            @($target.Applications).Count | Should -Be 0
            @($target.Errors).Count | Should -BeGreaterThan 0
            ($target.Errors -join ' ') | Should -Match 'fail'
        }
    }

    It 'rejects <PackageId> as an explicit package selector' -ForEach @(
        @{ PackageId = '   ' },
        @{ PackageId = '--exact' }
    ) {
        $target = Get-ConsoleTargetApplications -OperationType Install -PackageIds @($PackageId)

        @($target.Applications).Count | Should -Be 0
        @($target.Errors).Count | Should -BeGreaterThan 0
    }

    Context 'updates-only and desired versions' {
        It 'filters explicit and search candidates instead of unioning every update' {
            $update = [ApplicationInfo]::new('Update', 'Update.App'); $update.Source = 'winget'; $update.IsInstalled = $true; $update.HasUpdate = $true
            $current = [ApplicationInfo]::new('Current', 'Current.App'); $current.Source = 'winget'; $current.IsInstalled = $true
            $unrelated = [ApplicationInfo]::new('Unrelated', 'Unrelated.App'); $unrelated.Source = 'winget'; $unrelated.IsInstalled = $true; $unrelated.HasUpdate = $true
            $searchCurrent = [ApplicationInfo]::new('Search Current', 'Search.Current'); $searchCurrent.Source = 'winget'; $searchCurrent.IsInstalled = $true
            $Script:State.AllApplications['Update.App'] = $update
            $Script:State.AllApplications['Current.App'] = $current
            $Script:State.AllApplications['Unrelated.App'] = $unrelated
            Mock Search-WinGetApplications { ,@($searchCurrent) }

            $target = Get-ConsoleTargetApplications -OperationType Install -PackageIds @('Update.App', 'Current.App') -SearchTerm 'current' -UpdatesOnly

            @($target.Applications.PackageId) | Should -Be @('Update.App')
        }

        It 'uses installed updates as candidates only when no narrower selector was supplied' {
            $update = [ApplicationInfo]::new('Update', 'Update.App'); $update.Source = 'winget'; $update.IsInstalled = $true; $update.HasUpdate = $true
            $current = [ApplicationInfo]::new('Current', 'Current.App'); $current.Source = 'winget'; $current.IsInstalled = $true
            $Script:State.AllApplications['Update.App'] = $update
            $Script:State.AllApplications['Current.App'] = $current

            $target = Get-ConsoleTargetApplications -OperationType Install -UpdatesOnly

            @($target.Applications.PackageId) | Should -Be @('Update.App')
        }

        It 'makes an explicit desired version eligible when the installed version differs' {
            $app = [ApplicationInfo]::new('Pinned', 'Pinned.App'); $app.Source = 'winget'
            $app.IsInstalled = $true; $app.CurrentVersion = '1.0'; $app.DesiredVersion = '2.0'; $app.HasUpdate = $false
            $target = [PSCustomObject]@{
                Applications = @($app); UnresolvedPackageIds = @(); Errors = @(); Warnings = @(); SelectionHints = @('json')
                Ring = 'All'; RingPercent = 100; RingExcluded = @()
            }

            $bundle = New-ConsoleDeploymentPlan -TargetSet $target -OperationType Install

            $bundle.Plan.EligibleCount | Should -Be 1
            $bundle.Plan.Items[0].Eligible | Should -BeTrue
            $bundle.Plan.Items[0].Reason | Should -Be 'DesiredVersionMismatch'
        }

        It 'does not make a matching desired version eligible without an update' {
            $app = [ApplicationInfo]::new('Pinned', 'Pinned.App'); $app.Source = 'winget'
            $app.IsInstalled = $true; $app.CurrentVersion = '2.0'; $app.DesiredVersion = '2.0'; $app.HasUpdate = $false
            $target = [PSCustomObject]@{
                Applications = @($app); UnresolvedPackageIds = @(); Errors = @(); Warnings = @(); SelectionHints = @('json')
                Ring = 'All'; RingPercent = 100; RingExcluded = @()
            }

            $bundle = New-ConsoleDeploymentPlan -TargetSet $target -OperationType Install

            $bundle.Plan.EligibleCount | Should -Be 0
            $bundle.Plan.Items[0].Reason | Should -Be 'AlreadyInstalledAndCurrent'
        }
    }

    Context 'ring validation' {
        It 'rejects an invalid ring override <Override>' -ForEach @(
            @{ Override = -1 },
            @{ Override = 101 }
        ) {
            { Get-ConsoleRingPercent -Ring Pilot -RingPercentOverride $Override } | Should -Throw '*0..100*'
        }

        It 'rejects a nonzero override for Ring All' {
            { Select-ConsoleDeploymentRing -TargetSet ([PSCustomObject]@{ Applications = @() }) -Ring All -RingPercentOverride 1 } | Should -Throw '*Ring All*'
        }

        It 'rejects Ring All with an override before initializing console context' {
            $ConsoleRing = 'All'
            $ConsoleRingPercent = 10
            Mock Initialize-ConsoleContext { throw 'Context must not initialize for invalid ring options.' }

            Invoke-ConsoleModeAction | Should -BeFalse
            Should -Invoke Initialize-ConsoleContext -Times 0 -Exactly
        }

        It 'rejects out-of-range ConsoleRingPercent at the entry-script boundary' -ForEach @(
            @{ Override = -1 },
            @{ Override = 101 }
        ) {
            $output = & $script:hostExe -NoProfile -ExecutionPolicy Bypass -File $script:entryPath -UIMode Console -ConsoleRingPercent $Override 2>&1 | Out-String

            $LASTEXITCODE | Should -Be 1
            $output | Should -Match 'ConsoleRingPercent'
            $output | Should -Match 'range|0..100|greater|less'
        }
    }

    Context 'plan artifact output' {
        BeforeEach {
            $app = [ApplicationInfo]::new('A', 'A.App'); $app.Source = 'winget'
            $Script:State.AllApplications['A.App'] = $app
            $ConsolePackageIds = @('A.App')
            Mock Initialize-ConsoleContext { $true }
        }

        It 'writes the plan artifact when Plan has an explicit report path' {
            $ConsoleReportPath = Join-Path $script:tmp 'plans [explicit]\plan [1].json'

            Invoke-ConsoleModeAction | Should -BeTrue

            Test-Path -LiteralPath $ConsoleReportPath | Should -BeTrue
            $artifact = Get-Content -LiteralPath $ConsoleReportPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $artifact.ArtifactType | Should -Be 'Plan'
            $artifact.Plan.Items[0].PackageId | Should -Be 'A.App'
        }

        It 'fails Plan when the requested artifact cannot be written' {
            $ConsoleReportPath = Join-Path $script:tmp 'plan-write-failure.json'
            Mock Write-Utf8NoBomFile { throw 'disk full' }

            Invoke-ConsoleModeAction | Should -BeFalse
        }
    }

    Context 'default and explicit artifact paths' {
        It 'returns policy-compliant default <Kind> paths' -ForEach @(
            @{ Kind = 'report'; Command = 'Resolve-ConsoleArtifactPath' },
            @{ Kind = 'checkpoint'; Command = 'Resolve-ConsoleCheckpointPath' }
        ) {
            $env:APPDATA = Join-Path $script:tmp '[appdata]'
            if ($Command -eq 'Resolve-ConsoleArtifactPath') {
                $path = Resolve-ConsoleArtifactPath -ArtifactName 'plan'
            } else {
                $path = Resolve-ConsoleCheckpointPath
            }

            Test-SafePathPolicy -Path $path -AllowNonExisting | Should -Be $path
        }

        It 'rejects a junction in the default <Kind> directory' -ForEach @(
            @{ Kind = 'report'; Command = 'Resolve-ConsoleArtifactPath' },
            @{ Kind = 'checkpoint'; Command = 'Resolve-ConsoleCheckpointPath' }
        ) {
            $target = Join-Path $script:tmp 'outside'
            [void][System.IO.Directory]::CreateDirectory($target)
            $link = Join-Path $script:tmp '[appdata-link]'
            New-Item -ItemType Junction -Path $link -Target $target | Out-Null
            $env:APPDATA = $link
            try {
                if ($Command -eq 'Resolve-ConsoleArtifactPath') {
                    { Resolve-ConsoleArtifactPath -ArtifactName 'plan' } | Should -Throw '*reparse point*'
                } else {
                    { Resolve-ConsoleCheckpointPath } | Should -Throw '*reparse point*'
                }
            }
            finally {
                $env:APPDATA = $script:tmp
                [System.IO.Directory]::Delete($link)
            }
        }

        It 'resolves an explicit bracketed checkpoint path literally' {
            $requested = Join-Path $script:tmp '[checkpoints]\state [1].json'

            $resolved = Resolve-ConsoleCheckpointPath -RequestedPath $requested

            $resolved | Should -Be $requested
            Test-Path -LiteralPath ([System.IO.Path]::GetDirectoryName($resolved)) | Should -BeTrue
        }
    }
}
