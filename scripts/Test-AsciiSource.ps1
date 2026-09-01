<#
.SYNOPSIS
    Fails when any PowerShell source file contains a non-ASCII byte.
.DESCRIPTION
    Reads each .ps1 file as raw bytes and reports any byte greater than 127,
    including a UTF-8 BOM. Byte-level scanning is deliberate: a text-mode search
    cannot see a BOM, and Windows PowerShell 5.1 decodes BOM-less files as ANSI,
    so non-ASCII source is silently corrupted rather than rejected.
.PARAMETER Path
    Directory to scan recursively. Defaults to the repository root.
.PARAMETER PassThru
    Emit violation objects instead of formatted text.
#>
[CmdletBinding()]
param(
    [string]$Path,
    [switch]$PassThru
)

# Resolve the default in the body, not in the param block: under `powershell.exe -File`,
# $PSScriptRoot is still empty while parameter defaults are evaluated.
if ([string]::IsNullOrWhiteSpace($Path)) {
    $Path = Join-Path $PSScriptRoot '..'
}

$resolved = (Resolve-Path -LiteralPath $Path).Path
$files = Get-ChildItem -LiteralPath $resolved -Recurse -Filter '*.ps1' -File |
    Where-Object { $_.Name -notlike '._*' -and $_.FullName -notmatch '\\\.git\\' }

$violations = New-Object System.Collections.Generic.List[object]

foreach ($file in $files) {
    $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
    if ($bytes.Length -eq 0) { continue }

    $line = 1
    $lineStart = 0
    $reportedOnLine = -1

    for ($i = 0; $i -lt $bytes.Length; $i++) {
        if ($bytes[$i] -eq 10) {
            $line++
            $lineStart = $i + 1
            continue
        }
        if ($bytes[$i] -gt 127 -and $reportedOnLine -ne $line) {
            $reportedOnLine = $line
            $end = $lineStart
            while ($end -lt $bytes.Length -and $bytes[$end] -ne 10) { $end++ }
            $text = [System.Text.Encoding]::UTF8.GetString($bytes, $lineStart, $end - $lineStart).TrimEnd("`r")
            $violations.Add([PSCustomObject]@{
                File = $file.FullName
                Line = $line
                Text = $text
            })
        }
    }
}

if ($PassThru) {
    $violations
}
else {
    foreach ($v in $violations) {
        Write-Output ("{0}:{1}: {2}" -f $v.File, $v.Line, $v.Text)
    }
}

if ($violations.Count -gt 0) { exit 1 }
exit 0
