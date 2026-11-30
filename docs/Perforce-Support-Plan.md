# Git and Perforce project support

Status: implementation complete on feat/perforce-support for version 1.5.0; automated validation complete, awaiting user acceptance. Git hook equivalents remain excluded. Tests use disposable loopback p4d servers, never the live game workspace/server. Real Unreal, browser/GUI and team acceptance remain manual gates.

## Outcome

Install and use UEToolSuite in Git-backed and Perforce-backed Unreal projects, retaining the existing Git workflows. Shared Unreal, workspace, docs, AI, art, and multiplayer features should work in either project. Source-control-specific behavior should use the selected provider's actual capabilities.

The suite's own source repository and release publishing can remain Git/GitHub-backed. A Perforce target project must never acquire a `.git` directory merely to use the suite.

## Initial inventory (before implementation)

- `UEToolSuite.Core.psm1`, `UEToolSuite.AI.psm1`, `UEToolSuite.Docs.psm1`, `UEToolSuite.Aliases.psm1`, and `Scripts/Unreal/ProjectContext.ps1` contain Git-root discovery paths. The generated global launcher in `Install-UEToolSuite.ps1` also discovers projects through Git.
- `UEToolSuite.Init.psm1` configures Git/LFS, hooks, aliases, and ignored-file untracking; these need provider selection before execution.
- `UEToolSuite.Unreal.psm1` reads Git revision differences, tracked-file membership, and in-progress Git operation state. Manual build behavior and Git hook behavior must be separated explicitly.
- `ue-tool-suite.manifest.json` installs `.githooks`, `Scripts/git-hooks`, `.gitignore`, and `.gitattributes` as common assets today.
- `UEToolSuite.Update.psm1` uses Git to discover/download suite releases. That is a distribution dependency, distinct from target project source control.
- GUI progress strings describe Git setup. Documentation and readiness summaries also need provider-aware wording.
- Docs and settings promise optimistic concurrency, conflict detection, and recoverable multi-file mutations. Perforce checkout must preserve those contracts.

This is an initial inventory, not an exhaustive call-site audit. Phase 0 finishes the inventory before production changes.

## Feature decisions

| Existing functionality | Perforce treatment |
|---|---|
| Project/Engine/target discovery; build choices and saved selections | Keep; discover project independently of provider and server availability |
| Regeneration, generated-file cleanup, compilation | Keep; protect depot-tracked files from cleanup and prepare tracked outputs before writes |
| VS Code workspace settings, Team overlays, provenance ledger | Keep; tracked Team files participate in checkout; private overlays/ledgers remain local |
| Docs site, bridge, page editing, structure editing, site settings | Keep; all affected tracked files must be prepared before mutation |
| AI startup prompts and ArtSource helpers | Keep; remove Git-only discovery and review context exclusions; track authored content, exclude generated/private content |
| Multiplayer launch, stop, logs, summary | Keep; retain process ownership checks and private session state |
| Init, readiness, shell aliases, global CLI/bootstrap | Keep; split shared setup from provider setup |
| Installer/update ownership, backups, candidates, ledgers | Keep; provider-specific payload selection and precise pending-file handling |
| Git LFS and `.gitattributes` filters/merge drivers | Git-only; validate/report Perforce file types and exclusive checkout where appropriate |
| Git hook activation and merge/checkout revision triggers | Git-only; no Perforce equivalent of checkout/merge hooks or their sync/build automation |
| Git binary ours/theirs/continue/abort/restart and approval ledgers | Git-only; do not translate these commands to Perforce resolve/revert |
| Ignored tracked-file removal from Git index | Git-only; Perforce reports tracked generated files for deliberate cleanup |
| Git branch/PR standards | Git-only content; provide Perforce changelist/shelve/resolve workflow guidance |
| Suite GitHub release publishing | Keep maintainer workflow unchanged |

Initial Perforce scope: existing classic and stream clients, Windows + PowerShell 7, existing user authentication. Server creation, depot/stream administration, typemap modification, general submit/merge UI, and Git-to-Perforce project migration are outside this change.

## Architecture and contracts

### Project identity and provider selection

