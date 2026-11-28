<#
.SYNOPSIS
    Validates JSON content for security and structural integrity.
.DESCRIPTION
    Checks JSON content for size limits, array complexity limits, and required
    schema properties. Prevents JSON bomb attacks and validates PackageId uniqueness.
.PARAMETER JsonContent
    The JSON string content to validate.
#>
function Test-JsonValidity {
    [CmdletBinding()]
    [OutputType([System.Collections.Hashtable])]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$JsonContent)

    try {
        if ([string]::IsNullOrWhiteSpace($JsonContent)) {
            return @{ IsValid = $false; Error = "JSON content cannot be empty."; ParsedData = $null }
        }

        # SECURITY FIX: Prevent JSON bomb attacks
        # 1. Limit JSON content size
        if ($JsonContent.Length -gt 10MB) {
            return @{ IsValid = $false; Error = "JSON content is too large (max 10MB)."; ParsedData = $null }
        }

        # 2. Limit array size to prevent resource exhaustion
        $estimatedArraySize = [regex]::Matches($JsonContent, '\[|\{').Count
        if ($estimatedArraySize -gt 10000) {
            return @{ IsValid = $false; Error = "JSON structure is too complex (max 10000 elements)."; ParsedData = $null }
        }

        # ConvertFrom-Json -Depth is PowerShell 6+ only; on Windows PowerShell 5.1 (the target
        # runtime) it throws "A parameter cannot be found that matches parameter name 'Depth'",
        # which broke EVERY JSON-list load (console -JsonFilePath, GUI Open list). Guard by version;
        # the size (10MB) and element-count (10000) limits above already bound JSON-bomb risk.
        $parsedJson = if ($PSVersionTable.PSVersion.Major -ge 6) {
            $JsonContent | ConvertFrom-Json -Depth 10
        } else {
            $JsonContent | ConvertFrom-Json
        }

        # Support both legacy array format [...] and new schema format { SchemaVersion, Applications: [...] }.
        $trimmedJson = $JsonContent.TrimStart()
        $isObjectDocument = $parsedJson -is [PSCustomObject] -or $parsedJson -is [System.Collections.IDictionary]
        $appList = @()
        if ($trimmedJson.StartsWith('[')) {
            if ($null -eq $parsedJson) {
                return @{ IsValid = $false; Error = "JSON application array cannot be empty."; ParsedData = $null }
            }
            # Windows PowerShell unwraps a single-element root array.
            $appList = @($parsedJson)
        }
        elseif ($isObjectDocument) {
            if (-not $parsedJson.PSObject.Properties['Applications']) {
                return @{ IsValid = $false; Error = "JSON object must contain an 'Applications' array."; ParsedData = $null }
            }
            if ($parsedJson.PSObject.Properties['SchemaVersion']) {
                $schemaVersion = $parsedJson.SchemaVersion
                if ($schemaVersion -is [string]) {
                    $normalizedSchema = $schemaVersion
                }
                elseif ($schemaVersion -is [int] -or $schemaVersion -is [long] -or
                        $schemaVersion -is [double] -or $schemaVersion -is [decimal]) {
                    $normalizedSchema = [Convert]::ToString($schemaVersion, [System.Globalization.CultureInfo]::InvariantCulture)
                }
                else {
                    return @{ IsValid = $false; Error = "List SchemaVersion must be a supported scalar version."; ParsedData = $null }
                }
                if ($normalizedSchema -notin @('1.0','1.1')) {
                    return @{ IsValid = $false; Error = "Unsupported list SchemaVersion '$normalizedSchema'."; ParsedData = $null }
                }
            }
            # Inspect the property before @() wraps it: a map or scalar must never become
            # an apparently valid one-item application array.
            $applications = $parsedJson.Applications
            if ($applications -isnot [System.Collections.IList]) {
                return @{ IsValid = $false; Error = "JSON object 'Applications' property must be an array."; ParsedData = $null }
            }
            $appList = @($applications)
        }
        else {
            return @{ IsValid = $false; Error = "JSON must be an array of applications or an object with an 'Applications' array."; ParsedData = $null }
        }

        $seenPackageIds = @{}
        foreach ($item in $appList) {
            if ($item -isnot [PSCustomObject] -and $item -isnot [System.Collections.IDictionary]) {
                return @{ IsValid = $false; Error = "Each application entry must be an object."; ParsedData = $null }
            }
            if (-not $item.PSObject.Properties['PackageId']) {
                return @{ IsValid = $false; Error = "An item in the JSON is missing required 'PackageId' property."; ParsedData = $null }
            }
            if ($item.PackageId -isnot [string] -or [string]::IsNullOrWhiteSpace($item.PackageId)) {
                return @{ IsValid = $false; Error = "Application PackageId must be a non-empty string."; ParsedData = $null }
            }
            foreach ($field in @('Name','Source','Category','Priority','DesiredVersion','VersionPin','Version')) {
                if ($item.PSObject.Properties[$field] -and $item.$field -isnot [string]) {
                    return @{ IsValid = $false; Error = "Application $field must be a string."; ParsedData = $null }
                }
            }

            $packageIdValue = $item.PackageId.Trim()
            if ($seenPackageIds.ContainsKey($packageIdValue)) {
                return @{ IsValid = $false; Error = "Duplicate PackageId '$packageIdValue' found. Each entry must have a unique PackageId."; ParsedData = $null }
            }
            $seenPackageIds[$packageIdValue] = $true
        }

        return @{ IsValid = $true; Error = ""; ParsedData = $parsedJson }
    }
    catch {
        return @{ IsValid = $false; Error = "JSON parsing error: $($_.Exception.Message)"; ParsedData = $null }
    }
}

<#
.SYNOPSIS
    Returns the currently active document tab.
.DESCRIPTION
    Gets the active document from the currently selected tab, or falls back to
    open documents based on modified state or recency.
.PARAMETER FallbackToOpenDocuments
    If no document is selected, fall back to open documents.
#>
function Get-ActiveDocument {
    [CmdletBinding()]
    param(
        [switch]$FallbackToOpenDocuments
    )

    try {
        # First: check the currently selected tab
        if ($Script:State.GUI.MainTabControl -and $Script:State.GUI.MainTabControl.SelectedItem) {
            $selectedTab = $Script:State.GUI.MainTabControl.SelectedItem
            if ($selectedTab.Tag -and $selectedTab.Tag.GetType().Name -eq 'UserListDocument') {
                return $selectedTab.Tag
            }
        }

        # Fallback: when the selected tab is not a document tab but open documents exist
        if ($FallbackToOpenDocuments -and $Script:State.OpenDocuments -and $Script:State.OpenDocuments.Count -gt 0) {
            # If exactly one document is open, return it
            if ($Script:State.OpenDocuments.Count -eq 1) {
                return $Script:State.OpenDocuments[0]
            }

            # Multiple open documents: prefer the one that is modified
            $modifiedDoc = $Script:State.OpenDocuments | Where-Object { $_.IsModified } | Select-Object -First 1
            if ($modifiedDoc) {
                return $modifiedDoc
            }

            # Otherwise return the most recently added (last) document
            return $Script:State.OpenDocuments[$Script:State.OpenDocuments.Count - 1]
        }
    }
    catch {
        Write-LogMessage "Error getting the active document: $($_.Exception.Message)" -Level Error
    }

    return $null
}

function Get-ApplicationPropertyValue {
    [CmdletBinding()]
    param(
        [AllowNull()]$Application,
        [Parameter(Mandatory)][string]$PropertyName,
        $DefaultValue = $null
    )

    if (-not $Application) {
        return $DefaultValue
    }

    if ($Application -is [hashtable] -and $Application.ContainsKey($PropertyName)) {
        return $Application[$PropertyName]
    }

    $property = $Application.PSObject.Properties[$PropertyName]
    if ($property) {
        return $property.Value
    }

    return $DefaultValue
}

function ConvertTo-UserListApplicationInfo {
    [CmdletBinding()]
    [OutputType([ApplicationInfo])]
    param([AllowNull()]$Application)

    if (-not $Application) {
        return $null
    }

    if ($Application.GetType().Name -eq 'ApplicationInfo') {
        $appClone = $Application.Clone()
        $appClone.IsInMyList = $true
        return $appClone
    }

    $packageId = [string](Get-ApplicationPropertyValue -Application $Application -PropertyName 'PackageId' -DefaultValue '')
    if ([string]::IsNullOrWhiteSpace($packageId)) {
        return $null
    }
    $packageId = $packageId.Trim()

    $name = [string](Get-ApplicationPropertyValue -Application $Application -PropertyName 'Name' -DefaultValue $packageId)
    if ([string]::IsNullOrWhiteSpace($name)) {
        $name = $packageId
    }

    $appInfo = [ApplicationInfo]::new($name.Trim(), $packageId)
    foreach ($propertyName in @('Category', 'Priority', 'CurrentVersion', 'AvailableVersion', 'DesiredVersion', 'Publisher', 'Source')) {
        $value = Get-ApplicationPropertyValue -Application $Application -PropertyName $propertyName
        if ($null -ne $value) {
            $appInfo.$propertyName = [string]$value
        }
    }

    foreach ($propertyName in @('HasUpdate', 'IsInstalled', 'IsSelected')) {
        $value = Get-ApplicationPropertyValue -Application $Application -PropertyName $propertyName
        if ($null -ne $value) {
            if ($value -is [bool]) {
                $appInfo.$propertyName = $value
                continue
            }

            $parsedValue = $false
            if ([bool]::TryParse([string]$value, [ref]$parsedValue)) {
                $appInfo.$propertyName = $parsedValue
            }
        }
    }

    $appInfo.IsInMyList = $true
    $appInfo.UpdateComputedProperties()
    return $appInfo
}

function Set-ApplicationListMembershipFlag {
    [CmdletBinding()]
    param(
        [AllowNull()]$Application,
        [bool]$IsInMyList
    )

    if (-not $Application) {
        return
    }

    if ($Application.PSObject.Properties['IsInMyList']) {
        $Application.IsInMyList = $IsInMyList
        return
    }

    $Application | Add-Member -MemberType NoteProperty -Name 'IsInMyList' -Value $IsInMyList -Force
}

<#
.SYNOPSIS
    Restores open document tabs when reloading the application.
.DESCRIPTION
    Iterates through open documents and recreates their tab items in the
    main tab control if they are not already present.
