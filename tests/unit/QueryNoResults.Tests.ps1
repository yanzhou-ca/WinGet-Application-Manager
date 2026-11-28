Describe 'winget queries that find nothing, and query failures' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Parser.ps1','Infra/WinGet.ps1','App/Services.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
    }
    AfterAll { Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue }
    BeforeEach {
        # Skip the one-time "--output json" probe so each test sees exactly one winget call.
        foreach ($key in 'search', 'list', 'source', 'features', 'show') { $Script:WinGetJsonOutputSupportByCommand[$key] = $false }
        Mock Write-LogMessage {}
    }

    Context 'Invoke-WinGetQuery' {
        It 'flags "no applications found" by its exit code, whatever language winget answered in' {
            # winget prints this localized; only the exit code (0x8A150014) is language independent.
            $localized = -join (0x672A, 0x627E, 0x5230, 0x7A0B, 0x5E8F, 0x5305 | ForEach-Object { [char]$_ })   # built from code points: sources stay ASCII
            Mock Invoke-WinGetCommand { @{ Success = $false; ExitCode = -1978335212; Output = $localized; ErrorMessage = $localized } }
            $q = Invoke-WinGetQuery -BaseArgs @('search', '--query', 'zzzz') -CommandName 'search'
            $q.Success | Should -BeFalse
            $q.NoResults | Should -BeTrue
            $q.ExitCode | Should -Be -1978335212
        }

        It 'does not cache a transient JSON probe failure as unsupported' {
            $Script:WinGetJsonOutputSupportByCommand['list'] = $null
            Mock Invoke-WinGetCommand {
                param($Arguments)
                if ($Arguments -contains '--output') { @{ Success = $false; ExitCode = -1; Output = ''; ErrorMessage = 'network unavailable' } }
                else { @{ Success = $true; ExitCode = 0; Output = "Name Id Version`n----------------`nGit Git.Git 1.0"; ErrorMessage = '' } }
            }

            $query = Invoke-WinGetQuery -BaseArgs @('list') -CommandName 'list'

            $query.Success | Should -BeTrue
            ($Script:WinGetJsonOutputSupportByCommand['list'] -ne $false) | Should -BeTrue
        }

        It 'does not flag a genuine failure as "no results"' {
            Mock Invoke-WinGetCommand { @{ Success = $false; ExitCode = -1978335163; Output = ''; ErrorMessage = 'Failed to open the source.' } }
            $q = Invoke-WinGetQuery -BaseArgs @('search', '--query', 'git') -CommandName 'search'
            $q.NoResults | Should -BeFalse
            $q.ExitCode | Should -Be -1978335163
        }
    }

    Context 'callers' {
        It 'Search-WinGetApplications treats zero results as information, not an error' {
            Mock Invoke-WinGetCommand { @{ Success = $false; ExitCode = -1978335212; Output = 'x'; ErrorMessage = 'localized no-match text' } }
            $result = Search-WinGetApplications -SearchTerm 'zzzz'
            $null -eq $result | Should -BeFalse
            $result -is [System.Array] | Should -BeTrue
            @($result).Count | Should -Be 0
            Should -Invoke Write-LogMessage -ParameterFilter { $Level -eq 'Error' } -Times 0 -Exactly
        }

        It 'Search-WinGetApplications still reports a real failure as an error' {
            Mock Invoke-WinGetCommand { @{ Success = $false; ExitCode = -1978335163; Output = ''; ErrorMessage = 'Failed to open the source.' } }
            $result = Search-WinGetApplications -SearchTerm 'git'
            $null -eq $result | Should -BeTrue
            Should -Invoke Write-LogMessage -ParameterFilter { $Level -eq 'Error' } -Times 1 -Exactly
        }

        It 'Get-AvailableUpdates treats "nothing to upgrade" as information, not an error' {
            Mock Invoke-WinGetCommand { @{ Success = $false; ExitCode = -1978335212; Output = 'x'; ErrorMessage = 'localized no-update text' } }
            (Get-AvailableUpdates).Count | Should -Be 0
            Should -Invoke Write-LogMessage -ParameterFilter { $Level -eq 'Error' } -Times 0 -Exactly
        }

        It 'Get-WinGetSources reports the real failure instead of failing on an invalid logger parameter' {
            Mock Invoke-WinGetCommand { @{ Success = $false; ExitCode = 1; Output = ''; ErrorMessage = 'sources exploded' } }
            @(Get-WinGetSources).Count | Should -Be 0
            Should -Invoke Write-LogMessage -ParameterFilter { $Level -eq 'Error' -and $Message -match 'sources exploded' } -Times 1 -Exactly
        }

        It 'Get-WinGetFeatures reports the real failure instead of failing on an invalid logger parameter' {
            Mock Invoke-WinGetCommand { @{ Success = $false; ExitCode = 1; Output = ''; ErrorMessage = 'features exploded' } }
            @(Get-WinGetFeatures).Count | Should -Be 0
            Should -Invoke Write-LogMessage -ParameterFilter { $Level -eq 'Error' -and $Message -match 'features exploded' } -Times 1 -Exactly
        }
    }
}