Introduce one shared project-context resolver and focused provider modules. Keep `-RepoRoot` compatibility; internally distinguish project root, Git root, Perforce client root, and mapped depot paths. A client may contain multiple Unreal projects, so its root is never automatically the project root.

Resolve explicit project/root selection first, then installed project markers and nearby `.uproject` candidates. Preserve existing Git-root behavior where unambiguous. Detect provider separately using local evidence and bounded Perforce validation. Support an explicit provider override and portable project selection; keep machine identity and credentials out of tracked settings. Both-provider evidence, multiple projects, unmapped paths, or inconsistent configuration require actionable diagnostics rather than guessing. Offline shared commands should still resolve an installed project.

Proposed provider operations: inspect context/capabilities, classify tracked paths, preview/prepare a mutation, and report resulting source-control state. Do not abstract Git SHA and Perforce changelist as interchangeable revision tokens. Git hook flags remain backward compatible.

### Perforce writes

Use the installed `p4` CLI with structured output, bounded execution, explicit working directory, literal argument handling, and sanitized diagnostics. Respect existing configuration; never persist passwords or automatically establish TLS trust.

For installer updates, settings capture, docs edits/moves/deletes, and generated tracked outputs:

1. Compute the full affected-file plan and validate existing content hashes/ownership.
2. Classify files as tracked, untracked, opened, deleted, unmapped, excluded, or unavailable. Check permissions, locks, and unresolved work.
3. Preview exact provider actions and select an explicit eligible pending changelist or create a dedicated operation changelist under the agreed policy.
4. Prepare only required tracked edits; integrate add/delete/move actions with the filesystem transaction according to tested Perforce semantics.
5. Revalidate concurrency before writing and apply existing conflict/rollback rules.
6. Report exact changed paths and provider actions. New authored files must have a defined add workflow; runtime state must never be added.

Preserve existing opened files and changelist membership. Never clear read-only bits as a checkout substitute, reconcile the whole workspace, submit, force-sync, or revert unrelated work. On failure, restore operation-owned bytes and undo only provably operation-owned provider changes. If rollback cannot complete, retain a precise recovery journal and report partial state. Idempotent retry must not duplicate actions. Offline writes to depot-controlled files fail before filesystem changes; read-only shared commands remain available.

Perforce preparation is an internal step of an authorized save/install, not a confirmation dialog on every save. Explicit provider operations and changelist selection must be predictable in noninteractive mode.

### Ignore and file-type policy

Generate a provider-specific managed `.p4ignore` block from a reviewed semantic policy; do not mechanically copy Git patterns. Preserve existing project patterns and respect the effective `P4IGNORE` configuration. Test effective ignores with the CLI. Keep authored Docs, website sources, portable Team settings, project bootstrap marker, and required payload files addable. Exclude dependencies, generated site/build data, caches, private settings, runtime descriptors, logs, sessions, ledgers, backups, and update reports.

Report `.uasset`/`.umap` file types and exclusive checkout readiness. Explain recommended configuration without silently modifying server typemaps or existing depot file types. Decide how tracked generated workspaces are handled without losing current settings behavior.

### Explicit workflows; no hook port

Perforce support excludes the Git hook functionality, including syncing from main when checking out branches, checkout/merge-triggered builds or regeneration, and automatic post-sync settings reconciliation. Existing Git hooks remain supported for Git projects.

Users sync or switch streams through their existing Perforce tools, then explicitly invoke shared commands such as `ue build` and `ue settings sync` when needed. Do not add `ue p4 sync`, post-sync change baselines, P4V hook substitutes, server triggers, or background watchers as part of this change. Shared build and settings behavior must work without Git revision metadata or hook state.

### Distribution

Initially Git may remain a documented dependency for downloading suite releases from GitHub, even in a Perforce project. This must be clearly distinguished from initializing/configuring Git in that project. Archive-based release acquisition can be a separate follow-up if a fully Git-free installation is required. Preserve pinned project versions, managed ownership, update reports, and bootstrap behavior.

## Execution sequence

Each phase is a bounded implementation/review unit. Write focused regressions before production edits where practical; keep all current Git acceptance cases.

