# Changelog

All notable changes to WinGet Application Manager are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [1.0.1] - 2026-11-30

Resolves both console known issues from 1.0.0.

### Changed

- **`-ConsoleResume` works after a partial apply.** The plan ID now identifies the request (operation,
  ring and the selector values: package IDs, search term, JSON list, updates-only) instead of the live
  package state, which every successful install changes. Reusing a recorded success is decided per
  package: each checkpoint entry stores a fingerprint of that package's state and pin taken just
  before it ran, and a package is skipped on resume only while its live state still matches. Any
  external change (newer update, new pin, changed desired version or source, uninstall) makes it run
  again if it is still eligible, and an entry without a fingerprint is never trusted. Fingerprints
  use a runtime-independent encoding, so a resume works across Windows PowerShell and PowerShell 7.
  Checkpoints written by 1.0.0 cannot be resumed; rerun the apply without `-ConsoleResume`.
- **A console apply with nothing to do succeeds** (exit code 0), for example `-ConsoleUpdatesOnly`
  when everything is current. The apply report has a new `NothingToDo` flag so automation can tell a
  no-op from applied work. Unresolved package IDs and failed searches still fail the apply.

### Security

- Parallel console apply (`-ConsoleParallelism` above 1) resolves winget through the same trusted
  resolver as every other call, instead of taking the first `winget.exe` on `PATH`.

## [1.0.0] - 2026-11-27

First tagged release. It contains the QA-audit fixes from October 2026, a broad security and
reliability hardening pass, and the fixes found while reviewing that pass before release.

### Security

- **Deployment policy.** Signed policies are verified against one bounded byte snapshot (10 MiB cap),
  so the file cannot change between the signature check and parsing. Signed policies use a `.ps1`
  container (JSON followed by the Authenticode block); it is parsed, never executed. New
  `AllowPackageImport` and `AllowConfigurationOperations` switches gate import and configure
  operations. The pin registry is authoritative in preflight: a requested version that conflicts with
  a pin is rejected.
- **WinGet arguments.** Every user-supplied value (package ID, version, source, header, setting name)
  is validated before it becomes an argument: no leading dash, no control or bidi characters. Installs
  always name their source explicitly (`--source winget` when unknown).
- **Package import.** Import files are read once, validated strictly (schema, alias/canonical
  conflicts, source and version format), checked against the deployment policy, and handed to winget
  as a normalized temporary snapshot. The user's file is never reopened.
- **Trusted winget.** Elevated sessions only run a signed winget from the per-user App Execution Alias
  or the App Installer package, never an arbitrary `winget.exe` found on `PATH`. Exported deployment
  scripts (PowerShell and batch) embed the same resolver instead of searching `PATH`.
- **Module integrity.** Manifest entries are validated (relative path, hash format, size), reparse
  points are refused, and module files missing from the manifest are reported. With
  `WINGETAPP_REQUIRE_INTEGRITY=1`, any gap is fatal.
- **Installer cache.** Paths are validated through opened handles so junctions cannot redirect writes
  or deletes. The cache index is protected by a DPAPI integrity sidecar, serialized across processes,
  and quarantined and rebuilt from verified installers when tampered with. Removal deletes through
  the validated handle.
- **Secret redaction.** Logs and observability events redact cookies, authorization headers, client
  secrets, API keys, and sensitive keys inside structured data.
- **Reports.** CSV cells that start with `=`, `+`, `-` or `@` are neutralized, Markdown output is
  escaped, and reports are written atomically.
- **Files on disk.** Settings, state, list, and checkpoint files use bounded reads, atomic writes with
  random temporary names, verified backups, and hard-link-safe replacement. The state file is
  shape-validated on load; an unreadable state file is preserved instead of overwritten.
- **Console mode.** Resume checkpoints fail closed (schema, plan identity, timestamps, result shape).
  Applies that share a checkpoint are serialized with a named mutex, ring percentages are validated,
  and plan errors block the apply.

### Reliability

- Circuit breaker is thread-safe and admits half-open probes by ticket, so only the probe that was
  admitted can close or reopen it. Fire-and-forget calls are refused while half-open, and
  incomplete output capture counts as a failure.
