<#
.SYNOPSIS
    Generate a SHA256 hash manifest for module integrity checking.
#>
[CmdletBinding()]
param(
    [string]$ModuleRoot,
    [string]$OutputPath
)

# Resolve defaults in the body, not in the param block: under `powershell.exe -File`,
# $PSScriptRoot is still empty while parameter defaults are evaluated, so the script
# could only ever be run from an interactive session.
if ([string]::IsNullOrWhiteSpace($ModuleRoot)) { $ModuleRoot = Join-Path $PSScriptRoot "..\modules" }
if ([string]::IsNullOrWhiteSpace($OutputPath)) { $OutputPath = Join-Path $PSScriptRoot "..\manifest.json" }

$resolvedModuleRoot = (Resolve-Path -LiteralPath $ModuleRoot -ErrorAction Stop).Path.TrimEnd('\')
# Localization.json drives every UI string, so it must be integrity-verified alongside code.
$files = Get-ChildItem -LiteralPath $resolvedModuleRoot -Recurse -File |
    Where-Object { $_.Extension -in @('.ps1', '.json') -and $_.Name -notlike '._*' }

# The manifest is committed and security-relevant, so it must be byte-reproducible: any clone
# regenerating unchanged modules should produce an identical file, which makes a diff mean "a
# hash actually changed" rather than "someone re-ran the script". A UTC timestamp and the
# generating machine's absolute path both broke that, and neither was ever read --
# Test-ModuleIntegrity consumes only Files. Git already records when and by whom.
$manifest = [ordered]@{
    ModuleRoot = 'modules'
    Files      = @()
}

foreach ($file in $files) {
    $relativePath = $file.FullName.Substring($resolvedModuleRoot.Length + 1).Replace('\', '/')
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    $manifest.Files += [ordered]@{
        Path     = $relativePath
        Hash     = $hash
        Required = $true
        Size     = $file.Length
    }
}

$outputDirectory = Split-Path -Path $OutputPath -Parent
if (-not [string]::IsNullOrWhiteSpace($outputDirectory) -and -not (Test-Path -LiteralPath $outputDirectory)) {
    New-Item -Path $outputDirectory -ItemType Directory -Force | Out-Null
}

# Byte-reproducible on both runtimes: Set-Content -Encoding UTF8 writes a BOM on Windows PowerShell 5.1
# (and none on PowerShell 7), and the line ending of ConvertTo-Json output follows the host. The committed
# file is BOM-less with CRLF endings (.gitattributes), so write exactly that.
$json = ($manifest | ConvertTo-Json -Depth 4) -replace "\r?\n", "`r`n"
$fullOutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
[System.IO.File]::WriteAllText($fullOutputPath, $json, (New-Object System.Text.UTF8Encoding($false)))
Write-Host "Generated manifest with $($manifest.Files.Count) files at $OutputPath"
