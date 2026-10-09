function Protect-SecretText {
    [CmdletBinding()]
    [OutputType([System.String])]
    param([AllowNull()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) {
        return $Text
    }

    $redacted = $Text
    $redacted = $redacted -replace '(?i)(Authorization\s*:\s*(?:Bearer|Basic)\s+)[^\s;]+', '$1<redacted>'
    $redacted = $redacted -replace '(?i)((?:token|password|secret|apikey|api_key|access_token)\s*[=:]\s*)[^\s;]+', '$1<redacted>'
    $redacted = $redacted -replace '(?i)(https?://)([^:/\s]+):([^@\s]+)@', '$1$2:<redacted>@'
    return $redacted
}

function Protect-WinGetArgumentsForLog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Arguments)

    $redactedArgs = [System.Collections.Generic.List[string]]::new()
    $sensitiveSwitches = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@('--header', '--authentication-account', '--authentication-mode', '--token', '--password'),
        [System.StringComparer]::OrdinalIgnoreCase
    )

    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $arg = [string]$Arguments[$i]
        if ($sensitiveSwitches.Contains($arg)) {
            [void]$redactedArgs.Add($arg)
            if ($i + 1 -lt $Arguments.Count) {
                $i++
                [void]$redactedArgs.Add('<redacted>')
            }
            continue
        }

        $inlineSensitive = $false
        foreach ($switchName in $sensitiveSwitches) {
            if ($arg.StartsWith("$switchName=", [System.StringComparison]::OrdinalIgnoreCase)) {
                [void]$redactedArgs.Add("$switchName=<redacted>")
                $inlineSensitive = $true
                break
            }
        }
        if ($inlineSensitive) {
            continue
        }

        [void]$redactedArgs.Add((Protect-SecretText -Text $arg))
    }

    return $redactedArgs.ToArray()
}

<#
.SYNOPSIS
    Writes a log message with timestamp and level to console, file, and GUI.
.DESCRIPTION
    Logs messages with color-coded output (Info/Success/Warning/Error) and optional GUI status updates.
    Supports file logging with thread-safe mutex, observability integration, and popup notifications.
.PARAMETER Message
    The message content to log.
.PARAMETER Level
    Log level: Info, Success, Warning, or Error. Defaults to Info.
.PARAMETER ShowInGUI
    Whether to update GUI status message. Defaults to true.
.PARAMETER ShowPopup
    Whether to show an error popup. Defaults to false.
#>
function Write-LogMessage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet("Info", "Success", "Warning", "Error")][string]$Level = "Info",
        [bool]$ShowInGUI = $true,
        [bool]$ShowPopup = $false
    )

    $colorMap = @{ Info = "Cyan"; Success = "Green"; Warning = "Yellow"; Error = "Red" }
    $safeMessage = Protect-SecretText -Text $Message
    $formattedMessage = "[$(Get-Date -Format 'HH:mm:ss')] [$Level] $safeMessage"

    # Cache command availability checks without making logging depend on state initialization.
    $commandCache = $null
    try {
        if (-not $Script:State) {
            $Script:State = @{ _CommandCache = @{} }
        }

        if (-not $Script:State._CommandCache) {
            $initMutexName = "Global\WinGetAppManagerCacheInit"
            $initMutex = [System.Threading.Mutex]::new($false, $initMutexName)
            $initMutexAcquired = $false
            try {
                try {
                    $initMutexAcquired = $initMutex.WaitOne(500)
                }
                catch [System.Threading.AbandonedMutexException] {
                    $initMutexAcquired = $true
                    Write-Debug "Command cache init mutex was abandoned; continuing with acquired mutex."
                }

                if ($initMutexAcquired -and -not $Script:State._CommandCache) {
                    if ($Script:State -is [hashtable]) {
                        $Script:State['_CommandCache'] = @{}
                    }
                    elseif ($Script:State.PSObject.Properties.Name -contains '_CommandCache') {
                        $Script:State._CommandCache = @{}
                    }
                    else {
                        $Script:State | Add-Member -MemberType NoteProperty -Name _CommandCache -Value @{} -Force
                    }
                }
                elseif (-not $initMutexAcquired) {
                    Write-Debug "Command cache init mutex timed out; using fallback command cache."
                }
            }
            finally {
                if ($initMutexAcquired) {
                    $initMutex.ReleaseMutex()
                }
                if ($initMutex) { $initMutex.Dispose() }
            }
        }

        if ($Script:State._CommandCache) {
            $commandCache = $Script:State._CommandCache
        }
    }
    catch {
        Write-Debug "Command cache initialization failed: $($_.Exception.Message)"
    }

    if (-not $commandCache) {
        if (-not $Script:CommandCacheFallback) {
            $Script:CommandCacheFallback = @{}
        }
        $commandCache = $Script:CommandCacheFallback
    }

    if (-not $commandCache.ContainsKey('Initialize-Observability')) {
        $commandCache['Initialize-Observability'] = [bool](Get-Command -Name Initialize-Observability -ErrorAction SilentlyContinue)
    }

    if ($commandCache['Initialize-Observability']) {
        if (-not $Script:State.Observability.Initialized) {
            Initialize-Observability
        }
    }

    # File Logging Support
    try {
        if (-not $Script:State.LogFilePath) {
            # Validate and sanitize PID before use in path
            $sanitizedPid = if ($PID -match '^\d+$') { $PID } else { [System.Diagnostics.Process]::GetCurrentProcess().Id }
            $safeDate = Get-Date -Format 'yyyyMMdd'

            # Use unique log file per session with PID to avoid multi-user conflicts
            $logDir = Join-Path $env:TEMP "WinGetAppManager"
            # Race condition fix: Use New-Item -Force instead of Test-Path + New-Item
            $null = New-Item -Path $logDir -ItemType Directory -Force -ErrorAction SilentlyContinue
            $Script:State.LogFilePath = Join-Path $logDir "winget-gui-manager-$sanitizedPid-$safeDate.log"
        }
        # Thread-safe logging: Use mutex for concurrent access
        $sanitizedPidForMutex = if ($PID -match '^\d+$') { $PID } else { [System.Diagnostics.Process]::GetCurrentProcess().Id }
        $mutexName = "Global\WinGetAppManagerLog-$sanitizedPidForMutex"
        $mutex = $null
        $mutexAcquired = $false
        try {
            $mutex = [System.Threading.Mutex]::new($false, $mutexName)
            try {
                $mutexAcquired = $mutex.WaitOne(1000)
            }
            catch [System.Threading.AbandonedMutexException] {
                $mutexAcquired = $true
                Write-Debug "Log mutex was abandoned; continuing with acquired mutex."
            }
            if (-not $mutexAcquired) {
                Write-Debug "Log mutex timed out; writing log entry without mutex fallback."
            }

            Add-Content -Path $Script:State.LogFilePath -Value $formattedMessage -Encoding UTF8 -ErrorAction Stop
        }
        finally {
            if ($mutexAcquired) {
                $mutex.ReleaseMutex()
            }
            if ($mutex) { $mutex.Dispose() }
        }
    }
    catch {
        Write-Debug "File log write failed: $($_.Exception.Message)"
    }

    Write-Host $formattedMessage -ForegroundColor $colorMap[$Level]
    Write-Debug "LOG: [$Level] $safeMessage"

    # Use cached command check
    if (-not $commandCache.ContainsKey('Add-ObservabilityMetric')) {
        $commandCache['Add-ObservabilityMetric'] = [bool](Get-Command -Name Add-ObservabilityMetric -ErrorAction SilentlyContinue)
    }

    if ($commandCache['Add-ObservabilityMetric']) {
        switch ($Level) {
            "Info" { Add-ObservabilityMetric -MetricName "LogInfoCount" }
            "Success" { Add-ObservabilityMetric -MetricName "LogSuccessCount" }
            "Warning" { Add-ObservabilityMetric -MetricName "LogWarningCount" }
            "Error" { Add-ObservabilityMetric -MetricName "LogErrorCount" }
        }
    }

    # Use cached command check
    if (-not $commandCache.ContainsKey('Write-ObservabilityEvent')) {
        $commandCache['Write-ObservabilityEvent'] = [bool](Get-Command -Name Write-ObservabilityEvent -ErrorAction SilentlyContinue)
    }

    if ($commandCache['Write-ObservabilityEvent']) {
        Write-ObservabilityEvent -EventType "log.message" -Level $Level -Message $safeMessage -Data @{
            ShowInGUI = $ShowInGUI
            ShowPopup = $ShowPopup
        }
    }

    if ($ShowInGUI -and $Script:State.GUI.StatusMessage) {
        try {
            $Script:State.GUI.StatusMessage.Text = $safeMessage
            $effectiveColors = [AppConfiguration]::GetEffectiveColors()
            # Cache BrushConverter instead of creating new instances
            if (-not $Script:State.GUI.BrushConverter) {
                $Script:State.GUI.BrushConverter = [System.Windows.Media.BrushConverter]::new()
            }
            $brushConverter = $Script:State.GUI.BrushConverter
            $brush = $brushConverter.ConvertFromString($effectiveColors.TextSecondary)
            switch ($Level) {
                "Error" { $brush = $brushConverter.ConvertFromString($effectiveColors.ErrorText) }
                "Warning" { $brush = $brushConverter.ConvertFromString($effectiveColors.WarningText) }
                "Success" { $brush = $brushConverter.ConvertFromString($effectiveColors.SuccessText) }
            }
            $Script:State.GUI.StatusMessage.Foreground = $brush
        }
        catch { Write-Debug "GUI status update failed: $($_.Exception.Message)" }
    }

    if ($ShowPopup -and $Script:State.GUI.Window -and $Level -eq "Error") {
        try {
            [System.Windows.MessageBox]::Show($Script:State.GUI.Window, $safeMessage, "Error", "OK", "Error")
        }
        catch {
            Write-Debug "Popup notification failed: $($_.Exception.Message)"
        }
    }

}

