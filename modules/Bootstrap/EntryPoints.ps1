<#
.SYNOPSIS
    Starts the application in GUI mode.
.DESCRIPTION
    Validates configuration, initializes settings, creates the main window, registers
    event handlers, and enters the WPF message loop. Handles document restoration
    and cleanup on window close.
#>
function Save-AllModifiedDocuments {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Documents)

    foreach ($doc in $Documents) {
        if ($doc.TabItem -and $Script:State.GUI.MainTabControl) {
            $Script:State.GUI.MainTabControl.SelectedItem = $doc.TabItem
        }
        $saved = Save-MyApplicationsList -Document $doc
        if (-not $saved) { return $false }
    }
    return $true
}

function Start-GUIMode {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param()

try {
    Write-Debug "Starting application in GUI mode."

    $configErrors = [AppConfiguration]::ValidateConfiguration()
    if ($configErrors.Count -gt 0) {
        Write-LogMessage "Configuration validation warnings - missing keys: $($configErrors -join ', ')" -Level Warning
    }

    $settings = Get-ApplicationSettings
    $Script:State.CategoryMappings = $settings.CategoryMappings
    Initialize-CategoryPatterns -CategoryMappings $settings.CategoryMappings

    if (-not (Test-Prerequisites)) { return $false }
    Test-WinGetCapabilities | Out-Null

    $window = New-MainWindow
    if (-not $window) {
        Write-Error "Failed to create main window"
        return $false
    }

    $Script:State.GUI.Window = $window

    if (Get-Command -Name Restore-OpenDocumentTabs -ErrorAction SilentlyContinue) {
        Restore-OpenDocumentTabs | Out-Null
    }

    Register-EventHandlers

    # Safety net: without a DispatcherUnhandledException handler, any stray exception on the
    # UI thread (timer ticks, WPF callbacks, event handlers) tears down the dispatcher and
    # kills the whole process. Log and mark handled so a recoverable UI fault cannot end
    # the session -- this is the classic "app dies after sitting idle" crash vector.
    $window.Dispatcher.add_UnhandledException({
        param($unhandledSender, $unhandledArgs)
        $null = $unhandledSender
        try {
            Write-LogMessage "Unhandled UI exception (suppressed): $($unhandledArgs.Exception.Message)" -Level Error
            if ($unhandledArgs.Exception.StackTrace) {
                Write-Debug "UI exception stack trace: $($unhandledArgs.Exception.StackTrace)"
            }
        }
        catch {
            # Logging must never throw inside the unhandled-exception path.
        }
        $unhandledArgs.Handled = $true
    })

    $window.Add_Closing({
        # Name the event args: inside the catch block below, $_ is the ErrorRecord, so setting
        # Cancel on $_ there would itself throw out of the Closing event.
        param($closingSender, $closingArgs)
        $null = $closingSender
        try {
            $unsavedDocs = @($Script:State.OpenDocuments | Where-Object { $_.IsModified })
            if ($unsavedDocs.Count -gt 0) {
                $names = ($unsavedDocs | ForEach-Object { $_.DisplayName }) -join ", "
                $result = [System.Windows.MessageBox]::Show(
                    "The following lists have unsaved changes:`n$names`n`nDo you want to save all before closing?",
                    "Unsaved Changes", "YesNoCancel", "Warning"
                )
                if ($result -eq "Cancel") {
                    $closingArgs.Cancel = $true
                    return
                }
                if ($result -eq "Yes") {
                    if (-not (Save-AllModifiedDocuments -Documents $unsavedDocs)) {
                        Write-LogMessage "Unable to save all modified lists. Close operation cancelled." -Level Error -ShowPopup $true
                        $closingArgs.Cancel = $true
                        return
                    }
                }
            }
        }
        catch {
            # A failure while prompting to save must not propagate out of the Closing event:
            # an exception escaping here unwinds through ShowDialog and ends the process
            # with exit code 1 after the window had been running fine.
            Write-LogMessage "Error while handling window close: $($_.Exception.Message)" -Level Error
            $closingArgs.Cancel = $true
        }
    })

    if ($JsonFilePath) {
        try {
            $resolvedJsonPath = Test-SafePathPolicy -Path $JsonFilePath
            if ($resolvedJsonPath -notmatch '\.json$') {
                Write-LogMessage "JsonFilePath must point to a .json file. Ignoring: $JsonFilePath" -Level Warning
            } elseif (Test-Path $resolvedJsonPath) {
                Open-MyApplicationsListFromFile -FilePath $resolvedJsonPath
            } else {
                Write-LogMessage "Specified file not found: $resolvedJsonPath" -Level Warning
            }
        } catch {
            Write-LogMessage "Invalid JsonFilePath: $($_.Exception.Message)" -Level Error
        }
    }

    $hasRestoredApplicationCache = $Script:State.AllApplications -and $Script:State.AllApplications.Count -gt 0
    $refreshMessage = "Refreshing application database in background..."
    if ($hasRestoredApplicationCache) {
        if (Get-Command -Name Update-CachedApplicationStats -ErrorAction SilentlyContinue) {
            Update-CachedApplicationStats
        }
        if (Get-Command -Name Update-UIElement -ErrorAction SilentlyContinue) {
            Update-UIElement -Element "All"
        }
        $refreshMessage = "Showing cached application list. Refreshing in background..."
    }
    elseif ($Script:State.GUI.StatusMessage) {
        $Script:State.GUI.StatusMessage.Text = "Loading application database..."
    }

    Write-LogMessage "WinGet Application Manager is ready." -Level Success
    [void](Start-ApplicationDatabaseBackgroundRefresh -ReasonMessage $refreshMessage -ShowProgressIndicator -ResetUIOnComplete)

    $null = $window.ShowDialog()

    if (Get-Command -Name Stop-ActiveBulkOperation -ErrorAction SilentlyContinue) {
        Stop-ActiveBulkOperation
    }
    Write-Debug "Window closed. Performing cleanup."

    foreach ($entry in @($Script:State.ActiveJobs.GetEnumerator())) {
        try {
            $job = $null
            if ($entry.Value -is [System.Management.Automation.Job]) {
                $job = $entry.Value
            }
            elseif ($entry.Value -is [int]) {
                $job = Get-Job -Id $entry.Value -ErrorAction SilentlyContinue
            }
            elseif ($entry.Key -is [int]) {
                $job = Get-Job -Id $entry.Key -ErrorAction SilentlyContinue
            }

            if ($job) {
                Stop-Job -Job $job -ErrorAction SilentlyContinue
                Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            }
        }
        catch {
            Write-Debug "Failed to cleanup background job $($entry.Key): $($_.Exception.Message)"
        }
    }
    $Script:State.ActiveJobs.Clear()

    return $true
}
catch {
    Invoke-ErrorPolicy -Context "Failed to start GUI" -ErrorRecord $_ -Level Error
    return $false
}

}

