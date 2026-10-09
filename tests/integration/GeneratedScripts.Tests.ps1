Describe 'Exported deployment scripts' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','App/Security.ps1','Infra/Persistence.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }

        $script:root = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-gen-' + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:root)
        $script:fakeDir = Join-Path $script:root 'fake'
        $null = New-FakeWingetExe -Directory $script:fakeDir

        # One app per interesting winget result. Exit codes: winget returnCodes.md.
        $script:codes = 'Alpha.One=0;Beta.Two=-1978335135;Gamma.Three=-1978335207;Delta.Four=1;Eps.Five=-1978335189;Notepad++.Notepad++=0'
        $script:apps = @(
            [ApplicationInfo]::new('Alpha', 'Alpha.One')            # success
            [ApplicationInfo]::new('Beta', 'Beta.Two')              # already installed          -> skipped
            [ApplicationInfo]::new('Gamma', 'Gamma.Three')          # command requires admin     -> FAILED
            [ApplicationInfo]::new('Delta', 'Delta.Four')           # generic failure            -> FAILED
            [ApplicationInfo]::new('Epsilon', 'Eps.Five')           # no applicable update       -> skipped
            [ApplicationInfo]::new('Notepad++', 'Notepad++.Notepad++')  # plus sign in the id      -> success
        )

        $script:savedPath = $env:PATH
        $script:savedCodes = $env:FAKE_WINGET_CODES
        $env:PATH = "$($script:fakeDir);$($env:PATH)"
        $env:FAKE_WINGET_CODES = $script:codes

        function script:Invoke-GeneratedFile {
            param([string]$FilePath, [string]$Executable, [string[]]$ArgumentList)
            $outFile = "$FilePath.out.txt"; $errFile = "$FilePath.err.txt"
            $p = Start-Process -FilePath $Executable -ArgumentList $ArgumentList -Wait -PassThru -NoNewWindow `
                -RedirectStandardOutput $outFile -RedirectStandardError $errFile
            return [PSCustomObject]@{
                ExitCode = $p.ExitCode
                Output   = (Get-Content -LiteralPath $outFile -Raw -ErrorAction SilentlyContinue)
                Error    = (Get-Content -LiteralPath $errFile -Raw -ErrorAction SilentlyContinue)
            }
        }
    }
    AfterAll {
        $env:PATH = $script:savedPath
        if ($null -eq $script:savedCodes) { Remove-Item Env:\FAKE_WINGET_CODES -ErrorAction SilentlyContinue } else { $env:FAKE_WINGET_CODES = $script:savedCodes }
        if ($script:root -and (Test-Path -LiteralPath $script:root)) { [System.IO.Directory]::Delete($script:root, $true) }
    }

    Context 'package ids with a plus sign (Notepad++.Notepad++)' {
        It 'are accepted by every exporter' {
            $plus = @([ApplicationInfo]::new('Notepad++', 'Notepad++.Notepad++'))
            { New-DeploymentScriptContent -Applications $plus -ListName 'x' } | Should -Not -Throw
            { New-DeploymentBatchContent -Applications $plus -ListName 'x' } | Should -Not -Throw
            { New-SimpleCommandsContent -Applications $plus -Format 'PowerShell' } | Should -Not -Throw
            { New-SimpleCommandsContent -Applications $plus -Format 'Batch' } | Should -Not -Throw
        }

        It 'still reject ids that could break out of the generated script' -ForEach @(
            @{ Id = 'Git.Git & del' }
            @{ Id = 'Git.Git;calc' }
            @{ Id = 'Git.Git"x' }
        ) {
            $bad = @([ApplicationInfo]::new('Bad', $Id))
            { New-DeploymentScriptContent -Applications $bad -ListName 'x' } | Should -Throw
            { New-DeploymentBatchContent -Applications $bad -ListName 'x' } | Should -Throw
            { New-SimpleCommandsContent -Applications $bad -Format 'PowerShell' } | Should -Throw
        }
    }

    Context 'simple batch commands' {
        It 'runs every command even when one fails (no && chaining) and keeps each command on its own line' {
            $two = @([ApplicationInfo]::new('Git', 'Git.Git'), [ApplicationInfo]::new('7-Zip', '7zip.7zip'))
            $content = New-SimpleCommandsContent -Applications $two -Format 'Batch'
            $content | Should -Not -Match '&&'
            @($content -split "`r?`n" | Where-Object { $_ -match '^winget install' }).Count | Should -Be 2
        }
    }

    Context 'the generated PowerShell deployment script, executed against a fake winget' -ForEach @(
        @{ Name = 'Windows PowerShell 5.1'; Exe = 'powershell.exe' }
        @{ Name = 'PowerShell 7';           Exe = 'pwsh.exe' }
    ) {
        It 'installs, skips and fails each app according to the real winget exit codes on <Name>' {
            if (-not (Get-Command $Exe -CommandType Application -ErrorAction SilentlyContinue)) {
                Set-ItResult -Skipped -Because "$Exe is not installed"
                return
            }
            $file = Join-Path $script:root ("deploy-" + [guid]::NewGuid().ToString('N') + ".ps1")
            Set-Content -LiteralPath $file -Value (New-DeploymentScriptContent -Applications $script:apps -ListName 'Fake List') -Encoding UTF8

            $run = Invoke-GeneratedFile -FilePath $file -Executable $Exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NonInteractive', '-File', $file)

            $run.Output | Should -Match 'Success:\s+2\b'
            $run.Output | Should -Match 'Skipped:\s+2\b'
            $run.Output | Should -Match 'Failed:\s+2\b'
            # The counts alone cannot tell a correct mapping from two swapped ones, so check WHICH apps failed:
            # "requires administrator" and a generic error fail; "already installed" / "no applicable update" do not.
            $run.Output | Should -Match 'Failed applications:'
            $failedSection = ($run.Output -split 'Failed applications:')[1]
            $failedSection | Should -Match 'Gamma'
            $failedSection | Should -Match 'Delta'
            $failedSection | Should -Not -Match 'Beta'
            $failedSection | Should -Not -Match 'Epsilon'
            $run.ExitCode | Should -Be 1
        }
    }

    Context 'the generated batch deployment file, executed against a fake winget' {
        It 'installs, skips and fails each app according to the real winget exit codes' {
            $file = Join-Path $script:root ("deploy-" + [guid]::NewGuid().ToString('N') + ".bat")
            Write-TextFileNoBom -Path $file -Content (New-DeploymentBatchContent -Applications $script:apps -ListName 'Fake List')

            $run = Invoke-GeneratedFile -FilePath $file -Executable 'cmd.exe' -ArgumentList @('/c', "`"$file`"")

            $run.Output | Should -Match 'Success: 2\s+Skipped: 2\s+Failed: 2'
            # Same reasoning as the PowerShell script: assert which packages ended up in the failed list.
            $run.Output | Should -Match 'Failed: Gamma\.Three Delta\.Four'
            $run.ExitCode | Should -Be 1
        }
    }
}