<#
.SYNOPSIS
    Tests whether a string has the shape of a WinGet package identifier.
.DESCRIPTION
    The single definition of "looks like a package id", shared by the search/list parsers and by every
    script exporter. Letters, digits, '.', '_', '-' and '+' (Notepad++.Notepad++,
    Microsoft.VCRedist.2015+.x64), at least two characters, starting with a letter or digit. The
    pattern is anchored with \z so a trailing newline cannot slip through.
.PARAMETER PackageId
    The candidate identifier.
#>
function Test-WinGetPackageIdFormat {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param([AllowNull()][AllowEmptyString()][string]$PackageId)

    if ([string]::IsNullOrWhiteSpace($PackageId)) {
        return $false
    }
    return [bool]($PackageId -match '^[A-Za-z0-9][A-Za-z0-9._+-]+\z')
}

<#
.SYNOPSIS
    Validates a WinGet package ID for security and format compliance.
.DESCRIPTION
    Checks package ID against patterns for ARP/MSIX identifiers, UUIDs, and valid WinGet naming rules.
    Optionally enforces source policy if deployment policy is configured.
.PARAMETER PackageId
    The package identifier to validate.
.PARAMETER Source
    The package source. Used for source policy validation.
.PARAMETER EnforceSourcePolicy
    Switch to enable source policy validation against deployment policy.
#>
function Test-ValidWinGetPackage {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [string]$Source = "unknown",
        [switch]$EnforceSourcePolicy
    )

    if ($PackageId -match '^(ARP|MSIX)\|' -or $PackageId -match '^\{[\w-]{8}-[\w-]{4}-[\w-]{4}-[\w-]{4}-[\w-]{12}\}$') {
        return $false
    }

    if (-not (Test-WinGetPackageIdFormat -PackageId $PackageId)) {
        return $false
    }

    $normalizedSource = "unknown"
    if (-not [string]::IsNullOrWhiteSpace($Source)) {
        $normalizedSource = $Source.Trim().ToLower()
    }

    if ($EnforceSourcePolicy -and (Get-Command -Name Get-DeploymentPolicy -ErrorAction SilentlyContinue)) {
        try {
            $policy = Get-DeploymentPolicy
            if (($policy.AllowedSources -and $policy.AllowedSources.Count -gt 0) -or ($policy.AllowedSourcePatterns -and $policy.AllowedSourcePatterns.Count -gt 0)) {
                if (-not (Test-SourcePolicyMatch -Source $normalizedSource -AllowedSources $policy.AllowedSources -AllowedPatterns $policy.AllowedSourcePatterns)) {
                    return $false
                }
            }
        }
        catch {
            Write-Debug "Source policy validation failed for package '$PackageId': $($_.Exception.Message)"
            return $false
        }
    }

    return $true

}

<#
.SYNOPSIS
    Validates command arguments for unsafe characters and patterns.
.DESCRIPTION
    Ensures arguments are safe for shell execution by checking for control characters,
    shell metacharacters, Unicode control characters, and path traversal attempts.
.PARAMETER Arguments
    Array of string arguments to validate.
#>
function Test-ArgumentSafety {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param([Parameter(Mandatory)][AllowEmptyString()][string[]]$Arguments)

    Write-Debug "Validating argument safety for: $((Protect-WinGetArgumentsForLog -Arguments $Arguments) -join ' ')"

    # Allow Unicode letters/marks/digits so non-ASCII search terms (CJK, accented Latin, etc.)
    # are accepted -- an ASCII-only allowlist here silently rejected e.g. Chinese queries. Shell
    # metacharacters, control characters, and path traversal are still rejected by the dedicated
    # checks above, so widening the letter/digit class does not weaken argument safety.
    #
    # Arguments are handed to winget.exe through ProcessStartInfo (UseShellExecute = $false) and
    # quoted by ConvertTo-WinGetArgumentString, so no shell ever interprets them. '&', parentheses,
    # apostrophes and brackets are therefore ordinary characters (AT&T, "Visual Studio (2022)",
    # O'Reilly, C:\Program Files (x86)\...). Command separators, redirection, braces and backticks
    # stay rejected because the same values are also embedded in generated scripts.
    $safeValuePattern = '^[\p{L}\p{M}\p{N}\._\-:/\\@=,+%\*\?&#\s''\(\)\[\]~]+$'
    $safeSwitchPattern = '^--?[A-Za-z0-9\-]+$'

    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $arg = $Arguments[$i]
        if ([string]::IsNullOrEmpty($arg)) { continue }
        $previousArg = if ($i -gt 0) { [string]$Arguments[$i - 1] } else { '' }
        $isSensitiveHeaderValue = $previousArg.Equals('--header', [System.StringComparison]::OrdinalIgnoreCase) -or
                                  $arg.StartsWith('--header=', [System.StringComparison]::OrdinalIgnoreCase)

        if ($arg -match '[\x00-\x1F]') {
            $errorMsg = "Control characters are not allowed in arguments: '$arg'."
            Write-LogMessage $errorMsg -Level Error -ShowPopup $true
            throw $errorMsg
        }

        if ($isSensitiveHeaderValue) {
            continue
        }

        if ($arg -match '[;|`<>\{\}]') {
            $errorMsg = "Potentially unsafe shell metacharacter detected in argument: '$arg'."
            Write-LogMessage $errorMsg -Level Error -ShowPopup $true
            throw $errorMsg
        }

        # Reject non-printable control characters without rejecting all Unicode format characters.
        if ($arg -match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]') {
            $errorMsg = "Unicode control characters are not allowed in arguments: '$arg'."
            Write-LogMessage $errorMsg -Level Error -ShowPopup $true
            throw $errorMsg
        }

        if ($arg -match '\.\.[\\/]') {
            $errorMsg = "Relative traversal is not allowed in arguments: '$arg'."
            Write-LogMessage $errorMsg -Level Error -ShowPopup $true
            throw $errorMsg
        }

        if ($arg.StartsWith('-')) {
            # --switch or --switch=value (e.g. --source=winget, --location=C:\Program Files\X).
            $switchName = $arg
            $switchValue = $null
            $equalsIndex = $arg.IndexOf('=')
            if ($equalsIndex -gt 0) {
                $switchName = $arg.Substring(0, $equalsIndex)
                $switchValue = $arg.Substring($equalsIndex + 1)
            }
            if ($switchName -notmatch $safeSwitchPattern -or
                (-not [string]::IsNullOrEmpty($switchValue) -and $switchValue -notmatch $safeValuePattern)) {
                $errorMsg = "Unsupported or unsafe switch format detected: '$arg'."
                Write-LogMessage $errorMsg -Level Error -ShowPopup $true
                throw $errorMsg
            }
            continue
        }

        if ($arg -notmatch $safeValuePattern) {
            $errorMsg = "Unsafe argument format detected: '$arg'."
            Write-LogMessage $errorMsg -Level Error -ShowPopup $true
            throw $errorMsg
        }
    }

    Write-Debug "All arguments passed safety validation."
    return $true

}

<#
.SYNOPSIS
    Sorts a ListView control by a specified property with toggle direction.
.DESCRIPTION
    Applies ascending sort on first click, descending on second click. Persists sort state in Script:State.
.PARAMETER ListView
    The ListView control to sort.
.PARAMETER SortByProperty
    The property name to sort by.
#>
function Invoke-ListViewSort {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Controls.ListView]$ListView,
        [Parameter(Mandatory)][string]$SortByProperty
    )

    try {
        $collectionView = [System.Windows.Data.CollectionViewSource]::GetDefaultView($ListView.ItemsSource)
        if (-not $collectionView) {
            Write-Debug "Cannot sort: ListView's data source is not available."
            return
        }

        $direction = 'Ascending'
        $sortStateKey = Get-ListViewSortStateKey -ListView $ListView
        $currentSortState = $Script:State.ViewSortState[$sortStateKey]

        if ($currentSortState -and $currentSortState.LastSortedBy -eq $SortByProperty -and $currentSortState.LastDirection -eq 'Ascending') {
            $direction = 'Descending'
        }

        $collectionView.SortDescriptions.Clear()
        $collectionView.SortDescriptions.Add(
            (New-Object System.ComponentModel.SortDescription -ArgumentList $SortByProperty, $direction)
        ) | Out-Null

        $Script:State.ViewSortState[$sortStateKey] = @{
            LastSortedBy  = $SortByProperty
            LastDirection = $direction
        }

        $collectionView.Refresh()

        # Reflect the active sort column + direction in the column headers so the user can see
        # what is sorted and which way (audit #15). Arrows: up = ascending, down = descending.
        try {
            $sortArrow = if ($direction -eq 'Descending') { [char]0x25BC } else { [char]0x25B2 }
            if ($ListView.View -is [System.Windows.Controls.GridView]) {
                foreach ($gvCol in $ListView.View.Columns) {
                    $hdr = $gvCol.Header
                    if ($hdr -is [System.Windows.Controls.Button] -and $hdr.Tag -is [hashtable] -and $hdr.Tag.ContainsKey('Header')) {
                        $baseHeaderText = [string]$hdr.Tag.Header
                        if ([string]$hdr.Tag.Property -eq $SortByProperty) {
                            $hdr.Content = "$baseHeaderText $sortArrow"
                        }
                        else {
                            $hdr.Content = $baseHeaderText
                        }
                    }
                }
            }
        }
        catch {
            Write-Debug "Sort-indicator header update failed: $($_.Exception.Message)"
        }

        Write-Debug "ListView sorted by '$SortByProperty' in '$direction' order."
    }
    catch {
        Write-LogMessage "ListView sorting failed: $($_.Exception.Message)" -Level Warning
    }

}

<#
.SYNOPSIS
    Generates a unique key for storing ListView sort state.
.DESCRIPTION
    Returns a key based on ListView Name or hash code for sort state tracking.
.PARAMETER ListView
    The ListView control to generate a key for.
