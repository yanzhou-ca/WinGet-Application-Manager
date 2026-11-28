# Reporting.ps1 - report/SBOM export framework.
# A data kind (Plan/Apply/Inventory) projects to a generic ReportModel; a format renders it.
# Export-Report is the single path-safe entry point.
# See docs/superpowers/specs/2026-06-16-export-framework-design.md

<#
.SYNOPSIS
    Maps a report/SBOM format name to its canonical file extension.
#>
function Get-ReportFileExtension {
    [CmdletBinding()]
    [OutputType([System.String])]
    param([Parameter(Mandatory)][ValidateSet('Json','Csv','Html','Markdown','Spdx','CycloneDx')][string]$Format)
    switch ($Format) {
        'Json'      { '.json' }
        'Csv'       { '.csv' }
        'Html'      { '.html' }
        'Markdown'  { '.md' }
        'Spdx'      { '.spdx.json' }
        'CycloneDx' { '.cdx.json' }
    }
}

<#
.SYNOPSIS
    Projects a console deployment Plan object into a generic ReportModel.
#>
function ConvertTo-PlanReportModel {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Plan)

    $summary = [ordered]@{
        PlanId          = $Plan.PlanId
        OperationType   = $Plan.OperationType
        Ring            = $Plan.Ring
        RingPercent     = $Plan.RingPercent
        RequestedCount  = $Plan.RequestedCount
        EligibleCount   = $Plan.EligibleCount
        SkippedCount    = $Plan.SkippedCount
        UnresolvedCount = $Plan.UnresolvedCount
        PreflightPassed = $Plan.Preflight.Passed
    }

    $itemRows = foreach ($item in @($Plan.Items)) {
        [PSCustomObject]@{
            PackageId        = $item.PackageId
            Source           = $item.Source
            CurrentVersion   = $item.CurrentVersion
            AvailableVersion = $item.AvailableVersion
            IsInstalled      = $item.IsInstalled
            HasUpdate        = $item.HasUpdate
            Eligible         = $item.Eligible
            Reason           = $item.Reason
        }
    }

    $sections = [System.Collections.Generic.List[object]]::new()
    $sections.Add([PSCustomObject]@{
        Name    = 'Items'
        Columns = @('PackageId','Source','CurrentVersion','AvailableVersion','IsInstalled','HasUpdate','Eligible','Reason')
        Rows    = @($itemRows)
    })
    if (@($Plan.UnresolvedPackageIds).Count -gt 0) {
        $sections.Add([PSCustomObject]@{ Name = 'Unresolved'; Columns = @('PackageId'); Rows = @(@($Plan.UnresolvedPackageIds) | ForEach-Object { [PSCustomObject]@{ PackageId = $_ } }) })
    }
    if (@($Plan.Warnings).Count -gt 0) {
        $sections.Add([PSCustomObject]@{ Name = 'Warnings'; Columns = @('Warning'); Rows = @(@($Plan.Warnings) | ForEach-Object { [PSCustomObject]@{ Warning = $_ } }) })
    }

    [PSCustomObject]@{
        Title          = "Deployment Plan ($($Plan.OperationType))"
        Kind           = 'Plan'
        GeneratedAtUtc = $Plan.GeneratedAtUtc
        Summary        = $summary
        Sections       = $sections.ToArray()
    }
}

<#
.SYNOPSIS
    Projects a console OR GUI apply report into a generic ReportModel.
.DESCRIPTION
    Reads the report's .Results collection and copies any present summary fields, so both the console
    applyReport object and the GUI operation report map through the same projection.
#>
function ConvertTo-ApplyReportModel {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Report)

    $summary = [ordered]@{}
    foreach ($field in 'RunId','PlanId','OperationType','AttemptedCount','SuccessCount','FailureCount','BlockedByPreflight','ResumedFromCheckpoint') {
        if ($Report.PSObject.Properties[$field]) { $summary[$field] = $Report.$field }
    }

    $rows = foreach ($r in @($Report.Results)) {
        [PSCustomObject]@{ Name = $r.Name; PackageId = $r.PackageId; Success = $r.Success; ExitCode = $r.ExitCode; DurationMs = $r.DurationMs; ErrorMessage = $r.ErrorMessage }
    }

    $opType = if ($Report.PSObject.Properties['OperationType']) { $Report.OperationType } else { '' }
    $generated = if ($Report.PSObject.Properties['GeneratedAtUtc']) { $Report.GeneratedAtUtc } else { [datetime]::UtcNow.ToString('o') }

    [PSCustomObject]@{
        Title          = ("Apply Report ($opType)").Trim()
        Kind           = 'Apply'
        GeneratedAtUtc = $generated
        Summary        = $summary
        Sections       = @([PSCustomObject]@{ Name = 'Results'; Columns = @('Name','PackageId','Success','ExitCode','DurationMs','ErrorMessage'); Rows = @($rows) })
    }
}