| Phase | Deliverable | Exit gate |
|---|---|---|
| 0: inventory and decisions | Complete command/write-site/provider-assumption inventory, test fixture design, finalized command and configuration contracts | Every public feature classified; unresolved policies below resolved or explicitly deferred |
| 1: shared discovery | Common context/capability resolver integrated into CLI, aliases, project shims, AI/docs/Unreal paths | Commands resolve Git and P4 projects from nested directories; no Git creation/config writes in P4; offline read-only cases pass |
| 2: install/init | Provider selection in manifest handling, installer/GUI/bootstrap, ignore policy and provider readiness | Clean install and upgrade pass in disposable P4 client with tracked read-only files; pending work preserved; Git suites pass |
| 3: tracked mutations | Shared provider preparation wired into installer, settings, docs content/structure/site settings, ArtSource and generated outputs | Real P4 add/edit/delete/move and injected rollback cases pass; browser/API/disk cases verified; no whole-client reconcile |
| 4: operator workflows and release | Provider-aware help/docs/readiness, explicit build/settings workflow guidance, packaging and acceptance record | Fresh teammate client bootstraps; Git behavior retained; remaining limits documented |

Phase 2 may use a minimal preparation subset of phase 3 for safe installer writes. Do not advertise Perforce install support before that subset passes real read-only-file integration tests. Do not ship docs editing as supported until the complete phase 3 transaction gate passes.

## Validation plan

Use mocked CLI output for deterministic edge cases and an isolated local `p4d` with two disposable clients for actual behavior. Do not use the user's live game workspace or production server as a test fixture. Choose and document the supported p4/p4d version floor during phase 0; no new runtime dependency beyond p4 is proposed.

Required cases:

- Git repository/worktree, P4 classic/stream client, nested/multiple projects, spaces/Unicode and case handling, alternate roots, excluded mappings, mixed Git/P4 evidence, missing CLI, offline server, expired authentication.
- Read-only and allwrite clients; file already opened in the same/different changelist; exclusive lock in a second client; unresolved files; special characters in filenames; legitimate unmapped local output versus invalid tracked destination.
- Clean install, rerun, upgrade, pinned-version bootstrap, customized managed files, obsolete files, failed checkout, interrupted update, exact ignore behavior and private-state exclusion.
- Docs save/no-op/stale hash, new files/images, page/section moves, reference rewrites, deletes, site configuration, settings capture and regeneration. Inject failure after filesystem and provider steps and verify both states.
- After an external Perforce sync or stream switch, explicit build/regeneration and settings sync work without Git metadata. Init installs no Git hooks or Perforce hook substitutes; shared commands do not sync project revisions or integrate main automatically.
- A second developer syncs submitted suite assets and initializes without copying another machine's identities, private state, or credentials.

Existing targeted gates as applicable: `installer`, `upgrade-compatibility`, `packaging-contracts`, `workspace-settings`, `ue-sync-regeneration`, `hooks`, alias/init suites, update-command suites, and `docs-tools`, using `Tests/Run-UEToolSuiteTests.ps1 -Name <suite> -FailFast` where registered. Add focused provider/discovery/transaction suites to the runner. Run website typecheck/build and browser integration when authoring behavior changes; compilation alone does not validate P4 writes.

Record exact commands, versions, counts, failures, and unvalidated manual behavior per phase.

## Implementation record: shared project discovery

Reproduced the failure with `Tests/Run-UEToolSuiteTests.ps1 -Name project-discovery -FailFast` before production edits: a nested non-Git Unreal directory failed with "Command must be run from inside a git repository or passed -RepoRoot."

Added a standalone local resolver and routed Core, AI, docs fallback, Unreal context, generated aliases, and the stable launcher through it. Added its runtime manifest entry and packaging contract. The source CLI now disables positional binding so a bare `help` or `build` command is not consumed as `RepoRoot`.

Discovery uses explicit root, then the nearest `.uproject`/installed marker/Git boundary. Explicit relative roots resolve against the current PowerShell location, with a regression reproduced before that fix. Discovery is independent of provider authentication and executables. Multiple project files fail clearly; explicit selection remains available. The installed-runtime regression exercises project-pinned dispatch with the active global descriptor unavailable and lazy alias loading in a fresh process.