#>
function Get-ListViewSortStateKey {
    [CmdletBinding()]
    [OutputType([System.String])]
    param([Parameter(Mandatory)][System.Windows.Controls.ListView]$ListView)

    if ($ListView.Name) {
        return "Name:$($ListView.Name)"
    }

    return "Hash:$($ListView.GetHashCode())"

}

<#
.SYNOPSIS
    Maps a display column position to the corresponding string index for fullwidth character handling.
.DESCRIPTION
    Handles wide/fullwidth characters (CJK, Hangul, fullwidth Latin) that occupy 2 display columns
    but only 1 string position, for accurate column slicing in WinGet table parsing.
.PARAMETER Text
    The text string to analyze.
.PARAMETER DisplayColumn
    The display column position (1-based) to map to string index.
#>
function script:Get-StringIndexAtDisplayColumn {
    param([string]$Text, [int]$DisplayColumn)
    if ($DisplayColumn -le 0) { return 0 }
    $targetColumn = $DisplayColumn - 1
    $dispCol = 0
    for ($si = 0; $si -lt $Text.Length; $si++) {
        if ($dispCol -ge $targetColumn) { return $si }
        $cp = [int][char]$Text[$si]
        if (($cp -ge 0x1100 -and $cp -le 0x115F) -or
            ($cp -eq 0x2329) -or ($cp -eq 0x232A) -or
            ($cp -ge 0x2E80 -and $cp -le 0x303E) -or
            ($cp -ge 0x3040 -and $cp -le 0x33FF) -or
            ($cp -ge 0x3400 -and $cp -le 0x4DBF) -or
            ($cp -ge 0x4E00 -and $cp -le 0x9FFF) -or
            ($cp -ge 0xA000 -and $cp -le 0xA4CF) -or
            ($cp -ge 0xA960 -and $cp -le 0xA97F) -or
            ($cp -ge 0xAC00 -and $cp -le 0xD7FF) -or
            ($cp -ge 0xF900 -and $cp -le 0xFAFF) -or
            ($cp -ge 0xFE10 -and $cp -le 0xFE19) -or
            ($cp -ge 0xFE30 -and $cp -le 0xFE4F) -or
            ($cp -ge 0xFF00 -and $cp -le 0xFF60) -or
            ($cp -ge 0xFFE0 -and $cp -le 0xFFE6)) {
            $dispCol += 2
        } else {
            $dispCol += 1
        }
    }
    return $Text.Length
}

<#
.SYNOPSIS
    Parses WinGet command output table into PSCustomObject array.
.DESCRIPTION
    Handles ANSI escape sequences, carriage return overwrites, and fullwidth character
    column mapping to correctly parse WinGet list/search output into structured objects.
.PARAMETER RawText
    Raw string output from WinGet list or search commands.
#>
function ConvertFrom-WinGetTable {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$RawText)

    try {
        Write-Debug "Parsing WinGet table output."
        if ([string]::IsNullOrWhiteSpace($RawText)) { return , @() }

        # Strip ANSI VT escape sequences (e.g. colors, progress bars) often present in modern terminals
        $RawText = $RawText -replace '\x1B(?:[@-Z\\-_]|\[[0-?]*[ -/]*[@-~])', ''

        # WinGet emits progress spinners using CR (`r) to overwrite text in-place.
        # When stdout is captured, these CR-separated fragments remain in the raw text.
        # Simulate terminal behavior: for each line, take the LAST non-empty CR segment.
        # (WinGet writes separator then header via successive \r overwrites; picking the
        # last segment correctly preserves the header over the same-length separator.)
        $rawLines = $RawText -split "`n"
        $lines = [System.Collections.Generic.List[string]]::new()
        foreach ($rl in $rawLines) {
            $segments = $rl -split "`r"
            $cleanLine = ''
            for ($si = $segments.Count - 1; $si -ge 0; $si--) {
                if (-not [string]::IsNullOrWhiteSpace($segments[$si])) {
                    $cleanLine = $segments[$si]
                    break
                }
            }
            [void]$lines.Add($cleanLine)
        }

        # Localized header words are written as \uXXXX escapes so this file stays pure ASCII.
        # Windows PowerShell 5.1 decodes BOM-less source as ANSI, which would silently corrupt
        # literal CJK/Cyrillic here; [regex]::Unescape is evaluated at runtime and is immune.
        # (PS 5.1 has no `u{...} string escape -- [regex]::Unescape is the portable construction.)
        $hdrNameZh = [regex]::Unescape('\u540D\u79F0')   # Chinese  "Name"
        $hdrNameJa = [regex]::Unescape('\u540D\u524D')   # Japanese "Name"
        $hdrNameKo = [regex]::Unescape('\uC774\uB984')   # Korean   "Name"
        $hdrNameCs = [regex]::Unescape('\u004E\u00E1\u007A\u0065\u0076')   # Czech "Nazev"
        $hdrNameRu = [regex]::Unescape('\u0418\u043C\u044F')               # Russian "Name"
        $hdrIdRu   = [regex]::Unescape('\u0418\u0434\u0435\u043D\u0442\u0438\u0444\u0438\u043A\u0430\u0442\u043E\u0440')

        $localizedHeaderPatterns = @(
            '^\s*Name\s+Id\b',
            '^\s*Name\s+ID\b',
            "^\s*$hdrNameZh\s+ID\b",
            "^\s*$hdrNameZh\s+Id\b",
            "^\s*$hdrNameJa\s+Id\b",
            "^\s*$hdrNameJa\s+ID\b",
            '^\s*Nom\s+Id\b',
            '^\s*Nom\s+ID\b',
            '^\s*Name\s+Kennung\b',
            "^\s*$hdrNameKo\s+Id\b",
            "^\s*$hdrNameKo\s+ID\b",
            # Additional locales (best-effort; validate against real localized winget output).
            # The primary detector below is language-agnostic -- it takes the line directly
            # above the dashed separator -- so these patterns only assist the CR-overwrite
            # fallback path when the separator-based detection cannot anchor the header.
            '^\s*Nombre\s+(Id|ID)\b',                 # Spanish
            '^\s*Nome\s+(Id|ID)\b',                   # Italian / Portuguese
            '^\s*Naam\s+(Id|ID)\b',                   # Dutch
            '^\s*Nazwa\s+(Id|ID|Identyfikator)\b',    # Polish
            "^\s*$hdrNameCs\s+(Id|ID)\b",             # Czech
            "^\s*$hdrNameRu\s+(Id|ID|$hdrIdRu)"       # Russian
        )

        $isRecognizedHeader = {
            param([string]$Line)
            foreach ($pattern in $localizedHeaderPatterns) {
                if ($Line -match $pattern) { return $true }
            }
            return $false
        }

        # A separator is a run of dashes. Short runs are legitimate: a single-column table such as
        # `winget show --versions` draws a separator only as wide as its widest value.
        $separatorPattern = '^\s*-{3,}\s*$|^\s*-{10,}'

        $headerLine = $null
        $headerIndex = -1
        $dataStartIndex = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match $separatorPattern) {
                $headerIndex = $i - 1
                $dataStartIndex = $i + 1
                if ($headerIndex -ge 0) {
                    $headerLine = $lines[$headerIndex]
                    break
                }
            }
        }

        # The line directly above the first separator is the header of whatever table this is
        # (Name/Argument/Explicit for `source list`, Field/Value, Feature/Status/..., Version).
        $anchoredHeaderLine = $headerLine
        $anchoredHeaderIndex = $headerIndex
        $anchoredDataStart = $dataStartIndex

        # Fallback: separator landed at index 0 or the found "header" is actually a dash-line
        # (CR-overwrite edge case where the separator was the longest segment and replaced
        # the header in the same \n-line). Scan for the header line directly -- WinGet always
        # outputs "Name" then "Id" as the first two column headers.
        if ($headerIndex -lt 0 -or [string]::IsNullOrWhiteSpace($headerLine) -or -not (& $isRecognizedHeader $headerLine)) {
            $headerLine = $null
            $headerIndex = -1
            $dataStartIndex = -1
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if (& $isRecognizedHeader $lines[$i]) {
                    $headerLine = $lines[$i]
                    $headerIndex = $i
                    # Find separator after header to determine data start
                    $dataStartIndex = $headerIndex + 1
                    for ($j = $headerIndex + 1; $j -lt $lines.Count; $j++) {
                        if ($lines[$j] -match $separatorPattern) {
                            $dataStartIndex = $j + 1
                            break
                        }
                    }
                    break
                }
            }
        }

        # No Name/Id header anywhere: this is a different winget table. Trust the separator-anchored
        # header as long as it is real text rather than another run of dashes.
        if ($headerIndex -lt 0 -and $anchoredHeaderIndex -ge 0 -and
            -not [string]::IsNullOrWhiteSpace($anchoredHeaderLine) -and
            $anchoredHeaderLine -notmatch $separatorPattern) {
            $headerLine = $anchoredHeaderLine
            $headerIndex = $anchoredHeaderIndex
            $dataStartIndex = $anchoredDataStart
        }

        if ($headerIndex -lt 0 -or [string]::IsNullOrWhiteSpace($headerLine)) {
            Write-Debug "No valid WinGet header found."
            return , @()
        }

        $headers = @()
        foreach ($match in [regex]::Matches($headerLine, '\S+')) {
            $headers += @{
                Name  = $match.Value
                Start = $match.Index
            }
        }

        if ($headers.Count -eq 0) {
            Write-Debug "No headers found in header line."
            return , @()
        }

        # Use List instead of array for O(1) append instead of O(n) array copy
        # Header-name translations, hoisted out of the row/column loops below: the switch that
        # uses them runs once per cell, and [regex]::Unescape should not run per cell.
        $hdrVerZh   = [regex]::Unescape('\u7248\u672C')
        $hdrVerJa   = [regex]::Unescape('\u30D0\u30FC\u30B8\u30E7\u30F3')
        $hdrVerKo   = [regex]::Unescape('\uBC84\uC804')
        $hdrAvailZh = [regex]::Unescape('\u53EF\u7528')
        $hdrAvailDe = [regex]::Unescape('\u0056\u0065\u0072\u0066\u00FC\u0067\u0062\u0061\u0072')
        $hdrAvailKo = [regex]::Unescape('\uC0AC\uC6A9') + '\s*' + [regex]::Unescape('\uAC00\uB2A5')
        $hdrSrcZh1  = [regex]::Unescape('\u6E90')
        $hdrSrcZh2  = [regex]::Unescape('\u6765\u6E90')
        $hdrSrcJa   = [regex]::Unescape('\u30BD\u30FC\u30B9')
        $hdrSrcKo   = [regex]::Unescape('\uC18C\uC2A4')

        $objects = [System.Collections.Generic.List[PSObject]]::new()

        for ($i = $dataStartIndex; $i -lt $lines.Count; $i++) {
            $line = $lines[$i]
            if ([string]::IsNullOrWhiteSpace($line)) { continue }

            $obj = [PSCustomObject]@{}

            for ($h = 0; $h -lt $headers.Count; $h++) {
                $header = $headers[$h]
                # Convert display column to string index to handle fullwidth (CJK) characters:
                # WinGet pads rows using display width, so character position != string index
                # when the row contains wide characters.
                $startPos = Get-StringIndexAtDisplayColumn $line ($header.Start + 1)

                $endPos = $line.Length
                if ($h + 1 -lt $headers.Count) {
                    $endPos = Get-StringIndexAtDisplayColumn $line ($headers[$h + 1].Start + 1)
                }

                $value = ""
                if ($startPos -lt $line.Length) {
                    $length = [Math]::Min($endPos - $startPos, $line.Length - $startPos)
                    if ($length -gt 0) {
                        $value = $line.Substring($startPos, $length).Trim()
                    }
                }

                $propName = $header.Name
                switch -Regex ($header.Name) {
                    "^(Name|$hdrNameZh|$hdrNameJa|Nom|$hdrNameKo)$" { $propName = 'Name' }
                    "^(Ver|Version|$hdrVerZh|$hdrVerJa|$hdrVerKo)$" { $propName = 'Version' }
                    "^(Avail|Available|$hdrAvailZh|Disponible|$hdrAvailDe|$hdrAvailKo)$" { $propName = 'Available' }
                    '^(ID|Id|Kennung)$' { $propName = 'Id' }
                    "^(Source|$hdrSrcZh1|$hdrSrcZh2|$hdrSrcJa|Quelle|$hdrSrcKo)$" { $propName = 'Source' }
                }

                if (-not [string]::IsNullOrWhiteSpace($propName) -and $propName -notmatch '[\\/<>:"|?*]') {
                    try {
                        $obj | Add-Member -MemberType NoteProperty -Name $propName -Value $value -Force
                    }
                    catch {
                        Write-Debug "Failed to add property '$propName': $($_.Exception.Message)"
                    }
                }
            }

            $objects.Add($obj) | Out-Null
        }

        Write-Debug "Successfully parsed $($objects.Count) objects from WinGet output."
        return , $objects.ToArray()
    }
    catch {
        Write-LogMessage "Error parsing WinGet table: $($_.Exception.Message)" -Level Error
        return , @()
    }

}

