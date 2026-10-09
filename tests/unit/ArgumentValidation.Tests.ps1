Describe 'Package id and argument validation' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }

    Context 'Test-ValidWinGetPackage' {
        It 'accepts real winget ids, including ids that contain a plus sign' -ForEach @(
            @{ Id = 'Git.Git' }
            @{ Id = '7zip.7zip' }
            @{ Id = 'Notepad++.Notepad++' }
            @{ Id = 'Microsoft.VCRedist.2015+.x64' }
            @{ Id = 'Microsoft.VCRedist.2015+.x86' }
            @{ Id = '9NBLGGH4NNS1' }
        ) {
            Test-ValidWinGetPackage -PackageId $Id | Should -BeTrue
        }

        It 'still rejects injection attempts and malformed ids' -ForEach @(
            @{ Id = 'Git.Git & del' }
            @{ Id = '-rf' }
            @{ Id = 'a b' }
            @{ Id = 'x' }
            @{ Id = 'ARP\Machine\X64\Foo' }
            @{ Id = 'Foo;Bar' }
            @{ Id = 'Foo|Bar' }
        ) {
            Test-ValidWinGetPackage -PackageId $Id | Should -BeFalse
        }
    }

    Context 'Test-ArgumentSafety' {
        It 'accepts legitimate search terms and paths that contain punctuation' -ForEach @(
            @{ Arg = 'Visual Studio (2022)' }
            @{ Arg = 'AT&T' }
            @{ Arg = "O'Reilly" }
            @{ Arg = 'C:\Program Files (x86)\Vendor\App' }
            @{ Arg = 'Notepad++' }
            @{ Arg = 'node.js' }
        ) {
            { Test-ArgumentSafety -Arguments @($Arg) } | Should -Not -Throw
        }

        It 'accepts --switch=value forms' {
            { Test-ArgumentSafety -Arguments @('--source=winget') } | Should -Not -Throw
            { Test-ArgumentSafety -Arguments @('--location=C:\Program Files (x86)\Vendor\App') } | Should -Not -Throw
        }

        It 'still rejects genuinely dangerous input' -ForEach @(
            @{ Arg = 'a;b' }
            @{ Arg = 'a|b' }
            @{ Arg = 'a<b' }
            @{ Arg = 'a>b' }
            @{ Arg = 'a{b}' }
            @{ Arg = 'a`b' }
            @{ Arg = '..\secret' }
            @{ Arg = "line1`nline2" }
            @{ Arg = '--source=a;b' }
            @{ Arg = '--bad;switch' }
        ) {
            { Test-ArgumentSafety -Arguments @($Arg) } | Should -Throw
        }
    }

    Context 'Test-TransientWinGetFailure' {
        It 'does not treat file-not-found style errors or version numbers as transient' {
            Test-TransientWinGetFailure -ExitCode 5 -ErrorMessage 'Windows error 0x80070002 file not found' | Should -BeFalse
            Test-TransientWinGetFailure -ExitCode 5 -ErrorMessage 'No installer for version 6.0.503' | Should -BeFalse
            Test-TransientWinGetFailure -ExitCode 5 -ErrorMessage 'Windows error 3010' | Should -BeFalse
        }

        It 'still treats real network and service failures as transient' {
            Test-TransientWinGetFailure -ExitCode 5 -ErrorMessage 'The operation timed out' | Should -BeTrue
            Test-TransientWinGetFailure -ExitCode 5 -ErrorMessage 'HTTP status 503 Service Unavailable' | Should -BeTrue
            Test-TransientWinGetFailure -ExitCode 5 -ErrorMessage 'Windows error 1460' | Should -BeTrue
            Test-TransientWinGetFailure -ExitCode 5 -ErrorMessage 'rate limit exceeded' | Should -BeTrue
        }
    }
}