#>
function Restore-OpenDocumentTabs {
    [CmdletBinding()]
    [OutputType([System.Int32])]
    param()

    try {
        if (-not $Script:State.GUI.MainTabControl) {
            return 0
        }

        $restoredCount = 0
        $firstRestoredTab = $null
        foreach ($doc in @($Script:State.OpenDocuments)) {
            if (-not $doc -or $doc.GetType().Name -ne 'UserListDocument') {
                continue
            }

            if ($doc.TabItem -and $Script:State.GUI.MainTabControl.Items.Contains($doc.TabItem)) {
                continue
            }

            $tabItem = New-ListDocumentTab -Document $doc
            $Script:State.GUI.MainTabControl.Items.Add($tabItem) | Out-Null
            if (-not $firstRestoredTab) {
                $firstRestoredTab = $tabItem
            }
            $restoredCount++
        }

        if ($firstRestoredTab) {
            $Script:State.GUI.MainTabControl.SelectedItem = $firstRestoredTab
        }

        if ($restoredCount -gt 0) {
            Update-AllUIElements
            Write-LogMessage "Restored $restoredCount document tab(s) into the main window." -Level Info
        }

        return $restoredCount
    }
    catch {
        Write-LogMessage "Failed to restore document tabs: $($_.Exception.Message)" -Level Warning
        return 0
    }
}

<#
.SYNOPSIS
    Adds applications to the active document list.
.DESCRIPTION
    Adds the specified applications to the active document, updating both the
    document and the global application state. Marks state as dirty for persistence.
.PARAMETER Applications
    Array of ApplicationInfo objects to add to the list.
.PARAMETER Document
    Optional specific document to add to. Defaults to active document.
#>
function Add-ToMyList {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [Parameter(Mandatory)]$Applications,
        $Document
    )

    try {
        $doc = $null
        if ($Document) { $doc = $Document } else { $doc = Get-ActiveDocument }
        if (-not $doc) {
            Write-LogMessage "Cannot add applications: No active list. Please create or open a list first." -Level Warning
            return $false
        }

        $addedCount = 0

        foreach ($app in @($Applications)) {
            $appClone = ConvertTo-UserListApplicationInfo -Application $app
            if (-not $appClone) {
                Write-Debug "Skipping application object without a PackageId"
                continue
            }

            $packageId = $appClone.PackageId
            if (-not $doc.Applications.ContainsKey($packageId)) {
                $doc.Applications[$packageId] = $appClone

                if ($Script:State.AllApplications.ContainsKey($packageId)) {
                    Set-ApplicationListMembershipFlag -Application $Script:State.AllApplications[$packageId] -IsInMyList $true
                }
                else {
                    $masterApp = $appClone.Clone()
                    $masterApp.IsInMyList = $true
                    $Script:State.AllApplications[$packageId] = $masterApp
                }

                # Also update SearchResults to keep it in sync
                if ($Script:State.SearchResults.ContainsKey($packageId)) {
                    Set-ApplicationListMembershipFlag -Application $Script:State.SearchResults[$packageId] -IsInMyList $true
                }

                $addedCount++
                Write-Debug "Added '$($appClone.Name)' to list '$($doc.DisplayName)'."
            }
        }

        if ($addedCount -gt 0) {
            $doc.SetModifiedState($true)
            # Mark OpenDocuments as dirty when apps are added
            if (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue) {
                Register-StateDirty -Domain "OpenDocuments"
            }
            Update-AllUIElements
            if (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue) {
                Register-StateDirty -Domain "Applications"
            }
            Write-LogMessage "Added $addedCount application(s) to '$($doc.DisplayName)'." -Level Success
            return $true
        } else {
            Write-LogMessage "Selected applications are already in the list." -Level Info
            return $false
        }
    }
    catch {
        Write-LogMessage "Error adding applications to list: $($_.Exception.Message)" -Level Error
        return $false
    }
}

<#
.SYNOPSIS
    Removes applications from the active document list.
.DESCRIPTION
    Removes the specified applications from the active document, updating both the
    document and the global application state.
.PARAMETER Applications
    Array of ApplicationInfo objects to remove from the list.
#>
function Remove-FromMyList {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param([Parameter(Mandatory)]$Applications)

    try {
        $doc = Get-ActiveDocument
        if (-not $doc) {
            Write-LogMessage "Cannot remove applications: No active list." -Level Warning
            return $false
        }

        $removedCount = 0

        # Create snapshot of OpenDocuments before enumeration
        $openDocsSnapshot = @($Script:State.OpenDocuments)

        foreach ($app in $Applications) {
            if ($doc.Applications.ContainsKey($app.PackageId)) {
                $doc.Applications.Remove($app.PackageId)

                $isStillInAList = $openDocsSnapshot | Where-Object {
                    $_ -ne $doc -and $_.Applications.ContainsKey($app.PackageId)
                } | Select-Object -First 1

                $isInAnyOpenList = [bool]$isStillInAList
                if ($Script:State.AllApplications.ContainsKey($app.PackageId)) {
                    Set-ApplicationListMembershipFlag -Application $Script:State.AllApplications[$app.PackageId] -IsInMyList $isInAnyOpenList
                }

                # Also update SearchResults to keep it in sync
                if ($Script:State.SearchResults.ContainsKey($app.PackageId)) {
                    Set-ApplicationListMembershipFlag -Application $Script:State.SearchResults[$app.PackageId] -IsInMyList $isInAnyOpenList
                }

                $removedCount++
                Write-Debug "Removed '$($app.Name)' from list '$($doc.DisplayName)'."
            }
        }

        if ($removedCount -gt 0) {
            $doc.SetModifiedState($true)
            Update-AllUIElements
            if (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue) {
                Register-StateDirty -Domain "Applications"
                Register-StateDirty -Domain "OpenDocuments"
            }
            Write-LogMessage "Removed $removedCount application(s) from '$($doc.DisplayName)'." -Level Success
            return $true
        } else {
            Write-LogMessage "Selected applications were not in the active list." -Level Info
            return $false
        }
    }
    catch {
        Write-LogMessage "Error removing applications from list: $($_.Exception.Message)" -Level Error
        return $false
    }
}

<#
.SYNOPSIS
    Closes a document tab with optional save prompt.
.DESCRIPTION
    Closes the specified tab item, prompting to save if the document is modified.
    Updates application state to reflect that apps from the closed document are
    no longer in any open list.
.PARAMETER TabItem
    The TabItem to close.
#>
function Close-DocumentTab {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Controls.TabItem]$TabItem)

    try {
        if (-not ($TabItem.Tag -and $TabItem.Tag.GetType().Name -eq 'UserListDocument')) {
            $Script:State.GUI.MainTabControl.Items.Remove($TabItem)
            return
        }

        $doc = $TabItem.Tag

        if ($doc.IsModified) {
            $result = [System.Windows.MessageBox]::Show(
                "Do you want to save changes to '$($doc.DisplayName)'?", "Unsaved Changes", "YesNoCancel", "Question"
            )
            if ($result -eq "Yes") {
                if (-not (Save-MyApplicationsList -Document $doc)) { return }
            }
            elseif ($result -eq "Cancel") {
                return
            }
        }

        # Create snapshot before modifying collections
        $remainingDocs = @($Script:State.OpenDocuments | Where-Object { $_ -ne $doc })

        $Script:State.OpenDocuments.Remove($doc) | Out-Null
        $Script:State.GUI.MainTabControl.Items.Remove($TabItem)
        # Mark OpenDocuments as dirty after removal
        if (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue) {
            Register-StateDirty -Domain "OpenDocuments"
        }

        $applicationMembershipChanged = $false
        foreach ($app in $doc.Applications.Values) {
            $isStillInAList = $remainingDocs | Where-Object {
                $_.Applications.ContainsKey($app.PackageId)
            } | Select-Object -First 1

            $isInAnyOpenList = [bool]$isStillInAList
            if ($Script:State.AllApplications.ContainsKey($app.PackageId)) {
                Set-ApplicationListMembershipFlag -Application $Script:State.AllApplications[$app.PackageId] -IsInMyList $isInAnyOpenList
                $applicationMembershipChanged = $true
            }
            if ($Script:State.SearchResults.ContainsKey($app.PackageId)) {
                Set-ApplicationListMembershipFlag -Application $Script:State.SearchResults[$app.PackageId] -IsInMyList $isInAnyOpenList
                $applicationMembershipChanged = $true
            }
        }

        Update-AllUIElements
        if ($applicationMembershipChanged -and (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue)) {
            Register-StateDirty -Domain "Applications"
        }
        Write-LogMessage "Closed document: $($doc.DisplayName)" -Level Info
    }
    catch {
        Write-LogMessage "Error closing document tab: $($_.Exception.Message)" -Level Error
    }
}

<#
.SYNOPSIS
    Creates a new application list document.
.DESCRIPTION
    Creates a new empty UserListDocument, opens it in a tab, and optionally
    populates it with initial applications.
.PARAMETER InitialApps
    Optional array of ApplicationInfo objects to pre-populate the new list.
#>
function New-MyApplicationsList {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param($InitialApps = @())

    try {
        Write-Debug "Creating new application list."
        $doc = [UserListDocument]::new()
        $doc.DisplayName = "Untitled-$($Script:State.UntitledCounter)"
        $Script:State.UntitledCounter++

        $initialAddedCount = 0
        foreach ($app in @($InitialApps)) {
            $appClone = ConvertTo-UserListApplicationInfo -Application $app
            if (-not $appClone) {
                Write-Debug "Skipping application object without a PackageId"
                continue
            }

            $doc.Applications[$appClone.PackageId] = $appClone
            $initialAddedCount++
        }

        $tabItem = New-ListDocumentTab -Document $doc
        $Script:State.GUI.MainTabControl.Items.Add($tabItem) | Out-Null
        $Script:State.GUI.MainTabControl.SelectedItem = $tabItem

        $Script:State.OpenDocuments.Add($doc) | Out-Null
        # Mark OpenDocuments as dirty after addition
        if (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue) {
            Register-StateDirty -Domain "OpenDocuments"
        }

        foreach ($app in $doc.Applications.Values) {
            if ($Script:State.AllApplications.ContainsKey($app.PackageId)) {
                Set-ApplicationListMembershipFlag -Application $Script:State.AllApplications[$app.PackageId] -IsInMyList $true
            }
            else {
                $masterApp = $app.Clone()
                $masterApp.IsInMyList = $true
                $Script:State.AllApplications[$app.PackageId] = $masterApp
            }
            if ($Script:State.SearchResults.ContainsKey($app.PackageId)) {
                Set-ApplicationListMembershipFlag -Application $Script:State.SearchResults[$app.PackageId] -IsInMyList $true
            }
        }

        if ($doc.Applications.Count -gt 0) {
            $doc.SetModifiedState($true)
            if (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue) {
                Register-StateDirty -Domain "Applications"
            }
        }

        Update-AllUIElements
        Write-LogMessage "Created new list: $($doc.DisplayName)" -Level Success

        if ($initialAddedCount -gt 0) {
            Write-LogMessage "Added $initialAddedCount application(s) to new list." -Level Info
        }

        return $true
    }
    catch {
        Write-LogMessage "Failed to create new application list: $($_.Exception.Message)" -Level Error
        return $false
    }
}