function ConvertFrom-WinGetKeyValueOutput {
    [CmdletBinding()]
    [OutputType([System.Object[]])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$RawText)

    $rows = [System.Collections.Generic.List[PSObject]]::new()
    if ([string]::IsNullOrWhiteSpace($RawText)) {
        return , @()
    }

    $text = $RawText -replace '\x1B(?:[@-Z\\-_]|\[[0-?]*[ -/]*[@-~])', ''
    $knownKeys = @(
        'Name', 'Id', 'Version', 'Publisher', 'Publisher Url', 'Publisher URL',
        'Description', 'Notes', 'Homepage', 'Url', 'Website', 'License',
        'License Url', 'License URL', 'Privacy Url', 'Privacy URL', 'Moniker',
        'Installer', 'Installer Type', 'Installer Url', 'Installer Sha256',
        'Release Date', 'Dependencies', 'Available Versions', 'Source',
        'Package Family Name', 'Product Code', 'Installer Locale',
        'Architecture', 'Scope', 'Package Version', 'Published By'
    )
    $keyPattern = '^(' + (($knownKeys | ForEach-Object { [regex]::Escape($_) }) -join '|') + '):\s*(.*)$'

    $currentRow = $null
    foreach ($line in ($text -split "`r?`n")) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }

        $trimmed = $line.Trim()
        if ($trimmed -match '^Found\s+(.+?)(?:\s+\[[^\]]+\])?\s*$') {
            $currentRow = [PSCustomObject]@{ Key = 'Found'; Value = $matches[1].Trim() }
            [void]$rows.Add($currentRow)
            continue
        }

        if ($trimmed -match $keyPattern) {
            $currentRow = [PSCustomObject]@{
                Key = $matches[1].Trim()
                Value = $matches[2].Trim()
            }
            [void]$rows.Add($currentRow)
            continue
        }

        if ($line -match '^\s+' -and $currentRow) {
            if ([string]::IsNullOrWhiteSpace($currentRow.Value)) {
                $currentRow.Value = $trimmed
            }
            else {
                $currentRow.Value = "$($currentRow.Value); $trimmed"
            }
        }
    }

    return , $rows.ToArray()
}

<#
.SYNOPSIS
    Converts argument array to properly escaped WinGet argument string.
.DESCRIPTION
    Quotes arguments containing spaces or quotes, handles backslash escaping for WinGet CLI.
.PARAMETER Arguments
    Array of arguments to convert to string.
#>
function ConvertTo-WinGetArgumentString {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][AllowNull()][object[]]$Arguments)

    $escaped = foreach ($arg in $Arguments) {
        if ($null -eq $arg) {
            continue
        }

        $value = [string]$arg
        if ($value.Length -eq 0) {
            '""'
            continue
        }

        if ($value -match '[\s"]') {
            $quoted = $value -replace '(\\*)"', '$1$1\"'
            $quoted = $quoted -replace '(\\+)$', '$1$1'
            '"' + $quoted + '"'
        }
        else {
            $value
        }
    }

    return ($escaped -join ' ')

}

<#
.SYNOPSIS
    Determines if a WinGet failure is transient and safe to retry.
.DESCRIPTION
    Checks exit code and error message patterns for known transient conditions
    like timeouts, network errors, and rate limiting.
.PARAMETER ExitCode
    The process exit code.
.PARAMETER ErrorMessage
    The error message to analyze.
#>
function Test-TransientWinGetFailure {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [int]$ExitCode,
        [string]$ErrorMessage
    )

    if ($ExitCode -eq 0) {
        return $false
    }

    # More precise transient error detection
    # First check exit codes which are most reliable
    $transientExitCodes = @(
        -1,      # Process killed / timeout
        1460     # Windows: timeout
    )
    if ($ExitCode -in $transientExitCodes) {
        return $true
    }

    # Then check specific error messages with precise patterns
    $text = "$ErrorMessage"
    # Only true transient patterns - avoid overly broad matches like "try again"
    $transientPatterns = @(
        'timeout',
        'timed?\s*out',
        'network.{0,10}(?:error|unavailable|reset|refused)',
        'connection.{0,10}(?:reset|refused|timeout)',
        'temporar(?:y|ily)',
        'service.{0,10}unavailable',
        'rate.{0,10}limit',
        # HTTP status codes only -- not a segment of a version number such as 6.0.503.
        '(?<![\d.])503(?!\.?\d)',
        '(?<![\d.])429(?!\.?\d)',
        'failed.{0,10}open.{0,10}source',
        # ERROR_TIMEOUT only. Windows errors 2/3 (file/path not found) are permanent, and a
        # greedy ".{0,10}" used to let "0x80070002" or "3010" satisfy the old pattern.
        'windows.{0,10}error\s*:?\s*1460\b'
    )
    $pattern = $transientPatterns -join '|'
    if ($text -match $pattern) {
        return $true
    }

    return $false

}

<#
.SYNOPSIS
    Writes text to a file as UTF-8 without a byte-order mark, identically on every runtime.
.DESCRIPTION
    `Set-Content -Encoding UTF8` emits a BOM on Windows PowerShell 5.1 (and none on PowerShell 7),
    which strict JSON readers reject. The path is resolved against the PowerShell location, not the
    process working directory that .NET would use.
.PARAMETER Path
    Destination file (created or overwritten).
.PARAMETER Content
    Text to write.
#>
function Write-Utf8NoBomFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][AllowNull()][string]$Content
    )

    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($fullPath, [string]$Content, $encoding)
}

<#
.SYNOPSIS
    Determines whether a non-zero WinGet result says the winget service itself is unhealthy.
.DESCRIPTION
    The circuit breaker exists to stop hammering a broken winget/source/network. Most non-zero
    exits are not that: "no packages found", "no applicable update", "already installed", a hash
    mismatch or an installer's own failure all prove winget is up and answering. Only source,
    service, network and timeout failures count against the breaker.
.PARAMETER ExitCode
    The process exit code.
.PARAMETER ErrorMessage
    Combined stdout/stderr text from the command.
#>
function Test-WinGetServiceFailure {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [int]$ExitCode,
        [string]$ErrorMessage
    )

    if ($ExitCode -eq 0) {
        return $false
    }

    # Names per winget-cli doc/windows/package-manager/winget/returnCodes.md
    $serviceExitCodes = @(
        -1978335231,  # 0x8A150001 INTERNAL_ERROR
        -1978335221,  # 0x8A15000B SOURCES_INVALID
        -1978335217,  # 0x8A15000F SOURCE_DATA_MISSING
        -1978335175,  # 0x8A150039 RESTSOURCE_INVALID_DATA
        -1978335173,  # 0x8A15003B RESTAPI_INTERNAL_ERROR
        -1978335169,  # 0x8A15003F SOURCE_DATA_INTEGRITY_FAILURE
        -1978335163,  # 0x8A150045 SOURCE_OPEN_FAILED
        -1978335157,  # 0x8A15004B FAILED_TO_OPEN_ALL_SOURCES
        -1978335123,  # 0x8A15006D SERVICE_UNAVAILABLE
        -1978335106,  # 0x8A15007E SQLITE_CONNECTION_TERMINATED
        -1978334969   # 0x8A150107 INSTALL_NO_NETWORK
    )
    if ($ExitCode -in $serviceExitCodes) {
        return $true
    }

    return (Test-TransientWinGetFailure -ExitCode $ExitCode -ErrorMessage $ErrorMessage)
}

