# Test Catalog

## Perforce integration

Run `pwsh -NoLogo -NoProfile -File Tests/Run-UEToolSuiteTests.ps1 -Name 'perforce*' -FailFast` with `p4` available and `UE_TOOLS_TEST_P4D` pointing to a local test `p4d.exe`. This selects `perforce`, `perforce-providers`, `perforce-workspace`, and `perforce-ignore-syntax`. The last suite needs only the local P4 matcher and does not connect to a server. The fixture also recognizes `%TEMP%\uetools-perforce-test-tools\p4d.exe`. Use an official Perforce server executable; do not point the suite at a production server.

The suite starts its own Unicode server on a loopback port and creates disposable clients, local configuration and user-state directories. It restores process environment and terminates only its own fixture processes. Submission is used only to prepare fixture baselines; production suite operations never submit. This suite is opt-in for ordinary development because it needs p4d, and is an explicit release gate.

## Suite inventory

`Tests/ToolSuiteManifest.ps1` is the authoritative inventory and currently exposes 21 named suites. The table highlights their entrypoints and constraints; consult the manifest for selection defaults.

| Suite id | File | Category | Installed fixture required | Exclusive | Default | Behavior covered |
|---|---|---|---|---|---|---|
| `project-discovery` | `Tests/Test-ProjectDiscovery.ps1` | runtime | no | no | yes | non-Git roots, worktrees, installed launchers, aliases and offline discovery |
| `perforce` | `Tests/Test-Perforce.ps1` | source-control | no | no | no | real transactions, HTTP authoring, install/upgrade and teammate bootstrap |
| `perforce-providers` | `Tests/Test-PerforceProviders.ps1` | source-control | no | no | no | clients, mapping, ignores, pending-state concurrency, auth and offline failures |
| `perforce-workspace` | `Tests/Test-PerforceWorkspace.ps1` | source-control | no | no | no | generation, settings provenance/adoption and tracked-output protection |
| `perforce-ignore-syntax` | `Tests/Test-PerforceIgnoreSyntax.ps1` | source-control | no | no | no | every payload ignore rule, root/nested witnesses, directory scope, comments and negation |
| `workspace-settings` | `Tests/Test-WorkspaceSettings.ps1` | unreal | no | no | yes | layered settings, provenance, conflicts and adoption |
| `update-commands` | `Tests/Test-UpdateCommands.ps1` | update | no | no | yes | release lookup and project update contracts |
| `multiplayer-launcher` | `Tests/Test-MultiplayerLauncher.ps1` | multiplayer | no | no | yes | launch selection, process ownership, logs and summaries |
| `installer` | `Tests/Test-Install-UEToolSuite.ps1` | installer | no | no | yes | fresh install, update, backups, docs migration, website adoption, theme/logo, legacy cleanup |
| `upgrade-compatibility` | `Tests/Test-UpgradeCompatibility.ps1` | upgrade | no | no | yes | stable entrypoints and alias behavior across updates |
| `packaging-contracts` | `Tests/Test-PackagingContracts.ps1` | packaging | no | no | yes | GUI packaging and committed payload contract |
| `standards-advisory` | `Tests/Test-Standards-Advisory.ps1` | standards | no | no | yes | advisory static analysis checks |
| `hooks` | `Scripts/git-hooks/Test-Hooks.ps1` | hooks | yes | no | yes | git hook plumbing |
| `shell-aliases` | `payload/Scripts/Tests/Test-UESyncShellAliases.ps1` | shell | yes | no | yes | alias registration/bootstrap behavior |
| `docs-tools` | `payload/Scripts/Tests/Test-DocsTools.ps1` | docs | yes | no | yes | docs CLI, API, lifecycle, bridge, build, visibility, domains |
| `ai-startup-prompt` | `payload/Scripts/Tests/Test-AIStartupPrompt.ps1` | ai | yes | no | yes | prompt generation |
| `ue-sync-regeneration` | `payload/Scripts/Tests/Test-UnrealSync-Regeneration.ps1` | unreal | yes | no | yes | project-file regen/build fallback rules |
| `init-repo-tool-readiness` | `payload/Scripts/Tests/Test-InitRepoToolReadiness.ps1` | init | yes | no | yes | init optional-tool readiness and docs migration integration |
| `new-artsource-path` | `payload/Scripts/Tests/Test-New-ArtSourcePath.ps1` | art | yes | no | yes | ArtSource path handling |
| `ue-sync-automated` | `payload/Scripts/Tests/Test-UnrealSync.ps1` | unreal | yes | yes | no | hook trigger classification and automation behavior |
| `binary-guard-fixes` | `payload/Scripts/Tests/Test-BinaryGuard-Fixes.ps1` | binary-guard | yes | yes | no | guarded binary conflict helpers |

