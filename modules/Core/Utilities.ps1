function Protect-SecretText {
    [CmdletBinding()]
    [OutputType([System.String])]
    param([AllowNull()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) {
        return $Text
    }

    $redacted = $Text
    $redacted = $redacted -replace '(?i)(Authorization\s*:\s*(?:Bearer|Basic)\s+)\S+', '$1<redacted>'
    $redacted = $redacted -replace '(?im)(\bAuthorization\s*:(?!\s*(?:Bearer|Basic)\s)\s*)[^\r\n]+', '$1<redacted>'
    $redacted = $redacted -replace '(?im)(\b(?:Set-Cookie|Cookie|Cookies)\s*:\s*)[^\r\n]+', '$1<redacted>'
    $redacted = $redacted -replace '(?i)((?<![\w-])(?:[\w]+[._-])*(?:client[_-]?secret|db[_-]?password|refresh[_-]?token|x[_-]?api[_-]?key|api[_-]?key|token|password|passwd|pwd|secret|access[_-]?token|cookie|cookies|set[_-]?cookie|authorization(?!\s*[=:]\s*(?:Bearer|Basic)\s))\s*[=:]\s*)(?:"[^"]*"\S*|''[^'']*''\S*|\S+)', '$1<redacted>'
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

function Get-WinGetTextLogLimitBytes {
    $configured = $null
    if ($Script:State -and $Script:State.Observability -and $Script:State.Observability.ContainsKey('MaxEventLogSizeBytes')) {
        $configured = [int64]$Script:State.Observability.MaxEventLogSizeBytes
    }
    if ($configured -gt 0) { return $configured }
    return 10MB
}

function Invoke-WinGetTextLogRetention {
    param([Parameter(Mandatory)][string]$LogFilePath)

    $directory = Split-Path -Parent $LogFilePath
    if ([string]::IsNullOrWhiteSpace($directory) -or -not (Test-Path -LiteralPath $directory -PathType Container)) {
        return
    }

    $maxFiles = 10
    if ($Script:State -and $Script:State.Observability -and $Script:State.Observability.ContainsKey('MaxLogFiles')) {
        $maxFiles = [Math]::Max(5, [int]$Script:State.Observability.MaxLogFiles)
    }
    $activeFullPath = [System.IO.Path]::GetFullPath($LogFilePath)
    $maxBytes = Get-WinGetTextLogLimitBytes
    $retained = 0
    $files = Get-ChildItem -LiteralPath $directory -Filter 'winget-gui-manager-*.log*' -File -ErrorAction SilentlyContinue |
        Sort-Object -Property LastWriteTime, Name -Descending
    foreach ($file in $files) {
        if ($file.Length -gt $maxBytes) {
            Limit-Utf8FileBytes -Path $file.FullName -MaxBytes $maxBytes
        }
        if ([string]::Equals($file.FullName, $activeFullPath, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        $retained++
        if ($retained -ge $maxFiles) {
            Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-WinGetTextLogRotationIfNeeded {
    param(
        [Parameter(Mandatory)][string]$LogFilePath,
        [Parameter(Mandatory)][int]$IncomingBytes
    )

    if (-not (Test-Path -LiteralPath $LogFilePath -PathType Leaf)) { return }
    $current = Get-Item -LiteralPath $LogFilePath -ErrorAction SilentlyContinue
    if (-not $current -or $current.Length -eq 0) { return }
    if ($current.Length + $IncomingBytes -le (Get-WinGetTextLogLimitBytes)) { return }

    $archivePath = "$LogFilePath.1"
    if (Test-Path -LiteralPath $archivePath) {
        Remove-Item -LiteralPath $archivePath -Force -ErrorAction SilentlyContinue
    }
    Move-Item -LiteralPath $LogFilePath -Destination $archivePath -Force -ErrorAction Stop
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
                Write-Debug "Log mutex timed out; dropping file entry to preserve bounded rotation."
            }
            else {
                $logEntry = $formattedMessage + [Environment]::NewLine
                $incomingBytes = [System.Text.Encoding]::UTF8.GetByteCount($logEntry)
                Invoke-WinGetTextLogRotationIfNeeded -LogFilePath $Script:State.LogFilePath -IncomingBytes $incomingBytes
                Write-Utf8BoundedAppend -Path $Script:State.LogFilePath -Content $logEntry -MaxBytes (Get-WinGetTextLogLimitBytes)
                Invoke-WinGetTextLogRetention -LogFilePath $Script:State.LogFilePath
            }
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
function script:Get-CharacterDisplayWidth {
    param([char]$Character)

    $cp = [int]$Character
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
        return 2
    }
    return 1
}

function script:Get-StringIndexAtDisplayColumn {
    param([string]$Text, [int]$DisplayColumn)
    if ($DisplayColumn -le 0) { return 0 }
    $targetColumn = $DisplayColumn - 1
    $dispCol = 0
    for ($si = 0; $si -lt $Text.Length; $si++) {
        if ($dispCol -ge $targetColumn) { return $si }
        $dispCol += Get-CharacterDisplayWidth -Character $Text[$si]
    }
    return $Text.Length
}

function script:Get-StringDisplayColumnAtIndex {
    param([string]$Text, [int]$Index)

    $displayColumn = 0
    for ($si = 0; $si -lt $Index -and $si -lt $Text.Length; $si++) {
        $displayColumn += Get-CharacterDisplayWidth -Character $Text[$si]
    }
    return $displayColumn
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
                Start = Get-StringDisplayColumnAtIndex -Text $headerLine -Index $match.Index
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

function Get-Utf8TextWithinByteLimit {
    param(
        [AllowNull()][string]$Text,
        [Parameter(Mandatory)][int64]$MaxBytes
    )

    if ($MaxBytes -le 0) { return $Text }
    $encoding = New-Object System.Text.UTF8Encoding($false)
    $value = [string]$Text
    $byteCount = $encoding.GetByteCount($value)
    if ($byteCount -le $MaxBytes) { return $value }

    $bytes = $encoding.GetBytes($value)
    $length = [int]$MaxBytes
    # If the cut lands in a multibyte sequence, back up to its leading byte and exclude the
    # whole character. Retained output therefore remains valid UTF-8 rather than ending mid-codepoint.
    while ($length -gt 0 -and $length -lt $bytes.Length -and (($bytes[$length] -band 0xC0) -eq 0x80)) {
        $length--
    }
    if ($length -eq 0) { return '' }
    return $encoding.GetString($bytes, 0, $length)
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
.PARAMETER MaxBytes
    Optional encoded UTF-8 byte limit. Oversized content is truncated at a character boundary.
#>
function Write-Utf8NoBomFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][AllowNull()][string]$Content,
        [int64]$MaxBytes = 0
    )

    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $encoding = New-Object System.Text.UTF8Encoding($false)
    $boundedContent = if ($MaxBytes -gt 0) { Get-Utf8TextWithinByteLimit -Text $Content -MaxBytes $MaxBytes } else { [string]$Content }
    [System.IO.File]::WriteAllText($fullPath, $boundedContent, $encoding)
}

function Limit-Utf8FileBytes {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][int64]$MaxBytes
    )

    if ($MaxBytes -le 0 -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $file = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if (-not $file -or $file.Length -le $MaxBytes) { return }
    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $content = [System.IO.File]::ReadAllText($fullPath)
    Write-Utf8NoBomFile -Path $fullPath -Content $content -MaxBytes $MaxBytes
}

function Write-Utf8BoundedAppend {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][AllowNull()][string]$Content,
        [Parameter(Mandatory)][int64]$MaxBytes
    )

    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $encoding = New-Object System.Text.UTF8Encoding($false)
    $boundedContent = Get-Utf8TextWithinByteLimit -Text $Content -MaxBytes $MaxBytes
    $incomingBytes = $encoding.GetByteCount($boundedContent)
    if (Test-Path -LiteralPath $fullPath -PathType Leaf) {
        $currentLength = (Get-Item -LiteralPath $fullPath).Length
        if ($currentLength + $incomingBytes -gt $MaxBytes) {
            throw "Cannot append UTF-8 content within the configured $MaxBytes-byte log limit."
        }
    }
    [System.IO.File]::AppendAllText($fullPath, $boundedContent, $encoding)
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

function Get-WinGetAppInstallerExecutable {
    <#
    .SYNOPSIS
        Returns winget.exe inside the current user's registered Microsoft.DesktopAppInstaller package.
    .DESCRIPTION
        Uses the AppX API rather than listing Program Files\WindowsApps, which a non-packaged process
        such as Windows PowerShell 5.1 is not allowed to enumerate. The package family name is derived
        from the publisher certificate, so a look-alike package cannot claim it.
    #>
    [CmdletBinding()]
    [OutputType([System.String])]
    param()

    if (-not (Get-Command -Name Get-AppxPackage -ErrorAction SilentlyContinue)) { return $null }
    try {
        $package = @(Get-AppxPackage -Name 'Microsoft.DesktopAppInstaller' -ErrorAction Stop) |
            Where-Object { $_.PackageFamilyName -eq 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe' -and $_.InstallLocation } |
            Sort-Object -Property @{ Expression = { try { [version]$_.Version } catch { [version]'0.0' } } } -Descending |
            Select-Object -First 1
        if (-not $package) { return $null }
        $candidate = Join-Path ([string]$package.InstallLocation) 'winget.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf) { return [System.IO.Path]::GetFullPath($candidate) }
    }
    catch {
        Write-Debug "App Installer package lookup failed: $($_.Exception.Message)"
    }
    return $null
}

function Test-WinGetAppInstallerPackageTrusted {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param([AllowNull()][string]$PackageRoot)

    # Positive results are cached per session: this runs before every winget call and the AppX
    # query costs about a second. A package update changes the path, which forces a re-check.
    if ($Script:WinGetTrustedAppInstallerPath -and
        (Test-Path -LiteralPath $Script:WinGetTrustedAppInstallerPath -PathType Leaf)) {
        return $true
    }

    $packageExe = Get-WinGetAppInstallerExecutable
    if ([string]::IsNullOrWhiteSpace($packageExe)) { return $false }
    if ([string]::IsNullOrWhiteSpace($PackageRoot)) { return $false }
    $rootPrefix = [System.IO.Path]::GetFullPath($PackageRoot).TrimEnd('\') + '\'
    if (-not $packageExe.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }

    if (Get-Command -Name Get-AuthenticodeSignature -ErrorAction SilentlyContinue) {
        try {
            $signature = Get-AuthenticodeSignature -LiteralPath $packageExe
            if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) { return $false }
        }
        catch { return $false }
    }
    $Script:WinGetTrustedAppInstallerPath = $packageExe
    return $true
}

function Test-WinGetTrustedExecutable {
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowNull()][string]$AliasPath,
        [AllowNull()][string]$PackageRoot
    )

    try { $fullPath = [System.IO.Path]::GetFullPath($Path) }
    catch { return $false }
    if (-not [string]::Equals([System.IO.Path]::GetFileName($fullPath), 'winget.exe', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $isAlias = -not [string]::IsNullOrWhiteSpace($AliasPath) -and
        [string]::Equals($fullPath, [System.IO.Path]::GetFullPath($AliasPath), [System.StringComparison]::OrdinalIgnoreCase)
    $isPackage = $false
    if (-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
        $packageFullPath = [System.IO.Path]::GetFullPath($PackageRoot)
        $isPackage = [string]::Equals([System.IO.Path]::GetDirectoryName($fullPath), $packageFullPath, [System.StringComparison]::OrdinalIgnoreCase)
    }
    if (-not $isAlias -and -not $isPackage) { return $false }
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) { return $false }

    if ($isAlias) {
        $aliasItem = Get-Item -LiteralPath $fullPath -Force -ErrorAction SilentlyContinue
        if ($aliasItem -and ($aliasItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            # The real per-user winget.exe is an App Execution Alias: an AppExecLink reparse point that
            # cannot be opened for reading, so Get-AuthenticodeSignature always throws on it ("The file
            # cannot be accessed by the system"). Trust it only when the package it activates is the
            # registered Microsoft.DesktopAppInstaller and that package's winget.exe is validly signed.
            return (Test-WinGetAppInstallerPackageTrusted -PackageRoot $PackageRoot)
        }
    }

    # Elevated callers never fall back to an unverified file, even in a WindowsApps directory.
    if (Get-Command -Name Get-AuthenticodeSignature -ErrorAction SilentlyContinue) {
        try {
            $signature = Get-AuthenticodeSignature -LiteralPath $fullPath
            if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) { return $false }
        }
        catch { return $false }
    }
    return $true
}

<#
.SYNOPSIS
    Resolves the full path of winget.exe, or $null when it is not installed.
.DESCRIPTION
    Only an application match counts. Elevated sessions accept only the per-user WindowsApps alias
    or a Program Files WindowsApps Microsoft.DesktopAppInstaller package, with a Valid Authenticode
    signature when signature checking is available. Non-elevated sessions retain the PATH fallback.
#>
function Get-WinGetExecutablePath {
    [CmdletBinding()]
    [OutputType([System.String])]
    param()

    $aliasPath = $null
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $aliasPath = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
    }
    $packageRoot = $null
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramFiles)) {
        $packageRoot = Join-Path $env:ProgramFiles 'WindowsApps'
    }

    # Elevation is a security boundary: only an explicit Boolean false permits the PATH fallback.
    # A failed, missing, or malformed check therefore uses the trusted-WindowsApps-only path.
    $isElevated = $true
    try {
        if (Get-Command -Name Test-IsElevatedSession -ErrorAction SilentlyContinue) {
            $elevationErrors = @()
            $elevationResult = Test-IsElevatedSession -ErrorVariable elevationErrors
            if ($elevationErrors.Count -eq 0 -and $elevationResult -is [bool]) {
                $isElevated = $elevationResult
            }
        }
        else {
            $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
            $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
            $isElevated = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
        }
    }
    catch { $isElevated = $true }

    if ($isElevated) {
        if ($aliasPath -and (Test-WinGetTrustedExecutable -Path $aliasPath -AliasPath $aliasPath -PackageRoot $packageRoot)) {
            return [System.IO.Path]::GetFullPath($aliasPath)
        }

        if ($packageRoot -and (Test-Path -LiteralPath $packageRoot -PathType Container)) {
            $packageDirectories = Get-ChildItem -LiteralPath $packageRoot -Directory -Filter 'Microsoft.DesktopAppInstaller_*' -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending
            foreach ($packageDirectory in $packageDirectories) {
                $candidate = Join-Path $packageDirectory.FullName 'winget.exe'
                if (Test-WinGetTrustedExecutable -Path $candidate -AliasPath $aliasPath -PackageRoot $packageDirectory.FullName) {
                    return [System.IO.Path]::GetFullPath($candidate)
                }
            }
        }

        foreach ($command in @(Get-Command -Name 'winget.exe' -CommandType Application -All -ErrorAction SilentlyContinue)) {
            if ([string]::IsNullOrWhiteSpace([string]$command.Source)) { continue }
            if (Test-WinGetTrustedExecutable -Path $command.Source -AliasPath $aliasPath -PackageRoot $packageRoot) {
                return [System.IO.Path]::GetFullPath([string]$command.Source)
            }
        }
        return $null
    }

    $command = Get-Command -Name 'winget.exe' -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($command -and -not [string]::IsNullOrWhiteSpace([string]$command.Source)) {
        return [System.IO.Path]::GetFullPath([string]$command.Source)
    }
    if ($aliasPath -and (Test-Path -LiteralPath $aliasPath -PathType Leaf)) {
        return [System.IO.Path]::GetFullPath($aliasPath)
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
    HalfOpenSuccesses = 0
    StateVersion = 0
    StateMutationUtcTicks = [long]0
    HalfOpenGeneration = 0
    ProbeTickets = @{}
}
$Script:CircuitBreakerSyncRoot = [object]::new()
# Session cache for Test-WinGetAppInstallerPackageTrusted (validated App Installer winget.exe).
$Script:WinGetTrustedAppInstallerPath = $null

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

function Get-CircuitBreakerProbeTickets {
    $tickets = Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'ProbeTickets'
    if ($tickets -isnot [System.Collections.IDictionary]) {
        $tickets = @{}
        Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'ProbeTickets' -Value $tickets
    }
    return $tickets
}

function Advance-CircuitBreakerStateVersion {
    # Callers hold CircuitBreakerSyncRoot. StateVersion remains a local diagnostic counter;
    # StateMutationUtcTicks is the globally comparable ordering token for snapshots.
    $version = [long](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'StateVersion')
    $previousMutation = [long](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'StateMutationUtcTicks')
    $mutation = [datetime]::UtcNow.Ticks
    if ($mutation -le $previousMutation) { $mutation = $previousMutation + 1 }
    Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'StateVersion' -Value ($version + 1)
    Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'StateMutationUtcTicks' -Value $mutation
}

function Get-CircuitBreakerSnapshot {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param()

    if (-not $Script:CircuitBreakerSyncRoot) { $Script:CircuitBreakerSyncRoot = [object]::new() }
    $snapshot = $null
    $lockTaken = $false
    [System.Threading.Monitor]::Enter($Script:CircuitBreakerSyncRoot)
    $lockTaken = $true
    try {
        $source = $Script:CircuitBreaker
        $snapshot = @{
            Failures = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'Failures')
            LastFailure = Get-CircuitBreakerValue -CircuitBreaker $source -Name 'LastFailure'
            IsOpen = [bool](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'IsOpen')
            IsHalfOpen = [bool](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'IsHalfOpen')
            Threshold = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'Threshold')
            TimeoutSeconds = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'TimeoutSeconds')
            HalfOpenMaxCalls = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'HalfOpenMaxCalls')
            HalfOpenCalls = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'HalfOpenCalls')
            HalfOpenSuccesses = [int](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'HalfOpenSuccesses')
            StateVersion = [long](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'StateVersion')
            StateMutationUtcTicks = [long](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'StateMutationUtcTicks')
            HalfOpenGeneration = [long](Get-CircuitBreakerValue -CircuitBreaker $source -Name 'HalfOpenGeneration')
        }
    }
    finally {
        if ($lockTaken) { [System.Threading.Monitor]::Exit($Script:CircuitBreakerSyncRoot) }
    }
    return $snapshot
}