<#
.SYNOPSIS
    Resolves the full path of winget.exe, or $null when it is not installed.
.DESCRIPTION
    Only an application match counts (a function or alias named winget must not be launched via
    ProcessStartInfo). Falls back to the per-user App Execution Alias location, which is often
    absent from the PATH of elevated or scheduled-task sessions.
#>
function Get-WinGetExecutablePath {
    [CmdletBinding()]
    [OutputType([System.String])]
    param()

    $command = Get-Command -Name 'winget.exe' -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($command -and -not [string]::IsNullOrWhiteSpace([string]$command.Source)) {
        return [string]$command.Source
    }

    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $aliasPath = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
        if (Test-Path -LiteralPath $aliasPath -PathType Leaf) {
            return $aliasPath
        }
    }

    return $null
}

<#
.SYNOPSIS
    Gets timeout value for a WinGet operation from configuration or environment.
.DESCRIPTION
    Checks AppConfiguration timeouts first, then WINGETAPP_TIMEOUT_* environment variables.
.PARAMETER TimeoutKey
    The timeout configuration key name.
.PARAMETER FallbackSeconds
    Default timeout if not found in configuration. Defaults to 120.
#>
function Get-CommandTimeoutSeconds {
    [CmdletBinding()]
    [OutputType([System.Int32])]
    param(
        [Parameter(Mandatory)][string]$TimeoutKey,
        [int]$FallbackSeconds = 120
    )

    if ([AppConfiguration]::Timeouts.ContainsKey($TimeoutKey)) {
        $FallbackSeconds = [int][AppConfiguration]::Timeouts[$TimeoutKey]
    }

    # ToUpperInvariant: under tr-TR "i" upper-cases to the dotted capital I, which would never
    # match the variable name the user actually set.
    $envKey = "WINGETAPP_TIMEOUT_" + ($TimeoutKey.ToUpperInvariant())
    $envValue = [Environment]::GetEnvironmentVariable($envKey)
    if (-not [string]::IsNullOrWhiteSpace($envValue)) {
        $parsed = 0
        if ([int]::TryParse($envValue, [ref]$parsed) -and $parsed -gt 0) {
            return $parsed
        }
    }

    return $FallbackSeconds

}

# Circuit breaker pattern for external service calls
$Script:CircuitBreaker = [PSCustomObject]@{
    Failures = 0
    LastFailure = $null
    IsOpen = $false
    IsHalfOpen = $false
    Threshold = 5
    TimeoutSeconds = 60
    HalfOpenMaxCalls = 3
    HalfOpenCalls = 0
}

function Get-CircuitBreakerValue {
    param(
        [Parameter(Mandatory)]$CircuitBreaker,
        [Parameter(Mandatory)][string]$Name
    )

    if ($CircuitBreaker -is [System.Collections.IDictionary]) {
        if ($CircuitBreaker.Contains($Name)) { return $CircuitBreaker[$Name] }
        if ($CircuitBreaker.ContainsKey($Name)) { return $CircuitBreaker[$Name] }
        return $null
    }

    if ($CircuitBreaker.PSObject.Properties[$Name]) {
        return $CircuitBreaker.$Name
    }

    return $null
}

function Set-CircuitBreakerValue {
    param(
        [Parameter(Mandatory)]$CircuitBreaker,
        [Parameter(Mandatory)][string]$Name,
        [AllowNull()]$Value
    )

    if ($CircuitBreaker -is [System.Collections.IDictionary]) {
        $CircuitBreaker[$Name] = $Value
        return
    }

    if ($CircuitBreaker.PSObject.Properties[$Name]) {
        $CircuitBreaker.$Name = $Value
    }
    else {
        $CircuitBreaker | Add-Member -MemberType NoteProperty -Name $Name -Value $Value -Force
    }
}

function Get-CircuitBreakerSnapshot {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param()

    $source = $Script:CircuitBreaker
    return @{
        Failures = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'Failures')
        LastFailure = Get-CircuitBreakerValue -CircuitBreaker $source -Name 'LastFailure'
        IsOpen = [bool](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'IsOpen')
        IsHalfOpen = [bool](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'IsHalfOpen')
        Threshold = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'Threshold')
        TimeoutSeconds = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'TimeoutSeconds')
        HalfOpenMaxCalls = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'HalfOpenMaxCalls')
        HalfOpenCalls = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'HalfOpenCalls')
    }
}

function Sync-CircuitBreakerState {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$CircuitBreaker)

    $keys = @('Failures', 'LastFailure', 'IsOpen', 'IsHalfOpen', 'Threshold', 'TimeoutSeconds', 'HalfOpenMaxCalls', 'HalfOpenCalls')
    foreach ($key in $keys) {
        $value = Get-CircuitBreakerValue -CircuitBreaker $CircuitBreaker -Name $key
        if ($null -eq $value -and $key -notin @('LastFailure')) {
            continue
        }

        Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name $key -Value $value
        if ($Script:State -and $Script:State.PSObject.Properties['CircuitBreaker'] -and $Script:State.CircuitBreaker) {
            Set-CircuitBreakerValue -CircuitBreaker $Script:State.CircuitBreaker -Name $key -Value $value
        }
    }
}

function Update-CircuitBreakerStateMirror {
    [CmdletBinding()]
    param()

    if ($Script:State -and $Script:State.PSObject.Properties['CircuitBreaker'] -and $Script:State.CircuitBreaker) {
        Sync-CircuitBreakerState -CircuitBreaker (Get-CircuitBreakerSnapshot)
    }
}

<#
.SYNOPSIS
    Tests if the circuit breaker allows execution.
.DESCRIPTION
    Returns whether WinGet commands can proceed based on failure count and timeout.
    Circuit breaker opens after threshold failures and resets after timeout period.
#>
function Test-CircuitBreaker {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param()

    if (-not $Script:CircuitBreaker.IsOpen) {
        return @{ CanExecute = $true; State = "Closed" }
    }

    $elapsed = ([datetime]::UtcNow - $Script:CircuitBreaker.LastFailure).TotalSeconds
    if ($elapsed -ge $Script:CircuitBreaker.TimeoutSeconds) {
        # Cooldown elapsed: enter (or stay in) HALF-OPEN. Keep IsOpen=$true and track a distinct
        # IsHalfOpen flag so Register-CircuitBreakerSuccess's half-open accounting actually runs --
        # the breaker only fully closes after HalfOpenMaxCalls successes, and probe calls are
        # limited to that budget. Previously IsOpen was cleared here, making that path dead code and
        # letting a single success close the breaker with no probe limit (I7).
        if (-not $Script:CircuitBreaker.IsHalfOpen) {
            $Script:CircuitBreaker.IsHalfOpen = $true
            $Script:CircuitBreaker.HalfOpenCalls = 0
            Update-CircuitBreakerStateMirror
            Write-LogMessage "Circuit breaker entering HALF-OPEN state" -Level Warning
        }
        if ($Script:CircuitBreaker.HalfOpenCalls -lt $Script:CircuitBreaker.HalfOpenMaxCalls) {
            return @{ CanExecute = $true; State = "HalfOpen" }
        }
        # Probe budget spent while awaiting enough successes to close; hold off briefly.
        return @{ CanExecute = $false; State = "HalfOpen"; RetryAfterSeconds = 1 }
    }

    return @{
        CanExecute = $false
        State = "Open"
        RetryAfterSeconds = [int]($Script:CircuitBreaker.TimeoutSeconds - $elapsed)
    }
}

<#
.SYNOPSIS
    Records a failure in the circuit breaker.
.DESCRIPTION
    Increments failure count and opens circuit if threshold is reached.
.PARAMETER Context
    Failure context description for logging.
#>
function Register-CircuitBreakerFailure {
    [CmdletBinding()]
    param([string]$Context = "Unknown")

    $Script:CircuitBreaker.Failures++
    $Script:CircuitBreaker.LastFailure = [datetime]::UtcNow

    if ($Script:CircuitBreaker.IsHalfOpen) {
        # A half-open probe failed: trip straight back to fully OPEN and restart the cooldown (I7).
        $Script:CircuitBreaker.IsHalfOpen = $false
        $Script:CircuitBreaker.IsOpen = $true
        $Script:CircuitBreaker.HalfOpenCalls = 0
        Update-CircuitBreakerStateMirror
        Write-LogMessage "Circuit breaker RE-OPENED after a half-open probe failed (Context: $Context)" -Level Error
        return
    }

    if ($Script:CircuitBreaker.Failures -ge $Script:CircuitBreaker.Threshold) {
        $Script:CircuitBreaker.IsOpen = $true
        Update-CircuitBreakerStateMirror
        Write-LogMessage "Circuit breaker OPENED after $($Script:CircuitBreaker.Threshold) failures (Context: $Context)" -Level Error
    }
    else {
        Update-CircuitBreakerStateMirror
    }
}

<#
.SYNOPSIS
    Records a success in the circuit breaker to restore service.
.DESCRIPTION
    In half-open state, tracks successful calls and closes circuit after max calls.
    In closed state, resets failure counter on success.
