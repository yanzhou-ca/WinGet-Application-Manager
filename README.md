# WinGet Application Manager

![Main GUI](screenshots/main.png)

A WinGet package-management application written entirely in PowerShell. A single
entry script, `winget-gui-manager.ps1`, runs either a **WPF GUI** (default) or a
non-interactive **console mode** for deployment automation (plan/apply, reports,
SBOM, sources, pins, DSC v3, configuration).

## Screenshots

| Main GUI | Export |
| :---: | :---: |
| ![Main GUI](screenshots/main.png) | ![Export](screenshots/export.png) |

## Requirements

- **Windows PowerShell 5.1** (the primary target runtime) or PowerShell 7+.
- The [WinGet](https://learn.microsoft.com/windows/package-manager/winget/) CLI on `PATH`.
- .NET Framework 4.5+ (WPF assemblies) for GUI mode.

## Running

```powershell
# Launch the GUI (default)
.\winget-gui-manager.ps1

# Console mode: plan an install (non-interactive)
.\winget-gui-manager.ps1 -UIMode Console -ConsoleAction Plan -ConsoleOperation Install -ConsolePackageIds 'Git.Git'

# Console mode: inventory + available-update summary
.\winget-gui-manager.ps1 -UIMode Console -ConsoleAction Summary

# Load all functions into the current session WITHOUT launching (interactive testing)
. .\winget-gui-manager.ps1
```

Console actions include `Summary`, `Plan`, `Apply`, `Report`, `ExportScript`,
`Sbom`, `Hash`, `Validate`, `DscV3`, `Source`, `Pin`, `Settings`, and `Configure`.
Run `. .\winget-gui-manager.ps1` and read the printed help for the full parameter list.

## Development

```powershell
# Run the test suite
Invoke-Pester -Path tests

# Full validation: structure, syntax parse of every .ps1, PSScriptAnalyzer, Pester
.\scripts\validate-repo.ps1

# Read-only smoke test against the real winget CLI (never installs/uninstalls)
.\scripts\smoke-winget-tools.ps1

# Regenerate the module integrity manifest after editing any file under modules/
.\scripts\Generate-HashManifest.ps1
```

Verify changes under **Windows PowerShell 5.1** (`powershell.exe`), not only `pwsh`,
since 5.1 is the target runtime. See [CONTRIBUTING.md](CONTRIBUTING.md) for the
architecture and the conventions the codebase follows.

## Architecture (short version)

Modules under `modules/` are plain `.ps1` fragments dot-sourced into the entry
script's single shared scope, in the fixed order listed in `$requiredModules`.
State is a thread-safe `ApplicationState` singleton (`$Script:State`). All winget
CLI calls funnel through one pipeline (Utilities → Parser → Services) with argument
validation, retry, and a circuit breaker. The WPF GUI is built in code (no XAML
files). See [CLAUDE.md](CLAUDE.md) and [CONTRIBUTING.md](CONTRIBUTING.md) for details.

## License

[MIT](LICENSE). The copyright holder line is a placeholder — set it to the project
owner before distributing.