function Sync-CircuitBreakerState {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$CircuitBreaker)

    if (-not $Script:CircuitBreakerSyncRoot) { $Script:CircuitBreakerSyncRoot = [object]::new() }
    $lockTaken = $false
    [System.Threading.Monitor]::Enter($Script:CircuitBreakerSyncRoot)
    $lockTaken = $true
    try {
        $tickets = Get-CircuitBreakerProbeTickets
        $incomingVersionValue = Get-CircuitBreakerValue -CircuitBreaker $CircuitBreaker -Name 'StateVersion'
        $incomingMutationValue = Get-CircuitBreakerValue -CircuitBreaker $CircuitBreaker -Name 'StateMutationUtcTicks'
        $hasIncomingMutation = $null -ne $incomingMutationValue
        $incomingMutation = [long]0
        $hasValidMutation = $hasIncomingMutation -and
            [long]::TryParse([string]$incomingMutationValue, [ref]$incomingMutation) -and
            $incomingMutation -ge 0
        $liveVersion = [long](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'StateVersion')
        $liveMutation = [long](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'StateMutationUtcTicks')
        $liveGeneration = [long](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'HalfOpenGeneration')

        # Numeric versions are local to each dot-sourced runspace. Only the UTC mutation timestamp
        # can order independent snapshots; an older snapshot is ignored regardless of its version.
        if ($hasValidMutation -and $incomingMutation -lt $liveMutation) { return }

        # A versionless, timestamp-less partial object is an explicit local initialization/update.
        # Versioned objects without a usable timestamp are legacy/ambiguous snapshots and must merge.
        $isExplicitLocalMutation = $null -eq $incomingVersionValue -and -not $hasIncomingMutation
        $isNewerSnapshot = $hasValidMutation -and $incomingMutation -gt $liveMutation
        $canReplace = ($isExplicitLocalMutation -or $isNewerSnapshot) -and $tickets.Count -eq 0
        $keys = @('Failures', 'LastFailure', 'IsOpen', 'IsHalfOpen', 'Threshold', 'TimeoutSeconds', 'HalfOpenMaxCalls', 'HalfOpenCalls', 'HalfOpenSuccesses')

        if ($canReplace) {
            foreach ($key in $keys) {
                $value = Get-CircuitBreakerValue -CircuitBreaker $CircuitBreaker -Name $key
                if ($null -eq $value -and $key -notin @('LastFailure')) { continue }
                Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name $key -Value $value
            }
        }
        else {
            # Equal, missing, malformed, or ticket-conflicted snapshots cannot prove that an OPEN
            # state or a newer failure was superseded. Merge those facts conservatively.
            $incomingFailures = Get-CircuitBreakerValue -CircuitBreaker $CircuitBreaker -Name 'Failures'
            if ($null -ne $incomingFailures) {
                $liveFailures = [int](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'Failures')
                Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'Failures' -Value ([Math]::Max($liveFailures, [int]$incomingFailures))
            }

            foreach ($key in @('IsOpen', 'IsHalfOpen')) {
                $incomingValue = Get-CircuitBreakerValue -CircuitBreaker $CircuitBreaker -Name $key
                if ($null -ne $incomingValue) {
                    $liveValue = [bool](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name $key)
                    Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name $key -Value ($liveValue -or [bool]$incomingValue)
                }
            }

            $incomingLastFailure = Get-CircuitBreakerValue -CircuitBreaker $CircuitBreaker -Name 'LastFailure'
            if ($null -ne $incomingLastFailure) {
                $liveLastFailure = Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'LastFailure'
                if ($null -eq $liveLastFailure -or ([datetime]$incomingLastFailure) -gt ([datetime]$liveLastFailure)) {
                    Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'LastFailure' -Value $incomingLastFailure
                }
            }

            foreach ($key in @('Threshold', 'TimeoutSeconds', 'HalfOpenMaxCalls')) {
                $value = Get-CircuitBreakerValue -CircuitBreaker $CircuitBreaker -Name $key
                if ($null -ne $value) {
                    Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name $key -Value $value
                }
            }

            # Reservations and their generation belong to this runspace. Never replace them from a
            # snapshot; without reservations, retain the greatest observed half-open counters.
            if ($tickets.Count -eq 0) {
                foreach ($key in @('HalfOpenCalls', 'HalfOpenSuccesses')) {
                    $incomingValue = Get-CircuitBreakerValue -CircuitBreaker $CircuitBreaker -Name $key
                    if ($null -ne $incomingValue) {
                        $liveValue = [int](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name $key)
                        Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name $key -Value ([Math]::Max($liveValue, [int]$incomingValue))
                    }
                }
            }
        }

        $incomingGenerationValue = Get-CircuitBreakerValue -CircuitBreaker $CircuitBreaker -Name 'HalfOpenGeneration'
        # A reserved ticket is valid only for the live generation. Keep that generation
        # and its registry untouched until every local reservation has been resolved.
        if ($tickets.Count -eq 0 -and $null -ne $incomingGenerationValue) {
            Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'HalfOpenGeneration' -Value ([Math]::Max($liveGeneration, [long]$incomingGenerationValue))
        }

        if ($isExplicitLocalMutation) {
            Advance-CircuitBreakerStateVersion
        }
        else {
            # Keep the numeric counter local and monotonic, but retain the source mutation timestamp.
            # Equal-timestamp peers can therefore continue to merge conservatively.
            Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'StateVersion' -Value ($liveVersion + 1)
            if ($isNewerSnapshot) {
                Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'StateMutationUtcTicks' -Value $incomingMutation
            }
        }
        Update-CircuitBreakerStateMirror
    }
    finally {
        if ($lockTaken) { [System.Threading.Monitor]::Exit($Script:CircuitBreakerSyncRoot) }
    }
}