<#
.SYNOPSIS
    Opens an application list from a JSON file.
.DESCRIPTION
    Loads an application list from a JSON file, validates it, and creates a
    new document tab with the applications. Handles legacy and new JSON formats.
.PARAMETER FilePath
    Optional path to the JSON file. If not specified, shows an OpenFileDialog.
#>
function Open-MyApplicationsListFromFile {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param([string]$FilePath)

    try {
        if (-not $FilePath) {
            $openDialog = New-Object System.Windows.Forms.OpenFileDialog -Property @{
                Title = "Open Application List"
                Filter = "JSON files (*.json)|*.json|All files (*.*)|*.*"
                InitialDirectory = [Environment]::GetFolderPath("MyDocuments")
            }

            if ($openDialog.ShowDialog() -ne "OK") { return $false }
            $FilePath = $openDialog.FileName
        }

        $FilePath = Test-SafePathPolicy -Path $FilePath

        if (-not (Test-Path $FilePath)) {
            Write-LogMessage "File not found: $FilePath" -Level Error -ShowPopup $true
            return $false
        }

        # Prevent opening the same file in multiple tabs
        $resolvedPath = (Resolve-Path $FilePath).Path
        $existingDoc = $Script:State.OpenDocuments | Where-Object { $_.FilePath -and (Resolve-Path $_.FilePath -ErrorAction SilentlyContinue).Path -eq $resolvedPath } | Select-Object -First 1
        if ($existingDoc -and $existingDoc.TabItem) {
            $Script:State.GUI.MainTabControl.SelectedItem = $existingDoc.TabItem
            Write-LogMessage "File already open: $([System.IO.Path]::GetFileNameWithoutExtension($FilePath)). Switched to existing tab." -Level Info
            return $true
        }

        Write-LogMessage "Opening application list from: $resolvedPath" -Level Info
        $jsonContent = Get-Content -Path $resolvedPath -Raw -Encoding UTF8

        # Test-JsonValidity now returns the parsed data, eliminating the need
        # to call ConvertFrom-Json a second time on the same content.
        $validation = Test-JsonValidity -JsonContent $jsonContent
        if (-not $validation.IsValid) {
            Write-LogMessage "Invalid JSON file: $($validation.Error)" -Level Error -ShowPopup $true
            return $false
        }

        $parsedData = $validation.ParsedData
        # Support both legacy array format and new schema format
        $jsonApps = @()
        if ($parsedData -is [array]) {
            $jsonApps = $parsedData
        } elseif ($parsedData.PSObject.Properties['Applications']) {
            $jsonApps = @($parsedData.Applications)
        } else {
            Write-LogMessage "Unrecognized file format." -Level Error -ShowPopup $true
            return $false
        }
        $doc = [UserListDocument]::new()
        $doc.FilePath = $resolvedPath
        $doc.DisplayName = [System.IO.Path]::GetFileNameWithoutExtension($resolvedPath)

        $notFoundApps = [System.Collections.Generic.List[string]]::new()
        $skippedCount = 0

        foreach ($jsonApp in $jsonApps) {
            try {
                if (-not $jsonApp.PSObject.Properties['PackageId']) { continue }

                $packageId = [string]$jsonApp.PackageId
                if ([string]::IsNullOrWhiteSpace($packageId)) { continue }
                $packageId = $packageId.Trim()

                $installedApp = $null
                if ($Script:State.AllApplications.ContainsKey($packageId)) {
                    $installedApp = $Script:State.AllApplications[$packageId]
                }

                $appName = ""
                if ($jsonApp.PSObject.Properties['Name'] -and -not [string]::IsNullOrWhiteSpace([string]$jsonApp.Name)) {
                    $appName = ([string]$jsonApp.Name).Trim()
                } elseif ($installedApp -and -not [string]::IsNullOrWhiteSpace($installedApp.Name)) {
                    $appName = $installedApp.Name
                } else {
                    $appName = $packageId
                }

                $app = [ApplicationInfo]::new($appName, $packageId)
                $app.IsInMyList = $true

                $app.Category = "General"
                if ($jsonApp.Category) { $app.Category = $jsonApp.Category }

                $app.Priority = "Medium"
                if ($jsonApp.Priority) { $app.Priority = $jsonApp.Priority }

                foreach ($versionProperty in @('DesiredVersion', 'VersionPin', 'Version')) {
                    if ($jsonApp.PSObject.Properties[$versionProperty] -and -not [string]::IsNullOrWhiteSpace([string]$jsonApp.$versionProperty)) {
                        $app.DesiredVersion = [string]$jsonApp.$versionProperty
                        break
                    }
                }

                if ($jsonApp.PSObject.Properties['Source'] -and -not [string]::IsNullOrWhiteSpace([string]$jsonApp.Source)) {
                    $app.Source = ([string]$jsonApp.Source).Trim()
                }

                if ($installedApp) {
                    $app.IsInstalled = $installedApp.IsInstalled
                    $app.HasUpdate = $installedApp.HasUpdate
                    $app.CurrentVersion = $installedApp.CurrentVersion
                    $app.AvailableVersion = $installedApp.AvailableVersion
                    $app.Publisher = $installedApp.Publisher
                    $app.Source = $installedApp.Source
                    # Refresh StateLabel - IsInstalled/HasUpdate were set after construction.
                    $app.UpdateComputedProperties()
                }
                else {
                    $app.IsInstalled = $false
                    $notFoundApps.Add($app.Name)
                }

                $doc.Applications[$app.PackageId] = $app
            }
            catch {
                $skippedCount++
                Write-Debug "Error processing app from JSON: $($_.Exception.Message)"
            }
        }

        if ($skippedCount -gt 0) {
            $entryWord = if ($skippedCount -eq 1) { 'entry was' } else { 'entries were' }
            Write-LogMessage "$skippedCount $entryWord skipped while loading the list (could not be parsed). Enable -DebugMode for per-entry details." -Level Warning
        }

        $tabItem = New-ListDocumentTab -Document $doc
        $Script:State.GUI.MainTabControl.Items.Add($tabItem) | Out-Null
        $Script:State.GUI.MainTabControl.SelectedItem = $tabItem

        $Script:State.OpenDocuments.Add($doc) | Out-Null
        # Mark OpenDocuments as dirty after addition
        if (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue) {
            Register-StateDirty -Domain "OpenDocuments"
        }

        foreach ($app in $doc.Applications.Values) {
            if ($Script:State.AllApplications.ContainsKey($app.PackageId)) {
                Set-ApplicationListMembershipFlag -Application $Script:State.AllApplications[$app.PackageId] -IsInMyList $true
            }
            else {
                $masterApp = $app.Clone()
                $masterApp.IsInMyList = $true
                $Script:State.AllApplications[$app.PackageId] = $masterApp
            }
            if ($Script:State.SearchResults.ContainsKey($app.PackageId)) {
                Set-ApplicationListMembershipFlag -Application $Script:State.SearchResults[$app.PackageId] -IsInMyList $true
            }
        }
        if (Get-Command -Name Register-StateDirty -ErrorAction SilentlyContinue) {
            Register-StateDirty -Domain "Applications"
        }

        Update-AllUIElements

        $message = "Opened list: $($doc.DisplayName) ($($doc.Applications.Count) applications)"
        if ($notFoundApps.Count -gt 0) {
            $message += "`nNote: $($notFoundApps.Count) app(s) not found in winget/msstore catalogs"
        }
        Write-LogMessage $message -Level Success
        return $true
    }
    catch {
        Write-LogMessage "Failed to open file: $FilePath - $($_.Exception.Message)" -Level Error
        return $false
    }
}

function New-PersistenceTemporaryPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$DestinationPath)

    $bytes = [byte[]]::new(32)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { [void]$rng.GetBytes($bytes) }
    finally { $rng.Dispose() }
    $token = [System.BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant()
    $parent = Split-Path -Path $DestinationPath -Parent
    return Join-Path $parent ([System.IO.Path]::GetFileName($DestinationPath) + ".$token.tmp")
}

function Write-PersistenceTemporaryFile {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$DestinationPath,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )

    $tempPath = New-PersistenceTemporaryPath -DestinationPath $DestinationPath
    $stream = $null
    $writer = $null
    $created = $false
    try {
        $stream = [System.IO.FileStream]::new(
            $tempPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::None)
        $created = $true
        $writer = [System.IO.StreamWriter]::new($stream, (New-Object System.Text.UTF8Encoding($false)))
        $writer.Write($Content)
        $writer.Flush()
        $stream.Flush($true)
        $writer.Dispose()
        $writer = $null
        $stream.Dispose()
        $stream = $null
        return $tempPath
    }
    catch {
        if ($writer) { $writer.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($created -and (Test-Path -LiteralPath $tempPath -PathType Leaf)) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Get-PersistenceStreamHash {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][System.IO.Stream]$Stream)

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($Stream)
        return [System.BitConverter]::ToString($hash).Replace('-', '')
    }
    finally { $sha.Dispose() }
}