#>
function Register-CircuitBreakerSuccess {
    [CmdletBinding()]
    param()

    if ($Script:CircuitBreaker.IsHalfOpen) {
        # Count this successful probe; close only after HalfOpenMaxCalls consecutive successes.
        $Script:CircuitBreaker.HalfOpenCalls++
        if ($Script:CircuitBreaker.HalfOpenCalls -ge $Script:CircuitBreaker.HalfOpenMaxCalls) {
            $Script:CircuitBreaker.IsOpen = $false
            $Script:CircuitBreaker.IsHalfOpen = $false
            $Script:CircuitBreaker.Failures = 0
            $Script:CircuitBreaker.HalfOpenCalls = 0
            Update-CircuitBreakerStateMirror
            Write-LogMessage "Circuit breaker CLOSED - service recovered" -Level Success
        } else {
            Update-CircuitBreakerStateMirror
        }
    } else {
        # Reset failures on success in closed state
        if ($Script:CircuitBreaker.Failures -gt 0) {
            $Script:CircuitBreaker.Failures = 0
            Update-CircuitBreakerStateMirror
        }
    }
}

#region WinGet Command Execution Functions

<#
.SYNOPSIS
    Best-effort termination of a process and its entire descendant tree, safe on both
    Windows PowerShell 5.1 (.NET Framework) and PowerShell 7. Never throws.
.DESCRIPTION
    Process.Kill([bool]) exists only on .NET Core 3+, so Kill($true) on Windows PowerShell 5.1
    throws (and its error is swallowed), leaving a timed-out winget process and its child
    installer running -- and a retry could then launch a second concurrent install (C4). This
    reaps the whole tree via taskkill /T on all runtimes, then falls back to Kill().
#>
function Stop-ProcessTree {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Diagnostics.Process]$Process)

    try {
        if ($Process.HasExited) { return }
    } catch { return }

    $procId = $null
    try { $procId = $Process.Id } catch { $procId = $null }

    if ($procId) {
        try {
            $tk = Start-Process -FilePath 'taskkill.exe' -ArgumentList @('/PID', "$procId", '/T', '/F') `
                    -NoNewWindow -PassThru -Wait -ErrorAction Stop
            if ($tk.ExitCode -eq 0) { return }
        } catch {
            Write-Debug "taskkill failed for PID ${procId}: $($_.Exception.Message)"
        }
    }

    try { $Process.Kill() } catch { Write-Debug "Fallback Kill() failed: $($_.Exception.Message)" }
}

<#
.SYNOPSIS
    Starts a WinGet process and captures output with timeout support.
.DESCRIPTION
    Spawns WinGet process with redirected stdout/stderr, reads output line-by-line
    with configurable timeout, returns exit code and captured streams.
.PARAMETER ExecutablePath
    Path to winget.exe.
.PARAMETER Arguments
    Command line arguments string.
.PARAMETER TimeoutSeconds
    Process timeout in seconds. Defaults to 120.
#>
function Start-WinGetProcess {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param(
        [Parameter(Mandatory)][string]$ExecutablePath,
        [Parameter(Mandatory)][string]$Arguments,
        [int]$TimeoutSeconds = 120
    )

    $processStartInfo = New-Object System.Diagnostics.ProcessStartInfo
    $processStartInfo.FileName = $ExecutablePath
    $processStartInfo.Arguments = $Arguments
    $processStartInfo.RedirectStandardOutput = $true
    $processStartInfo.RedirectStandardError = $true
    $processStartInfo.UseShellExecute = $false
    $processStartInfo.CreateNoWindow = $true
    $processStartInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $processStartInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $processStartInfo

    try {
        $started = $process.Start()
        if (-not $started) {
            throw "Failed to start WinGet process"
        }

        $timeoutMs = [Math]::Max(1000, $TimeoutSeconds * 1000)
        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()

        $tasks = [System.Threading.Tasks.Task[]]@($stdoutTask, $stderrTask)
        $processCompleted = $process.WaitForExit($timeoutMs)
        if (-not $processCompleted) {
            Stop-ProcessTree -Process $process
        }

        try {
            [void][System.Threading.Tasks.Task]::WaitAll($tasks, 5000)
        }
        catch {
            Write-Debug "Failed to complete WinGet stream readers: $($_.Exception.Message)"
        }

        $stopwatch.Stop()

        $stdout = ""
        $stderr = ""

        if ($stdoutTask.IsCompleted -and -not $stdoutTask.IsFaulted -and -not $stdoutTask.IsCanceled) {
            $stdout = $stdoutTask.Result
        }

        if ($stderrTask.IsCompleted -and -not $stderrTask.IsFaulted -and -not $stderrTask.IsCanceled) {
            $stderr = $stderrTask.Result
        }

        if (-not $processCompleted) {
            $stderr = ($stderr + "`nWinGet command timed out after $TimeoutSeconds seconds.").Trim()
        }

        $finalExitCode = -1
        if ($process.HasExited) {
            $finalExitCode = $process.ExitCode
        }

        return @{
            ExitCode = $finalExitCode
            StandardOutput = $stdout
            StandardError = $stderr
            Process = $process
        }
    }
    catch {
        if ($process -and -not $process.HasExited) {
            Stop-ProcessTree -Process $process
        }
        throw
    }
    finally {
        if ($process) {
            $process.Dispose()
        }
    }
}

<#
.SYNOPSIS
    Synchronously executes a WinGet command with circuit breaker integration.
.DESCRIPTION
    Runs WinGet via Start-WinGetProcess, registers success/failure with circuit breaker,
    returns structured result with success flag and output/error streams.
.PARAMETER WingetPath
    Path to winget.exe.
.PARAMETER Arguments
    Arguments string for WinGet.
.PARAMETER TimeoutSeconds
    Timeout in seconds. Defaults to 120.
.PARAMETER Attempt
    Current attempt number for logging.
.PARAMETER ProgressState
    Optional hashtable for progress tracking.
#>
function Invoke-WinGetCommandSync {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param(
        [Parameter(Mandatory)][string]$WingetPath,
        [Parameter(Mandatory)][string]$Arguments,
        [int]$TimeoutSeconds = 120,
        [int]$Attempt = 0,
        [hashtable]$ProgressState,
        [switch]$SkipCircuitBreaker
    )

    try {
        if ($ProgressState) {
            $ProgressState.LastAttempt = $Attempt
        }
        Write-Debug ("Running WinGet command synchronously: winget " + (Protect-SecretText -Text $Arguments))

        $result = Start-WinGetProcess -ExecutablePath $WingetPath -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds

        if ($result.ExitCode -eq 0) {
            if (-not $SkipCircuitBreaker) {
                Register-CircuitBreakerSuccess
            }
            return @{
                Success = $true
                ExitCode = $result.ExitCode
                Output = $result.StandardOutput
                Error = $result.StandardError
                Attempt = $Attempt
            }
        }
        else {
            $combinedText = (($result.StandardOutput, $result.StandardError) -join [Environment]::NewLine)
            if (-not $SkipCircuitBreaker) {
                if (Test-WinGetServiceFailure -ExitCode $result.ExitCode -ErrorMessage $combinedText) {
                    Register-CircuitBreakerFailure -Context "WinGetExitCode_$($result.ExitCode)"
                }
                else {
                    # winget answered with a package-level result (no match, already installed, hash
                    # mismatch, ...). That proves it is responsive, so it ends any failure streak.
                    Register-CircuitBreakerSuccess
                }
            }
            return @{
                Success = $false
                ExitCode = $result.ExitCode
                Output = $result.StandardOutput
                Error = $result.StandardError
                Attempt = $Attempt
                IsTransient = Test-TransientWinGetFailure -ExitCode $result.ExitCode -ErrorMessage $combinedText
            }
        }
    }
    catch {
        if (-not $SkipCircuitBreaker) {
            Register-CircuitBreakerFailure -Context "WinGetException_$($_.Exception.GetType().Name)"
        }
        return @{
            Success = $false
            ExitCode = -1
            Output = $null
            Error = $_.Exception.Message
            Attempt = $Attempt
            # Use -1 (this block's own ExitCode), not $LASTEXITCODE: on the exception path
            # $LASTEXITCODE is a stale value from some unrelated prior native command, and when it
            # happens to be 0 the transience check returns false regardless of the message (M1).
            IsTransient = Test-TransientWinGetFailure -ExitCode -1 -ErrorMessage $_.Exception.Message
        }
    }
}

<#
.SYNOPSIS
    Invokes WinGet command with automatic retry for transient failures.
.DESCRIPTION
    High-level command execution with circuit breaker, retry logic, and async support.
    Validates arguments, checks circuit breaker, handles retries with exponential backoff.
.PARAMETER Arguments
    Array of WinGet command arguments.
.PARAMETER TimeoutSeconds
    Timeout in seconds. Defaults to 120.
.PARAMETER Async
    Switch to run asynchronously.
.PARAMETER NoWait
    Switch to start async job without waiting.
.PARAMETER RetryCount
    Number of retries for transient failures. Defaults to 0.
.PARAMETER RetryDelaySeconds
    Initial delay between retries in seconds. Defaults to 1.
.PARAMETER Attempt
    Current attempt number.
.PARAMETER ProgressState
    Optional hashtable for progress tracking.
.PARAMETER SkipCircuitBreaker
    Switch to bypass circuit breaker checks.
