---
title: "CLI: Perforce"
sidebar_position: 11
slug: /cli/perforce
---

# Perforce projects

UEToolSuite supports existing Perforce classic and stream workspaces on Windows with PowerShell 7 and a 2025.1 or newer P4 CLI/server. The suite manages project tooling and authored files; use Perforce/P4V for syncing, switching streams, shelving, resolving and submitting.

## Install and initialize

First select and authenticate your existing client locally. Keep connection settings in your existing P4 configuration; never commit passwords, tickets, trust files or another developer's client identity. The suite respects that configuration and does not run `p4 login`, accept TLS fingerprints, create clients, or change server typemaps.

```powershell
p4 info
p4 login -s

# Run from the installer checkout/package. Substitute your project directory.
pwsh -NoProfile -File Install-UEToolSuite.ps1 `
  -TargetRepoRoot C:\Projects\MyGame `
  -SourceControlProvider Perforce -RunInit -InitNonInteractive `
  -SkipUnrealSync
```

The GUI provides the same Auto/Git/Perforce choice. Auto uses portable project configuration and local repository/configuration evidence. Ambiguous Git and Perforce evidence requires an explicit choice. The project directory can be nested beneath the client root; a workspace containing several projects does not make its client root the selected project.

The tracked `.ue-tools/source-control.json` contains only:

```json
{"schemaVersion": 1, "provider": "Perforce"}
```

Perforce initialization configures shared tooling and checks the selected client. It skips Git initialization, LFS, Git configuration, GitHub defaults, Git conflict aliases and hook installation. Optional shell aliases, docs tooling, ArtSource and the explicitly requested initial build remain available.

Git is still a dependency for downloading suite releases from GitHub. Using Git to acquire the suite does not initialize a Git repository in the Perforce project. A teammate must install the same released suite version declared by `.ue-tools/global-cli.json`; unpublished development versions require the matching development installer.

## Everyday commands

```powershell
ue p4 status
ue p4 doctor
ue build choices
ue build -NoBuild -NonInteractive
ue settings status
ue settings sync
ue docs start --background
ue ai prompt -Task "Investigate project startup"
```

Build selection, settings, docs, AI, ArtSource, and multiplayer commands share local project discovery. Shared read-only commands such as help, build choices and settings status use local data without a live Perforce connection. Perforce status/doctor and writes to Perforce-controlled project files require a usable client and authentication.

After syncing or switching streams in Perforce/P4V, invoke `ue build` or `ue settings sync` explicitly. There is no `ue p4 sync`, hook replacement, automatic main integration, post-sync watcher, or automatic submit. `ue git` conflict helpers remain Git-only.

## Pending changelists

Newly opened authored files use a new numbered changelist for each operation by default. Files already opened in this client keep their existing changelist. To collect subsequent new changes into one pending changelist:

```powershell
ue p4 changelist 123
ue p4 changelist new # Restore the per-operation default.
```

The selected numbered changelist must be pending and owned by the current user/client. Selection is private in `.ue-tools/local/source-control.json`. Inspect the results in P4V and submit deliberately. Do not submit the suite's local ledgers, runtime descriptors, logs or backup directories.

## Checkout-safe writes

Installer updates, docs CLI/API authoring, settings capture/adoption and project-file regeneration use the shared provider layer. Multi-file docs and installer operations are planned in a disposable tree, then checked against the original read set before applying. Only changed files are prepared. Existing content hashes, ownership conflicts, unsupported MDX validation and rollback rules remain active.

Tracked files are opened for edit/delete or moved with Perforce history. Newly authored files are opened for add. Deleting a file that is still pending add cancels that add. New generated workspaces/solutions and compiler response data stay local; existing tracked workspaces can still be updated through checkout. Provider warnings are checked against the resulting pending actions rather than treated as successful checkout.

Unresolved files, exclusive checkout/locks in another client, unmapped authored destinations, stale hashes and incompatible pending actions stop the operation. Case-only renames on Windows require an explicit intermediate name. Names containing the Perforce `...` wildcard are rejected. Perforce workspace paths must remain within the selected project; the private User settings profile is the sole supported external settings-write location.

Unreal regeneration stages project descriptors, source/configuration and plugin descriptors/source before applying generated project files and settings. It does not stage game assets. Builds and cleanup refuse depot-tracked `Binaries`, `Intermediate` or explicitly cleaned cache/save directories. Review their tracking deliberately before using those workflows; the suite never silently removes them from the depot.

## Ignore rules and file types

The installer merges a managed block into `.p4ignore`, preserving project rules outside that block. This is a Perforce policy, not a copy of `.gitignore`.

Run `ue p4 doctor` to inspect the effective ignore behavior. If your existing `P4IGNORE` configuration selects a different file, include `.p4ignore` in that configuration locally while retaining its existing rules. The suite does not rewrite connection/configuration files or run persistent `p4 set` commands. Use `p4 ignores -i -v <path>` to diagnose which rule applies.

Authored Docs, website source, portable Team overlays, the project shim and version/provider markers remain addable. Dependencies, generated website output, `.ue-tools/local`, `.ue-tools/state`, installer backups/update reports and runtime descriptors stay local. Already tracked files are unaffected by ignore rules; private/generated suite state found tracked is reported as an error.

`ue p4 doctor` also reports Unreal assets lacking the recommended `binary+l` type. Review type/typemap policy with your administrator; the suite changes neither server typemaps nor existing file types.

## Failures and recovery

A failed transaction restores its own file bytes and pending metadata, including an existing edit's changelist. It never reverts unrelated files or reconciles the entire workspace. A failure before writes preserves external concurrent edits.

If rollback cannot finish, the error identifies `.ue-tools/local/transactions/<id>/journal.json`. Keep that directory. It records affected paths, original pending actions/changelists, and numbered byte backups. Compare those paths with `p4 opened` and the local files before recovering; never run a workspace-wide revert to clear a suite error. A concurrent edit that prevents rollback is preserved and reported.

The suite reports completion without submitting. If installation succeeds but optional init fails, resolve the reported prerequisite and rerun `ue init`; reinstalling or discarding pending work is unnecessary.

Successful transactions list each changed project-relative path. `P4` entries show the pending action and changelist, including files already opened before the operation. `LOCAL` entries identify generated files or private state that were changed on disk without opening them in Perforce. The total counts both categories; nothing is automatically submitted.

Disposable `%TEMP%/uetools-plan-*` staging trees are removed when planning and application finish, including failures. Cleanup failures produce a warning with the exact directory. Forced process termination or a machine shutdown can interrupt cleanup. Recovery journals for incomplete rollback are deliberately retained as described above; they are not disposable staging trees.
