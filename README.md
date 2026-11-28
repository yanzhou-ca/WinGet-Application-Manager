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
# Run the test suite (needs Pester 5+; Windows ships 3.4, which cannot run these tests).
#   Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -Force -SkipPublisherCheck
.\scripts\Invoke-Tests.ps1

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
files). See [CONTRIBUTING.md](CONTRIBUTING.md) for details.

## Environment variables

| Variable | Effect |
| --- | --- |
| `WINGETAPP_DEPLOYMENT_POLICY` | Path to a deployment policy JSON file, loaded at start-up. If it is set but the file is missing or invalid, deployment preflight fails closed. |
| `WINGETAPP_REQUIRE_SIGNED_POLICY=1` | Requires the deployment policy to carry a valid Authenticode signature. Signed policies use a `.ps1` container: the JSON policy followed by the signature block (it is parsed, never executed). |
| `WINGETAPP_POLICY_SIGNER_THUMBPRINT` | With a signed policy, also requires the signing certificate to have this thumbprint. |
| `WINGETAPP_TIMEOUT_<KEY>` | Overrides a winget timeout in seconds, e.g. `WINGETAPP_TIMEOUT_WINGETINSTALL=3600` (keys: `WINGETVERSION`, `WINGETCAPABILITY`, `WINGETLIST`, `WINGETSEARCH`, `WINGETINSTALL`, `WINGETIMPORT`, `WINGETDOWNLOAD`, `WINGETCONFIGURE`). |
| `WINGETAPP_TELEMETRY_OPTOUT=1` | Disables the local observability event log. |
| `WINGETAPP_REQUIRE_INTEGRITY=1` | Refuses to start unless `manifest.json` verifies every module. |
| `WINGETAPP_SEARCH_MAX_RESULTS` | Caps the number of search results (default 500, maximum 2000). |
| `WINGETAPP_PACKAGE_CACHE_ROOT` | Location of the offline installer cache. |

## License

[MIT](LICENSE). The copyright holder line is a placeholder — set it to the project
owner before distributing.
