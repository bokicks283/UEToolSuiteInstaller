[CmdletBinding()]
param([switch]$FailFast)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'TestSupport/UEProjectFixtures.ps1')
$scratch = New-TestScratchRoot -Prefix 'ue project discovery'
$originalLocation = Get-Location
$originalGlobalRoot = $env:UE_TOOLS_GLOBAL_CLI_ROOT
try {
  $project = New-TestUEProjectRepo -Root $scratch -Name 'P4 Game'
  Write-TestUtf8NoBomFile -Path (Join-Path $project '.p4config') -Content "P4PORT=127.0.0.1:1`nP4CLIENT=offline-discovery-fixture`n"
  $nested = Join-Path $project 'Source/Nested'
  New-Item -ItemType Directory -Path $nested -Force | Out-Null
  Import-Module (Join-Path $repoRoot 'payload/Scripts/UETools/UEToolSuite.Core.psm1') -Force -DisableNameChecking
  Set-Location -LiteralPath $nested
  $resolved = Resolve-UEToolSuiteRepoRoot
  if ($resolved -ne $project) { throw "Nested non-Git project resolved incorrectly: $resolved" }
  if (Test-Path -LiteralPath (Join-Path $project '.git')) { throw 'Discovery created Git metadata.' }
  if ((Resolve-UEToolSuiteRepoRoot -ExplicitRepoRoot '../..') -ne $project) { throw 'Relative RepoRoot was not resolved against the current PowerShell location.' }
  Write-Host '[PASS] Nested non-Git project discovery without Git metadata'

  $scripts = Join-Path $repoRoot 'payload/Scripts'
  Import-Module (Join-Path $scripts 'UETools/UEToolSuite.AI.psm1') -Force
  if ((Resolve-UEToolSuiteAIRepoRoot) -ne $project) { throw 'AI discovery differs from shared discovery.' }
  . (Join-Path $scripts 'Unreal/ProjectContext.ps1')
  if ((Get-ProjectContext).RepoRoot -ne $project) { throw 'Unreal context discovery differs from shared discovery.' }
  Import-Module (Join-Path $scripts 'UETools/UEToolSuite.Docs.psm1') -Force -DisableNameChecking
  if ((Get-DocsToolsRepoRoot) -ne $project) { throw 'Docs discovery differs from shared discovery.' }
  Write-Host '[PASS] AI, docs and Unreal use the same non-Git root'
  foreach($relative in @('.ue-tools/local/recovery.md','.ue-tools/state/generated.md','.ue-tools-installer-updates/candidate.md','website/build-debug/generated.md')){
    if(-not(Test-UEToolSuiteAIExcludedMarkdownPath $relative)){throw "Private/derived Markdown entered AI shared context: $relative"}
  }

  Import-Module (Join-Path $scripts 'UETools/UEToolSuite.Aliases.psm1') -Force -DisableNameChecking
  $bootstrap = Get-ProjectShellAliasBootstrapScriptContent -ScriptsRoot $scripts
  & ([scriptblock]::Create($bootstrap))
  if ((Resolve-UEToolSuiteAliasRepoRoot) -ne $project) { throw 'Generated aliases cannot discover non-Git projects.' }
  $bootstrapPath = Join-Path $scratch 'alias bootstrap.ps1'
  $aliasProbePath = Join-Path $scratch 'alias probe.ps1'
  Write-TestUtf8NoBomFile -Path $bootstrapPath -Content $bootstrap
  Write-TestUtf8NoBomFile -Path $aliasProbePath -Content @'
param($BootstrapPath)
$ErrorActionPreference = 'Stop'
# Match lazy profile loading: bootstrap invocation scope ends before alias use.
& $BootstrapPath
Resolve-UEToolSuiteAliasRepoRoot
'@
  $aliasRoot = @(& pwsh -NoLogo -NoProfile -File $aliasProbePath $bootstrapPath) -join "`n"
  if ($LASTEXITCODE -ne 0 -or $aliasRoot -ne $project) { throw "Alias bootstrap resolver did not survive lazy load scope: $aliasRoot" }
  Write-Host '[PASS] Generated alias bootstrap discovers non-Git projects'

  $globalRoot = Join-Path $scratch 'shared runtime'
  $env:UE_TOOLS_GLOBAL_CLI_ROOT = $globalRoot
  $installer = Join-Path $repoRoot 'Install-UEToolSuite.ps1'
  # This fixture tests offline discovery, not authenticated P4 installation
  # (covered by perforce). Select the no-server installer path explicitly.
  $installOutput = @(& pwsh -NoLogo -NoProfile -File $installer -TargetRepoRoot $project -GlobalCliRoot $globalRoot -SourceControlProvider Git -SkipWebsite -SkipDocs -SkipAITools -SkipArtSourceTools)
  if ($LASTEXITCODE -ne 0) { throw "Fixture installation failed: $($installOutput -join ' ')" }
  if (Test-Path -LiteralPath (Join-Path $project '.git')) { throw 'Fixture installation initialized Git unexpectedly.' }
  $launcher = Join-Path $globalRoot 'bin/ue-tools.ps1'
  foreach ($entrypoint in @((Join-Path $scripts 'ue-tools.ps1'), (Join-Path $project 'Scripts/ue-tools.ps1'), $launcher)) {
    $output = @(& pwsh -NoLogo -NoProfile -File $entrypoint help) -join "`n"
    if ($LASTEXITCODE -ne 0 -or $output -notlike '*build*') { throw "Public help failed from nested project: $entrypoint $output" }
    $output = @(& pwsh -NoLogo -NoProfile -File $entrypoint build choices) -join "`n"
    if ($LASTEXITCODE -ne 0 -or $output -notlike '*P4 Game*') { throw "Build choices failed from nested project: $entrypoint $output" }
  }
  Write-Host '[PASS] Source, installed shim and stable global launcher work from a nested non-Git project'

  # A project-pinned shim must win even when the stable runtime descriptor is
  # unavailable; discovery must not silently fall through to a different version.
  $descriptor = Join-Path $globalRoot 'current.json'
  Move-Item -LiteralPath $descriptor -Destination ($descriptor + '.disabled')
  $output = @(& pwsh -NoLogo -NoProfile -File $launcher help) -join "`n"
  if ($LASTEXITCODE -ne 0 -or $output -notlike '*build*') { throw 'Stable launcher did not honor project-pinned runtime.' }
  Write-Host '[PASS] Stable launcher honors project runtime before active global descriptor'

  # Neither discovery nor shared read-only commands should invoke either VCS.
  $probe = Join-Path $scratch 'offline probe.ps1'
  Write-TestUtf8NoBomFile -Path $probe -Content @'
param($ScriptsRoot)
$ErrorActionPreference = 'Stop'
function global:git { throw 'Unexpected git invocation during offline discovery.' }
function global:p4 { throw 'Unexpected p4 invocation during offline discovery.' }
& (Join-Path $ScriptsRoot 'ue-tools.ps1') build choices
if (-not $?) { exit 1 }
'@
  $output = @(& pwsh -NoLogo -NoProfile -File $probe $scripts) -join "`n"
  if ($LASTEXITCODE -ne 0) { throw "Offline build choices failed: $output" }
  Write-Host '[PASS] Shared read-only command needs neither Git nor a Perforce connection'

  Write-TestUtf8NoBomFile -Path (Join-Path $project 'Another.uproject') -Content '{}'
  try { Resolve-UEToolSuiteRepoRoot | Out-Null; throw 'Ambiguous project was accepted.' }
  catch { if ($_.Exception.Message -notlike '*Multiple .uproject*') { throw } }
  if ((Resolve-UEToolSuiteRepoRoot -ExplicitRepoRoot $project) -ne $project) { throw 'Explicit selection did not resolve ambiguity.' }
  $output = @(& pwsh -NoLogo -NoProfile -File $launcher help) -join "`n"
  if ($LASTEXITCODE -eq 0 -or $output -notlike '*Multiple .uproject*') { throw 'Stable launcher swallowed ambiguous project error.' }
  Write-Host '[PASS] Multiple projects fail clearly; explicit root remains available'
  Remove-Item -LiteralPath (Join-Path $project 'Another.uproject')

  $gitProject = New-TestUEProjectRepo -Root $scratch -Name 'Git Game' -WithGit
  $gitNested = Join-Path $gitProject 'Source/Nested'
  New-Item -ItemType Directory -Path $gitNested -Force | Out-Null
  Set-Location -LiteralPath $gitNested
  if ((Resolve-UEToolSuiteRepoRoot) -ne $gitProject) { throw 'Git project discovery regressed.' }
  & git -C $gitProject add -A
  & git -C $gitProject commit -qm 'Fixture'
  if ($LASTEXITCODE -ne 0) { throw 'Could not commit worktree fixture.' }
  $worktree = Join-Path $scratch 'Git Worktree'
  & git -C $gitProject worktree add -qb discovery-test $worktree
  if ($LASTEXITCODE -ne 0) { throw 'Could not create worktree fixture.' }
  Set-Location -LiteralPath $worktree
  if ((Resolve-UEToolSuiteRepoRoot) -ne $worktree) { throw 'Git worktree discovery regressed.' }
  Write-Host '[PASS] Existing Git project and worktree discovery remain available'

  $container = Join-Path $scratch 'Container'
  New-Item -ItemType Directory -Path $container -Force | Out-Null
  & git -C $container init -q
  $innerProject = New-TestUEProjectRepo -Root $container -Name 'Nested Game'
  Set-Location -LiteralPath $innerProject
  if ((Resolve-UEToolSuiteRepoRoot) -ne $innerProject) { throw 'Enclosing Git root displaced the selected Unreal project.' }
  Set-Location -LiteralPath $container
  if ((Resolve-UEToolSuiteRepoRoot) -ne $container) { throw 'Plain Git root discovery regressed.' }
  Write-Host '[PASS] Project root is distinct from an enclosing repository root'

  try { Resolve-UEToolSuiteRepoRoot -ExplicitRepoRoot (Join-Path $project 'P4 Game.uproject') | Out-Null; throw 'File accepted as root.' }
  catch { if ($_.Exception.Message -notlike '*not a directory*') { throw } }
  Write-Host '[PASS] Explicit root rejects files'

  $markerOnly = Join-Path $scratch 'Marker Only'
  Write-TestUtf8NoBomFile -Path (Join-Path $markerOnly '.ue-tools/global-cli.json') -Content '{"schemaVersion":2,"version":"1.4.0"}'
  Set-Location -LiteralPath (Join-Path $markerOnly '.ue-tools')
  if ((Resolve-UEToolSuiteRepoRoot) -ne $markerOnly) { throw 'Installed marker discovery failed without a .uproject.' }
  Set-Location -LiteralPath $scratch
  try { Resolve-UEToolSuiteRepoRoot | Out-Null; throw 'Unrelated directory was accepted.' }
  catch { if ($_.Exception.Message -notlike '*inside an Unreal project*') { throw } }
  Write-Host '[PASS] Installed marker discovery and unrelated-directory diagnostics'
}
finally {
  $env:UE_TOOLS_GLOBAL_CLI_ROOT = $originalGlobalRoot
  Set-Location -LiteralPath $originalLocation
  $resolvedScratch = [IO.Path]::GetFullPath($scratch)
  if (-not $resolvedScratch.StartsWith([IO.Path]::GetTempPath(), [StringComparison]::OrdinalIgnoreCase)) { throw 'Scratch cleanup escaped temporary root.' }
  Remove-Item -LiteralPath $resolvedScratch -Recurse -Force
}