<#
.SYNOPSIS
    Projects an installed-application inventory into a generic ReportModel.
#>
function ConvertTo-InventoryReportModel {
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Applications = @())

    $rows = foreach ($app in $Applications) {
        $version = if ($app.PSObject.Properties['CurrentVersion'] -and $app.CurrentVersion) { $app.CurrentVersion }
                   elseif ($app.PSObject.Properties['Version']) { $app.Version } else { '' }
        [PSCustomObject]@{
            Name      = $app.Name
            PackageId = $app.PackageId
            Version   = $version
            Publisher = $app.Publisher
            Source    = $app.Source
            Category  = if ($app.PSObject.Properties['Category']) { $app.Category } else { '' }
        }
    }

    [PSCustomObject]@{
        Title          = 'Installed Applications'
        Kind           = 'Inventory'
        GeneratedAtUtc = [datetime]::UtcNow.ToString('o')
        Summary        = [ordered]@{ Count = @($rows).Count; MachineName = $env:COMPUTERNAME }
        Sections       = @([PSCustomObject]@{ Name = 'Applications'; Columns = @('Name','PackageId','Version','Publisher','Source','Category'); Rows = @($rows) })
    }
}

<#
.SYNOPSIS
    Renders the primary section of a ReportModel as CSV.
#>
function ConvertTo-ReportCsv {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Model)
    $section = @($Model.Sections)[0]
    if (-not $section) { return '' }
    $columns = @($section.Columns)
    if (@($section.Rows).Count -eq 0) { return ('"' + ($columns -join '","') + '"') }
    $projected = foreach ($row in @($section.Rows)) {
        $safe = [ordered]@{}
        foreach ($column in $columns) {
            $value = $row.$column
            if ($value -is [string] -and $value -match '^\s*[=+\-@]') { $value = "'" + $value }
            $safe[$column] = $value
        }
        [PSCustomObject]$safe
    }
    (@($projected) | ConvertTo-Csv -NoTypeInformation) -join "`r`n"
}

<#
.SYNOPSIS
    Renders a ReportModel (summary + all sections) as a self-contained HTML document.
#>
function ConvertTo-ReportHtml {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Model)
    $esc = { param($v) [System.Net.WebUtility]::HtmlEncode([string]$v) }
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('<!DOCTYPE html><html><head><meta charset="utf-8">')
    [void]$sb.AppendLine('<style>body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#201f1e}h1{font-size:22px}h2{font-size:16px;margin-top:24px}table{border-collapse:collapse;width:100%;margin:8px 0}th,td{border:1px solid #d2d0ce;padding:6px 10px;text-align:left;font-size:13px}th{background:#f3f2f1}tr:nth-child(even){background:#faf9f8}.summary td{border:none;padding:2px 12px 2px 0}</style></head><body>')
    [void]$sb.AppendLine("<h1>$(& $esc $Model.Title)</h1>")
    [void]$sb.AppendLine("<p>Generated: $(& $esc $Model.GeneratedAtUtc)</p>")
    [void]$sb.AppendLine('<table class="summary">')
    foreach ($key in $Model.Summary.Keys) { [void]$sb.AppendLine("<tr><td><b>$(& $esc $key)</b></td><td>$(& $esc $Model.Summary[$key])</td></tr>") }
    [void]$sb.AppendLine('</table>')
    foreach ($section in @($Model.Sections)) {
        [void]$sb.AppendLine("<h2>$(& $esc $section.Name)</h2><table><thead><tr>")
        foreach ($col in @($section.Columns)) { [void]$sb.AppendLine("<th>$(& $esc $col)</th>") }
        [void]$sb.AppendLine('</tr></thead><tbody>')
        foreach ($row in @($section.Rows)) {
            [void]$sb.AppendLine('<tr>')
            foreach ($col in @($section.Columns)) { [void]$sb.AppendLine("<td>$(& $esc $row.$col)</td>") }
            [void]$sb.AppendLine('</tr>')
        }
        [void]$sb.AppendLine('</tbody></table>')
    }
    [void]$sb.AppendLine('</body></html>')
    $sb.ToString()
}

<#
.SYNOPSIS
    Renders a ReportModel (summary list + section tables) as GitHub-flavored Markdown.
#>
function ConvertTo-MarkdownSafeText {
    [CmdletBinding()]
    param([AllowNull()]$Value)

    $text = ([string]$Value) -replace '[\r\n]+', ' '
    $text = $text.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;')
    return ($text -replace '([\\`*_{}\[\]()#+\-.!|])', '\$1')
}

