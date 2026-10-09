# Contributing

## Architecture you must know first

Modules under `modules/` are **not** PowerShell modules (`.psm1`). They are plain
`.ps1` fragments **dot-sourced** into the entry script's single shared scope, in the
exact order listed in `$requiredModules` in `winget-gui-manager.ps1`. Consequences:

- Every function sees `$Script:State`, `$UIMode`, and the entry-script parameters
  directly. Load order matters (`Core/Types.ps1` first, then State, Observability,
  Utilities, Infra, App, Console, Bootstrap; UI modules only in GUI mode).
- If you add a module file, register it in `$requiredModules` (and in
  `UI/Components.ps1` for UI component files).
- Top-level code in a module runs at dot-source time — keep module files
  function-definitions-only apart from deliberate initialization.
- Functions dot-sourced **inside** a function body, `ForEach-Object` block, or a
  runspace `SessionStateFunctionEntry` do **not** escape that scope — dot-source at
  the caller's scope (e.g. a plain `foreach` in a Pester `BeforeAll`).

## Target runtime: Windows PowerShell 5.1

The GUI targets .NET Framework WPF assemblies. **Verify every change under
`powershell.exe` (5.1), not only `pwsh`.** Avoid pwsh-7-only syntax (ternary, `??`,
`?.`, pipeline chain operators) and .NET-Core-only APIs. Known traps that 5.1 does
**not** support: `New-Item -LiteralPath`, `Process.Kill($true)`. WPF `DispatcherTimer`
and event-handler scriptblocks do not capture enclosing locals at fire time — carry
state on `.Tag` (see the timer/dialog handlers in `UI/Handlers.ps1`).

## Conventions

- Logging through `Write-LogMessage -Level Info|Success|Warning|Error` (there is no
  `Debug` level and no other parameters -- `Write-Debug` is for diagnostics; a test
  checks every call); error handling through `Invoke-ErrorPolicy`. No `Write-Host` in
  modules except the logger itself and console-mode user messages.
- PowerShell class methods ignore default parameter values: write overloads instead
  (a test fails on any `[void]Method([int]$x = 5)`).
- Do not combine `Set-Content -Encoding UTF8` with output that other tools parse: it
  writes a BOM on Windows PowerShell 5.1. Use `Write-Utf8NoBomFile`.
- Approved PowerShell verbs, `[CmdletBinding()]`, comment-based help, and `#region N`
  section markers that continue a numbering scheme across files.
- Design tokens live in the static `AppConfiguration` class (`Core/Types.ps1`).
  `Typography.*` values must stay plain ints (consumers cast them).
- All winget CLI calls go through `Invoke-WinGetCommand` / `Invoke-WinGetQuery` — never
  shell out to `winget` directly.

## Before you push

```powershell
.\scripts\Invoke-Tests.ps1         # Pester 5+ guard; add/extend a test for every fix
.\scripts\validate-repo.ps1        # structure, syntax parse, ASCII check, analyzer, Pester
```

**Module integrity:** if `manifest.json` exists at the repo root, editing any file
under `modules/` requires rerunning `.\scripts\Generate-HashManifest.ps1` or the app
refuses to start. Regenerate it as the final step of a change set.
