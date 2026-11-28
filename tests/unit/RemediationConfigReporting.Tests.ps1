Describe 'Remediation config and reporting safety' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
        foreach ($m in @(
            'Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1',
            'Core/Config.ps1','App/Security.ps1','Infra/StateStore.ps1','Infra/Reporting.ps1'
        )) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $script:moduleRoot = Get-AppModuleRoot
    }
    BeforeEach {
        $script:tmp = Use-TempAppData
        $Script:State.SettingsFilePath = Join-Path $script:tmp 'settings.json'
        $Script:State.DeploymentHistory = [System.Collections.ArrayList]::new()
        Mock Write-LogMessage {}
    }
    AfterEach {
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) {
            [System.IO.Directory]::Delete($script:tmp, $true)
        }
    }

    It 'rejects a non-object CategoryMappings settings value' {
        [System.IO.File]::WriteAllText($Script:State.SettingsFilePath, '{"CategoryMappings":"precious"}')

        $settings = Get-ApplicationSettings

        $settings.CategoryMappings.ContainsKey('Length') | Should -BeFalse
    }

    It 'merges category mappings from concurrent settings writers' {
        $child = Join-Path $script:tmp 'save-settings-child.ps1'
        $ready = Join-Path $script:tmp 'ready'
        $go = Join-Path $script:tmp 'go'
        @'
param([string]$ModuleRoot, [string]$SettingsPath, [string]$Category, [string]$Ready, [string]$Go)
$ErrorActionPreference = 'Stop'
foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Core/Config.ps1','App/Security.ps1')) {
    . (Join-Path $ModuleRoot $m)
}
$Script:State.SettingsFilePath = $SettingsPath
[System.IO.File]::WriteAllText($Ready, 'ready')
$deadline = [datetime]::UtcNow.AddSeconds(20)
while (-not (Test-Path -LiteralPath $Go) -and [datetime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 25 }
Save-Settings -Settings @{ CategoryMappings = @{ $Category = @($Category) } } -PassThru | Out-Null
'@ | Set-Content -LiteralPath $child -Encoding UTF8
        $hostExe = (Get-Process -Id $PID).Path
        $processes = @()
        try {
            foreach ($category in @('ProcA', 'ProcB')) {
                $categoryReady = "$ready-$category"
                $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$child,$script:moduleRoot,$Script:State.SettingsFilePath,$category,$categoryReady,$go) |
                    ForEach-Object { '"' + $_ + '"' }
                $processes += Start-Process -FilePath $hostExe -ArgumentList $arguments -WindowStyle Hidden -PassThru
            }
            $deadline = [datetime]::UtcNow.AddSeconds(20)
            while (@('ProcA','ProcB' | ForEach-Object { Test-Path -LiteralPath "$ready-$_" }) -contains $false -and [datetime]::UtcNow -lt $deadline) {
                Start-Sleep -Milliseconds 25
            }
            [System.IO.File]::WriteAllText($go, 'go')
            foreach ($process in $processes) {
                if (-not $process.WaitForExit(30000)) { throw 'Settings writer timed out.' }
            }
        }
        finally {
            foreach ($process in $processes) { if (-not $process.HasExited) { $process.Kill() } }
        }

        $settings = Get-ApplicationSettings
        $settings.CategoryMappings.ContainsKey('ProcA') | Should -BeTrue
        $settings.CategoryMappings.ContainsKey('ProcB') | Should -BeTrue
    }

    It 'escapes raw HTML and markdown links in report text' {
        $model = [pscustomobject]@{
            Title = '<img src=x onerror=alert(1)>'
            GeneratedAtUtc = '2026-01-01T00:00:00Z'
            Summary = [ordered]@{ '[link](javascript:bad)' = '<script>bad</script>' }
            Sections = @([pscustomobject]@{ Name = '<h1>bad</h1>'; Columns = @('Name'); Rows = @([pscustomobject]@{ Name = '[x](javascript:bad)' }) })
        }

        $markdown = ConvertTo-ReportMarkdown -Model $model

        $markdown | Should -Not -Match '<img|<script|<h1'
        $markdown | Should -Not -Match '\]\(javascript:'
        $markdown | Should -Match '&lt;img|&lt;script|&lt;h1'
    }

    It 'rejects a report format whose extension does not match' {
        $path = Join-Path $script:tmp 'inventory.txt'

        $result = Export-Report -Data @() -Kind Inventory -Format Html -Path $path

        $result | Should -BeNullOrEmpty
        Test-Path -LiteralPath $path | Should -BeFalse
    }

    It 'preserves an existing report when serialization fails' {
        $path = Join-Path $script:tmp 'inventory.json'
        [System.IO.File]::WriteAllText($path, 'ORIGINAL')
        # Export-Report writes through Write-ReportAtomicFile (temp file + replace), so fail the
        # serialization step itself. Mocking the old Write-Utf8NoBomFile writer here was a no-op
        # that only passed while every report overwrite was failing.
        Mock ConvertTo-Json { throw 'simulated serialization failure' }

        $result = Export-Report -Data @([PSCustomObject]@{ Name = 'A'; PackageId = 'A.App' }) -Kind Inventory -Format Json -Path $path

        $result | Should -BeNullOrEmpty
        [System.IO.File]::ReadAllText($path) | Should -Be 'ORIGINAL'
    }

    It 'returns null instead of success when deployment history parent is missing' {
        $oldPreference = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $result = Export-DeploymentHistory -OutputPath (Join-Path $script:tmp 'missing\history.json')
            $result | Should -BeNullOrEmpty
        }
        finally { $ErrorActionPreference = $oldPreference }
    }

    It 'writes deployment history as BOM-less UTF-8' {
        $Script:State.DeploymentHistory.Add([pscustomobject]@{ PackageId = 'A.App'; Success = $true }) | Out-Null
        $path = Join-Path $script:tmp 'history.json'

        $result = Export-DeploymentHistory -OutputPath $path
        $bytes = [System.IO.File]::ReadAllBytes($path)

        $result | Should -Be $path
        ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
    }
}