## Implemented phases 0–4

- Shared offline project discovery covers nested projects, aliases, installed/pinned launchers, Git worktrees and ambiguous roots.
- Provider selection is explicit or inferred from portable configuration and local evidence. Only provider/schema are portable; P4 identity, tickets and trust remain local. Existing classic/stream clients require P4 2025.1 or newer.
- Provider transactions preflight complete read sets, mappings, locks and unresolved work. They perform exact add/edit/delete/move actions, verify resulting metadata, retain existing changelist membership, and journal byte/pending-state recovery. No submit, sync, workspace-wide reconcile, automatic login/trust or server changes occur.
- Installer/GUI/init select provider assets, merge `.p4ignore`, skip Git setup in P4, stage authored changes, preserve smart-update ownership and install a matching versioned user runtime. Git still supplies release acquisition.
- Docs CLI/API content, structure, themes and site settings stage whole operations before checkout. Existing MDX, optimistic hash, routing/link and conflict contracts remain active. Runtime invalidation follows the real commit.
- Settings capture/adoption and explicit Unreal generation retain original workspace identity across staging. User profiles join the transaction through a restricted private external namespace. Generated new workspaces stay local; tracked outputs are checked out. Tracked generated build/cache directories stop cleanup rather than being silently removed.
- AI excludes private/generated state. ArtSource and multiplayer retain shared discovery and local output behavior. `ue p4 status`, `doctor`, and `changelist` provide readiness and pending-list selection; Git conflict helpers/hooks remain Git-only.
- Packaging includes provider/discovery modules and a managed Perforce guide. Release preflight explicitly requires opt-in `perforce*` integration suites. Version 1.5.0 separates this implementation from older Git-only runtime pins; it has not been published.

Final policies: new changes use one dedicated pending numbered changelist per operation unless the user selects an eligible one with `ue p4 changelist <number>`. Already opened files keep their list. No configuration wizard or Perforce administration is included. Case-only renames require an intermediate name. Git-free release downloads remain a separate follow-up.

### Regression findings resolved

Real fixture tests reproduced read-only writes, incorrect JSON mode for P4 form/ignore commands, warning-only checkout failures, special-character adds, pending-add deletion/rename behavior, reference-planning writes outside staging, and stage path/provenance leakage. Guards and focused tests now cover those boundaries. Workspace equality now ignores JSON object property order while preserving array ordering and distinct values; the first-run provenance guard remains enabled. Staging restores the caller's location before cleanup. Even no-op stages validate the complete read set; a concurrent edit remains untouched and produces a conflict.

### Automated validation record

Run commands from repository root with PowerShell 7. Named suites use `pwsh -NoLogo -NoProfile -File Tests/Run-UEToolSuiteTests.ps1 -Name <name> -FailFast`. Multiple names must be passed as an actual PowerShell array via `& ./Tests/Run-UEToolSuiteTests.ps1 -Name @('name1','name2')`, not a comma string to `pwsh -File`.