<#
.SYNOPSIS
    Starts the application in console mode.
.DESCRIPTION
    Invokes the console mode action handler for non-interactive operation.
#>
function Start-ConsoleMode {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param()

try {
    return (Invoke-ConsoleModeAction)
}
catch {
    Invoke-ErrorPolicy -Context "An error occurred in Console mode" -ErrorRecord $_ -Level Error
    return $false
}

}

<#
.SYNOPSIS
    Main entry point that dispatches to the appropriate UI mode.
.DESCRIPTION
    Initializes the runtime, selects the mode based on UIMode setting, completes
    the runtime on exit, and returns success/failure status.
#>
function Start-ApplicationManager {
    [CmdletBinding()]
    [OutputType([System.Boolean])]
    param()

try {
    Write-Debug "Starting Application Manager in '$UIMode' mode."
    $Script:State.ShowDiscoveredApps = $ShowDiscoveredApps

    if (-not (Initialize-ApplicationRuntime)) {
        return $false
    }

    $success = $false
    switch ($UIMode) {
        "GUI"     { $success = Start-GUIMode }
        "Console" { $success = Start-ConsoleMode }
        default   {
            Write-LogMessage "Unknown UI mode: $UIMode" -Level Error
            $success = $false
        }
    }

    Complete-ApplicationRuntime -Success:$success
    return $success
}
catch {
    Invoke-ErrorPolicy -Context "A critical error occurred in the WinGet Application Manager" -ErrorRecord $_ -Level Error
    Complete-ApplicationRuntime -Success:$false
    return $false
}

}