function Update-CircuitBreakerStateMirror {
    [CmdletBinding()]
    param()

    if ($Script:State -and $Script:State.PSObject.Properties['CircuitBreaker'] -and $Script:State.CircuitBreaker) {
        $snapshot = Get-CircuitBreakerSnapshot
        foreach ($key in $snapshot.Keys) {
            Set-CircuitBreakerValue -CircuitBreaker $Script:State.CircuitBreaker -Name $key -Value $snapshot[$key]
        }
    }
}

<#
.SYNOPSIS
    Tests if the circuit breaker allows execution.
.DESCRIPTION
    Returns whether WinGet commands can proceed based on failure count and timeout.
    Circuit breaker opens after threshold failures and resets after timeout period.
.PARAMETER NoWait
    Reject half-open admission because a fire-and-forget caller cannot return a probe ticket.
#>
function Test-CircuitBreaker {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param([switch]$NoWait)

    if (-not $Script:CircuitBreakerSyncRoot) { $Script:CircuitBreakerSyncRoot = [object]::new() }
    $enteredHalfOpen = $false
    $result = $null
    $lockTaken = $false
    [System.Threading.Monitor]::Enter($Script:CircuitBreakerSyncRoot)
    $lockTaken = $true
    try {
        if (-not $Script:CircuitBreaker.IsOpen) {
            return @{ CanExecute = $true; State = "Closed" }
        }

        $lastFailure = $Script:CircuitBreaker.LastFailure
        if ($null -eq $lastFailure) {
            return @{ CanExecute = $false; State = "Open"; RetryAfterSeconds = [int]$Script:CircuitBreaker.TimeoutSeconds }
        }
        $elapsed = ([datetime]::UtcNow - $lastFailure).TotalSeconds
        if ($elapsed -ge $Script:CircuitBreaker.TimeoutSeconds) {
            $tickets = Get-CircuitBreakerProbeTickets
            if (-not $Script:CircuitBreaker.IsHalfOpen) {
                $Script:CircuitBreaker.IsHalfOpen = $true
                $Script:CircuitBreaker.HalfOpenCalls = 0
                $Script:CircuitBreaker.HalfOpenSuccesses = 0
                $generation = [long](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'HalfOpenGeneration') + 1
                Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'HalfOpenGeneration' -Value $generation
                $tickets.Clear()
                Advance-CircuitBreakerStateVersion
                $enteredHalfOpen = $true
            }
            $generation = [long](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'HalfOpenGeneration')
            $maxCalls = [Math]::Max(1, [int]$Script:CircuitBreaker.HalfOpenMaxCalls)
            if ($Script:CircuitBreaker.HalfOpenCalls -lt $maxCalls -and -not $NoWait) {
                # Reserve a slot before the caller launches. Only this admission's GUID ticket
                # may release or count it during completion.
                $ticket = [guid]::NewGuid().ToString('N')
                $tickets[$ticket] = $generation
                $Script:CircuitBreaker.HalfOpenCalls++
                Advance-CircuitBreakerStateVersion
                $result = @{ CanExecute = $true; State = "HalfOpen"; ProbeTicket = $ticket }
            }
            else {
                $result = @{ CanExecute = $false; State = "HalfOpen"; RetryAfterSeconds = 1 }
            }
            Update-CircuitBreakerStateMirror
        }
        else {
            $result = @{
                CanExecute = $false
                State = "Open"
                RetryAfterSeconds = [int]($Script:CircuitBreaker.TimeoutSeconds - $elapsed)
            }
        }
    }
    finally {
        if ($lockTaken) { [System.Threading.Monitor]::Exit($Script:CircuitBreakerSyncRoot) }
    }
    if ($enteredHalfOpen) { Write-LogMessage "Circuit breaker entering HALF-OPEN state" -Level Warning }
    return $result
}