#>
function Invoke-WinGetCommand {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param(
        [Parameter(Mandatory)][string[]]$Arguments,
        [int]$TimeoutSeconds = 120,
        [switch]$Async,
        [switch]$NoWait,
        [int]$RetryCount = 0,
        [int]$RetryDelaySeconds = 1,
        [int]$Attempt = 0,
        [hashtable]$ProgressState,
        [switch]$SkipCircuitBreaker
    )

    # Only a failure that happens once winget has actually been launched says anything about the
    # service. Rejected arguments, a refusal while the breaker is open and a missing executable
    # are the caller's or the machine's problem and must not feed (or extend) the breaker.
    $winGetLaunched = $false

    try {
        $logArguments = Protect-WinGetArgumentsForLog -Arguments $Arguments
        Write-Debug "Running WinGet command: winget $($logArguments -join ' ')"
        $null = Test-ArgumentSafety -Arguments $Arguments

        if (-not $SkipCircuitBreaker) {
            $circuitState = Test-CircuitBreaker
            if (-not $circuitState.CanExecute) {
                throw "Circuit breaker is OPEN. WinGet temporarily unavailable. Retry after $($circuitState.RetryAfterSeconds) seconds."
            }
        }

        if ($Attempt -eq 0 -and (Get-Command -Name Add-ObservabilityMetric -ErrorAction SilentlyContinue)) {
            Add-ObservabilityMetric -MetricName "CommandsExecuted"
        }

        $wingetPath = Get-WinGetExecutablePath
        if ([string]::IsNullOrWhiteSpace($wingetPath)) {
            # A missing winget executable is an environment/configuration problem, not a
            # transient service failure. Recording a circuit-breaker failure here would trip
            # the breaker on the very first call and mask the real "winget not installed"
            # error for every subsequent command, so surface the error without penalising it.
            throw "WinGet executable not found in PATH."
        }

        $argString = ConvertTo-WinGetArgumentString -Arguments $Arguments

        if ($Async -or $NoWait) {
            $winGetLaunched = $true
            $job = Start-WinGetAsyncJob -WingetPath $wingetPath -ArgumentString $argString -TimeoutSeconds $TimeoutSeconds
            if ($NoWait) {
                return $job
            }
            $resultPayload = Receive-WinGetAsyncJob -Job $job -TimeoutSeconds $TimeoutSeconds
            return $resultPayload
        }

        $currentAttempt = [Math]::Max(0, $Attempt)
        while ($true) {
            $syncResult = Invoke-WinGetCommandSync -WingetPath $wingetPath -Arguments $argString -TimeoutSeconds $TimeoutSeconds -Attempt $currentAttempt -ProgressState $ProgressState -SkipCircuitBreaker:$SkipCircuitBreaker

            if ($syncResult.Success) {
                return @{
                    Success = $true
                    Output = $syncResult.Output
                    ErrorMessage = $syncResult.Error
                    ExitCode = $syncResult.ExitCode
                }
            }

            if (-not $syncResult.IsTransient -or $currentAttempt -ge $RetryCount) {
                # winget prints most of its failure text ("No package found matching input
                # criteria.", "No installed package found...") on stdout and leaves stderr empty,
                # so fall back to stdout or callers would see a blank error message.
                $failureMessage = $syncResult.Error
                if ([string]::IsNullOrWhiteSpace($failureMessage) -and -not [string]::IsNullOrWhiteSpace($syncResult.Output)) {
                    $failureMessage = ([string]$syncResult.Output).Trim()
                }
                return @{
                    Success = $false
                    Output = $syncResult.Output
                    ErrorMessage = $failureMessage
                    ExitCode = $syncResult.ExitCode
                }
            }

            $nextAttempt = $currentAttempt + 1
            $delaySeconds = $RetryDelaySeconds * [Math]::Pow(2, $currentAttempt)
            Write-Debug "WinGet command failed with transient error. Retrying in $delaySeconds seconds (attempt $nextAttempt/$RetryCount)..."
            Start-Sleep -Seconds $delaySeconds
            $currentAttempt = $nextAttempt
        }
    }
    catch {
        Write-Debug "WinGet command failed: $($_.Exception.Message)"
        if (Get-Command -Name Add-ObservabilityMetric -ErrorAction SilentlyContinue) {
            Add-ObservabilityMetric -MetricName "CommandFailures"
        }
        # Everything thrown before winget was launched (argument rejection, breaker already open,
        # winget not installed) is excluded from circuit-breaker accounting; otherwise a few bad
        # search terms trip the breaker and then every refused call restarts the cooldown.
        if (-not $SkipCircuitBreaker -and $winGetLaunched) {
            Register-CircuitBreakerFailure -Context "Exception"
        }
        return @{ Success = $false; ErrorMessage = $_.Exception.Message; ExitCode = -1 }
    }
}

<#
.SYNOPSIS
    Starts a WinGet command as a background PowerShell job.
.DESCRIPTION
    Creates a background job with script block to run WinGet process asynchronously,
    with stdout/stderr capture and timeout handling.
.PARAMETER WingetPath
    Path to winget.exe.
.PARAMETER ArgumentString
    Pre-formatted argument string.
.PARAMETER TimeoutSeconds
    Timeout in seconds. Defaults to 120.
#>
function Start-WinGetAsyncJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WingetPath,
        [Parameter(Mandatory)][string]$ArgumentString,
        [int]$TimeoutSeconds = 120
    )

    $jobScriptBlock = {
        param($ArgumentString, $ExePath, $LocalTimeoutSeconds)
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $ExePath
        $psi.Arguments = $ArgumentString
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
        $psi.CreateNoWindow = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        $timeoutMs = [Math]::Max(1, [int]$LocalTimeoutSeconds) * 1000

        try {
            if (-not $proc.WaitForExit($timeoutMs)) {
                try { $proc.Kill($true) } catch {
                    try { $proc.Kill() } catch { Write-Debug "Failed to terminate timed-out process: $($_.Exception.Message)" }
                }
                return @{
                    FullOutput = ""
                    ErrorOutput = "WinGet command timed out after $LocalTimeoutSeconds seconds."
                    ErrorMessage = "WinGet command timed out after $LocalTimeoutSeconds seconds."
                    ExitCode = -1
                    TimedOut = $true
                }
            }

            $allTasks = [System.Threading.Tasks.Task[]]@($stdoutTask, $stderrTask)
            [void][System.Threading.Tasks.Task]::WaitAll($allTasks, 5000)

            $stdout = ""
            $stderr = ""
            try { $stdout = $stdoutTask.GetAwaiter().GetResult() } catch { Write-Debug "Failed to read stdout: $($_.Exception.Message)" }
            try { $stderr = $stderrTask.GetAwaiter().GetResult() } catch { Write-Debug "Failed to read stderr: $($_.Exception.Message)" }

            return @{
                FullOutput = $stdout
                ErrorOutput = $stderr
                ErrorMessage = $stderr
                ExitCode = $proc.ExitCode
                TimedOut = $false
            }
        }
        finally {
            if ($proc) { $proc.Dispose() }
        }
    }

    $job = Start-Job -ScriptBlock $jobScriptBlock -ArgumentList $ArgumentString, $WingetPath, $TimeoutSeconds
    $Script:State.ActiveJobs[$job.Id] = $job
    return $job
}

<#
.SYNOPSIS
    Receives and processes result from a WinGet async job.
.DESCRIPTION
    Waits for background job completion, extracts result hashtable, returns structured output.
.PARAMETER Job
    The PowerShell Job object from Start-WinGetAsyncJob.
.PARAMETER TimeoutSeconds
    Maximum wait time in seconds. Defaults to 120.
#>
function Receive-WinGetAsyncJob {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param(
        [Parameter(Mandatory)][System.Management.Automation.Job]$Job,
        [int]$TimeoutSeconds = 120
    )

    $waitTimeout = $TimeoutSeconds + 30
    if (-not ($Job | Wait-Job -Timeout $waitTimeout)) {
        $Script:State.ActiveJobs.Remove($Job.Id) | Out-Null
        $Job | Stop-Job -ErrorAction SilentlyContinue
        $Job | Remove-Job -Force -ErrorAction SilentlyContinue
        throw "WinGet command timed out after $TimeoutSeconds seconds."
    }

    $rawResult = @($Job | Receive-Job)
    $Script:State.ActiveJobs.Remove($Job.Id) | Out-Null
    $Job | Remove-Job -Force

    $result = $null
    for ($ri = $rawResult.Count - 1; $ri -ge 0; $ri--) {
        $candidate = $rawResult[$ri]
        if ($candidate -is [hashtable] -or ($null -ne $candidate -and $candidate.PSObject -and $candidate.PSObject.Properties['ExitCode'])) {
            $result = $candidate
            break
        }
    }

    if (-not $result) {
        throw "WinGet job returned unexpected output (no result hashtable found)."
    }

    $out = ""
    if ($result.ExitCode -eq 0) {
        $out = $result.FullOutput
    }

    $errorParts = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($result.ErrorOutput)) {
        $errorParts.Add($result.ErrorOutput.Trim())
    }
    if ($result.ExitCode -ne 0 -and -not [string]::IsNullOrWhiteSpace($result.FullOutput)) {
        $errorParts.Add($result.FullOutput.Trim())
    }
    $err = $errorParts -join [Environment]::NewLine

    return @{
        Success = ($result.ExitCode -eq 0)
        Output = $out
        ErrorMessage = $err
        ExitCode = $result.ExitCode
    }
}

<#
.SYNOPSIS
    Creates ApplicationInfo object from a parsed WinGet table row.
.DESCRIPTION
    Shared helper that converts parsed PSCustomObject from ConvertFrom-WinGetTable
    into strongly-typed ApplicationInfo with validation, versioning, and category detection.
.PARAMETER ParsedApp
    The parsed application object with Name, Id, Version, Source properties.
.PARAMETER MarkAsInstalled
    Switch to set IsInstalled flag and current version.
