Describe 'Application data freshness and repair fallback' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','Infra/RepairEngine.ps1','App/Services.ps1','App/Database.ps1')) {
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
    BeforeEach {
        $Script:State.AllApplications.Clear()
        $Script:State._CachedUpdateCandidates = $null
        Mock Write-LogMessage {}
    }

    It 'returns null when the update query fails instead of pretending there are no updates' {
        Mock Invoke-WinGetQuery { [PSCustomObject]@{ Success = $false; Rows = @(); ErrorMessage = 'offline'; NoResults = $false } }

        $result = Get-AvailableUpdates
        ($null -eq $result) | Should -BeTrue
    }

    It 'clears stale update flags when a successful update query returns no updates' {
        $app = [ApplicationInfo]::new('App', 'App.App')
        $app.Source = 'winget'
        $app.IsInstalled = $true
        $app.CurrentVersion = '1.0'
        $app.AvailableVersion = '2.0'
        $app.HasUpdate = $true
        $Script:State.AllApplications[$app.PackageId] = $app
        Mock Test-CacheExpired { $false }
        Mock Get-AvailableUpdates { @{} }

        $cached = @(Get-InstalledApplication)

        $cached.Count | Should -Be 1
        $cached[0].HasUpdate | Should -BeFalse
        $cached[0].AvailableVersion | Should -Be '1.0'
    }

    It 'preserves update flags when the update query fails' {
        $app = [ApplicationInfo]::new('App', 'App.App')
        $app.Source = 'winget'
        $app.IsInstalled = $true
        $app.CurrentVersion = '1.0'
        $app.AvailableVersion = '2.0'
        $app.HasUpdate = $true
        $Script:State.AllApplications[$app.PackageId] = $app
        Mock Test-CacheExpired { $false }
        Mock Get-AvailableUpdates { $null }

        $cached = @(Get-InstalledApplication)

        $cached[0].HasUpdate | Should -BeTrue
        $cached[0].AvailableVersion | Should -Be '2.0'
    }

    It 'preserves update flags when the cache mutex is contended and no cache exists' {
        $app = [ApplicationInfo]::new('App', 'App.App')
        $app.Source = 'winget'
        $app.IsInstalled = $true
        $app.CurrentVersion = '1.0'
        $app.AvailableVersion = '2.0'
        $app.HasUpdate = $true
        $Script:State.AllApplications[$app.PackageId] = $app
        Mock Test-CacheExpired { $false }
        $safeUserName = ([Environment]::UserName -replace '[^A-Za-z0-9_.-]', '_')
        $sessionId = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
        $mutexName = "Local\WinGetAppManager_${safeUserName}_${sessionId}_CacheUpdate"
        $readyPath = Join-Path $script:tmp 'mutex-ready'
        $holder = [powershell]::Create()
        [void]$holder.AddScript({
            param($Name, $ReadyPath)
            $held = [System.Threading.Mutex]::new($false, $Name)
            [void]$held.WaitOne()
            [System.IO.File]::WriteAllText($ReadyPath, 'ready')
            Start-Sleep -Seconds 4
            $held.ReleaseMutex()
            $held.Dispose()
        }).AddArgument($mutexName).AddArgument($readyPath)
        $pending = $holder.BeginInvoke()
        try {
            $deadline = [datetime]::UtcNow.AddSeconds(3)
            while (-not (Test-Path -LiteralPath $readyPath) -and [datetime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 50 }
            Test-Path -LiteralPath $readyPath | Should -BeTrue
            $cached = @(Get-InstalledApplication)
            $cached[0].HasUpdate | Should -BeTrue
            $cached[0].AvailableVersion | Should -Be '2.0'
        }
        finally { $null = $holder.EndInvoke($pending); $holder.Dispose() }
    }

    It 'keeps version and source arguments on repair retry and returns the retry error' {
        $script:operationCalls = @()
        Mock Get-DeploymentPolicy { [PSCustomObject]@{ AllowRepairFallback = $true } }
        Mock Invoke-ApplicationRepair { [PSCustomObject]@{ Success = $true } }
        Mock Invoke-WinGetCommand {
            param($Arguments)
            $script:operationCalls += ,$Arguments
            if ($script:operationCalls.Count -eq 1) { @{ Success = $false; ExitCode = 1; ErrorMessage = 'original failure' } }
            else { @{ Success = $false; ExitCode = 2; ErrorMessage = 'retry failure' } }
        }
        $app = [PSCustomObject]@{
            Name = 'App'; PackageId = 'App.App'; Source = 'corp'; IsInstalled = $true; HasUpdate = $true
            PinnedVersion = '1.2.3'; DesiredVersion = '9.9.9'
        }

        $result = Invoke-ApplicationOperation -Application $app -OperationType Install -RetryCount 0

        $result.Success | Should -BeFalse
        $result.ErrorMessage | Should -Be 'retry failure'
        $script:operationCalls.Count | Should -Be 2
        $versionIndex = [array]::IndexOf($script:operationCalls[1], '--version')
        $sourceIndex = [array]::IndexOf($script:operationCalls[1], '--source')
        $versionIndex | Should -BeGreaterOrEqual 0
        $sourceIndex | Should -BeGreaterOrEqual 0
        $script:operationCalls[1][$versionIndex + 1] | Should -Be '1.2.3'
        $script:operationCalls[1][$sourceIndex + 1] | Should -Be 'corp'
    }

    It 'stores the parsed source update timestamp instead of the TryParse boolean' {
        Mock Invoke-WinGetQuery {
            [PSCustomObject]@{
                Success = $true
                Rows = @([PSCustomObject]@{ Field = 'Updated'; Value = '2026-10-09T12:34:56Z' })
                ErrorMessage = ''
            }
        }

        $source = Get-WinGetSourceDetails -Name 'corp'

        $source.Updated | Should -Not -BeNullOrEmpty
        $source.Updated | Should -BeOfType ([datetime])
    }
}