function Resolve-CircuitBreakerProbeTicket {
    param([Parameter(Mandatory)][string]$ProbeTicket)

    $tickets = Get-CircuitBreakerProbeTickets
    if (-not $tickets.Contains($ProbeTicket)) { return $false }
    $ticketGeneration = [long]$tickets[$ProbeTicket]
    $tickets.Remove($ProbeTicket)
    $currentGeneration = [long](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'HalfOpenGeneration')
    if (-not $Script:CircuitBreaker.IsHalfOpen -or $ticketGeneration -ne $currentGeneration) { return $false }
    if ($Script:CircuitBreaker.HalfOpenCalls -gt 0) { $Script:CircuitBreaker.HalfOpenCalls-- }
    return $true
}

<#
.SYNOPSIS
    Records a failure in the circuit breaker.
.DESCRIPTION
    Increments failure count and opens circuit if threshold is reached.
.PARAMETER Context
    Failure context description for logging.
.PARAMETER ProbeTicket
    Ticket returned by the half-open admission that this completion belongs to.
#>
function Register-CircuitBreakerFailure {
    [CmdletBinding()]
    param(
        [string]$Context = "Unknown",
        [AllowEmptyString()][string]$ProbeTicket
    )

    if (-not $Script:CircuitBreakerSyncRoot) { $Script:CircuitBreakerSyncRoot = [object]::new() }
    $reopened = $false
    $opened = $false
    $lockTaken = $false
    [System.Threading.Monitor]::Enter($Script:CircuitBreakerSyncRoot)
    $lockTaken = $true
    try {
        $hasProbeTicket = -not [string]::IsNullOrWhiteSpace($ProbeTicket)
        if ($hasProbeTicket) {
            if (-not (Resolve-CircuitBreakerProbeTicket -ProbeTicket $ProbeTicket)) { return }
        }
        elseif ($Script:CircuitBreaker.IsHalfOpen) {
            # Half-open accounting is admission-scoped; an unticketed completion cannot consume
            # another caller's reserved slot or count as a probe result.
            return
        }

        $Script:CircuitBreaker.Failures++
        $Script:CircuitBreaker.LastFailure = [datetime]::UtcNow

        if ($Script:CircuitBreaker.IsHalfOpen) {
            # A half-open probe failed: trip straight back to fully OPEN and restart the cooldown.
            $Script:CircuitBreaker.IsHalfOpen = $false
            $Script:CircuitBreaker.IsOpen = $true
            $Script:CircuitBreaker.HalfOpenCalls = 0
            $Script:CircuitBreaker.HalfOpenSuccesses = 0
            $generation = [long](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'HalfOpenGeneration') + 1
            Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'HalfOpenGeneration' -Value $generation
            (Get-CircuitBreakerProbeTickets).Clear()
            $reopened = $true
        }
        elseif ($Script:CircuitBreaker.Failures -ge $Script:CircuitBreaker.Threshold) {
            $Script:CircuitBreaker.IsOpen = $true
            $opened = $true
        }
        Advance-CircuitBreakerStateVersion
        Update-CircuitBreakerStateMirror
    }
    finally {
        if ($lockTaken) { [System.Threading.Monitor]::Exit($Script:CircuitBreakerSyncRoot) }
    }
    if ($reopened) {
        Write-LogMessage "Circuit breaker RE-OPENED after a half-open probe failed (Context: $Context)" -Level Error
    }
    elseif ($opened) {
        Write-LogMessage "Circuit breaker OPENED after $($Script:CircuitBreaker.Threshold) failures (Context: $Context)" -Level Error
    }
}

