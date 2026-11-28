Describe 'RemediationTrust import and policy snapshot boundaries' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1', 'Core/State.ps1', 'Observability/Observability.ps1', 'Core/Utilities.ps1', 'App/Security.ps1', 'Infra/WinGet.ps1', 'App/Services.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
        $script:tmp = Use-TempAppData
        $script:savedSignedPolicy = $env:WINGETAPP_REQUIRE_SIGNED_POLICY
        $script:savedSignerThumbprint = $env:WINGETAPP_POLICY_SIGNER_THUMBPRINT

        function script:Write-ImportFixture {
            param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][object]$Manifest)
            $path = Join-Path $script:tmp $Name
            $json = $Manifest | ConvertTo-Json -Depth 10
            [System.IO.File]::WriteAllText($path, $json, [System.Text.UTF8Encoding]::new($false))
            return $path
        }

        function script:New-TestSigningIdentity {
            $key = [System.Security.Cryptography.RSACryptoServiceProvider]::new(2048)
            $request = [System.Security.Cryptography.X509Certificates.CertificateRequest]::new(
                'CN=RemediationTrust Test Signer', $key,
                [System.Security.Cryptography.HashAlgorithmName]::SHA256,
                [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
            $eku = [System.Security.Cryptography.OidCollection]::new()
            [void]$eku.Add([System.Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.3'))
            [void]$request.CertificateExtensions.Add(
                [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($eku, $false))
            $certificate = $request.CreateSelfSigned(
                [DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays(1))
            return [PSCustomObject]@{ Certificate = $certificate; Key = $key }
        }

        $script:signingIdentity = New-TestSigningIdentity
    }

    AfterAll {
        Restore-TempAppData
        if ($null -eq $script:savedSignedPolicy) {
            Remove-Item Env:\WINGETAPP_REQUIRE_SIGNED_POLICY -ErrorAction SilentlyContinue
        }
        else {
            $env:WINGETAPP_REQUIRE_SIGNED_POLICY = $script:savedSignedPolicy
        }
        if ($null -eq $script:savedSignerThumbprint) {
            Remove-Item Env:\WINGETAPP_POLICY_SIGNER_THUMBPRINT -ErrorAction SilentlyContinue
        }
        else {
            $env:WINGETAPP_POLICY_SIGNER_THUMBPRINT = $script:savedSignerThumbprint
        }
        if ($script:signingIdentity) {
            $script:signingIdentity.Certificate.Dispose()
            $script:signingIdentity.Key.Dispose()
        }
        if ($script:tmp -and (Test-Path -LiteralPath $script:tmp)) {
            [System.IO.Directory]::Delete($script:tmp, $true)
        }
    }

    BeforeEach {
        $Script:State.DeploymentPolicy = $null
        $Script:State.PinRegistry.Clear()
        $env:WINGETAPP_REQUIRE_SIGNED_POLICY = '0'
        $env:WINGETAPP_POLICY_SIGNER_THUMBPRINT = $null
        Mock Test-IsElevatedSession { $true }
        Mock Write-LogMessage {}
    }

    Context 'Import-WinGetPackages strict normalization' {
        BeforeEach {
            $script:capturedImports = [System.Collections.Generic.List[object]]::new()
            $script:preflightApplications = $null
            Mock Test-DeploymentOperationPreflight {
                [PSCustomObject]@{ Passed = $true; Errors = @() }
            }
            # The canonical snapshot takes SourceDetails from the machine's configured sources.
            Mock Get-WinGetConfiguredSourceDetails {
                $map = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($s in @(
                    @{ Name = 'winget'; Argument = 'https://cdn.winget.microsoft.com/cache'; Identifier = 'Microsoft.Winget.Source_8wekyb3d8bbwe'; Type = 'Microsoft.PreIndexed.Package' },
                    @{ Name = 'corp'; Argument = 'https://corp.example.invalid/api'; Identifier = 'CorpSource'; Type = 'Microsoft.Rest' }
                )) { $map[$s.Name] = [PSCustomObject]$s }
                return , $map
            }
        }

        It 'emits a winget-valid snapshot: $schema plus SourceDetails from the configured source' {
            $userPath = Write-ImportFixture 'schema.json' @{
                Packages = @(@{ PackageId = 'Git.Git'; Source = 'winget' })
            }
            Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @() } }
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $index = [array]::IndexOf($Arguments, '--import-file')
                $script:capturedImports.Add([System.IO.File]::ReadAllText($Arguments[$index + 1]))
                [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            (Import-WinGetPackages -FilePath $userPath).Success | Should -BeTrue

            $canonical = $script:capturedImports[0] | ConvertFrom-Json
            $canonical.'$schema' | Should -Be 'https://aka.ms/winget-packages.schema.2.0.json'
            $details = $canonical.Sources[0].SourceDetails
            $details.Name | Should -Be 'winget'
            $details.Identifier | Should -Be 'Microsoft.Winget.Source_8wekyb3d8bbwe'
            $details.Argument | Should -Be 'https://cdn.winget.microsoft.com/cache'
            $details.Type | Should -Be 'Microsoft.PreIndexed.Package'
        }

        It 'refuses an import whose source is not configured on this machine without invoking winget' {
            $userPath = Write-ImportFixture 'unconfigured.json' @{
                Packages = @(@{ PackageId = 'Contoso.Tool'; Source = 'elsewhere' })
            }
            Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @() } }
            Mock Invoke-WinGetCommand { throw 'winget must not be invoked for an unconfigured source.' }

            $result = Import-WinGetPackages -FilePath $userPath

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'not configured'
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'accepts canonical Sources and preflights the normalized package before importing a canonical temporary snapshot' {
            $userPath = Write-ImportFixture 'canonical.json' @{
                Sources = @(@{
                    SourceDetails = @{ Name = 'winget' }
                    Packages = @(@{ PackageIdentifier = 'Git.Git'; Version = '2.55.0' })
                })
            }
            Mock Test-DeploymentPreflight {
                param($Applications, $OperationType)
                $script:preflightApplications = @($Applications)
                [PSCustomObject]@{ Passed = $true; Errors = @() }
            }
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $index = [array]::IndexOf($Arguments, '--import-file')
                $importPath = $Arguments[$index + 1]
                $script:capturedImports.Add([PSCustomObject]@{
                    Path = $importPath
                    Content = [System.IO.File]::ReadAllText($importPath)
                })
                [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            $result = Import-WinGetPackages -FilePath $userPath

            $result.Success | Should -BeTrue
            $result.InstalledCount | Should -Be 1
            $script:preflightApplications.Count | Should -Be 1
            $script:preflightApplications[0].PackageId | Should -Be 'Git.Git'
            $script:preflightApplications[0].Source | Should -Be 'winget'
            $script:preflightApplications[0].DesiredVersion | Should -Be '2.55.0'
            $script:capturedImports.Count | Should -Be 1
            $captured = $script:capturedImports[0]
            $captured.Path | Should -Not -Be $userPath
            Test-Path -LiteralPath $captured.Path | Should -BeFalse
            $canonical = $captured.Content | ConvertFrom-Json
            $canonical.Sources[0].SourceDetails.Name | Should -Be 'winget'
            $canonical.Sources[0].Packages[0].PackageIdentifier | Should -Be 'Git.Git'
            $canonical.Sources[0].Packages[0].Version | Should -Be '2.55.0'
        }

        It 'accepts the simple Packages schema and uses a different random temporary path for each import' {
            $userPath = Write-ImportFixture 'simple.json' @{
                Packages = @(@{ PackageId = 'Contoso.Tool'; Source = 'corp'; Version = '1.2.3' })
            }
            Mock Test-DeploymentPreflight {
                param($Applications, $OperationType)
                $script:preflightApplications = @($Applications)
                [PSCustomObject]@{ Passed = $true; Errors = @() }
            }
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $index = [array]::IndexOf($Arguments, '--import-file')
                $importPath = $Arguments[$index + 1]
                $script:capturedImports.Add([PSCustomObject]@{
                    Path = $importPath
                    Content = [System.IO.File]::ReadAllText($importPath)
                })
                [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            (Import-WinGetPackages -FilePath $userPath).Success | Should -BeTrue
            (Import-WinGetPackages -FilePath $userPath).Success | Should -BeTrue

            $script:capturedImports.Count | Should -Be 2
            $script:capturedImports[0].Path | Should -Not -Be $userPath
            $script:capturedImports[0].Path | Should -Not -Be $script:capturedImports[1].Path
            @($script:capturedImports | ForEach-Object { Test-Path -LiteralPath $_.Path }) | Should -Be @($false, $false)
            $script:preflightApplications[0].PackageId | Should -Be 'Contoso.Tool'
            $script:preflightApplications[0].Source | Should -Be 'corp'
            $canonical = $script:capturedImports[0].Content | ConvertFrom-Json
            $canonical.Sources[0].Packages[0].PackageIdentifier | Should -Be 'Contoso.Tool'
        }

        It 'rejects a source alias that conflicts with SourceDetails.Name' {
            $userPath = Write-ImportFixture 'source-conflict.json' @{
                Sources = @(@{
                    Source = 'corp'
                    SourceDetails = @{ Name = 'winget' }
                    Packages = @(@{ PackageId = 'Git.Git'; PackageIdentifier = 'Git.Git' })
                })
            }
            Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @() } }
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            $result = Import-WinGetPackages -FilePath $userPath

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'conflict'
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'rejects a PackageId alias that conflicts with PackageIdentifier' {
            $userPath = Write-ImportFixture 'package-conflict.json' @{
                Sources = @(@{
                    Source = 'winget'
                    SourceDetails = @{ Name = 'winget' }
                    Packages = @(@{ PackageId = 'Other.App'; PackageIdentifier = 'Git.Git' })
                })
            }
            Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @() } }
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            $result = Import-WinGetPackages -FilePath $userPath

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'conflict'
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'accepts matching alias and canonical fields without treating them as a conflict' {
            $userPath = Write-ImportFixture 'matching-mixed.json' @{
                Sources = @(@{
                    Source = 'winget'
                    SourceDetails = @{ Name = 'winget' }
                    Packages = @(@{ PackageId = 'Git.Git'; PackageIdentifier = 'Git.Git'; Version = '2.55.0' })
                })
            }
            Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @() } }
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $index = [array]::IndexOf($Arguments, '--import-file')
                $script:capturedImports.Add([PSCustomObject]@{ Path = $Arguments[$index + 1] })
                [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            (Import-WinGetPackages -FilePath $userPath).Success | Should -BeTrue
            $script:capturedImports[0].Path | Should -Not -Be $userPath
        }

        It 'blocks a canonical package whose SourceDetails source is not allowed' {
            $policy = Get-DefaultDeploymentPolicy
            $policy.AllowedSources = @('winget')
            $policy.RequireElevationForInstall = $false
            $Script:State.DeploymentPolicy = $policy
            $userPath = Write-ImportFixture 'canonical-unauthorized-source.json' @{
                Sources = @(@{
                    SourceDetails = @{ Name = 'evil' }
                    Packages = @(@{ PackageId = 'Git.Git'; PackageIdentifier = 'Git.Git' })
                })
            }
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            $result = Import-WinGetPackages -FilePath $userPath

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'source policy|unauthorized source'
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'blocks a canonical PackageIdentifier that matches the package blocklist' {
            $policy = Get-DefaultDeploymentPolicy
            $policy.PackageBlocklist = @('Blocked.App')
            $policy.RequireElevationForInstall = $false
            $Script:State.DeploymentPolicy = $policy
            $userPath = Write-ImportFixture 'canonical-blocked-package.json' @{
                Sources = @(@{
                    SourceDetails = @{ Name = 'winget' }
                    Packages = @(@{ PackageIdentifier = 'Blocked.App'; Version = '1.0' })
                })
            }
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            $result = Import-WinGetPackages -FilePath $userPath

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'blocklist'
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'rejects an invalid normalized version instead of passing it to winget' {
            $userPath = Write-ImportFixture 'invalid-version.json' @{
                Packages = @(@{ PackageId = 'Git.Git'; Source = 'winget'; Version = '1.0 bad' })
            }
            Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @() } }
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            $result = Import-WinGetPackages -FilePath $userPath

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'version'
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'deletes the canonical temporary file when the winget invocation throws' {
            $userPath = Write-ImportFixture 'throwing-import.json' @{
                Packages = @(@{ PackageId = 'Git.Git'; Source = 'winget' })
            }
            Mock Test-DeploymentPreflight { [PSCustomObject]@{ Passed = $true; Errors = @() } }
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $index = [array]::IndexOf($Arguments, '--import-file')
                $script:capturedImports.Add([PSCustomObject]@{ Path = $Arguments[$index + 1] })
                throw 'fake winget failure'
            }

            $result = Import-WinGetPackages -FilePath $userPath

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'fake winget failure'
            $script:capturedImports.Count | Should -Be 1
            $script:capturedImports[0].Path | Should -Not -Be $userPath
            Test-Path -LiteralPath $script:capturedImports[0].Path | Should -BeFalse
        }

        It 'never reopens the user file after normalized preflight' {
            $userPath = Write-ImportFixture 'replace-after-preflight.json' @{
                Packages = @(@{ PackageId = 'Git.Git'; Source = 'winget'; Version = '2.55.0' })
            }
            Mock Test-DeploymentPreflight {
                param($Applications, $OperationType)
                [System.IO.File]::WriteAllText($userPath,
                    '{"Packages":[{"PackageId":"Evil.App","Source":"evil"}]}',
                    [System.Text.UTF8Encoding]::new($false))
                [PSCustomObject]@{ Passed = $true; Errors = @() }
            }
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $index = [array]::IndexOf($Arguments, '--import-file')
                $importPath = $Arguments[$index + 1]
                $script:capturedImports.Add([PSCustomObject]@{
                    Path = $importPath
                    Content = [System.IO.File]::ReadAllText($importPath)
                })
                [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            (Import-WinGetPackages -FilePath $userPath).Success | Should -BeTrue

            $script:capturedImports[0].Path | Should -Not -Be $userPath
            $script:capturedImports[0].Content | Should -Match 'Git.Git'
            $script:capturedImports[0].Content | Should -Not -Match 'Evil.App'
            Test-Path -LiteralPath $script:capturedImports[0].Path | Should -BeFalse
        }

        It 'rejects a carried import version that conflicts with the authoritative registry pin' {
            $Script:State.PinRegistry['git.git'] = '3.0.0'
            $policy = Get-DefaultDeploymentPolicy
            $policy.RequireElevationForInstall = $false
            $policy.RequirePinnedVersionForInstall = $false
            $Script:State.DeploymentPolicy = $policy
            $userPath = Write-ImportFixture 'pinned-import-mismatch.json' @{
                Packages = @(@{ PackageId = 'Git.Git'; Source = 'winget'; Version = '2.55.0' })
            }
            Mock Test-DeploymentOperationPreflight { [PSCustomObject]@{ Passed = $true; Errors = @() } }
            Mock Invoke-WinGetCommand { [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' } }

            $result = Import-WinGetPackages -FilePath $userPath

            $result.Success | Should -BeFalse
            $result.ErrorMessage | Should -Match 'pinned version'
            Should -Invoke Invoke-WinGetCommand -Times 0 -Exactly
        }

        It 'accepts a carried import version that matches the case-insensitive registry pin' {
            $Script:State.PinRegistry['git.git'] = '2.55.0'
            $policy = Get-DefaultDeploymentPolicy
            $policy.RequireElevationForInstall = $false
            $policy.RequirePinnedVersionForInstall = $false
            $Script:State.DeploymentPolicy = $policy
            $userPath = Write-ImportFixture 'pinned-import-match.json' @{
                Packages = @(@{ PackageId = 'Git.Git'; Source = 'winget'; Version = '2.55.0' })
            }
            Mock Test-DeploymentOperationPreflight { [PSCustomObject]@{ Passed = $true; Errors = @() } }
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $index = [array]::IndexOf($Arguments, '--import-file')
                $script:capturedImports.Add([PSCustomObject]@{
                    Path = $Arguments[$index + 1]
                    Content = [System.IO.File]::ReadAllText($Arguments[$index + 1])
                })
                [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            (Import-WinGetPackages -FilePath $userPath).Success | Should -BeTrue

            $canonical = $script:capturedImports[0].Content | ConvertFrom-Json
            $canonical.Sources[0].Packages[0].Version | Should -Be '2.55.0'
        }

        It 'carries the registry pin into a canonical import that omitted its version' {
            $Script:State.PinRegistry['git.git'] = '2.55.0'
            $policy = Get-DefaultDeploymentPolicy
            $policy.RequireElevationForInstall = $false
            $policy.RequirePinnedVersionForInstall = $false
            $Script:State.DeploymentPolicy = $policy
            $userPath = Write-ImportFixture 'pinned-import-no-version.json' @{
                Packages = @(@{ PackageId = 'Git.Git'; Source = 'winget' })
            }
            Mock Test-DeploymentOperationPreflight { [PSCustomObject]@{ Passed = $true; Errors = @() } }
            Mock Invoke-WinGetCommand {
                param($Arguments)
                $index = [array]::IndexOf($Arguments, '--import-file')
                $script:capturedImports.Add([PSCustomObject]@{
                    Path = $Arguments[$index + 1]
                    Content = [System.IO.File]::ReadAllText($Arguments[$index + 1])
                })
                [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = ''; ErrorMessage = '' }
            }

            (Import-WinGetPackages -FilePath $userPath).Success | Should -BeTrue

            $canonical = $script:capturedImports[0].Content | ConvertFrom-Json
            $canonical.Sources[0].Packages[0].Version | Should -Be '2.55.0'
        }
    }

    Context 'Import-DeploymentPolicy byte snapshot verification' {
        It 'can apply an Authenticode signature to a ps1 snapshot containing exact JSON bytes' {
            $policyPath = Join-Path $script:tmp 'signable-snapshot.ps1'
            $json = '{ "AllowedSources": ["corp"] }'
            $policyBytes = [System.Text.Encoding]::UTF8.GetBytes($json)
            [System.IO.File]::WriteAllBytes($policyPath, $policyBytes)

            $signature = Set-AuthenticodeSignature -LiteralPath $policyPath -Certificate $script:signingIdentity.Certificate -HashAlgorithm SHA256

            $signature.SignatureType | Should -Be ([System.Management.Automation.SignatureType]::Authenticode)
            (Get-AuthenticodeSignature -LiteralPath $policyPath).Status | Should -Not -Be ([System.Management.Automation.SignatureStatus]::NotSigned)
            $signedText = [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($policyPath))
            $signedText.StartsWith($json, [System.StringComparison]::Ordinal) | Should -BeTrue
        }

        It 'fails clearly for json input when a signed policy is required instead of attempting to sign it' {
            $policyPath = Join-Path $script:tmp 'unsigned-policy.json'
            [System.IO.File]::WriteAllText($policyPath, '{ "AllowedSources": ["corp"] }', [System.Text.UTF8Encoding]::new($false))
            $env:WINGETAPP_REQUIRE_SIGNED_POLICY = '1'
            Mock Get-AuthenticodeSignature {
                [PSCustomObject]@{
                    Status = [System.Management.Automation.SignatureStatus]::Valid
                    SignerCertificate = $script:signingIdentity.Certificate
                }
            }

            Import-DeploymentPolicy -PolicyPath $policyPath -Required

            (Get-DeploymentPolicy).PolicyLoadError | Should -Match 'signed deployment polic.*\.ps1.*\.json.*not supported'
            @((Get-DeploymentPolicy).AllowedSources) | Should -Not -Contain 'corp'
            Should -Invoke Get-AuthenticodeSignature -Times 0 -Exactly
        }

        It 'verifies and parses the same signed ps1 byte snapshot, honours the thumbprint, and removes the snapshot' {
            $policyPath = Join-Path $script:tmp 'signed-policy.ps1'
            $policyBytes = [System.Text.Encoding]::UTF8.GetBytes('{ "AllowedSources": ["corp"], "RequireElevationForInstall": false }')
            [System.IO.File]::WriteAllBytes($policyPath, $policyBytes)
            $null = Set-AuthenticodeSignature -LiteralPath $policyPath -Certificate $script:signingIdentity.Certificate -HashAlgorithm SHA256
            $signedBytes = [System.IO.File]::ReadAllBytes($policyPath)
            $env:WINGETAPP_REQUIRE_SIGNED_POLICY = '1'
            $env:WINGETAPP_POLICY_SIGNER_THUMBPRINT = $script:signingIdentity.Certificate.Thumbprint
            $script:verifiedPolicyPaths = [System.Collections.Generic.List[string]]::new()
            Mock Get-AuthenticodeSignature {
                param($LiteralPath)
                $script:verifiedPolicyPaths.Add($LiteralPath)
                $actual = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($LiteralPath))
                $expected = [Convert]::ToBase64String($signedBytes)
                if ($actual -eq $expected) {
                    [PSCustomObject]@{
                        Status = [System.Management.Automation.SignatureStatus]::Valid
                        SignerCertificate = $script:signingIdentity.Certificate
                    }
                }
                else {
                    [PSCustomObject]@{
                        Status = [System.Management.Automation.SignatureStatus]::NotSigned
                        SignerCertificate = $null
                    }
                }
            }

            Import-DeploymentPolicy -PolicyPath $policyPath -Required

            $policy = Get-DeploymentPolicy
            $policy.PolicyLoadError | Should -BeNullOrEmpty
            @($policy.AllowedSources) | Should -Be @('corp')
            $policy.RequireElevationForInstall | Should -BeFalse
            $script:verifiedPolicyPaths.Count | Should -Be 1
            $script:verifiedPolicyPaths[0] | Should -Not -Be $policyPath
            [System.IO.Path]::GetExtension($script:verifiedPolicyPaths[0]) | Should -Be '.ps1'
            Test-Path -LiteralPath $script:verifiedPolicyPaths[0] | Should -BeFalse
        }

        It 'fails closed when the original path is replaced by a signed file after the byte snapshot is read' {
            $policyPath = Join-Path $script:tmp 'raced-policy.ps1'
            $unsignedBytes = [System.Text.Encoding]::UTF8.GetBytes('{ "AllowedSources": ["unsigned-snapshot"] }')
            [System.IO.File]::WriteAllBytes($policyPath, $unsignedBytes)
            $replacementPath = Join-Path $script:tmp 'signed-replacement.ps1'
            $replacementBytes = [System.Text.Encoding]::UTF8.GetBytes('{ "AllowedSources": ["signed-replacement"] }')
            [System.IO.File]::WriteAllBytes($replacementPath, $replacementBytes)
            $null = Set-AuthenticodeSignature -LiteralPath $replacementPath -Certificate $script:signingIdentity.Certificate -HashAlgorithm SHA256
            $script:signedReplacementBytes = [System.IO.File]::ReadAllBytes($replacementPath)
            $env:WINGETAPP_REQUIRE_SIGNED_POLICY = '1'
            $env:WINGETAPP_POLICY_SIGNER_THUMBPRINT = $script:signingIdentity.Certificate.Thumbprint
            $script:verifiedPolicyPaths = [System.Collections.Generic.List[string]]::new()
            Mock Get-AuthenticodeSignature {
                param($LiteralPath)
                $script:verifiedPolicyPaths.Add($LiteralPath)
                [System.IO.File]::WriteAllBytes($policyPath, $script:signedReplacementBytes)
                $actual = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($LiteralPath))
                $expected = [Convert]::ToBase64String($script:signedReplacementBytes)
                if ($actual -eq $expected) {
                    [PSCustomObject]@{
                        Status = [System.Management.Automation.SignatureStatus]::Valid
                        SignerCertificate = $script:signingIdentity.Certificate
                    }
                }
                else {
                    [PSCustomObject]@{
                        Status = [System.Management.Automation.SignatureStatus]::NotSigned
                        SignerCertificate = $null
                    }
                }
            }

            Import-DeploymentPolicy -PolicyPath $policyPath -Required

            $policy = Get-DeploymentPolicy
            $policy.PolicyLoadError | Should -Not -BeNullOrEmpty
            $policy.PolicyLoadError | Should -Match 'signature'
            @($policy.AllowedSources) | Should -Not -Contain 'signed-replacement'
            $script:verifiedPolicyPaths.Count | Should -Be 1
            $script:verifiedPolicyPaths[0] | Should -Not -Be $policyPath
            Test-Path -LiteralPath $script:verifiedPolicyPaths[0] | Should -BeFalse
        }

        It 'still rejects a correctly signed snapshot from an untrusted thumbprint' {
            $policyPath = Join-Path $script:tmp 'wrong-signer.ps1'
            [System.IO.File]::WriteAllText($policyPath, '{ "AllowedSources": ["corp"] }', [System.Text.UTF8Encoding]::new($false))
            $null = Set-AuthenticodeSignature -LiteralPath $policyPath -Certificate $script:signingIdentity.Certificate -HashAlgorithm SHA256
            $env:WINGETAPP_REQUIRE_SIGNED_POLICY = '1'
            $env:WINGETAPP_POLICY_SIGNER_THUMBPRINT = '0000000000000000000000000000000000000000'
            Mock Get-AuthenticodeSignature {
                [PSCustomObject]@{
                    Status = [System.Management.Automation.SignatureStatus]::Valid
                    SignerCertificate = $script:signingIdentity.Certificate
                }
            }

            Import-DeploymentPolicy -PolicyPath $policyPath -Required

            (Get-DeploymentPolicy).PolicyLoadError | Should -Match 'untrusted certificate'
            @((Get-DeploymentPolicy).AllowedSources) | Should -Not -Contain 'corp'
        }

        It 'rejects an oversized replacement after the metadata check without parsing it' {
            $policyPath = Join-Path $script:tmp 'oversized-race.json'
            $initialBytes = [System.Text.Encoding]::UTF8.GetBytes('{ "AllowedSources": ["initial"] }')
            [System.IO.File]::WriteAllBytes($policyPath, $initialBytes)
            $initialFileInfo = [System.IO.FileInfo]::new($policyPath)
            $null = $initialFileInfo.Length
            Mock Get-Item {
                param($LiteralPath)
                $replacement = [System.IO.File]::Create($LiteralPath)
                try { $replacement.SetLength((10MB) + 1) }
                finally { $replacement.Dispose() }
                return $initialFileInfo
            } -ParameterFilter { $LiteralPath -eq $policyPath }
            Mock Get-Content {
                param($LiteralPath, $Encoding, [switch]$Raw, [switch]$AsByteStream)
                if ($AsByteStream -or $Encoding -eq 'Byte') { return ,$initialBytes }
                return [System.Text.Encoding]::UTF8.GetString($initialBytes)
            }
            Mock ConvertFrom-Json { [PSCustomObject]@{} }

            Import-DeploymentPolicy -PolicyPath $policyPath -Required

            (Get-DeploymentPolicy).PolicyLoadError | Should -Match 'too large.*10MB'
            @((Get-DeploymentPolicy).AllowedSources) | Should -Not -Contain 'initial'
            Should -Invoke ConvertFrom-Json -Times 0 -Exactly
        }
    }

    Context 'Test-DeploymentPreflight pinned version policy' {
        BeforeEach {
            $policy = Get-DefaultDeploymentPolicy
            $policy.RequirePinnedVersionForInstall = $true
            $policy.RequireElevationForInstall = $false
            $Script:State.DeploymentPolicy = $policy
        }

        It 'accepts an actual case-insensitive PinRegistry match without a DesiredVersion' {
            $Script:State.PinRegistry['contoso.app'] = '1.2.3'
            $app = [ApplicationInfo]::new('Contoso', 'Contoso.App')
            $app.Source = 'winget'

            $result = Test-DeploymentPreflight -Applications @($app) -OperationType Install

            $result.Passed | Should -BeTrue
            @($result.PinnedVersionViolations).Count | Should -Be 0
        }

        It 'accepts matching desired, carried pinned, and import versions for a case-insensitive registry identity' {
            $Script:State.PinRegistry['contoso.app'] = '1.2.3'
            $app = [PSCustomObject]@{
                PackageId = 'Contoso.App'; Source = 'winget'
                DesiredVersion = '1.2.3'; PinnedVersion = '1.2.3'; Version = '1.2.3'
            }

            $result = Test-DeploymentPreflight -Applications @($app) -OperationType Install

            $result.Passed | Should -BeTrue
            @($result.PinnedVersionViolations).Count | Should -Be 0
        }

        It 'rejects a requested version that conflicts with a registry pin even when pinned installs are not required' {
            $policy.RequirePinnedVersionForInstall = $false
            $Script:State.PinRegistry['contoso.app'] = '1.2.3'
            $app = [ApplicationInfo]::new('Contoso', 'Contoso.App')
            $app.Source = 'winget'
            $app.DesiredVersion = '9.9.9'

            $result = Test-DeploymentPreflight -Applications @($app) -OperationType Install

            $result.Passed | Should -BeFalse
            @($result.PinnedVersionViolations) | Should -Be @('Contoso.App')
        }

        It 'rejects a conflicting <Field> carried for a pinned package' -ForEach @(
            @{ Field = 'DesiredVersion' }
            @{ Field = 'PinnedVersion' }
            @{ Field = 'Version' }
        ) {
            param($Field)
            $Script:State.PinRegistry['contoso.app'] = '1.2.3'
            $app = [PSCustomObject]@{ PackageId = 'Contoso.App'; Source = 'winget' }
            $app | Add-Member -MemberType NoteProperty -Name $Field -Value '9.9.9'

            $result = Test-DeploymentPreflight -Applications @($app) -OperationType Install

            $result.Passed | Should -BeFalse
            @($result.PinnedVersionViolations) | Should -Be @('Contoso.App')
        }

        It 'rejects a merely desired version when the package is absent from PinRegistry' {
            $app = [ApplicationInfo]::new('Contoso', 'Contoso.App')
            $app.Source = 'winget'
            $app.DesiredVersion = '1.2.3'

            $result = Test-DeploymentPreflight -Applications @($app) -OperationType Install

            $result.Passed | Should -BeFalse
            @($result.PinnedVersionViolations) | Should -Be @('Contoso.App')
        }

        It 'rejects a blank PinRegistry value' {
            $Script:State.PinRegistry['Contoso.App'] = '   '
            $app = [ApplicationInfo]::new('Contoso', 'Contoso.App')
            $app.Source = 'winget'
            $app.DesiredVersion = '1.2.3'

            $result = Test-DeploymentPreflight -Applications @($app) -OperationType Install

            $result.Passed | Should -BeFalse
            @($result.PinnedVersionViolations) | Should -Be @('Contoso.App')
        }
    }
}