## Case inventory by file

| File | Named cases | Example coverage |
|---|---:|---|
| `Tests/Test-Install-UEToolSuite.ps1` | 19 | install/update, docs migration, runtime stop, managed website refresh, theme/logo, preserve existing site |
| `payload/Scripts/Tests/Test-DocsTools.ps1` | 32 | help, theme list/apply, API routes, cross-domain move, domain-root reorder, migrate-sections, start/stop/status, docs check |
| `payload/Scripts/Tests/Test-InitRepoToolReadiness.ps1` | 9 | optional tool setup, docs npm drift recovery, skip flags, docs migration failure surfacing |
| `payload/Scripts/Tests/Test-UnrealSync.ps1` | 12 | hook context, rebase skip logic, DryRun, tty/noninteractive behavior |
| `payload/Scripts/Tests/Test-UnrealSync-Regeneration.ps1` | 11 | UVS success/fallback, engine-root failure, VS Code workspace preservation, build-vs-regen triggers |
| `payload/Scripts/Tests/Test-UESyncShellAliases.ps1` | 4 | alias registration, bootstrap markers, lazy loading, active repo resolution |
| `payload/Scripts/Tests/Test-AIStartupPrompt.ps1` | 3 | default prompt, task/private context, freshness reporting |
| Other named-case files in the current search | 7 | remaining explicit `Case` steps reported by `rg` | 

## Docs-tools case map

`payload/Scripts/Tests/Test-DocsTools.ps1` is the highest-value integration suite for the docs system.

| Case range | Main topic |
|---|---|
| `1` to `1g` | CLI help, theme list/apply, API endpoint smoke coverage |
| `1h` to `1ii` | cross-domain moves, legacy normalization, long-distance same-parent reorder |
| `1j` | legacy section migration and doctor |
| `2` to `2e` | section creation and reorder |
| `3` to `3f` | page creation and visibility |
| `4` | VS Code bridge install |
| `5` to `5e` | foreground/background lifecycle, status, stop, API port conflict |
| `6` to `6b` | passthrough website scripts and raw Docusaurus args |
| `7` | TOC queueing via bridge |
| `8` to `10` | docs check, slug validation, TOC marker validation |

## Coverage matrix

| Feature | Primary automated coverage | Gaps |
|---|---|---|
| installer copy/update | `Test-Install-UEToolSuite.ps1` | live user repo acceptance still environment-dependent |
| docs CLI | `Test-DocsTools.ps1` | browser-rendered authoring UI still relies on integration/manual verification |
| docs API routes | `Test-DocsTools.ps1` | full hostile-input negative coverage was not proven in this pass |
| runtime lifecycle | `Test-DocsTools.ps1` Case `5*` | live multi-process desktop/debugger scenarios remain partially environment-specific |
| runtime discovery frontend | source-backed docs + integration behavior | no separate dedicated frontend unit test file was identified in this checkout |
| packaging contracts | `Test-PackagingContracts.ps1` | served-bundle parity still requires installed-site inspection |
| UnrealSync | `Test-UnrealSync.ps1`, `Test-UnrealSync-Regeneration.ps1` | real engine/toolchain integration still depends on environment |

## Known test-system limitations

- Several suites rely on scratch installed fixtures rather than narrow unit seams.
- Exclusive suites are intentionally excluded from default runs.
- Background docs lifecycle coverage can depend on environment toggles and available process startup behavior.