<#
.SYNOPSIS
    Records a success in the circuit breaker to restore service.
.DESCRIPTION
    In half-open state, tracks successful calls and closes circuit after max calls.
    In closed state, resets failure counter on success.
.PARAMETER ProbeTicket
    Ticket returned by the half-open admission that this completion belongs to.
#>
function Register-CircuitBreakerSuccess {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$ProbeTicket)

    if (-not $Script:CircuitBreakerSyncRoot) { $Script:CircuitBreakerSyncRoot = [object]::new() }
    $closed = $false
    $lockTaken = $false
    [System.Threading.Monitor]::Enter($Script:CircuitBreakerSyncRoot)
    $lockTaken = $true
    try {
        $hasProbeTicket = -not [string]::IsNullOrWhiteSpace($ProbeTicket)
        if ($hasProbeTicket) {
            if (-not (Resolve-CircuitBreakerProbeTicket -ProbeTicket $ProbeTicket)) { return }
        }
        elseif ($Script:CircuitBreaker.IsHalfOpen) {
            return
        }

        if ($Script:CircuitBreaker.IsHalfOpen) {
            $Script:CircuitBreaker.HalfOpenSuccesses++
            if ($Script:CircuitBreaker.HalfOpenSuccesses -ge [Math]::Max(1, [int]$Script:CircuitBreaker.HalfOpenMaxCalls)) {
                $Script:CircuitBreaker.IsOpen = $false
                $Script:CircuitBreaker.IsHalfOpen = $false
                $Script:CircuitBreaker.Failures = 0
                $Script:CircuitBreaker.HalfOpenCalls = 0
                $Script:CircuitBreaker.HalfOpenSuccesses = 0
                $generation = [long](Get-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'HalfOpenGeneration') + 1
                Set-CircuitBreakerValue -CircuitBreaker $Script:CircuitBreaker -Name 'HalfOpenGeneration' -Value $generation
                (Get-CircuitBreakerProbeTickets).Clear()
                $closed = $true
            }
        }
        else {
            $Script:CircuitBreaker.Failures = 0
            $Script:CircuitBreaker.HalfOpenSuccesses = 0
        }
        Advance-CircuitBreakerStateVersion
        Update-CircuitBreakerStateMirror
    }
    finally {
        if ($lockTaken) { [System.Threading.Monitor]::Exit($Script:CircuitBreakerSyncRoot) }
    }
    if ($closed) { Write-LogMessage "Circuit breaker CLOSED - service recovered" -Level Success }
}