function Copy-PersistenceBackup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$BackupPath
    )

    $tempPath = New-PersistenceTemporaryPath -DestinationPath $BackupPath
    $source = $null
    $stream = $null
    $created = $false
    try {
        $source = [System.IO.FileStream]::new(
            $SourcePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
            ([System.IO.FileShare]::Read -bor [System.IO.FileShare]::Delete))
        $stream = [System.IO.FileStream]::new(
            $tempPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None)
        $created = $true

        # Hash the exact source snapshot, then prove both the copy and the still-open source
        # match it. A same-length concurrent write must fail just like a truncated copy.
        $sourceHash = Get-PersistenceStreamHash -Stream $source
        $source.Position = 0
        $source.CopyTo($stream)
        $stream.Flush($true)
        $stream.Position = 0
        $copyHash = Get-PersistenceStreamHash -Stream $stream
        $source.Position = 0
        $currentSourceHash = Get-PersistenceStreamHash -Stream $source
        if (-not [string]::Equals($sourceHash, $copyHash, [System.StringComparison]::Ordinal) -or
            -not [string]::Equals($sourceHash, $currentSourceHash, [System.StringComparison]::Ordinal)) {
            throw "List backup verification failed at: $BackupPath"
        }

        $stream.Dispose()
        $stream = $null

        if (Test-Path -LiteralPath $BackupPath) {
            $backupItem = Get-Item -LiteralPath $BackupPath -Force -ErrorAction Stop
            if ($backupItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                throw "List backup path is a reparse point which is not allowed: $BackupPath"
            }
        }
        # Replacing the directory entry atomically avoids writing through an existing hard link.
        Move-Item -LiteralPath $tempPath -Destination $BackupPath -Force -ErrorAction Stop
        $tempPath = $null
        if (-not (Test-Path -LiteralPath $BackupPath -PathType Leaf)) {
            throw "List backup was not created at: $BackupPath"
        }
        # Retain the live-source lock through the atomic backup replacement. Readers and
        # delete-sharing consumers remain compatible, but no writer can exploit the gap.
        $source.Dispose()
        $source = $null
    }
    catch {
        if ($source) { $source.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($created -and $tempPath -and (Test-Path -LiteralPath $tempPath -PathType Leaf)) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

<#
.SYNOPSIS
    Saves the application list to a JSON file.
.DESCRIPTION
    Saves the active or specified document to a JSON file. If no filepath is
    provided, shows a SaveFileDialog. Creates a backup of existing files.
.PARAMETER FilePath
    Optional path to save the file. Uses document's existing path if not specified.
.PARAMETER Document
    Optional specific document to save. Defaults to active document.
#>
function Save-MyApplicationsList {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [string]$FilePath,
        $Document
    )

    $tempFile = $null
    try {
        $doc = $null
        if ($Document) {
            $doc = $Document
        } else {
            $doc = Get-ActiveDocument -FallbackToOpenDocuments
        }

        if (-not $doc) {
            # No document exists - auto-create one from selected apps in the current view
            $selectedApps = @(Get-CheckboxSelectedApps -ViewType "Current")
            if ($selectedApps.Count -gt 0) {
                Write-LogMessage "No active list found. Creating a new list from $($selectedApps.Count) selected application(s)..." -Level Info
                $created = New-MyApplicationsList -InitialApps $selectedApps
                if ($created) {
                    $doc = Get-ActiveDocument -FallbackToOpenDocuments
                }
            }

            if (-not $doc) {
                Write-LogMessage "No active list to save. Please select a list tab or create a new list first." -Level Warning
                return $false
            }
        }

        # Switch to the document's tab so the user sees which list is being saved
        if ($doc.TabItem -and $Script:State.GUI.MainTabControl) {
            try {
                $Script:State.GUI.MainTabControl.SelectedItem = $doc.TabItem
            } catch {
                Write-Debug "Failed to switch to document tab: $($_.Exception.Message)"
            }
        }

        if (-not $FilePath) {
            if ($doc.FilePath) {
                $FilePath = $doc.FilePath
            } else {
                $saveDialog = New-Object System.Windows.Forms.SaveFileDialog -Property @{
                    Title = "Save Application List"
                    Filter = "JSON files (*.json)|*.json|All files (*.*)|*.*"
                    InitialDirectory = [Environment]::GetFolderPath("MyDocuments")
                    FileName = "$($doc.DisplayName).json"
                }

                if ($saveDialog.ShowDialog() -ne "OK") { return $false }
                $FilePath = $saveDialog.FileName
            }
        }

        $FilePath = Test-SafePathPolicy -Path $FilePath -AllowNonExisting

        if ($FilePath -notmatch '\.json$') {
            $FilePath = "$FilePath.json"
        }
        # Validate the actual destination, not only the name before extension appending.
        $FilePath = Test-SafePathPolicy -Path $FilePath -AllowNonExisting

        $exportData = @{
            SchemaVersion = "1.1"
            ExportedAt = [datetime]::UtcNow.ToString('o')
            Applications = @(
                foreach ($app in @($doc.Applications.Values | Sort-Object Name, PackageId)) {
                    $record = @{
                        Name = $app.Name
                        PackageId = $app.PackageId
                        Category = $app.Category
                        Priority = $app.Priority
                    }
                    if (-not [string]::IsNullOrWhiteSpace($app.DesiredVersion)) {
                        $record.DesiredVersion = $app.DesiredVersion.Trim()
                    }
                    # Without the source a reopened list cannot be policy-checked or installed from
                    # the console (Test-DeploymentPreflight needs it), so persist it.
                    if (-not [string]::IsNullOrWhiteSpace($app.Source)) {
                        $record.Source = $app.Source.Trim()
                    }
                    $record
                }
            )
        }

        $jsonContent = $exportData | ConvertTo-Json -Depth 5
        $tempFile = Write-PersistenceTemporaryFile -DestinationPath $FilePath -Content $jsonContent
        if (Test-Path -LiteralPath $FilePath -PathType Leaf) {
            $backupPath = Test-SafePathPolicy -Path ($FilePath + '.bak') -AllowNonExisting
            Copy-PersistenceBackup -SourcePath $FilePath -BackupPath $backupPath
        }
        Move-Item -LiteralPath $tempFile -Destination $FilePath -Force -ErrorAction Stop
        $tempFile = $null

        $doc.FilePath = $FilePath
        $doc.DisplayName = [System.IO.Path]::GetFileNameWithoutExtension($FilePath)
        $doc.SetModifiedState($false)
        Update-AllUIElements
        Write-LogMessage "Saved list: $($doc.DisplayName)" -Level Success

        return $true
    }
    catch {
        if ($tempFile -and (Test-Path -LiteralPath $tempFile -PathType Leaf)) {
            Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
        }
        Write-LogMessage "Failed to save application list: $($_.Exception.Message)" -Level Error
        return $false
    }
}

<#
.SYNOPSIS
    Exports the application list as a deployment script.
.DESCRIPTION
    Exports the active or specified document as a PowerShell or Batch script
    that can be used for automated deployment.
.PARAMETER FilePath
    Optional path for the export file.
.PARAMETER Document
    Optional specific document to export. Defaults to active document.
.PARAMETER ExportFormat
    The export format - PowerShell, Batch, or DeploymentScript.
#>
function Export-DeploymentScript {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param(
        [string]$FilePath,
        $Document,
        [ValidateSet('PowerShell','Batch','DeploymentScript','DeploymentBatch')]
        [string]$ExportFormat
    )

    try {
        $doc = $null
        if ($Document) {
            $doc = $Document
        } else {
            $doc = Get-ActiveDocument -FallbackToOpenDocuments
        }

        if (-not $doc) {
            $selectedApps = @(Get-CheckboxSelectedApps -ViewType "Current")
            if ($selectedApps.Count -gt 0) {
                Write-LogMessage "No active list found. Creating a new list from $($selectedApps.Count) selected application(s)..." -Level Info
                $created = New-MyApplicationsList -InitialApps $selectedApps
                if ($created) {
                    $doc = Get-ActiveDocument -FallbackToOpenDocuments
                }
            }

            if (-not $doc) {
                Write-LogMessage "No active list to export. Please select a list tab or create a new list first." -Level Warning
                return $false
            }
        }

        if ($doc.Applications.Count -eq 0) {
            Write-LogMessage "Cannot export an empty list. Add applications to the list first." -Level Warning
            return $false
        }

        $chosenFormat = $ExportFormat

        if (-not $FilePath) {
            $defaultName = $doc.DisplayName
            if ($defaultName -match '\.json$') {
                $defaultName = [System.IO.Path]::GetFileNameWithoutExtension($defaultName)
            }
            # Strip characters that are invalid in Windows filenames
            $defaultName = $defaultName -replace '[\\/:*?"<>|]', '_'

            $saveDialog = New-Object System.Windows.Forms.SaveFileDialog -Property @{
                Title = "Export Install Commands"
                Filter = "PowerShell commands (*.ps1)|*.ps1|Batch commands (*.bat)|*.bat|Advanced deployment script (*.ps1)|*.ps1|Batch deployment file (*.bat)|*.bat|All files (*.*)|*.*"
                FilterIndex = 1
                InitialDirectory = [Environment]::GetFolderPath("MyDocuments")
                FileName = "$defaultName-install.ps1"
            }

            if ($saveDialog.ShowDialog() -ne "OK") { return $false }
            $FilePath = $saveDialog.FileName

            if (-not $chosenFormat) {
                $chosenFormat = switch ($saveDialog.FilterIndex) {
                    1 { 'PowerShell' }
                    2 { 'Batch' }
                    3 { 'DeploymentScript' }
                    4 { 'DeploymentBatch' }
                    default { 'PowerShell' }
                }
            }
        }

        if (-not $chosenFormat) {
            $chosenFormat = 'DeploymentScript'
        }

        $FilePath = Test-SafePathPolicy -Path $FilePath -AllowNonExisting

        switch ($chosenFormat) {
            { $_ -in 'Batch', 'DeploymentBatch' } {
                if ($FilePath -notmatch '\.(bat|cmd)$') { $FilePath = "$FilePath.bat" }
            }
            default {
                if ($FilePath -notmatch '\.ps1$') { $FilePath = "$FilePath.ps1" }
            }
        }
        $FilePath = Test-SafePathPolicy -Path $FilePath -AllowNonExisting

        $sortedApps = @($doc.Applications.Values | Sort-Object Name, PackageId)

        $scriptContent = switch ($chosenFormat) {
            'PowerShell'       { New-SimpleCommandsContent -Applications $sortedApps -Format 'PowerShell' }
            'Batch'            { New-SimpleCommandsContent -Applications $sortedApps -Format 'Batch' }
            'DeploymentScript' { New-DeploymentScriptContent -Applications $sortedApps -ListName $doc.DisplayName }
            'DeploymentBatch'  { New-DeploymentBatchContent -Applications $sortedApps -ListName $doc.DisplayName }
        }

        # Batch outputs must be BOM-less (Set-Content -Encoding UTF8 emits a BOM on PS 5.1, which
        # cmd.exe renders as a stray glyph before @echo off). PowerShell outputs keep UTF8.
        if ($chosenFormat -in 'Batch', 'DeploymentBatch') {
            Write-TextFileNoBom -Path $FilePath -Content $scriptContent
        }
        else {
            Set-Content -LiteralPath $FilePath -Value $scriptContent -Encoding UTF8
        }

        $formatLabel = switch ($chosenFormat) {
            'PowerShell'       { 'PowerShell commands' }
            'Batch'            { 'batch commands' }
            'DeploymentScript' { 'deployment script' }
            'DeploymentBatch'  { 'batch deployment file' }
        }

        Write-LogMessage "Exported $formatLabel ($($sortedApps.Count) apps): $FilePath" -Level Success
        return $true
    }
    catch {
        Write-LogMessage "Failed to export: $($_.Exception.Message)" -Level Error
        return $false
    }
}

function Get-DeploymentWinGetTrustScript {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    # Shared by both generated formats. PATH is never searched, and elevation fails closed.
    # Kept concise because batch carries this text in one -EncodedCommand argument.
    return @'
function Get-DeploymentMachineProgramFilesRoot{try{$f=[Environment]::GetEnvironmentVariable('ProgramW6432','Machine');if([string]::IsNullOrWhiteSpace($f)){$f=[Environment]::GetEnvironmentVariable('ProgramFiles','Machine')};if([string]::IsNullOrWhiteSpace($f)){return $null};return [IO.Path]::GetFullPath($f)}catch{return $null}}
function Test-DeploymentElevation{try{return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)}catch{return $true}}
function Test-DeploymentWinGetCandidate{
param($CandidatePath,$Elevated)
try{
$p=[IO.Path]::GetFullPath($CandidatePath)
$i=gi -LiteralPath $p -Force -EA Stop
if($i-isnot[IO.FileInfo]){return $false}
$r=($i.Attributes-band[IO.FileAttributes]::ReparsePoint)-ne0
$a=$env:LOCALAPPDATA-and$p-eq[IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'))
$k=$false
$f=Get-DeploymentMachineProgramFilesRoot
if($f){
$root=[IO.Path]::GetFullPath((Join-Path $f 'WindowsApps'))+'\'
if($p.StartsWith($root,[StringComparison]::OrdinalIgnoreCase)){
$q=($p.Substring($root.Length))-split'[\\/]'
$k=$q.Count-eq2-and$q[0]-match'^Microsoft\.DesktopAppInstaller_[0-9]+(?:\.[0-9]+){3}_(?:x64|x86|arm64)__8wekyb3d8bbwe$'-and$q[1]-ieq'winget.exe'
}
}
if(($Elevated-and!$k)-or(!$Elevated-and!$a-and!$k)-or($k-and$r)){return $false}
try{$s=Get-AuthenticodeSignature -LiteralPath $p -EA Stop}catch{return(!$Elevated-and$a-and$r)}
return ($s.Status-eq'Valid')-or(!$Elevated-and$a-and$r-and$s.Status-eq'UnknownError')
}catch{return $false}
}
'@
}

function Get-DeploymentWinGetResolverScript {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $resolver = @'
function Get-DeploymentWinGetVersionWithTimeout {
    param([string]$FilePath, [int]$TimeoutSeconds = 5)

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FilePath
    $psi.Arguments = '--version'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $process = $null
    try {
        $process = [System.Diagnostics.Process]::Start($psi)
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $timeoutMs = [Math]::Max(1, [Math]::Min(5, $TimeoutSeconds)) * 1000
        if (-not $process.WaitForExit($timeoutMs)) {
            $taskkillPath = Join-Path $env:SystemRoot 'System32\taskkill.exe'
            try {
                $killer = Start-Process -FilePath $taskkillPath -ArgumentList @('/PID', [string]$process.Id, '/T', '/F') -NoNewWindow -PassThru -Wait -ErrorAction Stop
                if ($killer.ExitCode -eq 0) { return $null }
            }
            catch { }
            try { $process.Kill() } catch { }
            return $null
        }
        [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($stdoutTask, $stderrTask), 2000)
        if ($process.ExitCode -ne 0 -or -not $stdoutTask.IsCompleted -or $stdoutTask.IsFaulted) { return $null }
        return $stdoutTask.Result.Trim()
    }
    catch { return $null }
    finally {
        if ($process) { $process.Dispose() }
    }
}

function Resolve-DeploymentWinGet {
    param([int]$TimeoutSeconds = 5)

    $Script:WinGetPath = $null
    $elevated = Test-DeploymentElevation
    $candidates = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if (-not $elevated -and -not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        [void]$candidates.Add([System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe')))
    }
    $programFiles = Get-DeploymentMachineProgramFilesRoot
    if (-not [string]::IsNullOrWhiteSpace($programFiles)) {
        $packageRoot = [System.IO.Path]::GetFullPath((Join-Path $programFiles 'WindowsApps'))
        if (Test-Path -LiteralPath $packageRoot -PathType Container) {
            $packageDirs = Get-ChildItem -LiteralPath $packageRoot -Directory -Filter 'Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe' -ErrorAction SilentlyContinue
            foreach ($packageDir in $packageDirs) { [void]$candidates.Add((Join-Path $packageDir.FullName 'winget.exe')) }
        }
    }

    $deadline = [datetime]::UtcNow.AddSeconds([Math]::Max(1, [Math]::Min(10, $TimeoutSeconds)))
    foreach ($candidate in $candidates) {
        if (-not $seen.Add($candidate)) { continue }
        if (-not (Test-DeploymentWinGetCandidate -CandidatePath $candidate -Elevated $elevated)) { continue }
        $remaining = ($deadline - [datetime]::UtcNow).TotalSeconds
        if ($remaining -le 0) { break }
        $probeSeconds = [Math]::Max(1, [Math]::Min(5, [int][Math]::Ceiling($remaining)))
        $version = Get-DeploymentWinGetVersionWithTimeout -FilePath $candidate -TimeoutSeconds $probeSeconds
        if ($null -ne $version) {
            # Probe and execute this same validated full path; never resolve the name again.
            $Script:WinGetPath = $candidate
            return $version
        }
    }
    return $null
}
'@
    return (Get-DeploymentWinGetTrustScript) + "`r`n" + $resolver
}

function Get-DeploymentBatchWinGetResolverScript {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    # Path-only resolver for -EncodedCommand: no version text may enter the for /f capture.
    $resolver = @'
function Resolve-DeploymentWinGet{
$Script:WinGetPath=$null
$e=Test-DeploymentElevation
$c=@()
if(!$e-and$env:LOCALAPPDATA){$c+=[IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'))}
$f=Get-DeploymentMachineProgramFilesRoot
if($f){
$r=[IO.Path]::GetFullPath((Join-Path $f 'WindowsApps'))
if(Test-Path -LiteralPath $r -PathType Container){$c+=@(gci -LiteralPath $r -Directory -Filter 'Microsoft.DesktopAppInstaller_*__8wekyb3d8bbwe' -EA SilentlyContinue|%{Join-Path $_.FullName 'winget.exe'})}
}
foreach($p in $c){if(Test-DeploymentWinGetCandidate $p $e){$Script:WinGetPath=$p;return $p}}
}
'@
    return (Get-DeploymentWinGetTrustScript) + "`r`n" + $resolver
}

<#
.SYNOPSIS
    Generates a Windows deployment script for automated installation.
.DESCRIPTION
    Creates a self-contained PowerShell script that installs applications using
    winget with proper error handling, elevation checks, and logging.
.PARAMETER Applications
    Array of ApplicationInfo objects to include in the deployment script.
.PARAMETER ListName
    The name of the application list for metadata in the generated script.
#>
function New-DeploymentScriptContent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Applications,
        [string]$ListName = "My Applications"
    )

# Use JSON serialization instead of string concatenation to prevent injection
$appEntries = foreach ($app in $Applications) {
    $packageId = [string]$app.PackageId
    if (-not (Test-WinGetPackageIdFormat -PackageId $packageId)) {
        throw "Invalid WinGet PackageId in deployment script export: $packageId"
    }

    $sanitizedName = $app.Name -replace '[\x00-\x1F]', ''

    $safeApp = @{
        PackageId = $packageId.Trim()
        Name = $sanitizedName
    }
    if (-not [string]::IsNullOrWhiteSpace($app.DesiredVersion)) {
        $safeApp.Version = $app.DesiredVersion.Trim()
    }
    if (-not [string]::IsNullOrWhiteSpace($app.Source) -and $app.Source -ne 'winget') {
        $safeApp.Source = $app.Source
    }

    # Use ConvertTo-Json for safe serialization
    $jsonFragment = $safeApp | ConvertTo-Json -Compress
    # Wrap in single quotes for valid PS syntax; escape any embedded single quotes
    "    '$($jsonFragment -replace "'", "''")'"
}

$appArrayContent = $appEntries -join ",`r`n"
$resolverContent = Get-DeploymentWinGetResolverScript

$generatedDate = [datetime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss UTC')

$scriptBody = @"
<#
.SYNOPSIS
    Windows Deployment Script - Automated Application Installation via WinGet
.DESCRIPTION
    This script installs a predefined set of applications using Windows Package Manager (winget).
    It is designed to run during first boot / OOBE provisioning or any fresh Windows deployment.

    Generated by WinGet Application Manager on {GENERATED_DATE}
    Source list: {LIST_NAME}
    Application count: {APP_COUNT}
.NOTES
    - Requires Windows 10 1809+ (build 17763+) or Windows 11/Windows Server 2025
    - WinGet (App Installer) must be available or will be waited for automatically
    - Run as Administrator for best results (some packages require elevation)
    - Safe to re-run: already-installed apps are skipped automatically by winget
.EXAMPLE
    # Run directly:
    powershell.exe -ExecutionPolicy Bypass -File "{SCRIPT_NAME}"

    # Run from deployment task sequence:
    powershell.exe -ExecutionPolicy Bypass -NoProfile -NonInteractive -File "{SCRIPT_NAME}"
#>
[CmdletBinding()]
param(
    [int]`$WinGetWaitTimeoutSeconds = 300,
    [int]`$PerAppTimeoutSeconds = 600,
    [switch]`$DryRun
)

`$ErrorActionPreference = 'Continue'
`$ProgressPreference = 'SilentlyContinue'
`$Script:WinGetPath = `$null

# Logging
`$Script:LogPath = Join-Path `$env:TEMP ("deployment-log-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + ".log")

function Write-DeployLog {
    param([string]`$Message, [string]`$Level = "INFO")
    `$timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    `$entry = "[`$timestamp] [`$Level] `$Message"
    Write-Host `$entry -ForegroundColor `$(switch (`$Level) {
        "SUCCESS" { "Green" }
        "ERROR"   { "Red" }
        "WARN"    { "Yellow" }
        default   { "White" }
    })
    Add-Content -Path `$Script:LogPath -Value `$entry -ErrorAction SilentlyContinue
}

# Application List
# Parse JSON to objects safely
`$ApplicationsToInstall = @(
{APP_ARRAY}
) | ForEach-Object { `$_ | ConvertFrom-Json }

# Trusted WinGet resolver (embedded so the exported script is self-contained)
{DEPLOYMENT_WINGET_RESOLVER}

function Wait-ForWinGet {
    param([int]`$TimeoutSeconds = 300)

    Write-DeployLog "Checking for WinGet availability..."
    `$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    `$version = Resolve-DeploymentWinGet -TimeoutSeconds `$TimeoutSeconds
    if (`$null -ne `$version) {
        `$stopwatch.Stop()
        Write-DeployLog "WinGet is available: `$version" -Level SUCCESS
        return `$true
    }

    Write-DeployLog "WinGet not found. Waiting up to `$TimeoutSeconds seconds for App Installer..." -Level WARN
    while (`$stopwatch.Elapsed.TotalSeconds -lt `$TimeoutSeconds) {
        `$remainingSeconds = [Math]::Max(1, [int](`$TimeoutSeconds - `$stopwatch.Elapsed.TotalSeconds))
        Start-Sleep -Seconds ([Math]::Min(10, `$remainingSeconds))
        if (`$stopwatch.Elapsed.TotalSeconds -ge `$TimeoutSeconds) { break }

        # Re-enumerate only the trusted WindowsApps locations in case App Installer was provisioned.
        `$version = Resolve-DeploymentWinGet -TimeoutSeconds `$TimeoutSeconds
        if (`$null -ne `$version) {
            `$stopwatch.Stop()
            Write-DeployLog "WinGet became available after `$([int]`$stopwatch.Elapsed.TotalSeconds)s: `$version" -Level SUCCESS
            return `$true
        }

        Write-DeployLog "Still waiting for WinGet... (`$([int]`$stopwatch.Elapsed.TotalSeconds)s / `${TimeoutSeconds}s)"
    }
    `$stopwatch.Stop()

    Write-DeployLog "WinGet did not become available within `$TimeoutSeconds seconds." -Level ERROR
    return `$false
}

# Builds a Windows command line from separate arguments (quotes only what needs quoting).
function ConvertTo-ArgumentString {
    param([string[]]`$Arguments)
    `$parts = foreach (`$argument in `$Arguments) {
        if (`$argument -match '[\s"]') {
            '"' + ((`$argument -replace '(\\*)"', '`$1`$1\"') -replace '(\\+)`$', '`$1`$1') + '"'
        }
        else {
            `$argument
        }
    }
    return (`$parts -join ' ')
}

function Stop-DeploymentProcessTree {
    param([System.Diagnostics.Process]`$Process)

    if (-not `$Process -or `$Process.HasExited) { return }
    try {
        `$taskkillPath = Join-Path `$env:SystemRoot 'System32\taskkill.exe'
        `$killer = Start-Process -FilePath `$taskkillPath -ArgumentList @('/PID', [string]`$Process.Id, '/T', '/F') -NoNewWindow -PassThru -Wait -ErrorAction Stop
        if (`$killer.ExitCode -eq 0) { return }
    }
    catch {
        Write-DeployLog "taskkill failed for PID `$(`$Process.Id): `$(`$_.Exception.Message)" -Level WARN
    }
    try { `$Process.Kill() } catch { Write-DeployLog "Fallback process kill failed: `$(`$_.Exception.Message)" -Level WARN }
}

# Elevation Check
function Test-Elevation {
    `$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    `$principal = [Security.Principal.WindowsPrincipal]`$identity
    return `$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Main Execution
Write-DeployLog "================================================================"
Write-DeployLog "Windows Deployment Script - Application Installation"
Write-DeployLog "Source list: {LIST_NAME}"
Write-DeployLog "Applications to install: `$(`$ApplicationsToInstall.Count)"
Write-DeployLog "Machine: `$env:COMPUTERNAME | User: `$env:USERNAME"
Write-DeployLog "Log file: `$Script:LogPath"
Write-DeployLog "================================================================"

if (`$DryRun) {
    Write-DeployLog "DRY RUN MODE - No applications will be installed" -Level WARN
    foreach (`$app in `$ApplicationsToInstall) {
        `$cmd = "winget install --id `$(`$app.PackageId) --exact --silent --accept-source-agreements --accept-package-agreements"
        if (`$app.Version) { `$cmd += " --version `$(`$app.Version)" }
        if (`$app.Source) { `$cmd += " --source `$(`$app.Source)" }
        Write-DeployLog "  [DRY RUN] `$(`$app.Name): `$cmd"
    }
    Write-DeployLog "DRY RUN complete. `$(`$ApplicationsToInstall.Count) application(s) would be installed."
    exit 0
}

`$isElevated = Test-Elevation
if (-not `$isElevated) {
    Write-DeployLog "Running without Administrator privileges. Some installations may fail." -Level WARN
}

if (-not (Wait-ForWinGet -TimeoutSeconds `$WinGetWaitTimeoutSeconds)) {
    Write-DeployLog "FATAL: WinGet is not available. Cannot proceed with deployment." -Level ERROR
    exit 1
}

`$results = @{ Success = 0; Failed = 0; Skipped = 0 }
`$failedApps = @()
`$total = `$ApplicationsToInstall.Count
`$index = 0

foreach (`$app in `$ApplicationsToInstall) {
    `$index++
    Write-DeployLog "----------------------------------------------------------------"
    Write-DeployLog "[`$index/`$total] Installing: `$(`$app.Name) (`$(`$app.PackageId))"

    `$wingetArgs = @('install', '--id', `$app.PackageId, '--exact', '--silent',
              '--accept-source-agreements', '--accept-package-agreements')

    if (`$app.Version) {
        `$wingetArgs += @('--version', `$app.Version)
    }

    if (`$app.Source) {
        `$wingetArgs += @('--source', `$app.Source)
    }

    try {
        `$psi = [System.Diagnostics.ProcessStartInfo]::new()
        `$psi.FileName = `$Script:WinGetPath
        `$psi.UseShellExecute = `$false
        `$psi.CreateNoWindow = `$true
        # ProcessStartInfo.ArgumentList is .NET Core only (PowerShell 7); on Windows PowerShell 5.1
        # it is `$null, so the command line is built as a single quoted string that works on both.
        `$psi.Arguments = ConvertTo-ArgumentString -Arguments `$wingetArgs

        `$process = [System.Diagnostics.Process]::Start(`$psi)
        if (-not `$process) {
            throw "Failed to start winget.exe"
        }

        try {
            if (-not `$process.WaitForExit(`$PerAppTimeoutSeconds * 1000)) {
                Stop-DeploymentProcessTree -Process `$process
                throw "Timed out after `$PerAppTimeoutSeconds seconds"
            }

            switch (`$process.ExitCode) {
                0 {
                    Write-DeployLog "  `$(`$app.Name) installed successfully." -Level SUCCESS
                    `$results.Success++
                }
                {`$_ -in @(-1978335135, -1978334963, -1978335189)} {
                    # 0x8A150061 PACKAGE_ALREADY_INSTALLED, 0x8A15010D INSTALL_ALREADY_INSTALLED,
                    # 0x8A15002B UPDATE_NOT_APPLICABLE (installed and no newer version): nothing to do.
                    Write-DeployLog "  `$(`$app.Name) is already installed (or up to date). Skipping." -Level WARN
                    `$results.Skipped++
                }
                {`$_ -eq -1978335207} {
                    # 0x8A150019 COMMAND_REQUIRES_ADMIN: this is a failure, not an installed package.
                    Write-DeployLog "  `$(`$app.Name) needs Administrator privileges. Re-run this script elevated." -Level ERROR
                    `$results.Failed++
                    `$failedApps += `$app
                }
                default {
                    Write-DeployLog "  `$(`$app.Name) failed with exit code: `$(`$process.ExitCode)" -Level ERROR
                    `$results.Failed++
                    `$failedApps += `$app
                }
            }
        }
        finally {
            if (`$process) { `$process.Dispose() }
        }
    }
    catch {
        Write-DeployLog "  `$(`$app.Name) failed with exception: `$(`$_.Exception.Message)" -Level ERROR
        `$results.Failed++
        `$failedApps += `$app
    }
}

# Summary
Write-DeployLog "================================================================"
Write-DeployLog "Deployment Complete"
Write-DeployLog "  Total:    `$total"
Write-DeployLog "  Success:  `$(`$results.Success)"
Write-DeployLog "  Skipped:  `$(`$results.Skipped) (already installed)"
Write-DeployLog "  Failed:   `$(`$results.Failed)"
Write-DeployLog "  Log:      `$Script:LogPath"

if (`$failedApps.Count -gt 0) {
    Write-DeployLog "Failed applications:" -Level ERROR
    foreach (`$fa in `$failedApps) {
        Write-DeployLog "  - `$(`$fa.Name) (`$(`$fa.PackageId))" -Level ERROR
    }
}

Write-DeployLog "================================================================"

if (`$results.Failed -gt 0) {
    exit 1
}
exit 0
"@

# Sanitize ListName to prevent injection in generated script double-quoted strings and filenames.
$safeListName = $ListName -replace '[`$"]', '' -replace "`r", '' -replace "`n", ' '
$safeListName = $safeListName -replace "'", "''"
if ($safeListName.Length -gt 100) { $safeListName = $safeListName.Substring(0, 100) }
if ([string]::IsNullOrWhiteSpace($safeListName)) { $safeListName = "DefaultList" }
$scriptName = "$safeListName-deploy.ps1"
$scriptBody = $scriptBody -replace '\{GENERATED_DATE\}', $generatedDate
$scriptBody = $scriptBody -replace '\{LIST_NAME\}', $safeListName
$scriptBody = $scriptBody -replace '\{APP_COUNT\}', $Applications.Count
$scriptBody = $scriptBody -replace '\{SCRIPT_NAME\}', $scriptName
$scriptBody = $scriptBody -replace '\{APP_ARRAY\}', $appArrayContent
$scriptBody = $scriptBody.Replace('{DEPLOYMENT_WINGET_RESOLVER}', $resolverContent)

return $scriptBody

}

<#
.SYNOPSIS
    Generates simple install commands for applications.
.DESCRIPTION
    Creates winget install commands for the specified applications in either
    PowerShell or Batch format.
.PARAMETER Applications
    Array of ApplicationInfo objects to generate commands for.
.PARAMETER Format
    The output format - PowerShell or Batch.
#>
function New-SimpleCommandsContent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Applications,
        [Parameter(Mandatory)][ValidateSet('PowerShell','Batch')][string]$Format
    )

$maxPackageIdLength = 256
$maxVersionLength = 128
$maxSourceLength = 128
$maxCommandLineLength = 6000

$commands = foreach ($app in $Applications) {
    if ([string]::IsNullOrWhiteSpace($app.PackageId)) {
        Write-Warning "Skipping application with empty PackageId"
        continue
    }

    # Bound every value before validating or emitting it. Batch has a hard command-line limit,
    # and applying the same contract to PowerShell keeps both simple exporters consistent.
    $safePackageId = [string]$app.PackageId
    if ($safePackageId.Length -gt $maxPackageIdLength) {
        throw "WinGet PackageId exceeds $maxPackageIdLength characters in simple deployment export."
    }
    if (-not (Test-WinGetPackageIdFormat -PackageId $safePackageId)) {
        throw "Invalid characters in PackageId: $($app.PackageId)"
    }

    $parts = [System.Collections.Generic.List[string]]::new()
    [void]$parts.Add('winget install')
    [void]$parts.Add("--id=$safePackageId")
    [void]$parts.Add('--exact')
    [void]$parts.Add('--silent')
    [void]$parts.Add('--disable-interactivity')
    [void]$parts.Add('--accept-source-agreements')
    [void]$parts.Add('--accept-package-agreements')
    if (-not [string]::IsNullOrWhiteSpace($app.DesiredVersion)) {
        $version = ([string]$app.DesiredVersion).Trim()
        if ($version.Length -gt $maxVersionLength) {
            throw "WinGet version exceeds $maxVersionLength characters in simple deployment export."
        }
        if ($version -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*\z') {
            throw "Invalid WinGet version in simple deployment export: $version"
        }
        [void]$parts.Add('--version')
        [void]$parts.Add($version)
    }
    if (-not [string]::IsNullOrWhiteSpace($app.Source)) {
        $sourceName = ([string]$app.Source).Trim()
        if ($sourceName.Length -gt $maxSourceLength) {
            throw "WinGet source exceeds $maxSourceLength characters in simple deployment export."
        }
        if ($sourceName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\z') {
            throw "Invalid WinGet source in simple deployment export: $sourceName"
        }
        [void]$parts.Add('--source')
        [void]$parts.Add($sourceName)
    }
    $commandLine = $parts.ToArray() -join ' '
    if ($commandLine.Length -gt $maxCommandLineLength) {
        throw "Generated install command exceeds $maxCommandLineLength characters."
    }
    $commandLine
}

# PowerShell: ';' runs every command whatever the previous one returned. Batch: '&&' would stop at
# the first non-zero exit (and an already up-to-date app exits non-zero), so each command gets its own
# CRLF-terminated line instead of one chain (which could also exceed cmd.exe's line-length limit).
$separator = switch ($Format) {
    'PowerShell' { '  ; ' }
    'Batch'      { "`r`n" }
}

return ($commands -join $separator)

}

<#
.SYNOPSIS
    Writes text to a file as UTF-8 WITHOUT a byte-order mark.
.DESCRIPTION
    Set-Content -Encoding UTF8 emits a BOM on Windows PowerShell 5.1. A BOM before `@echo off` makes
    cmd.exe print the stray BOM bytes (EF BB BF) or error on the first line, so batch
.PARAMETER Path
    Destination file path.
.PARAMETER Content
    The text to write.
#>
function Write-TextFileNoBom {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )
    Write-Utf8NoBomFile -Path $Path -Content $Content
}

<#
.SYNOPSIS
    Generates a full-featured Windows batch (.bat) deployment file.
.DESCRIPTION
    The cmd-syntax counterpart of New-DeploymentScriptContent: @echo off, a header, per-app
    winget install with error handling, already-installed detection, a log file, a summary, and an
    exit code. Supports a "/dryrun" first argument that echoes commands without installing.
    CJK / non-ASCII application names are fully supported: the file switches the console to UTF-8
    (`chcp 65001`) before any app-name output and is normalized to CRLF (cmd.exe mis-parses labels
    in LF-only files). Write the result with Write-TextFileNoBom so cmd.exe sees BOM-less UTF-8.
.PARAMETER Applications
    Array of ApplicationInfo objects to include.
.PARAMETER ListName
    Source list name, used in the header/log for context.
#>
function New-DeploymentBatchContent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Applications,
        [string]$ListName = "My Applications"
    )

    # Strip control chars plus cmd-special / block-breaking chars, so a value is safe to embed in an
    # echo/comment inside a parenthesized block. PackageId is separately regex-validated (below).
    $sanitize = {
        param([string]$Value)
        if ([string]::IsNullOrEmpty($Value)) { return '' }
        $out = $Value -replace '[\x00-\x1F]', ''
        $out = $out -replace '[%!\^&<>|"()]', ''
        return $out.Trim()
    }

    $safeListName = & $sanitize $ListName
    if ([string]::IsNullOrWhiteSpace($safeListName)) { $safeListName = 'My Applications' }
    if ($safeListName.Length -gt 100) { $safeListName = $safeListName.Substring(0, 100) }

    $generatedDate = [datetime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss UTC')
    $appCount = $Applications.Count
    # Carry the trusted resolver inline as UTF-16LE base64. No TEMP file is written or decoded,
    # and the entry point emits only the validated full path for the for /f capture below.
    $resolverEntryPoint = '$null=Resolve-DeploymentWinGet;if($Script:WinGetPath){[Console]::Out.WriteLine($Script:WinGetPath)}'
    $resolverContent = (Get-DeploymentBatchWinGetResolverScript) + "`r`n`r`n" + $resolverEntryPoint
    $resolverEncoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($resolverContent))
    $resolverSetupLines = [System.Collections.Generic.List[string]]::new()
    for ($offset = 0; $offset -lt $resolverEncoded.Length; $offset += 1024) {
        $chunk = $resolverEncoded.Substring($offset, [Math]::Min(1024, $resolverEncoded.Length - $offset))
        $prefix = if ($offset -eq 0) { 'set "WGAM_RESOLVER=' } else { 'set "WGAM_RESOLVER=!WGAM_RESOLVER!' }
        $resolverSetupLines.Add($prefix + $chunk + '"')
    }
    $resolverSetupText = $resolverSetupLines -join "`r`n"
    $resolverCommand = 'for /f "delims=" %%P in (''"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand !WGAM_RESOLVER! 2^>nul'') do if not defined WINGET set "WINGET=%%~fP"'

    $maxNameLength = 512
    $maxPackageIdLength = 256
    $maxSourceLength = 128
    $maxVersionLength = 128
    $appBlocks = [System.Collections.Generic.List[string]]::new()
    foreach ($app in $Applications) {
        $packageId = [string]$app.PackageId
        if ($packageId.Length -gt $maxPackageIdLength) {
            throw "WinGet PackageId exceeds $maxPackageIdLength characters in batch deployment export."
        }
        if (-not (Test-WinGetPackageIdFormat -PackageId $packageId)) {
            throw "Invalid WinGet PackageId in batch deployment export: $packageId"
        }
        $safeName = & $sanitize ([string]$app.Name)
        if ([string]::IsNullOrWhiteSpace($safeName)) { $safeName = $packageId }
        if ($safeName.Length -gt $maxNameLength) {
            # Reserve room for an ellipsis and never split a UTF-16 surrogate pair.
            $keep = $maxNameLength - 3
            if ([char]::IsHighSurrogate($safeName[$keep - 1])) { $keep-- }
            $safeName = $safeName.Substring(0, $keep).TrimEnd() + '...'
        }

        $installArgs = "--id $packageId --exact --silent --disable-interactivity --accept-source-agreements --accept-package-agreements"
        if (-not [string]::IsNullOrWhiteSpace($app.DesiredVersion)) {
            $ver = ([string]$app.DesiredVersion).Trim()
            if ($ver.Length -gt $maxVersionLength) {
                throw "WinGet version exceeds $maxVersionLength characters in batch deployment export."
            }
            if ($ver -notmatch '^[A-Za-z0-9][A-Za-z0-9._+-]*\z') {
                throw "Invalid WinGet version in batch deployment export: $ver"
            }
            $installArgs += " --version $ver"
        }
        if (-not [string]::IsNullOrWhiteSpace($app.Source) -and $app.Source -ne 'winget') {
            $src = ([string]$app.Source).Trim()
            if ($src.Length -gt $maxSourceLength) {
                throw "WinGet source exceeds $maxSourceLength characters in batch deployment export."
            }
            if ($src -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*\z') {
                throw "Invalid WinGet source in batch deployment export: $src"
            }
            $installArgs += " --source $src"
        }

        $appBlocks.Add(@"
set /a _current+=1
call :log "[!_current!/$appCount] Installing $safeName ($packageId)..."
if defined DRYRUN (
    call :log "  DRYRUN: winget install $installArgs"
) else (
    "%WINGET%" install $installArgs
    call :handle_result "$safeName" "$packageId" !errorlevel!
)
"@)
    }
    $appBlockText = ($appBlocks -join "`r`n`r`n")

    $content = @"
@echo off
"%SystemRoot%\System32\chcp.com" 65001 >nul
setlocal enabledelayedexpansion
REM ============================================================================
REM  Windows Deployment Batch - Automated Application Installation via WinGet
REM  Generated by WinGet Application Manager on $generatedDate
REM  Source list: $safeListName
REM  Application count: $appCount
REM
REM  - Run as Administrator for best results (some packages require elevation).
REM  - Safe to re-run: already-installed apps are skipped automatically.
REM  - Dry run (print commands without installing):  "%~nx0" /dryrun
REM  - Console switches to UTF-8 (chcp 65001) so non-ASCII app names display
REM    correctly; keep this file saved as UTF-8 without a BOM.
REM ============================================================================

set "LOGFILE=%TEMP%\winget-deploy-%RANDOM%%RANDOM%.log"
set "_current=0"
set "_success=0"
set "_skipped=0"
set "_failed=0"
set "_failedlist="
set "DRYRUN="
if /i "%~1"=="/dryrun" set "DRYRUN=1"

call :log "================================================================"
call :log "WinGet Application Manager - Batch Deployment"
call :log "List: $safeListName   Apps: $appCount"
if defined DRYRUN call :log "DRY RUN - no changes will be made."
call :log "Log file: !LOGFILE!"
call :log "================================================================"

$resolverSetupText
set "WINGET="
    $resolverCommand
set "WGAM_RESOLVER="
if not defined WINGET goto :resolver_failed

"%SystemRoot%\System32\net.exe" session >nul 2>&1
if errorlevel 1 (
    call :log "[WARN] Not running as Administrator - some packages may fail to install."
)

$appBlockText

call :log "================================================================"
call :log "Deployment complete.  Total: $appCount   Success: !_success!   Skipped: !_skipped!   Failed: !_failed!"
if not "!_failedlist!"=="" call :log "Failed:!_failedlist!"
call :log "================================================================"

if !_failed! gtr 0 ( endlocal & exit /b 1 )
endlocal & exit /b 0

:handle_result
if "%~3"=="0" ( set /a _success+=1 & call :log "  OK: %~1" & goto :eof )
REM 0x8A15002B UPDATE_NOT_APPLICABLE, 0x8A150061 PACKAGE_ALREADY_INSTALLED, 0x8A15010D INSTALL_ALREADY_INSTALLED
if "%~3"=="-1978335189" ( set /a _skipped+=1 & call :log "  Already installed or up to date, skipped: %~1" & goto :eof )
if "%~3"=="-1978335135" ( set /a _skipped+=1 & call :log "  Already installed, skipped: %~1" & goto :eof )
if "%~3"=="-1978334963" ( set /a _skipped+=1 & call :log "  Already installed, skipped: %~1" & goto :eof )
REM 0x8A150019 COMMAND_REQUIRES_ADMIN is a failure, not an installed package.
if "%~3"=="-1978335207" call :log "  Administrator rights are required for: %~1. Re-run this file elevated."
set /a _failed+=1
set "_failedlist=!_failedlist! %~2"
call :log "  FAILED (exit %~3): %~1"
goto :eof

:log
echo %~1
REM Redirect-first (not a parenthesized wrapper) so a message containing literal parens -- e.g.
REM "Installing Git (Git.Git)..." -- does not close an (echo ...) block early, and a message ending
REM in a digit is not misread as a file-descriptor redirect.
>>"!LOGFILE!" echo [%DATE% %TIME%] %~1
goto :eof

:resolver_failed
call :log "[ERROR] A trusted WindowsApps winget executable could not be found and validated."
exit /b 1
"@

    # Normalize to CRLF regardless of how this source file was saved: cmd.exe mis-parses
    # labels (call :log / goto :eof) and parenthesized blocks in LF-only batch files.
    return ($content -replace "`r`n", "`n" -replace "`n", "`r`n")

}

<#
.SYNOPSIS
    Opens the Export Installed Applications dialog (selective-export UI).
.DESCRIPTION
    Checkbox-based selective export UI for installed applications.
    Supports "Export as JSON" and "Export as Script" (PowerShell deploy script).
    GUI callers should pass -OwnerWindow for proper modal behavior.
    The format-selection / source-filter / native-winget-export UI is in
    UI/Handlers/ExportDialog.ps1::Show-ExportInstalledAppsDialog.
.PARAMETER OwnerWindow
    Optional owner window for modal dialog behavior.
#>
function Show-SelectiveInstalledAppsExportDialog {
    [CmdletBinding()]
    param(
        [System.Windows.Window]$OwnerWindow
    )

    # $null means discovery failed; @($null) would be a one-element array holding nothing.
    $discoveredApps = Get-InstalledApplication
    $installedApps = if ($null -eq $discoveredApps) { @() } else { @($discoveredApps) }
    if ($installedApps.Count -eq 0) {
        [System.Windows.MessageBox]::Show(
            "No installed applications found. Run a database refresh first.",
            "Export",
            "OK",
            "Information"
        )
        return
    }

    $dialog = New-Object System.Windows.Window
    $dialog.Title = "Export Installed Applications"
    $dialog.Width = 580
    $dialog.Height = 520
    $dialog.WindowStartupLocation = "CenterOwner"
    $dialog.ShowInTaskbar = $false
    if ($OwnerWindow) {
        $dialog.Owner = $OwnerWindow
    }

    $mainGrid = New-Object System.Windows.Controls.Grid
    $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "28" }))
    $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "*" }))
    $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "28" }))
    $mainGrid.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" }))

    $headerLabel = New-Object System.Windows.Controls.Label
    $headerLabel.Content = "Select applications to export (default: all installed):"
    $headerLabel.Margin = "10,5,0,0"
    [System.Windows.Controls.Grid]::SetRow($headerLabel, 0)
    $mainGrid.Children.Add($headerLabel)

    $checkList = New-Object System.Windows.Controls.CheckBox
    $checkList.Content = "Select All"
    $checkList.IsChecked = $true
    $checkList.Margin = "10,5,0,0"
    $checkList.FontWeight = "Bold"
    [System.Windows.Controls.Grid]::SetRow($checkList, 1)

    $scrollViewer = New-Object System.Windows.Controls.ScrollViewer
    $scrollViewer.Margin = "10,5,10,5"
    $scrollViewer.VerticalScrollBarVisibility = "Auto"
    [System.Windows.Controls.Grid]::SetRow($scrollViewer, 1)

    $stackPanel = New-Object System.Windows.Controls.StackPanel

    $appCheckboxes = @{}
    foreach ($app in ($installedApps | Sort-Object Name)) {
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.IsChecked = $true
        $cb.Content = "$($app.Name) ($($app.PackageId))"
        $cb.ToolTip = "Version: $($app.CurrentVersion) | Source: $($app.Source) | Publisher: $($app.Publisher)"
        $cb.Tag = $app
        $cb.Margin = "0,2,0,2"
        $stackPanel.Children.Add($cb) | Out-Null
        $appCheckboxes[$app.PackageId] = $cb
    }

    $scrollViewer.Content = $stackPanel

    $countLabel = New-Object System.Windows.Controls.Label
    $countLabel.Content = "$($installedApps.Count) application(s) available"
    $countLabel.Margin = "10,5,0,0"
    [System.Windows.Controls.Grid]::SetRow($countLabel, 2)
    $mainGrid.Children.Add($checkList) | Out-Null
    $mainGrid.Children.Add($scrollViewer) | Out-Null
    $mainGrid.Children.Add($countLabel) | Out-Null

    $buttonPanel = New-Object System.Windows.Controls.StackPanel
    $buttonPanel.Orientation = "Horizontal"
    $buttonPanel.HorizontalAlignment = "Right"
    $buttonPanel.Margin = "10,8,10,8"
    [System.Windows.Controls.Grid]::SetRow($buttonPanel, 3)

    $exportJsonBtn = New-Object System.Windows.Controls.Button
    $exportJsonBtn.Content = "Export as JSON"
    $exportJsonBtn.Width = 110
    $exportJsonBtn.Margin = "0,0,10,0"

    $exportScriptBtn = New-Object System.Windows.Controls.Button
    $exportScriptBtn.Content = "Export as Script"
    $exportScriptBtn.Width = 110
    $exportScriptBtn.Margin = "0,0,10,0"

    $cancelBtn = New-Object System.Windows.Controls.Button
    $cancelBtn.Content = "Cancel"
    $cancelBtn.Width = 80

    $checkList.Add_Checked({
        foreach ($cb in $appCheckboxes.Values) { $cb.IsChecked = $true }
        $countLabel.Content = "$($installedApps.Count) application(s) selected"
    })
    $checkList.Add_Unchecked({
        foreach ($cb in $appCheckboxes.Values) { $cb.IsChecked = $false }
        $countLabel.Content = "0 application(s) selected"
    })

    foreach ($cb in $appCheckboxes.Values) {
        $cb.Add_Checked({
            $selected = @($appCheckboxes.Values | Where-Object { $_.IsChecked })
            $countLabel.Content = "$($selected.Count) application(s) selected"
            if ($selected.Count -eq $installedApps.Count) {
                $checkList.IsChecked = $true
            } else {
                $checkList.IsChecked = $null
            }
        })
        $cb.Add_Unchecked({
            $selected = @($appCheckboxes.Values | Where-Object { $_.IsChecked })
            $countLabel.Content = "$($selected.Count) application(s) selected"
        })
    }

    $selectedAppsCollector = {
        return @($appCheckboxes.Values | Where-Object { $_.IsChecked } | ForEach-Object { $_.Tag })
    }

    $exportJsonBtn.Add_Click({
        $selectedApps = & $selectedAppsCollector
        if ($selectedApps.Count -eq 0) {
            [System.Windows.MessageBox]::Show("No applications selected.", "Export", "OK", "Warning")
            return
        }
        $saveDialog = New-Object System.Windows.Forms.SaveFileDialog -Property @{
            Title = "Export Installed Applications as JSON"
            Filter = "JSON files (*.json)|*.json"
            FileName = "installed-apps-export.json"
        }
        if ($saveDialog.ShowDialog() -eq "OK") {
            $exportData = @{
                SchemaVersion = "1.0"
                ExportedAtUtc = [datetime]::UtcNow.ToString('o')
                MachineName = $env:COMPUTERNAME
                Applications = @(
                    foreach ($app in $selectedApps) {
                        @{
                            Name = $app.Name
                            PackageId = $app.PackageId
                            Version = $app.CurrentVersion
                            Category = $app.Category
                            Priority = $app.Priority
                            Publisher = $app.Publisher
                            Source = $app.Source
                        }
                    }
                )
            }
            $json = $exportData | ConvertTo-Json -Depth 5
            Set-Content -Path $saveDialog.FileName -Value $json -Encoding UTF8
            [System.Windows.MessageBox]::Show(
                "Exported $($selectedApps.Count) application(s) to:`n$($saveDialog.FileName)",
                "Export Complete",
                "OK",
                "Information"
            )
            $dialog.Close()
        }
    })

    $exportScriptBtn.Add_Click({
        $selectedApps = & $selectedAppsCollector
        if ($selectedApps.Count -eq 0) {
            [System.Windows.MessageBox]::Show("No applications selected.", "Export", "OK", "Warning")
            return
        }
        $saveDialog = New-Object System.Windows.Forms.SaveFileDialog -Property @{
            Title = "Export Installed Applications as Deploy Script"
            Filter = "PowerShell scripts (*.ps1)|*.ps1"
            FileName = "installed-apps-deploy.ps1"
        }
        if ($saveDialog.ShowDialog() -eq "OK") {
            $sortedApps = @($selectedApps | Sort-Object Name)
            $scriptContent = New-DeploymentScriptContent -Applications $sortedApps -ListName "Installed Apps Export"
            Set-Content -Path $saveDialog.FileName -Value $scriptContent -Encoding UTF8
            [System.Windows.MessageBox]::Show(
                "Exported $($selectedApps.Count) application(s) to:`n$($saveDialog.FileName)",
                "Export Complete",
                "OK",
                "Information"
            )
            $dialog.Close()
        }
    })

    $cancelBtn.Add_Click({ $dialog.Close() })

    $buttonPanel.Children.Add($exportJsonBtn) | Out-Null
    $buttonPanel.Children.Add($exportScriptBtn) | Out-Null
    $buttonPanel.Children.Add($cancelBtn) | Out-Null
    $mainGrid.Children.Add($buttonPanel) | Out-Null

    $dialog.Content = $mainGrid
    $dialog.ShowDialog() | Out-Null
}

#endregion 10 File Operations and Data Management
