Describe 'Get-ConsoleCheckpointState resume (I2)' {
    BeforeAll {
        . "$PSScriptRoot/../TestHelpers.ps1"
        foreach ($m in @('Core/Types.ps1','Core/State.ps1','Observability/Observability.ps1','Core/Utilities.ps1','Console/Mode.ps1')) {
            . (Join-Path (Get-AppModuleRoot) $m)
        }
    }
    BeforeEach { $script:cp = Join-Path ([System.IO.Path]::GetTempPath()) ("wgam-cp-" + [guid]::NewGuid().ToString('N') + ".json") }
    AfterEach  { Remove-Item -LiteralPath $script:cp -Force -ErrorAction SilentlyContinue }

    It 'falls back to a fresh checkpoint (no throw) when the plan fingerprint changed' {
        @{ SchemaVersion='1.1'; OperationType='Install'; PlanId='OLDPLAN'; UpdatedAtUtc=([datetime]::UtcNow).ToString('o'); Results=@(@{ PackageId='A'; Success=$true }) } |
            ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:cp -Encoding UTF8

        # No longer throws on a fingerprint change (that is the fix); a throw would fail the test here.
        $state = Get-ConsoleCheckpointState -CheckpointPath $script:cp -OperationType 'Install' -PlanId 'NEWPLAN'
        @($state.Results).Count | Should -Be 0
        $state.PlanId | Should -Be 'NEWPLAN'
    }

    It 'throws when the checkpoint cannot be written' {
        $missingParent = Join-Path ([System.IO.Path]::GetTempPath()) ('wgam-cp-missing-' + [guid]::NewGuid().ToString('N'))
        $checkpointPath = Join-Path $missingParent 'checkpoint.json'
        try {
            $state = New-ConsoleCheckpointState -OperationType 'Install' -PlanId 'P'
            { Save-ConsoleCheckpointState -CheckpointState $state -CheckpointPath $checkpointPath } | Should -Throw
        }
        finally { Remove-Item -LiteralPath $missingParent -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'loads prior results when the plan matches' {
        @{ SchemaVersion='1.1'; OperationType='Install'; PlanId='SAME'; UpdatedAtUtc=([datetime]::UtcNow).ToString('o'); Results=@(@{ PackageId='A'; Success=$true }) } |
            ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:cp -Encoding UTF8

        $state = Get-ConsoleCheckpointState -CheckpointPath $script:cp -OperationType 'Install' -PlanId 'SAME'
        @($state.Results).Count | Should -Be 1
    }
}