#region WinGet Command Execution Functions

function Invoke-SystemTaskKill {
    param([Parameter(Mandatory)][int]$ProcessId)

    $taskKillPath = [System.IO.Path]::GetFullPath((Join-Path $env:SystemRoot 'System32\taskkill.exe'))
    $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $taskKillPath
    $startInfo.Arguments = "/PID $ProcessId /T /F"
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $killer = [System.Diagnostics.Process]::Start($startInfo)
    try {
        $stdoutTask = $killer.StandardOutput.ReadToEndAsync()
        $stderrTask = $killer.StandardError.ReadToEndAsync()
        if (-not $killer.WaitForExit(5000)) {
            try { $killer.Kill() } catch { }
            throw "System taskkill timed out for PID $ProcessId."
        }
        [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($stdoutTask, $stderrTask), 5000)
        [void]$stdoutTask.Result
        [void]$stderrTask.Result
        if ($killer.ExitCode -ne 0) { throw "System taskkill exited with code $($killer.ExitCode) for PID $ProcessId." }
    }
    finally { $killer.Dispose() }
}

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
            Invoke-SystemTaskKill -ProcessId $procId
            return
        } catch {
            Write-Debug "taskkill failed for PID ${procId}: $($_.Exception.Message)"
        }
    }

    try { $Process.Kill() } catch { Write-Debug "Fallback Kill() failed: $($_.Exception.Message)" }
}

