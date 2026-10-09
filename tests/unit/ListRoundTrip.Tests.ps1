Describe 'Saved application lists round-trip with the package source' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Persistence.ps1','Console/Mode.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        # GUI refresh hook that Save-MyApplicationsList calls after writing; irrelevant to the file.
        function Update-AllUIElements { }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData
    }
    AfterAll {
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }
    BeforeEach {
        $Script:State.DeploymentPolicy = $null
        $Script:State.AllApplications.Clear()
        Mock Test-IsElevatedSession { $true }
        $script:listPath = Join-Path $script:tmp ("list-" + [guid]::NewGuid().ToString('N') + ".json")
    }

    It 'writes the source of each application and the console loader reads it back' {
        $git = [ApplicationInfo]::new('Git', 'Git.Git'); $git.Source = 'winget'; $git.Category = 'Development'; $git.Priority = 'High'
        $store = [ApplicationInfo]::new('Spotify', '9NCBCSZSJRSB'); $store.Source = 'msstore'
        $doc = [UserListDocument]::new(); $doc.DisplayName = 'roundtrip'
        $doc.Applications[$git.PackageId] = $git
        $doc.Applications[$store.PackageId] = $store

        Save-MyApplicationsList -FilePath $script:listPath -Document $doc | Should -BeTrue

        $saved = Get-Content -LiteralPath $script:listPath -Raw -Encoding UTF8 | ConvertFrom-Json
        ($saved.Applications | Where-Object PackageId -eq 'Git.Git').Source | Should -Be 'winget'
        ($saved.Applications | Where-Object PackageId -eq '9NCBCSZSJRSB').Source | Should -Be 'msstore'

        $loaded = Get-ConsoleApplicationsFromJson -InputFilePath $script:listPath
        @($loaded.Errors).Count | Should -Be 0
        ($loaded.Applications | Where-Object PackageId -eq '9NCBCSZSJRSB').Source | Should -Be 'msstore'
    }

    It 'omits the Source field for an application that has none' {
        $app = [ApplicationInfo]::new('Git', 'Git.Git')
        $doc = [UserListDocument]::new(); $doc.DisplayName = 'nosource'
        $doc.Applications[$app.PackageId] = $app
        Save-MyApplicationsList -FilePath $script:listPath -Document $doc | Should -BeTrue
        $saved = Get-Content -LiteralPath $script:listPath -Raw -Encoding UTF8 | ConvertFrom-Json
        @($saved.Applications)[0].PSObject.Properties['Source'] | Should -BeNullOrEmpty
    }

    It 'a list from an older build (no Source field) can still go through the install preflight' {
        $legacy = '{ "SchemaVersion": "1.1", "Applications": [ { "Name": "Git", "PackageId": "Git.Git", "Category": "Dev", "Priority": "High" } ] }'
        [System.IO.File]::WriteAllText($script:listPath, $legacy, (New-Object System.Text.UTF8Encoding $false))
        $loaded = Get-ConsoleApplicationsFromJson -InputFilePath $script:listPath
        @($loaded.Applications).Count | Should -Be 1

        { Test-DeploymentPreflight -Applications @($loaded.Applications) -OperationType Install } | Should -Not -Throw
        (Test-DeploymentPreflight -Applications @($loaded.Applications) -OperationType Install).Passed | Should -BeTrue
    }

    It 'a list containing a plus-sign package id can be saved and loaded' {
        $app = [ApplicationInfo]::new('Notepad++', 'Notepad++.Notepad++'); $app.Source = 'winget'
        $doc = [UserListDocument]::new(); $doc.DisplayName = 'plus'
        $doc.Applications[$app.PackageId] = $app
        Save-MyApplicationsList -FilePath $script:listPath -Document $doc | Should -BeTrue
        $loaded = Get-ConsoleApplicationsFromJson -InputFilePath $script:listPath
        @($loaded.Errors).Count | Should -Be 0
        @($loaded.Applications)[0].PackageId | Should -Be 'Notepad++.Notepad++'
    }
}