- WinGet output is captured with a bounded wait and drain; a timeout or incomplete capture is never
  reported as success. Process trees are stopped with the System32 `taskkill`.
- Text and observability logs are size-bounded, with rotation and retention.
- GUI: package import, the Upgrade All update check, every Tools window action, repair, and the cache
  dialog now run in background jobs instead of freezing the window. Only one bulk operation can run at
  a time, closing the window stops it, and stale refresh or search results are discarded.
- A failed update check keeps the last known update flags instead of reporting "no updates", and a
  failed search is distinguished from a search with no results.
- Table parsing handles headers that contain East Asian wide characters.
- Settings saves merge with concurrent writers under a lock. Changing settings refreshes the
  database in the background.
- Restored untitled lists keep their numbering. The resource monitor only closes the app instance it
  started and also recognizes Windows PowerShell hosts.
- `Invoke-Tests.ps1` and `validate-repo.ps1` fail on an empty suite. Script Analyzer errors and
  security rules are blocking, and the hash manifest generator refuses reparse points.

### Fixed (release review)

These defects were introduced by the hardening pass and were caught before release. Each has a
regression test in `tests/unit/ReviewFixes.Tests.ps1` or the suite noted.

- **Package import was broken.** winget rejected every generated import file ("JSON file is not
  valid") because it lacked `$schema` and the `SourceDetails` fields winget requires. The snapshot now
  carries both, with source details taken from the sources configured on the machine. An import that
  needs a source that is not configured is refused with a clear message.
- **Uninstall of apps without a source failed.** Uninstalls always added `--source winget`, so apps
  winget lists without a source (plain Add/Remove Programs and MSIX entries) could no longer be
  removed.
- **Elevated sessions on Windows PowerShell 5.1 could not find winget.** The App Execution Alias
  cannot be opened for an Authenticode check, and 5.1 cannot list `Program Files\WindowsApps`. The
  alias is now trusted when the registered App Installer package's `winget.exe` is validly signed
  (cached per session).
- **Background jobs ignored the deployment policy.** GUI import and Tools window jobs ran with the
  built-in default policy and an empty pin registry. They now reload the configured policy and
  receive the pins.
- **Tools window actions gave no feedback.** Source, pin, admin-setting, configuration, repair, and
  cache-clear actions showed neither result nor error. Results are shown by default, and failures are
  always shown and logged.
- **Overwriting an existing report always failed** on both runtimes. A reporting test that passed only
  because of this bug now tests a real serialization failure.
- **Settings.** A category with a single keyword could not be saved, and older settings files that
  contained one loaded as defaults. A deleted custom category came back on the next save, and a
  deleted built-in category could not be re-created.
- **Window close.** An error while asking to save modified lists could crash the app.
- **State store.** Optional fields stored as `null` made the whole state file unreadable, and on
  PowerShell 7 a deployment history entry could be saved twice.
- Smaller fixes: state labels are refreshed when previous update flags are kept, the observability
  sanitizer is depth-bounded and keeps value types, and integrity-check messages report the right
  manifest entry.

### Upgrade notes

- A signed deployment policy must be a `.ps1` container (see `WINGETAPP_REQUIRE_SIGNED_POLICY` in the
  README). Unsigned JSON policies are unchanged.
- An existing installer-cache index without an integrity sidecar is rebuilt from disk on first use;
  installers that do not match their recorded hash are left out.

### Known issues

- `-ConsoleResume` refuses to resume after a partially successful apply. The plan ID now includes
  live package state, and installing a package changes that state.
- A console apply with nothing eligible reports failure (exit code 1), for example
  `-ConsoleUpdatesOnly` when everything is already up to date. Scheduled update runs will see this
  as a failed run.
- Start-up is about 0.5 s slower on Windows PowerShell 5.1 because the installer-cache interop type
  is compiled when the app loads.

[1.0.1]: https://github.com/yanzhou-ca/WinGet-Application-Manager/releases/tag/v1.0.1
[1.0.0]: https://github.com/yanzhou-ca/WinGet-Application-Manager/releases/tag/v1.0.0