function Wait-WinGetProcessOutput {
    param(
        [Parameter(Mandatory)][System.Diagnostics.Process]$Process,
        [int]$TimeoutSeconds = 120,
        [int]$MinimumTimeoutMs = 1000
    )

    $streams = @(
        [PSCustomObject]@{ Reader = $Process.StandardOutput; Buffer = [char[]]::new(4096); Builder = [System.Text.StringBuilder]::new(); Task = $null; Complete = $false; Error = $null }
        [PSCustomObject]@{ Reader = $Process.StandardError; Buffer = [char[]]::new(4096); Builder = [System.Text.StringBuilder]::new(); Task = $null; Complete = $false; Error = $null }
    )
    foreach ($stream in $streams) {
        $stream.Task = $stream.Reader.ReadAsync($stream.Buffer, 0, $stream.Buffer.Length)
    }

    $timeoutMs = [Math]::Max($MinimumTimeoutMs, $TimeoutSeconds * 1000)
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $timedOut = $false
    $drainDeadline = $null
    while ($true) {
        $madeProgress = $false
        foreach ($stream in $streams) {
            if (-not $stream.Task -or -not $stream.Task.IsCompleted) { continue }
            $madeProgress = $true
            try { $count = $stream.Task.Result }
            catch {
                $stream.Error = $_.Exception.Message
                $stream.Complete = $true
                $stream.Task = $null
                continue
            }
            if ($count -gt 0) {
                [void]$stream.Builder.Append($stream.Buffer, 0, $count)
                $stream.Task = $stream.Reader.ReadAsync($stream.Buffer, 0, $stream.Buffer.Length)
            }
            else {
                $stream.Complete = $true
                $stream.Task = $null
            }
        }

        $hasExited = $false
        try { $hasExited = $Process.HasExited } catch { $hasExited = $false }
        if ($hasExited -and $null -eq $drainDeadline) { $drainDeadline = $stopwatch.ElapsedMilliseconds + 5000 }

        if (-not $hasExited -and -not $timedOut) {
            $remainingMs = $timeoutMs - $stopwatch.ElapsedMilliseconds
            if ($remainingMs -le 0) {
                $timedOut = $true
                Stop-ProcessTree -Process $Process
                [void]$Process.WaitForExit(2000)
                try { $hasExited = $Process.HasExited } catch { $hasExited = $false }
                $drainDeadline = $stopwatch.ElapsedMilliseconds + 5000
            }
            else {
                [void]$Process.WaitForExit([Math]::Min(50, $remainingMs))
            }
        }

        $allComplete = $true
        foreach ($stream in $streams) {
            if (-not $stream.Complete -or $stream.Error) { $allComplete = $false; break }
        }
        if ($allComplete -and ($hasExited -or $timedOut)) { break }
        if ($null -ne $drainDeadline -and $stopwatch.ElapsedMilliseconds -ge $drainDeadline) { break }
        if (-not $madeProgress) { Start-Sleep -Milliseconds 10 }
    }
    $stopwatch.Stop()

    $exitCode = -1
    try { if ($Process.HasExited) { $exitCode = $Process.ExitCode } } catch { $exitCode = -1 }
    $captureErrors = @($streams | Where-Object { $_.Error } | ForEach-Object { [string]$_.Error })
    return @{
        ExitCode = $exitCode
        StandardOutput = $streams[0].Builder.ToString()
        StandardError = $streams[1].Builder.ToString()
        OutputComplete = ($captureErrors.Count -eq 0 -and @($streams | Where-Object { -not $_.Complete }).Count -eq 0)
        CaptureErrors = $captureErrors
        TimedOut = $timedOut
    }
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

        $capture = Wait-WinGetProcessOutput -Process $process -TimeoutSeconds $TimeoutSeconds
        $errorParts = [System.Collections.Generic.List[string]]::new()
        if (-not [string]::IsNullOrEmpty($capture.StandardError)) {
            [void]$errorParts.Add($capture.StandardError.Trim())
        }
        if ($capture.TimedOut) {
            [void]$errorParts.Add("WinGet command timed out after $TimeoutSeconds seconds.")
        }
        if (-not $capture.OutputComplete) {
            [void]$errorParts.Add("WinGet command output incomplete: stdout/stderr readers did not complete before the bounded wait expired.")
            foreach ($captureError in $capture.CaptureErrors) {
                [void]$errorParts.Add("WinGet output reader failed: $captureError")
            }
        }

        return @{
            ExitCode = $capture.ExitCode
            StandardOutput = $capture.StandardOutput
            StandardError = ($errorParts -join [Environment]::NewLine)
            OutputComplete = [bool]$capture.OutputComplete
            TimedOut = [bool]$capture.TimedOut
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
.PARAMETER ProbeTicket
    Ticket returned by the half-open admission that owns this execution.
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
        [switch]$SkipCircuitBreaker,
        [AllowEmptyString()][string]$ProbeTicket
    )

    try {
        if ($ProgressState) {
            $ProgressState.LastAttempt = $Attempt
        }
        Write-Debug ("Running WinGet command synchronously: winget " + (Protect-SecretText -Text $Arguments))

        $result = Start-WinGetProcess -ExecutablePath $WingetPath -Arguments $Arguments -TimeoutSeconds $TimeoutSeconds

        $captureFailed = $result.OutputComplete -eq $false -or $result.TimedOut -eq $true
        if ($result.ExitCode -eq 0 -and -not $captureFailed) {
            if (-not $SkipCircuitBreaker) {
                Register-CircuitBreakerSuccess -ProbeTicket $ProbeTicket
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
                if ($captureFailed -or (Test-WinGetServiceFailure -ExitCode $result.ExitCode -ErrorMessage $combinedText)) {
                    Register-CircuitBreakerFailure -Context "WinGetExitCode_$($result.ExitCode)" -ProbeTicket $ProbeTicket
                }
                else {
                    # winget answered with a package-level result (no match, already installed, hash
                    # mismatch, ...). That proves it is responsive, so it ends any failure streak.
                    Register-CircuitBreakerSuccess -ProbeTicket $ProbeTicket
                }
            }
            return @{
                Success = $false
                ExitCode = $result.ExitCode
                Output = $result.StandardOutput
                Error = $result.StandardError
                Attempt = $Attempt
                IsTransient = $captureFailed -or (Test-TransientWinGetFailure -ExitCode $result.ExitCode -ErrorMessage $combinedText)
            }
        }
    }
    catch {
        if (-not $SkipCircuitBreaker) {
            Register-CircuitBreakerFailure -Context "WinGetException_$($_.Exception.GetType().Name)" -ProbeTicket $ProbeTicket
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
    $activeProbeTicket = $null

    try {
        $logArguments = Protect-WinGetArgumentsForLog -Arguments $Arguments
        Write-Debug "Running WinGet command: winget $($logArguments -join ' ')"
        $null = Test-ArgumentSafety -Arguments $Arguments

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
            if ($NoWait) {
                $winGetLaunched = $false
                if (-not $SkipCircuitBreaker) {
                    $circuitState = Test-CircuitBreaker -NoWait
                    if (-not $circuitState.CanExecute -or $circuitState.State -eq 'HalfOpen') {
                        # A fire-and-forget caller has no completion path that could safely return
                        # a probe ticket. Reject rather than reserve a slot that can never be released.
                        throw "Circuit breaker is OPEN. WinGet temporarily unavailable. Retry after $($circuitState.RetryAfterSeconds) seconds."
                    }
                }
                $winGetLaunched = $true
                return Start-WinGetAsyncJob -WingetPath $wingetPath -ArgumentString $argString -TimeoutSeconds $TimeoutSeconds
            }

            $currentAttempt = [Math]::Max(0, $Attempt)
            while ($true) {
                $winGetLaunched = $false
                $activeProbeTicket = $null
                if (-not $SkipCircuitBreaker) {
                    $circuitState = Test-CircuitBreaker
                    if (-not $circuitState.CanExecute) {
                        throw "Circuit breaker is OPEN. WinGet temporarily unavailable. Retry after $($circuitState.RetryAfterSeconds) seconds."
                    }
                    $activeProbeTicket = [string]$circuitState.ProbeTicket
                }
                $winGetLaunched = $true
                $job = Start-WinGetAsyncJob -WingetPath $wingetPath -ArgumentString $argString -TimeoutSeconds $TimeoutSeconds
                $resultPayload = Receive-WinGetAsyncJob -Job $job -TimeoutSeconds $TimeoutSeconds
                $captureFailed = $resultPayload.OutputComplete -eq $false -or $resultPayload.TimedOut -eq $true
                if ($resultPayload.Success -and -not $captureFailed) {
                    if (-not $SkipCircuitBreaker) { Register-CircuitBreakerSuccess -ProbeTicket $activeProbeTicket }
                    return $resultPayload
                }

                $combinedText = (($resultPayload.Output, $resultPayload.ErrorMessage) -join [Environment]::NewLine)
                if (-not $SkipCircuitBreaker) {
                    if ($captureFailed -or (Test-WinGetServiceFailure -ExitCode $resultPayload.ExitCode -ErrorMessage $combinedText)) {
                        Register-CircuitBreakerFailure -Context "WinGetExitCode_$($resultPayload.ExitCode)" -ProbeTicket $activeProbeTicket
                    }
                    else {
                        Register-CircuitBreakerSuccess -ProbeTicket $activeProbeTicket
                    }
                }

                $isTransient = $captureFailed -or (Test-TransientWinGetFailure -ExitCode $resultPayload.ExitCode -ErrorMessage $combinedText)
                if (-not $isTransient -or $currentAttempt -ge $RetryCount) {
                    return @{
                        Success      = $false
                        Output       = $resultPayload.Output
                        ErrorMessage = $resultPayload.ErrorMessage
                        ExitCode     = $resultPayload.ExitCode
                    }
                }

                $nextAttempt = $currentAttempt + 1
                $delaySeconds = $RetryDelaySeconds * [Math]::Pow(2, $currentAttempt)
                Write-Debug "Async WinGet command failed with transient error. Retrying in $delaySeconds seconds (attempt $nextAttempt/$RetryCount)..."
                Start-Sleep -Seconds $delaySeconds
                $currentAttempt = $nextAttempt
            }
        }

        $currentAttempt = [Math]::Max(0, $Attempt)
        while ($true) {
            $winGetLaunched = $false
            $activeProbeTicket = $null
            if (-not $SkipCircuitBreaker) {
                $circuitState = Test-CircuitBreaker
                if (-not $circuitState.CanExecute) {
                    throw "Circuit breaker is OPEN. WinGet temporarily unavailable. Retry after $($circuitState.RetryAfterSeconds) seconds."
                }
                $activeProbeTicket = [string]$circuitState.ProbeTicket
            }
            $winGetLaunched = $true
            $syncResult = Invoke-WinGetCommandSync -WingetPath $wingetPath -Arguments $argString -TimeoutSeconds $TimeoutSeconds -Attempt $currentAttempt -ProgressState $ProgressState -SkipCircuitBreaker:$SkipCircuitBreaker -ProbeTicket $activeProbeTicket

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
            Register-CircuitBreakerFailure -Context "Exception" -ProbeTicket $activeProbeTicket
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

    $utilitiesPath = Join-Path $PSScriptRoot 'Utilities.ps1'
    $jobScriptBlock = {
        param($ArgumentString, $ExePath, $LocalTimeoutSeconds, $UtilitiesPath)
        . $UtilitiesPath
        $result = Start-WinGetProcess -ExecutablePath $ExePath -Arguments $ArgumentString -TimeoutSeconds $LocalTimeoutSeconds
        $errorOutput = [string]$result.StandardError
        return @{
            FullOutput = [string]$result.StandardOutput
            ErrorOutput = $errorOutput
            ErrorMessage = $errorOutput
            ExitCode = [int]$result.ExitCode
            OutputComplete = [bool]$result.OutputComplete
            TimedOut = [bool]$result.TimedOut
        }
    }

    $job = Start-Job -ScriptBlock $jobScriptBlock -ArgumentList $ArgumentString, $WingetPath, $TimeoutSeconds, $utilitiesPath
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

    $out = [string]$result.FullOutput
    $outputComplete = $result.OutputComplete -ne $false -and $result.TimedOut -ne $true

    $errorParts = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($result.ErrorOutput)) {
        $errorParts.Add($result.ErrorOutput.Trim())
    }
    if (-not $outputComplete -and ($errorParts.Count -eq 0 -or (($errorParts -join ' ') -notmatch 'output incomplete'))) {
        $errorParts.Add("WinGet command output incomplete: stdout/stderr readers did not complete before the bounded wait expired.")
    }
    if ($result.TimedOut -eq $true -and (($errorParts -join ' ') -notmatch 'timed out')) {
        $errorParts.Add('WinGet command timed out.')
    }
    if ($result.ExitCode -ne 0 -and -not [string]::IsNullOrWhiteSpace($result.FullOutput)) {
        $errorParts.Add($result.FullOutput.Trim())
    }
    $err = $errorParts -join [Environment]::NewLine

    return @{
        Success = ($result.ExitCode -eq 0 -and $outputComplete)
        Output = $out
        ErrorMessage = $err
        ExitCode = $result.ExitCode
        OutputComplete = $outputComplete
        TimedOut = $result.TimedOut -eq $true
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