function ConvertTo-ReportMarkdown {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Model)
    $esc = { param($v) ConvertTo-MarkdownSafeText -Value $v }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("# $(& $esc $Model.Title)"); $lines.Add(''); $lines.Add("_Generated: $(& $esc $Model.GeneratedAtUtc)_"); $lines.Add('')
    $lines.Add('## Summary'); $lines.Add('')
    foreach ($key in $Model.Summary.Keys) { $lines.Add("- **$(& $esc $key)**: $(& $esc $Model.Summary[$key])") }
    foreach ($section in @($Model.Sections)) {
        $lines.Add(''); $lines.Add("## $(& $esc $section.Name)"); $lines.Add('')
        $cols = @($section.Columns | ForEach-Object { & $esc $_ })
        $lines.Add('| ' + ($cols -join ' | ') + ' |')
        $lines.Add('| ' + (($cols | ForEach-Object { '---' }) -join ' | ') + ' |')
        foreach ($row in @($section.Rows)) {
            $cells = foreach ($col in @($section.Columns)) { & $esc $row.$col }
            $lines.Add('| ' + ($cells -join ' | ') + ' |')
        }
    }
    ($lines -join "`r`n")
}

<#
.SYNOPSIS
    Produces an SPDX 2.3 SBOM (JSON) from an installed-application inventory. Licenses are NOASSERTION (MVP).
#>
function ConvertTo-SpdxSbom {
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Applications = @(), [string]$DocumentName = 'WinGet-Inventory')
    $created = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $packages = foreach ($app in $Applications) {
        $version = if ($app.PSObject.Properties['CurrentVersion'] -and $app.CurrentVersion) { $app.CurrentVersion } elseif ($app.PSObject.Properties['Version']) { $app.Version } else { 'NOASSERTION' }
        [ordered]@{
            SPDXID           = 'SPDXRef-Package-' + (([string]$app.PackageId) -replace '[^A-Za-z0-9.\-]','-')
            name             = [string]$app.Name
            versionInfo      = [string]$version
            downloadLocation = 'NOASSERTION'
            # SPDX 2.3 defaults filesAnalyzed to true, which would require a package verification
            # code; an inventory of installed products never analyses files.
            filesAnalyzed    = $false
            supplier         = if ($app.Publisher) { "Organization: $($app.Publisher)" } else { 'NOASSERTION' }
            licenseConcluded = 'NOASSERTION'
            licenseDeclared  = 'NOASSERTION'
            externalRefs     = @([ordered]@{ referenceCategory = 'PACKAGE-MANAGER'; referenceType = 'purl'; referenceLocator = "pkg:winget/$($app.PackageId)" })
        }
    }
    ([ordered]@{
        spdxVersion       = 'SPDX-2.3'
        dataLicense       = 'CC0-1.0'
        SPDXID            = 'SPDXRef-DOCUMENT'
        name              = $DocumentName
        documentNamespace = "urn:winget-app-manager:$([guid]::NewGuid().ToString())"
        creationInfo      = [ordered]@{ created = $created; creators = @('Tool: WinGet-Application-Manager') }
        packages          = @($packages)
    }) | ConvertTo-Json -Depth 8
}

<#
.SYNOPSIS
    Produces a CycloneDX 1.5 SBOM (JSON) from an installed-application inventory.
#>
function ConvertTo-CycloneDxSbom {
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Applications = @())
    $timestamp = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $components = foreach ($app in $Applications) {
        $version = if ($app.PSObject.Properties['CurrentVersion'] -and $app.CurrentVersion) { $app.CurrentVersion } elseif ($app.PSObject.Properties['Version']) { $app.Version } else { '' }
        $comp = [ordered]@{ type = 'application'; name = [string]$app.Name; version = [string]$version; purl = "pkg:winget/$($app.PackageId)"; 'bom-ref' = "pkg:winget/$($app.PackageId)" }
        if ($app.Publisher) { $comp['publisher'] = [string]$app.Publisher }
        $comp
    }
    ([ordered]@{
        bomFormat   = 'CycloneDX'
        specVersion = '1.5'
        version     = 1
        metadata    = [ordered]@{ timestamp = $timestamp; tools = @([ordered]@{ vendor = 'WinGet-Application-Manager'; name = 'winget-gui-manager' }) }
        components  = @($components)
    }) | ConvertTo-Json -Depth 8
}

# Tabular format registry: format name -> serializer over a ReportModel. Adding a tabular format = one entry.
$Script:ReportFormatters = @{
    Csv      = { param($Model) ConvertTo-ReportCsv -Model $Model }
    Html     = { param($Model) ConvertTo-ReportHtml -Model $Model }
    Markdown = { param($Model) ConvertTo-ReportMarkdown -Model $Model }
}