#>
function New-ApplicationInfoFromParsedRow {
    [CmdletBinding()]
    [OutputType([ApplicationInfo])]
    param(
        [Parameter(Mandatory)][PSCustomObject]$ParsedApp,
        [bool]$MarkAsInstalled = $false
    )

    $packageId = $ParsedApp.Id.Trim()
    $appName = $ParsedApp.Name.Trim()

    $source = "unknown"
    if ($ParsedApp.PSObject.Properties['Source'] -and $ParsedApp.Source) {
        $source = $ParsedApp.Source.Trim().ToLower()
    }

    if (-not (Test-ValidWinGetPackage -PackageId $packageId -Source $source)) {
        Write-Debug "Skipping invalid package: $packageId from $source"
        return $null
    }

    $app = [ApplicationInfo]::new($appName, $packageId)
    $app.Source = $source
    $app.IsInstalled = $MarkAsInstalled

    # Strip WinGet version prefix markers (e.g. Python Launcher reports "> 3.13.5")
    $cleanVersion = if ($ParsedApp.Version) { $ParsedApp.Version.Trim() -replace '^[><]=?\s*', '' } else { $null }

    if ($MarkAsInstalled) {
        $app.CurrentVersion = if ($cleanVersion) { $cleanVersion } else { "Unknown" }
        $app.AvailableVersion = $app.CurrentVersion
    }
    else {
        $app.AvailableVersion = if ($cleanVersion) { $cleanVersion } else { "Unknown" }
    }

    # Categorize using compiled patterns or fallback mappings
    if ($Script:State.CategoryPatterns.Count -gt 0) {
        $searchText = "$appName $packageId".ToLower()
        foreach ($category in $Script:State.CategoryPatterns.Keys) {
            if ($Script:State.CategoryPatterns[$category].IsMatch($searchText)) {
                $app.Category = $category
                break
            }
        }
    }
    else {
        $app.Category = $app.DetectCategory($Script:State.CategoryMappings)
    }

    # Refresh computed properties now that IsInstalled and all fields are set correctly.
    # The constructor calls UpdateComputedProperties() when IsInstalled/HasUpdate are both false,
    # so StateLabel would be stale if IsInstalled was set after construction.
    $app.UpdateComputedProperties()

    return $app
}

<#
.SYNOPSIS
    Rebuilds a live [ApplicationInfo] from a property bag that crossed a job/runspace boundary.
.DESCRIPTION
    Start-Job (search, refresh) returns class instances as "Deserialized.ApplicationInfo" property
    bags. Those do not bind to [ApplicationInfo] parameters and have no methods, so Install,
    Uninstall, Show Details and Download silently did nothing for rows that came from a search.
    Live objects are returned unchanged; null or rows without a package id yield $null.
.PARAMETER InputObject
    The live or deserialized application.
#>
function ConvertTo-LiveApplicationInfo {
    [CmdletBinding()]
    [OutputType([ApplicationInfo])]
    param([AllowNull()]$InputObject)

    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [ApplicationInfo]) { return $InputObject }
    if (-not $InputObject.PSObject.Properties['PackageId'] -or [string]::IsNullOrWhiteSpace([string]$InputObject.PackageId)) {
        return $null
    }

    $name = ''
    if ($InputObject.PSObject.Properties['Name']) { $name = [string]$InputObject.Name }
    $app = [ApplicationInfo]::new($name, ([string]$InputObject.PackageId).Trim())

    foreach ($field in @('Category', 'Priority', 'CurrentVersion', 'AvailableVersion', 'DesiredVersion', 'Publisher', 'Source')) {
        if ($InputObject.PSObject.Properties[$field] -and -not [string]::IsNullOrEmpty([string]$InputObject.$field)) {
            $app.$field = [string]$InputObject.$field
        }
    }
    foreach ($flag in @('HasUpdate', 'IsInstalled', 'IsInMyList', 'IsSelected')) {
        if ($InputObject.PSObject.Properties[$flag]) {
            $app.$flag = [bool]$InputObject.$flag
        }
    }
    $app.UpdateComputedProperties()
    return $app
}

<#
.SYNOPSIS
    Checks if the application list cache has expired.
.DESCRIPTION
    Compares last refresh time against CacheTimeoutMinutes configuration to determine
    if cached application list should be refreshed.
#>
function Test-CacheExpired {
    [CmdletBinding()]
    param()

    $timeoutMinutes = [AppConfiguration]::CacheTimeoutMinutes
    $isExpired = ([datetime]::UtcNow - $Script:State.LastRefreshTime).TotalMinutes -gt $timeoutMinutes
    Write-Debug "Cache expiry check: Expired=$isExpired (last refresh: $($Script:State.LastRefreshTime))"
    return $isExpired

}

<#
.SYNOPSIS
    Compiles category matching regex patterns from keyword mappings.
.DESCRIPTION
    Builds compiled regex patterns for each category to enable fast case-insensitive
    keyword matching during application categorization.
.PARAMETER CategoryMappings
    Hashtable of category names to keyword arrays.
#>
function Initialize-CategoryPatterns {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$CategoryMappings)

    $Script:State.CategoryPatterns = @{}
    $allKeywords = @{}
    foreach ($category in $CategoryMappings.Keys) {
        $keywords = @($CategoryMappings[$category] | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
        if ($keywords.Count -gt 0) {
            foreach ($kw in $keywords) {
                $kwLower = ([string]$kw).ToLowerInvariant()
                if ($allKeywords.ContainsKey($kwLower) -and $allKeywords[$kwLower] -ne $category) {
                    Write-Debug "Keyword overlap: '$kw' appears in both '$($allKeywords[$kwLower])' and '$category'. First match wins."
                }
                $allKeywords[$kwLower] = $category
            }
            $pattern = ($keywords | Sort-Object { ([string]$_).Length } -Descending | ForEach-Object { [regex]::Escape([string]$_) }) -join '|'
            $Script:State.CategoryPatterns[$category] = [regex]::new(
                "\b(?>$pattern)\b",
                [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
            )
        }
    }
    Write-Debug "Initialized category patterns for $($Script:State.CategoryPatterns.Count) categories."

}

<#
.SYNOPSIS
    Central error handling with optional retry logic.
.DESCRIPTION
    Logs errors, optionally retries with exponential backoff, optionally rethrows.
    Records detailed error information for observability.
.PARAMETER Context
    Error context description.
.PARAMETER ErrorRecord
    The error record to handle.
.PARAMETER Level
    Log level: Info, Warning, or Error. Defaults to Error.
.PARAMETER Critical
    Switch to rethrow after logging.
.PARAMETER Retry
    Switch to enable retry logic.
.PARAMETER MaxRetries
    Maximum retry attempts. Defaults to 3.
.PARAMETER RetryLogic
    Script block to execute for each retry attempt.
#>
function Invoke-ErrorPolicy {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Context,
        [Parameter(Mandatory)]$ErrorRecord,
        [ValidateSet("Info", "Warning", "Error")][string]$Level = "Error",
        [switch]$Critical,
        [switch]$Retry,
        [int]$MaxRetries = 3,
        [scriptblock]$RetryLogic
    )

    $message = "${Context}: $($ErrorRecord.Exception.Message)"
    Write-LogMessage $message -Level $Level

    # Record detailed error context for observability.
    $fullError = @{
        Context = $Context
        Exception = $ErrorRecord.Exception.GetType().FullName
        Message = $ErrorRecord.Exception.Message
        StackTrace = $ErrorRecord.Exception.StackTrace
        Time = [datetime]::UtcNow.ToString('o')
    }

    if ($Retry -and $MaxRetries -gt 0 -and $RetryLogic) {
        for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
            try {
                Write-LogMessage "Retry attempt $attempt/$MaxRetries for: $Context" -Level Warning
                $result = & $RetryLogic
                Write-LogMessage "Retry succeeded on attempt $attempt" -Level Info
                return $result
            }
            catch {
                if ($attempt -eq $MaxRetries) {
                    Write-LogMessage "All retry attempts failed for: $Context" -Level Error
                    $fullError.RetryFailed = $true
                    $fullError.RetryAttempts = $attempt

                    if ($Critical) {
                        throw $ErrorRecord.Exception
                    }
                }
                else {
                    $jitter = (Get-Random -Minimum 0 -Maximum 1000) / 1000.0
                    $delay = [Math]::Pow(2, $attempt) + $jitter
                    Write-LogMessage "Retry attempt $($attempt + 1)/$MaxRetries after $([Math]::Round($delay, 2))s for: $Context" -Level Warning
                    Start-Sleep -Seconds $delay
                }
            }
        }
    }

    if ($Critical) {
        throw $ErrorRecord.Exception
    }

}

<#
.SYNOPSIS
    Wraps script execution with timeout, error handling, and optional logging.
.DESCRIPTION
    Provides safe execution wrapper with configurable timeout, error logging,
    error return object, or default return value on failure.
.PARAMETER ScriptBlock
    The script block to execute.
.PARAMETER Context
    Operation name for logging.
.PARAMETER LogErrors
    Switch to enable error logging.
.PARAMETER ReturnError
    Switch to return error hashtable instead of throwing.
.PARAMETER TimeoutSeconds
    Execution timeout in seconds. 0 means no timeout.
.PARAMETER DefaultReturn
    Value to return on error if not throwing.
#>
function Invoke-Safe {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param(
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [string]$Context = "Operation",
        [switch]$LogErrors,
        [switch]$ReturnError,
        [int]$TimeoutSeconds = 0,
        [object]$DefaultReturn = $null
    )

    $startTime = [datetime]::UtcNow

    try {
        if ($TimeoutSeconds -gt 0) {
            $job = Start-Job -ScriptBlock $ScriptBlock -ErrorAction Stop
            $result = $job | Wait-Job -Timeout $TimeoutSeconds
            if (-not $result) {
                $job | Stop-Job -ErrorAction SilentlyContinue
                $job | Remove-Job -Force -ErrorAction SilentlyContinue
                throw "Operation '$Context' timed out after $TimeoutSeconds seconds"
            }
            $output = $job | Receive-Job
            $job | Remove-Job -Force
            return $output
        }
        else {
            return & $ScriptBlock
        }
    }
    catch {
        $elapsed = ([datetime]::UtcNow - $startTime).TotalSeconds
        $errorDetails = @{
            Context = $Context
            Exception = $_.Exception.GetType().Name
            Message = $_.Exception.Message
            ElapsedSeconds = $elapsed
            Timeout = ($TimeoutSeconds -gt 0)
        }

        if ($LogErrors) {
            Write-LogMessage "Error in $Context after ${elapsed}s: $($_.Exception.Message)" -Level Error
        }

        if ($ReturnError) {
            return @{
                Success = $false
                Error = $_
                Context = $Context
                Details = $errorDetails
            }
        }
        elseif ($null -ne $DefaultReturn) {
            return $DefaultReturn
        }
        else {
            throw
        }
    }
}

#endregion 5 Core Utility Functions