| Command / named suite | Final result |
|---|---|
| `-Name perforce` | Passed, 401.2 seconds: exact actions/rollback, installed HTTP authoring, upgrade/customization and second user/client bootstrap |
| `-Name perforce-providers` | Passed, 17.8 seconds: classic/stream/alternate/allwrite clients, effective ignores, no-op read-set conflict, pending-state race, mappings, locks/unresolved, auth/offline/timeout |
| `-Name perforce-workspace` | Passed, 27.1 seconds: semantic workspace equality, generation/reference outputs, path translation, Team/User provenance and root/nested-plugin output protection |
| `-Name project-discovery` | Passed; isolated runtime, nested/offline roots, aliases and worktree cases |
| `-Name workspace-settings` | Passed, 52 assertions |
| `-Name ue-sync-regeneration` | Passed, 75 assertions |
| `-Name installer` | Passed, 230 assertions |
| `-Name update-commands` | Passed, 9 assertions |
| `-Name hooks` | Passed |
| `-Name init-repo-tool-readiness` | Passed, 60 assertions |
| `-Name upgrade-compatibility` | Passed, 70 assertions |
| `-Name shell-aliases` | Passed, 43 assertions |
| `$env:UE_TOOLS_ENABLE_BACKGROUND_DOCS_TESTS='1'; & ./Tests/Run-UEToolSuiteTests.ps1 -Name docs-tools -FailFast` | Passed, 691 assertions, no skips; includes background runtime startup/reuse/shutdown/occupied-port cases |
| `-Name ai-startup-prompt` | Passed |
| `-Name new-artsource-path` | Passed |
| `-Name multiplayer-launcher` | Passed |
| `-Name packaging-contracts` | Passed, 608 assertions |
| `npm run build` in `payload/website` | Passed after correcting an unescaped table pipe in the new Init option documentation |
| `npm run typecheck` in `payload/website` | Existing configuration failure: TS5103 for `ignoreDeprecations: "6.0"` with the pinned TypeScript 5 compiler |
| `npm run typecheck -- --ignoreDeprecations 5.0` | Passed; no dependency/configuration change made |
| `dotnet build src/UEToolSuiteInstaller.Gui/UEToolSuiteInstaller.Gui.csproj --no-restore --output $env:TEMP/uetools-perforce-gui-build` | Passed, zero warnings/errors |
| PowerShell AST parse of all changed/new scripts; `git diff --check` | Passed |

The supported production floor is P4 2025.1; fixtures used the locally installed P4 2026.1 CLI and a disposable P4D 2025.1 server. No live game/server or publication was used.

### User acceptance checklist

Use the matching development installer for unpublished 1.5.0; do not request that version from GitHub until it is released. Start with a disposable project/client or a backed-up test branch/stream. Keep existing pending work and review the exact new pending actions in P4V.

1. In the selected client, verify `p4 info` and `p4 login -s`. Install with `pwsh -NoProfile -File Install-UEToolSuite.ps1 -TargetRepoRoot C:\Projects\MyGame -SourceControlProvider Perforce -RunInit -InitNonInteractive -SkipUnrealSync`. GUI: select Perforce and verify Git/LFS options are disabled appropriately.
2. From a nested project directory run `ue p4 status`, `ue p4 doctor`, `ue build choices`, and `ue settings status`. Check effective ignores and asset types; fix local P4IGNORE configuration deliberately if required.
3. Run `ue build -NoBuild -NonInteractive`, inspect regenerated workspace paths and Team/User settings, then run the real Editor build and open the project in Unreal/VS Code. Confirm custom engine/plugin generation paths work in this project. No stream/sync/build hooks should be installed.
4. Run `ue docs start --background`, open the displayed `http://localhost:<port>` URL, save a tracked page, create/move/delete a test page/section, and change a theme. Verify routes, links, browser reload, P4 actions and no-op saves. Trigger an external file edit before saving and verify conflict preserves the browser draft and external bytes.
5. Sync/switch externally, invoke regeneration/settings explicitly, and verify the suite never syncs, submits or integrates main itself. Inspect changelist membership, especially files opened before using the suite.
6. Submit only the intended authored suite assets after review. On a second developer's client/user, sync and install the matching runtime, then initialize using that developer's own authentication. No local ledgers, profiles, tickets, identities or recovery files should transfer.

Real engine compilation/generation, graphical acceptance and remote/team connectivity cannot be established by the synthetic project/local-server fixtures. These are the remaining user test gates; no live project changes were made for automated validation.

## Reference semantics

- [Perforce p4 edit](https://help.perforce.com/helix-core/server-apps/cmdref/current/Content/CmdRef/p4_edit.html): tracked-file preparation and pending changelists.
- [Perforce p4 reconcile](https://help.perforce.com/helix-core/server-apps/cmdref/current/Content/CmdRef/p4_reconcile.html): scoped reconciliation, preview, and ignore handling.
- [Perforce p4 status](https://help.perforce.com/helix-core/server-apps/cmdref/current/Content/CmdRef/p4_status.html): preview of offline changes.

Detailed command flags and rollback ordering must be verified against the selected supported CLI/server versions during implementation.