<#
.SYNOPSIS
    Internal: projects a domain object into a ReportModel based on its kind.
#>
function ConvertTo-ReportModel {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Data, [Parameter(Mandatory)][string]$Kind)
    switch ($Kind) {
        'Plan'      { return ConvertTo-PlanReportModel -Plan $Data }
        'Apply'     { return ConvertTo-ApplyReportModel -Report $Data }
        'Inventory' { return ConvertTo-InventoryReportModel -Applications @($Data) }
        default     { throw "Unknown report kind: $Kind" }
    }
}

<#
.SYNOPSIS
    Single path-safe entry point: serialize a Plan/Apply/Inventory object to the chosen format and write it.
.DESCRIPTION
    Json is a raw passthrough (back-compat). Csv/Html/Markdown render via the ReportModel registry.
    Spdx/CycloneDx render the raw inventory and are only valid for -Kind Inventory.
    Returns the written path on success, or $null (with a logged error) on failure.
#>
function Write-ReportAtomicFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )

    $tempPath = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    $stream = $null
    $writer = $null
    try {
        $stream = [System.IO.FileStream]::new($tempPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $writer = [System.IO.StreamWriter]::new($stream, (New-Object System.Text.UTF8Encoding($false)))
        $writer.Write($Content)
        $writer.Flush()
        $stream.Flush($true)
        $writer.Dispose()
        $writer = $null
        $stream.Dispose()
        $stream = $null
        if (Test-Path -LiteralPath $Path) {
            # A direct [IO.File]::Replace($a, $b, $null) call binds $null as "" (no-backup must be a
            # real null) and throws "path is not of a legal form" / "path is empty" on every overwrite.
            # Invoking through reflection passes a true null on Windows PowerShell and PowerShell 7.
            $replace = [System.IO.File].GetMethod('Replace', [System.Type[]]@([string], [string], [string]))
            $null = $replace.Invoke($null, [object[]]@($tempPath, $Path, $null))
        }
        else {
            [System.IO.File]::Move($tempPath, $Path)
        }
        $tempPath = $null
    }
    finally {
        if ($writer) { $writer.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($tempPath -and (Test-Path -LiteralPath $tempPath)) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
    }
}

function Export-Report {
    [CmdletBinding()]
    [OutputType([System.String])]
    param(
        [Parameter(Mandatory)]$Data,
        [Parameter(Mandatory)][ValidateSet('Plan','Apply','Inventory')][string]$Kind,
        [Parameter(Mandatory)][ValidateSet('Json','Csv','Html','Markdown','Spdx','CycloneDx')][string]$Format,
        [Parameter(Mandatory)][string]$Path
    )
    try {
        if ($Format -in @('Spdx','CycloneDx') -and $Kind -ne 'Inventory') {
            throw "Format '$Format' is only valid for Kind 'Inventory' (got '$Kind')."
        }

        $resolvedPath = [System.IO.Path]::GetFullPath($Path)
        if (Get-Command -Name Test-SafePathPolicy -ErrorAction SilentlyContinue) {
            $resolvedPath = Test-SafePathPolicy -Path $resolvedPath -AllowNonExisting
        }
        else {
            throw "Security module not loaded: Test-SafePathPolicy is unavailable. Cannot validate output path safely."
        }
        $expectedExtension = switch ($Format) {
            'Csv' { '.csv' }
            'Html' { '.html' }
            'Markdown' { '.md' }
            default { '.json' }
        }
        if ([System.IO.Path]::GetExtension($resolvedPath) -ine $expectedExtension) {
            throw "Report format '$Format' requires extension '$expectedExtension'."
        }
        $parent = Split-Path -Path $resolvedPath -Parent
        if ($parent -and -not (Test-Path -LiteralPath $parent)) { $null = New-Item -Path $parent -ItemType Directory -Force }

        switch ($Format) {
            'Json'      { $content = $Data | ConvertTo-Json -Depth 10 }
            'Spdx'      { $content = ConvertTo-SpdxSbom -Applications @($Data) }
            'CycloneDx' { $content = ConvertTo-CycloneDxSbom -Applications @($Data) }
            default {
                $model = ConvertTo-ReportModel -Data $Data -Kind $Kind
                $content = & $Script:ReportFormatters[$Format] $model
            }
        }

        Write-ReportAtomicFile -Path $resolvedPath -Content ([string]$content)
        Write-LogMessage "Wrote $Kind report ($Format) to: $resolvedPath" -Level Success
        return $resolvedPath
    }
    catch {
        Write-LogMessage "Failed to export $Kind report ($Format): $($_.Exception.Message)" -Level Error
        return $null
    }
}
