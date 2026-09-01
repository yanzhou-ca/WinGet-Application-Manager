@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        'PSAvoidUsingWriteHost',            # intentional in console UI + validate-repo
        'PSUseShouldProcessForStateChangingFunctions',
        'PSAvoidGlobalVars'
    )
    Rules = @{
        PSPlaceOpenBrace = @{ Enable = $true; OnSameLine = $true }
    }
}
