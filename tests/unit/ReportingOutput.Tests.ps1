Describe 'Report export output' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Reporting.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $env:WINGETAPP_TELEMETRY_OPTOUT = '1'
        $script:tmp = Use-TempAppData
        $script:apps = @(
            [PSCustomObject]@{ Name = 'Git'; PackageId = 'Git.Git'; CurrentVersion = '2.55.0'; Publisher = 'The Git Development Community' }
            [PSCustomObject]@{ Name = 'Notepad++'; PackageId = 'Notepad++.Notepad++'; CurrentVersion = '8.9'; Publisher = '' }
        )
    }
    AfterAll {
        Remove-Item Env:\WINGETAPP_TELEMETRY_OPTOUT -ErrorAction SilentlyContinue
        Restore-TempAppData
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) { [System.IO.Directory]::Delete($script:tmp, $true) }
    }

    It 'writes JSON and SBOM files without a byte-order mark (strict JSON readers reject one)' -ForEach @(
        @{ Format = 'Json' }
        @{ Format = 'Spdx' }
        @{ Format = 'CycloneDx' }
    ) {
        $path = Join-Path $script:tmp ("report-$Format.json")
        $written = Export-Report -Data $script:apps -Kind Inventory -Format $Format -Path $path
        $written | Should -Not -BeNullOrEmpty
        $bytes = [System.IO.File]::ReadAllBytes($written)
        $bytes.Length | Should -BeGreaterThan 3
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
        { [System.Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json } | Should -Not -Throw
    }

    It 'declares the SPDX packages as not file-analysed, as SPDX 2.3 requires without a verification code' {
        $json = ConvertTo-SpdxSbom -Applications $script:apps | ConvertFrom-Json
        @($json.packages).Count | Should -Be 2
        foreach ($package in @($json.packages)) {
            # -BeFalse alone would also accept a missing property ($null), so require it explicitly.
            $package.PSObject.Properties['filesAnalyzed'] | Should -Not -BeNullOrEmpty
            $package.filesAnalyzed | Should -BeOfType ([bool])
            $package.filesAnalyzed | Should -BeFalse
        }
    }

    It 'neutralizes spreadsheet formulas in CSV cells' {
        $model = [PSCustomObject]@{
            Sections = @([PSCustomObject]@{
                Columns = @('Name', 'PackageId')
                Rows = @([PSCustomObject]@{ Name = '=1+1'; PackageId = '@SUM(A1)' })
            })
        }

        $csv = ConvertTo-ReportCsv -Model $model
        $row = @($csv | ConvertFrom-Csv)[0]

        $row.Name | Should -Be "'=1+1"
        $row.PackageId | Should -Be "'@SUM(A1)"
    }

    It 'produces an SBOM with zero packages for an empty inventory' {
        $json = ConvertTo-SpdxSbom -Applications @() | ConvertFrom-Json
        @($json.packages).Count | Should -Be 0
    }
}
