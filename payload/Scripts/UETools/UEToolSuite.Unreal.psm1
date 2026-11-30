$settingsModulePath = Join-Path $PSScriptRoot 'UEToolSuite.Settings.psm1'
$projectContextPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Unreal\ProjectContext.ps1'
if (Test-Path -LiteralPath $projectContextPath -PathType Leaf) { . $projectContextPath }
if (Test-Path -LiteralPath $settingsModulePath -PathType Leaf) {
  Import-Module -Name $settingsModulePath -Global -DisableNameChecking
}

function Get-UEToolSuiteUnrealChangedFileRecords {
  [CmdletBinding()]
  param(
    [string]$OldRev,
    [string]$NewRev
  )

  if ([string]::IsNullOrWhiteSpace($OldRev) -or [string]::IsNullOrWhiteSpace($NewRev)) {
    return @()
  }

  $out = git diff --name-status $OldRev $NewRev 2>$null
  if ($LASTEXITCODE -ne 0) {
    return @()
  }

  $records = @()
  foreach ($line in @($out)) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }

    $parts = @($line -split "`t")
    if ($parts.Count -lt 2) { continue }

    $status = [string]$parts[0]
    if (($status.StartsWith("R") -or $status.StartsWith("C")) -and $parts.Count -ge 3) {
      $records += [pscustomobject]@{
        Status = $status
        Path = [string]$parts[2]
        OldPath = [string]$parts[1]
      }
      continue
    }

    $records += [pscustomobject]@{
      Status = $status
      Path = [string]$parts[1]
      OldPath = $null
    }
  }

  return @($records)
}

function Test-UEToolSuiteUnrealCppPath {
  [CmdletBinding()]
  param([string]$Path)

  if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
  return (
    $Path -match '^Source/.*\.(h|hpp|cpp|inl)$' -or
    $Path -match '^Plugins/.*\.(h|hpp|cpp|inl)$'
  )
}

function Test-UEToolSuiteUnrealProjectStructurePath {
  [CmdletBinding()]
  param([string]$Path)

  if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
  return (
    $Path -match '\.Build\.cs$' -or
    $Path -match '\.Target\.cs$' -or
    $Path -match '\.uproject$' -or
    $Path -match '^Plugins/.*\.uplugin$'
  )
}

function Test-UEToolSuiteUnrealAddDeleteOrRenameStatus {
  [CmdletBinding()]
  param([string]$Status)

  if ([string]::IsNullOrWhiteSpace($Status)) { return $false }
  return (
    $Status.StartsWith("A") -or
    $Status.StartsWith("D") -or
    $Status.StartsWith("R")
  )
}

function Test-UEToolSuiteWorkspaceTeamOverlayPath {
  [CmdletBinding()]
  param([string]$Path)

  if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
  $normalized = $Path.Replace('\', '/')
  if ($normalized.StartsWith('./')) { $normalized = $normalized.Substring(2) }
  return $normalized -ieq '.ue-tools/workspace-settings/team.jsonc'
}

function Get-UEToolSuiteUnrealSyncActionPlan {
  [CmdletBinding()]
  param([object[]]$ChangedFileRecords)

  if (-not $ChangedFileRecords -or $ChangedFileRecords.Count -eq 0) {
    return [pscustomobject]@{
      BuildTriggers = @()
      RegenTriggers = @()
      SettingsTriggers = @()
      ShouldBuild = $false
      ShouldRegen = $false
      ShouldSyncSettings = $false
    }
  }

  $buildTriggers = @()
  $regenTriggers = @()
  $settingsTriggers = @()

  foreach ($record in @($ChangedFileRecords)) {
    $paths = @($record.Path, $record.OldPath) |
      Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
      Sort-Object -Unique

    foreach ($path in $paths) {
      if (Test-UEToolSuiteWorkspaceTeamOverlayPath -Path $path) {
        $settingsTriggers += '.ue-tools/workspace-settings/team.jsonc'
        continue
      }

      if (Test-UEToolSuiteUnrealCppPath -Path $path) {
        $buildTriggers += $path
        if (Test-UEToolSuiteUnrealAddDeleteOrRenameStatus -Status $record.Status) {
          $regenTriggers += $path
        }
        continue
      }

      if (Test-UEToolSuiteUnrealProjectStructurePath -Path $path) {
        $buildTriggers += $path
        $regenTriggers += $path
      }
    }
  }

  $buildTriggers = @($buildTriggers | Sort-Object -Unique)
  $regenTriggers = @($regenTriggers | Sort-Object -Unique)
  $settingsTriggers = @($settingsTriggers | Sort-Object -Unique)

  return [pscustomobject]@{
    BuildTriggers = $buildTriggers
    RegenTriggers = $regenTriggers
    SettingsTriggers = $settingsTriggers
    ShouldBuild = ($buildTriggers.Count -gt 0)
    ShouldRegen = ($regenTriggers.Count -gt 0)
    ShouldSyncSettings = ($settingsTriggers.Count -gt 0)
  }
}

function Write-UEToolSuiteUnrealSyncActionPlan {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]$ActionPlan,
    [scriptblock]$WarnWriter
  )

  if (-not $ActionPlan -or (-not $ActionPlan.ShouldBuild -and -not $ActionPlan.ShouldRegen -and -not $ActionPlan.ShouldSyncSettings)) {
    return
  }

  if (-not $WarnWriter) {
    $WarnWriter = {
      param([string]$Message)
      Write-Warning $Message
    }
  }

  $actions = @()
  if ($ActionPlan.ShouldSyncSettings) { $actions += "synchronize VS Code workspace settings" }
  if ($ActionPlan.ShouldRegen) { $actions += "regenerate project files" }
  if ($ActionPlan.ShouldBuild) { $actions += "build the editor" }
  & $WarnWriter "UE Sync action plan: $($actions -join ' and ')."

  if ($ActionPlan.RegenTriggers.Count -gt 0) {
    & $WarnWriter "Project-file regeneration triggers:"
    foreach ($t in @($ActionPlan.RegenTriggers)) {
      & $WarnWriter " - $t"
    }
  }

  if ($ActionPlan.BuildTriggers.Count -gt 0) {
    & $WarnWriter "Build triggers:"
    foreach ($t in @($ActionPlan.BuildTriggers)) {
      & $WarnWriter " - $t"
    }
  }

  if (@($ActionPlan.SettingsTriggers).Count -gt 0) {
    & $WarnWriter "Workspace-settings triggers:"
    foreach ($t in @($ActionPlan.SettingsTriggers)) {
      & $WarnWriter " - $t"
    }
  }
}

function Test-UEToolSuiteUnrealEnvTrue {
  [CmdletBinding()]
  param([string]$Value)

  if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
  switch ($Value.Trim().ToLowerInvariant()) {
    "1" { return $true }
    "true" { return $true }
    "yes" { return $true }
    default { return $false }
  }
}

function Test-UEToolSuiteUnrealCanPrompt {
  [CmdletBinding()]
  param()

  try {
    if (-not [Environment]::UserInteractive) { return $false }
    if (-not $Host.UI -or -not $Host.UI.RawUI) { return $false }
    if ([Console]::IsInputRedirected) { return $false }
    if ([Console]::IsOutputRedirected) { return $false }
    return $true
  }
  catch { return $false }
}

function Add-UEToolSuiteUnrealDiagnosticAttempt {
  [CmdletBinding()]
  param(
    [System.Collections.Generic.List[string]]$Attempts,
    [string]$Message
  )

  if ($null -ne $Attempts) {
    [void]$Attempts.Add($Message)
  }
}

function Test-UEToolSuiteUnrealEngineRoot {
  [CmdletBinding()]
  param([string]$Root)

  if ([string]::IsNullOrWhiteSpace($Root)) { return $false }
  if (-not (Test-Path -LiteralPath $Root)) { return $false }
  return (Test-Path -LiteralPath (Join-Path $Root "Engine\Build\BatchFiles\Build.bat"))
}

function Resolve-UEToolSuiteUnrealPathRelativeTo {
  [CmdletBinding()]
  param(
    [string]$BaseDir,
    [string]$Path
  )

  if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
  if ([IO.Path]::IsPathRooted($Path)) { return $Path }
  return (Join-Path $BaseDir $Path)
}

function Get-UEToolSuiteUnrealRegistryPropertyString {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$KeyPath,
    [Parameter(Mandatory)][string]$PropertyName
  )

  if (-not (Test-Path -LiteralPath $KeyPath)) { return $null }
  $props = Get-ItemProperty -LiteralPath $KeyPath -ErrorAction SilentlyContinue
  if (-not $props) { return $null }

  $property = $props.PSObject.Properties[$PropertyName]
  if ($property) { return [string]$property.Value }
  return $null
}

function Test-UEToolSuiteUnrealGitTrackedPath {
  [CmdletBinding()]
  param([string]$RelativePath)

  if ([string]::IsNullOrWhiteSpace($RelativePath)) {
    return $false
  }

  $root=Resolve-RepoRootOrThrow
  if((Get-UEToolSuiteSourceControlContext $root).Provider -eq 'Perforce'){
    $actualRoot=Get-UEToolSuiteOriginalPath $root
    return [bool](Get-UEToolSuiteP4PathState $actualRoot $RelativePath).Tracked
  }
  if(-not(Get-Command git -ErrorAction SilentlyContinue)){return $false}
  & git ls-files --error-unmatch -- $RelativePath 2>$null | Out-Null
  return ($LASTEXITCODE -eq 0)
}

function Get-UEToolSuiteUnrealWorkspaceProtectionPaths {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]$ProjectContext,
    [string]$WorkspacePathOverride
  )

  $paths = New-Object System.Collections.Generic.List[string]
  if (-not [string]::IsNullOrWhiteSpace($WorkspacePathOverride)) {
    [void]$paths.Add((Resolve-UEToolSuiteUnrealPathRelativeTo -BaseDir $ProjectContext.RepoRoot -Path $WorkspacePathOverride))
  }

  if (-not [string]::IsNullOrWhiteSpace($ProjectContext.WorkspacePath)) {
    [void]$paths.Add($ProjectContext.WorkspacePath)
  }

  [void]$paths.Add((Join-Path $ProjectContext.RepoRoot "$($ProjectContext.ProjectName).code-workspace"))

  return @(
    $paths.ToArray() |
      Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
      ForEach-Object { [System.IO.Path]::GetFullPath($_) } |
      Sort-Object -Unique
  )
}

function New-UEToolSuiteUnrealProjectFileArtifactSnapshot {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)]$ProjectContext,
    [string]$WorkspacePathOverride
  )

  $workspaceSnapshots = @()
  foreach ($workspacePath in @(Get-UEToolSuiteUnrealWorkspaceProtectionPaths -ProjectContext $ProjectContext -WorkspacePathOverride $WorkspacePathOverride)) {
    $exists = Test-Path -LiteralPath $workspacePath -PathType Leaf
    $workspaceSnapshots += [pscustomobject]@{
      Path = $workspacePath
      Existed = $exists
      Content = if ($exists) { Get-Content -LiteralPath $workspacePath -Raw } else { $null }
    }
  }

  $ignorePath = Join-Path $ProjectContext.RepoRoot ".ignore"
  $ignoreExists = Test-Path -LiteralPath $ignorePath -PathType Leaf
  $ignoreTracked = Test-UEToolSuiteUnrealGitTrackedPath -RelativePath ".ignore"

  return [pscustomobject]@{
    WorkspaceSnapshots = @($workspaceSnapshots)
    IgnorePath = $ignorePath
    IgnoreExists = $ignoreExists
    IgnoreTracked = $ignoreTracked
    IgnoreContent = if ($ignoreExists) { Get-Content -LiteralPath $ignorePath -Raw } else { $null }
  }
}

function ConvertTo-UEToolSuiteUnrealBuildParameters {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [AllowNull()][string[]]$CommandArguments = @()
  )

  $switchMap = @{
    "force" = "Force"
    "cleangenerated" = "CleanGenerated"
    "cleansaved" = "CleanSaved"
    "cleancache" = "CleanCache"
    "noregen" = "NoRegen"
    "nobuild" = "NoBuild"
    "noninteractive" = "NonInteractive"
    "dryrun" = "DryRun"
    "skipsettingssync" = "SkipSettingsSync"
  }
  $valueMap = @{
    "oldrev" = "OldRev"
    "newrev" = "NewRev"
    "flag" = "Flag"
    "reporoot" = "RepoRoot"
    "workspacepath" = "WorkspacePath"
    "uprojectpath" = "UProjectPath"
    "config" = "Config"
    "target" = "Target"
    "platform" = "Platform"
  }

  $parameters = @{
    RepoRoot = $RepoRoot
  }

  $argsList = @()
  foreach ($argument in @($CommandArguments)) {
    if ($null -eq $argument) { continue }
    $text = [string]$argument
    if ([string]::IsNullOrWhiteSpace($text)) { continue }
    $argsList += $text
  }

  $i = 0
  while ($i -lt $argsList.Count) {
    $token = [string]$argsList[$i]
    if (-not ($token.StartsWith("-") -or $token.StartsWith("/"))) {
      throw "Unknown build argument '$token'. Run 'ue-tools help build'."
    }

    $normalized = $token.TrimStart('-', '/').ToLowerInvariant()
    if ($switchMap.ContainsKey($normalized)) {
      $parameters[$switchMap[$normalized]] = $true
      $i += 1
      continue
    }

    if ($valueMap.ContainsKey($normalized)) {
      if (($i + 1) -ge $argsList.Count) {
        throw "Missing value for build option '$token'."
      }
      $parameters[$valueMap[$normalized]] = [string]$argsList[$i + 1]
      $i += 2
      continue
    }

    throw "Unknown build option '$token'. Run 'ue-tools help build'."
  }

  if ($parameters.ContainsKey("Flag")) {
    $flagValue = 0
    if (-not [int]::TryParse([string]$parameters.Flag, [ref]$flagValue)) {
      throw "Invalid -Flag value '$($parameters.Flag)'. Expected integer."
    }
    $parameters.Flag = $flagValue
  }

  return $parameters
}

function Invoke-UEToolSuiteUnrealBuild {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [AllowNull()][string[]]$CommandArguments = @()
  )

  $resolvedRepoRoot = $RepoRoot
  $parameters = ConvertTo-UEToolSuiteUnrealBuildParameters -RepoRoot $resolvedRepoRoot -CommandArguments $CommandArguments

  if (-not (Get-Command -Name "Invoke-UEToolSuiteUnrealRuntime" -CommandType Function -ErrorAction SilentlyContinue)) {
    throw "Build runtime entrypoint function is unavailable in UEToolSuite.Unreal.psm1."
  }

  Invoke-UEToolSuiteUnrealRuntime @parameters
}

function Get-UEToolSuiteBuildChoices {
  param([Parameter(Mandatory)][string]$RepoRoot, [string]$UProjectPath, [string]$WorkspacePath)
  $project = Get-ProjectContext -RepoRoot $RepoRoot -UProjectPath $UProjectPath -WorkspacePath $WorkspacePath
  $targets = @(Get-ChildItem -LiteralPath (Join-Path $project.RepoRoot 'Source') -Filter '*.Target.cs' -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object { $_.Name -replace '\.Target\.cs$','' } | Sort-Object -Unique)
  if ($targets.Count -eq 0) { $targets = @("$($project.ProjectName)Editor") }
  $generated = @{}
  if ($project.WorkspacePath -and (Test-Path -LiteralPath $project.WorkspacePath -PathType Leaf)) {
    $workspace = ConvertFrom-UEToolSuiteJsoncText (Get-Content -LiteralPath $project.WorkspacePath -Raw) $project.WorkspacePath
    foreach ($task in @($workspace.tasks.tasks)) {
      if ($task.label -notmatch ' Build$') { continue }
      $args = @($task.args)
      if ([string]$task.command -match '(?i)(^|[\\/])Build\.bat$' -and $args.Count -ge 3) {
        $name = [string]$args[0]; $config = [string]$args[2]
      }
      elseif ([string]$task.command -eq 'pwsh' -and $args -contains '-Target' -and $args -contains '-Config') {
        $name = [string]$args[[array]::IndexOf($args,'-Target') + 1]
        $config = [string]$args[[array]::IndexOf($args,'-Config') + 1]
      }
      else { continue }
      if ($name -notin $targets) { continue }
      if (-not $generated.ContainsKey($name)) { $generated[$name] = [System.Collections.Generic.List[string]]::new() }
      if ($config -notin $generated[$name]) { $generated[$name].Add($config) }
    }
  }
  foreach ($name in ($targets | Sort-Object)) {
    $fallback = if ($name -match 'Editor$') { @('Debug','DebugGame','Development') } else { @('Debug','DebugGame','Development','Shipping','Test') }
    [pscustomobject]@{ Target = $name; Configurations = if ($generated.ContainsKey($name)) { @($generated[$name].ToArray()) } else { $fallback } }
  }
}

function Get-UEToolSuiteBuildSelectionPath { param([string]$RepoRoot) Join-Path $RepoRoot '.ue-tools\local\build-selection.json' }

function Get-UEToolSuiteBuildSelection {
  param([string]$RepoRoot)
  $path = Get-UEToolSuiteBuildSelectionPath $RepoRoot
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
  $selection = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
  if ($selection.schemaVersion -ne 1 -or [string]::IsNullOrWhiteSpace([string]$selection.target) -or [string]::IsNullOrWhiteSpace([string]$selection.config)) { throw "Invalid saved build selection: $path" }
  return $selection
}

function Resolve-UEToolSuiteBuildSelection {
  param([string]$RepoRoot,[string]$UProjectPath,[string]$WorkspacePath,[string]$Target,[string]$Config,[string]$Platform='Win64',[switch]$UseSaved)
  $project = Get-ProjectContext -RepoRoot $RepoRoot -UProjectPath $UProjectPath -WorkspacePath $WorkspacePath
  $saved = if ($UseSaved) { Get-UEToolSuiteBuildSelection $project.RepoRoot } else { $null }
  $resolvedTarget = if ($Target) { $Target } elseif ($saved) { [string]$saved.target } else { "$($project.ProjectName)Editor" }
  $resolvedConfig = if ($Config) { $Config } elseif ($saved) { [string]$saved.config } else { 'Development' }
  $choices = @(Get-UEToolSuiteBuildChoices -RepoRoot $project.RepoRoot -UProjectPath $project.UProjectPath -WorkspacePath $project.WorkspacePath)
  $choice = @($choices | Where-Object { $_.Target -ieq $resolvedTarget })
  if ($choice.Count -ne 1) { throw "Unknown build target '$resolvedTarget'. Available targets: $($choices.Target -join ', '). Run 'ue build choices'." }
  if ($resolvedConfig -notin @('Debug','DebugGame','Development','Shipping','Test')) { throw "Unknown build configuration '$resolvedConfig'. Choose Debug, DebugGame, Development, Shipping, or Test. Run 'ue build choices'." }
  if ($choice[0].Configurations.Count -gt 0 -and $resolvedConfig -notin $choice[0].Configurations) { throw "Configuration '$resolvedConfig' is not generated for target '$resolvedTarget'. Available: $($choice[0].Configurations -join ', '). Run 'ue build choices'." }
  $resolvedConfig = @('Debug','DebugGame','Development','Shipping','Test') | Where-Object { $_ -ieq $resolvedConfig } | Select-Object -First 1
  return [pscustomobject]@{ Target = $choice[0].Target; Config = $resolvedConfig; Platform = $Platform; Saved = $saved }
}

function Set-UEToolSuiteBuildSelection {
  param([string]$RepoRoot,[string]$UProjectPath,[string]$WorkspacePath,[string]$Target,[string]$Config)
  $project = Get-ProjectContext -RepoRoot $RepoRoot -UProjectPath $UProjectPath -WorkspacePath $WorkspacePath
  $resolved = Resolve-UEToolSuiteBuildSelection -RepoRoot $project.RepoRoot -UProjectPath $project.UProjectPath -WorkspacePath $project.WorkspacePath -Target $Target -Config $Config -UseSaved
  $path = Get-UEToolSuiteBuildSelectionPath $project.RepoRoot
  if((Get-UEToolSuiteSourceControlContext $project.RepoRoot).Provider -eq 'Perforce'){
    $value = [ordered]@{ schemaVersion = 1; target = $resolved.Target; config = $resolved.Config }
    Invoke-UEToolSuiteFileTransaction $project.RepoRoot @([pscustomobject]@{Path=[IO.Path]::GetRelativePath($project.RepoRoot,$path);Bytes=[Text.Encoding]::UTF8.GetBytes(($value|ConvertTo-Json)+"`n");ExpectedHash=(Get-UEToolSuiteFileHash $path)})
    return $resolved
  }
  $parent = Split-Path -Parent $path
  if (-not (Test-Path -LiteralPath $parent -PathType Container)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
  $value = [ordered]@{ schemaVersion = 1; target = $resolved.Target; config = $resolved.Config }
  $temporary = Join-Path $parent ('.build-selection-' + [guid]::NewGuid().ToString('N') + '.tmp')
  try {
    [IO.File]::WriteAllText($temporary, (($value | ConvertTo-Json) + "`n"), [Text.UTF8Encoding]::new($false))
    [IO.File]::Move($temporary, $path, $true)
  }
  finally { if (Test-Path -LiteralPath $temporary -PathType Leaf) { Remove-Item -LiteralPath $temporary -Force } }
  return $resolved
}

Export-ModuleMember -Function `
  Get-UEToolSuiteUnrealChangedFileRecords, `
  Test-UEToolSuiteUnrealCppPath, `
  Test-UEToolSuiteUnrealProjectStructurePath, `
  Get-UEToolSuiteUnrealSyncActionPlan, `
  Write-UEToolSuiteUnrealSyncActionPlan, `
  Test-UEToolSuiteUnrealEnvTrue, `
  Test-UEToolSuiteUnrealCanPrompt, `
  Add-UEToolSuiteUnrealDiagnosticAttempt, `
  Test-UEToolSuiteUnrealEngineRoot, `
  Resolve-UEToolSuiteUnrealPathRelativeTo, `
  Get-UEToolSuiteUnrealRegistryPropertyString, `
  Test-UEToolSuiteUnrealGitTrackedPath, `
  Get-UEToolSuiteUnrealWorkspaceProtectionPaths, `
  New-UEToolSuiteUnrealProjectFileArtifactSnapshot, `
  ConvertTo-UEToolSuiteUnrealBuildParameters, `
  Get-UEToolSuiteBuildChoices, Get-UEToolSuiteBuildSelection, Resolve-UEToolSuiteBuildSelection, Set-UEToolSuiteBuildSelection, `
  Invoke-UEToolSuiteUnrealBuild, `
  Invoke-UEToolSuiteUnrealRuntime

# -----------------------------------------------------------------------------
# Migrated runtime implementation (UnrealSync)
# Source previously lived in: payload/Scripts/UETools/UEToolSuite.Unreal.psm1
# -----------------------------------------------------------------------------
function Invoke-UEToolSuiteUnrealRuntime {
[CmdletBinding()]
param(
  # Hook parameters (optional for manual use)
  [string]$OldRev,
  [string]$NewRev,
  [int]$Flag = 1,

  # Manual / control flags
  [switch]$Force,           # Always run regen+build even if no structural triggers detected
  [switch]$CleanGenerated,  # Delete Binaries and Intermediate before selected actions
  [switch]$CleanSaved,      # Delete the Saved directory
  [switch]$CleanCache,      # Delete the DerivedDataCache directory
  [switch]$NoRegen,         # Skip generating project files
  [switch]$NoBuild,         # Skip building
  [switch]$NonInteractive,  # Tells the script to avoid prompting the user
  [switch]$DryRun,          # Validate detection/prompt flow without cleanup/build
  [switch]$SkipSettingsSync,# Leave regenerated workspace settings untouched

  # Optional: explicitly point at a repo root when running from outside the UE project
  [string]$RepoRoot,

  # Optional: explicitly point at a .code-workspace file
  [string]$WorkspacePath,

  # Optional: explicitly point at a .uproject file when the repo has more than one
  [string]$UProjectPath,

  [string]$Target,

  [string]$Config,

  [ValidateSet("Win64")]
  [string]$Platform = "Win64"
)


$ErrorActionPreference = "Stop"

$projectContextHelper = Join-Path (Split-Path -Parent $PSScriptRoot) "Unreal\ProjectContext.ps1"
if (-not (Test-Path -LiteralPath $projectContextHelper)) {
  throw "Project context helper not found: $projectContextHelper"
}
. $projectContextHelper
$script:UnrealScriptsRoot = Split-Path -Parent $PSScriptRoot
$coreModuleEntryPath = Join-Path $script:UnrealScriptsRoot "UETools\UETools.psd1"
if (-not (Test-Path -LiteralPath $coreModuleEntryPath -PathType Leaf)) {
  $coreModuleEntryPath = Join-Path $script:UnrealScriptsRoot "UETools\UEToolSuite.Core.psm1"
}
if (-not (Test-Path -LiteralPath $coreModuleEntryPath -PathType Leaf)) {
  throw "Core module entry not found: $coreModuleEntryPath"
}
if(Test-UEToolSuiteSourceControlStaging){
  # Preserve the active provider transaction and its original-path mapping.
  Import-Module -Name (Join-Path $PSScriptRoot 'UEToolSuite.Core.psm1') -DisableNameChecking
}else{
  Import-Module -Name $coreModuleEntryPath -Force -DisableNameChecking
}
Set-UEToolSuiteRuntimeContext -ScriptsRoot $script:UnrealScriptsRoot -StateKey "unreal-sync" -LogPrefix "[UE Sync]" -WriteFileEnsureParentDirectory

function Test-IsInteractiveConsole {
  try {
    if (-not [Environment]::UserInteractive) { return $false }
    if ($env:CI -or $env:GITHUB_ACTIONS -or $env:TF_BUILD -or $env:JENKINS_URL) { return $false }
    if ($Host.Name -eq "ServerRemoteHost") { return $false }

    # Preferred signal: real console host with usable RawUI and non-redirected input.
    if ($Host.UI -and $Host.UI.RawUI -and -not [Console]::IsInputRedirected) {
      return $true
    }

    # Fallback for hook contexts launched from an interactive shell (TTY can be hidden).
    if ($env:TERM -and $env:TERM -ne "dumb") { return $true }

    return $false
  }
  catch { return $false }
}

function Test-CanPrompt {
  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Test-UEToolSuiteUnrealCanPrompt" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    return (Test-UEToolSuiteUnrealCanPrompt)
  }

  try {
    if (-not [Environment]::UserInteractive) { return $false }
    if (-not $Host.UI -or -not $Host.UI.RawUI) { return $false }
    if ([Console]::IsInputRedirected) { return $false }
    if ([Console]::IsOutputRedirected) { return $false }
    return $true
  }
  catch { return $false }
}

function Test-EnvTrue {
  param([string]$Value)

  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Test-UEToolSuiteUnrealEnvTrue" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    return (Test-UEToolSuiteUnrealEnvTrue -Value $Value)
  }

  if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
  switch ($Value.Trim().ToLowerInvariant()) {
    "1" { return $true }
    "true" { return $true }
    "yes" { return $true }
    default { return $false }
  }
}

function Get-UProjectRootFromLocation {
  $candidate = (Get-Location).Path
  while (-not [string]::IsNullOrWhiteSpace($candidate)) {
    $uprojects = @(
      Get-ChildItem -LiteralPath $candidate -Filter "*.uproject" -File -ErrorAction SilentlyContinue |
        Select-Object -First 1
    )
    if ($uprojects.Count -gt 0) {
      return $candidate
    }

    $parent = Split-Path -Path $candidate -Parent
    if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $candidate) {
      break
    }

    $candidate = $parent
  }

  return $null
}

function Resolve-UnrealSyncRoot {
  param([string]$ExplicitRepoRoot)

  return (Resolve-RepoRootOrThrow -RepoRoot $ExplicitRepoRoot)
}


function Remove-IfExists {
  param(
    [Parameter(Mandatory)][string]$Path,
    [switch]$NonInteractive,
    [int]$MaxAutoRetries = 2
  )

  if (-not (Test-Path $Path)) { return $true }

  $attempt = 0
  while ($true) {
    try {
      # Some hosts leave stale progress rows after large recursive deletes.
      # Suppress progress for cleanup to keep hook/manual output stable.
      $oldProgressPreference = $ProgressPreference
      try {
        $ProgressPreference = "SilentlyContinue"
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
      }
      finally {
        $ProgressPreference = $oldProgressPreference
      }
      return $true
    }
    catch {
      $attempt++
      $errMsg = $_.Exception.Message

      if ($attempt -le $MaxAutoRetries) {
        Start-Sleep -Milliseconds 250
        continue
      }

      if ($NonInteractive) {
        Warn "Could not clean '$Path' because a file is in use. Continuing without deleting this folder."
        Warn $errMsg
        return $false
      }

      Warn "Could not clean '$Path' because a file is in use."
      Warn "Close apps/files using this path (for example VS Code tab, indexer, compiler), then choose Retry."
      $choice = (Read-Host "[UE Sync] Cleanup failed. [R]etry / [S]kip cleanup / [A]bort").Trim().ToLowerInvariant()

      switch ($choice) {
        { $_ -in @("", "r", "retry") } {
          $attempt = 0
          continue
        }
        { $_ -in @("s", "skip") } {
          Warn "Skipping cleanup for '$Path'."
          return $false
        }
        default {
          throw "Aborted by user during cleanup of '$Path'."
        }
      }
    }
  }
}

function Get-UProjectPath {
  $projectContext = Get-ProjectContext -RepoRoot $script:ResolvedRepoRoot -UProjectPath $UProjectPath -WorkspacePath $WorkspacePath
  return $projectContext.UProjectPath
}

function Get-ProjectName([string]$uprojectPath) {
  $projectContext = Get-ProjectContext -RepoRoot $script:ResolvedRepoRoot -UProjectPath $uprojectPath -WorkspacePath $WorkspacePath
  return $projectContext.ProjectName
}

function Add-DiagnosticAttempt([System.Collections.Generic.List[string]]$Attempts, [string]$Message) {
  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Add-UEToolSuiteUnrealDiagnosticAttempt" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    Add-UEToolSuiteUnrealDiagnosticAttempt -Attempts $Attempts -Message $Message
    return
  }

  if ($null -ne $Attempts) {
    [void]$Attempts.Add($Message)
  }
}

function Resolve-PathRelativeTo([string]$baseDir, [string]$path) {
  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Resolve-UEToolSuiteUnrealPathRelativeTo" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    return (Resolve-UEToolSuiteUnrealPathRelativeTo -BaseDir $baseDir -Path $path)
  }

  if (-not $path) { return $null }
  if ([IO.Path]::IsPathRooted($path)) { return $path }
  Join-Path $baseDir $path
}

function Get-EngineRootFromWorkspace(
  [string]$repoRoot,
  [string]$explicitWorkspacePath,
  [System.Collections.Generic.List[string]]$attempts = $null
) {
  $wsFile = $null

  if ($explicitWorkspacePath) {
    $workspaceCandidate = Resolve-PathRelativeTo $repoRoot $explicitWorkspacePath
    Add-DiagnosticAttempt $attempts "workspace override path: '$workspaceCandidate'"
    $wsFile = Get-Item -LiteralPath $workspaceCandidate -ErrorAction SilentlyContinue
    if (-not $wsFile) {
      Add-DiagnosticAttempt $attempts "workspace override not found"
    }
  }
  else {
    $workspaceCandidates = @(Get-ChildItem -Path $repoRoot -Filter *.code-workspace -File -ErrorAction SilentlyContinue)
    if ($workspaceCandidates.Count -gt 0) {
      $wsFile = $workspaceCandidates | Select-Object -First 1
      Add-DiagnosticAttempt $attempts "workspace auto-discovery: using '$($wsFile.FullName)'"
    }
    else {
      Add-DiagnosticAttempt $attempts "workspace auto-discovery: no *.code-workspace in repo root"
    }
  }

  if (-not $wsFile) { return $null }

  try {
    $json = Get-Content $wsFile.FullName -Raw | ConvertFrom-Json
  }
  catch {
    Add-DiagnosticAttempt $attempts "workspace parse failed: $($wsFile.FullName) ($($_.Exception.Message))"
    return $null
  }

  $folders = @($json.folders)
  if (-not $folders -or $folders.Count -eq 0) {
    Add-DiagnosticAttempt $attempts "workspace has no folders[] entries"
    return $null
  }

  # Prefer folders named UE5 / UE*
  $preferred = $folders | Where-Object { $_.name -and $_.name -match '^UE' } | Select-Object -First 1
  if ($preferred) {
    $p = Resolve-PathRelativeTo $repoRoot $preferred.path
    Add-DiagnosticAttempt $attempts "workspace preferred UE folder '$($preferred.name)' -> '$p'"
    if (Test-EngineRoot $p) {
      Add-DiagnosticAttempt $attempts "workspace preferred UE folder validated"
      return $p
    }
  }

  # Otherwise, find any folder path that looks like UE_5.x and validates
  foreach ($f in $folders) {
    $p = Resolve-PathRelativeTo $repoRoot $f.path
    if (-not $p) { continue }
    $folderName = if ($f.name) { $f.name } else { "<unnamed>" }
    Add-DiagnosticAttempt $attempts "workspace folder '$folderName' -> '$p'"

    if ($p -match 'UE_\d' -and (Test-EngineRoot $p)) {
      Add-DiagnosticAttempt $attempts "workspace UE_* path validated"
      return $p
    }

    # If path points inside ...\Engine\..., walk up to root
    $idx = $p.ToLower().IndexOf("\engine\")
    if ($idx -ge 0) {
      $root = $p.Substring(0, $idx)
      Add-DiagnosticAttempt $attempts "workspace folder points into Engine subpath; testing root '$root'"
      if (Test-EngineRoot $root) {
        Add-DiagnosticAttempt $attempts "workspace Engine-subpath root validated"
        return $root
      }
    }

    # Path points to ...\Engine
    if ($p.ToLower().EndsWith("\engine")) {
      $root = Split-Path $p -Parent
      Add-DiagnosticAttempt $attempts "workspace folder points to Engine dir; testing root '$root'"
      if (Test-EngineRoot $root) {
        Add-DiagnosticAttempt $attempts "workspace Engine parent root validated"
        return $root
      }
    }
  }

  return $null
}

function Get-UProjectEngineAssociation(
  [string]$uprojectPath,
  [System.Collections.Generic.List[string]]$attempts = $null
) {
  if (-not $uprojectPath) {
    Add-DiagnosticAttempt $attempts ".uproject path not provided for EngineAssociation lookup"
    return $null
  }
  if (-not (Test-Path -LiteralPath $uprojectPath)) {
    Add-DiagnosticAttempt $attempts ".uproject not found for EngineAssociation lookup: $uprojectPath"
    return $null
  }

  try {
    $uprojectJson = Get-Content -LiteralPath $uprojectPath -Raw | ConvertFrom-Json
  }
  catch {
    Add-DiagnosticAttempt $attempts ".uproject parse failed for EngineAssociation lookup ($($_.Exception.Message))"
    return $null
  }

  $association = [string]$uprojectJson.EngineAssociation
  if ([string]::IsNullOrWhiteSpace($association)) {
    Add-DiagnosticAttempt $attempts ".uproject has no EngineAssociation value"
    return $null
  }

  Add-DiagnosticAttempt $attempts ".uproject EngineAssociation='$association'"
  return $association.Trim()
}

function Get-EngineRootFromEngineAssociation(
  [string]$engineAssociation,
  [System.Collections.Generic.List[string]]$attempts = $null
) {
  if ([string]::IsNullOrWhiteSpace($engineAssociation)) { return $null }

  $hkcuBuilds = "Registry::HKEY_CURRENT_USER\SOFTWARE\Epic Games\Unreal Engine\Builds"
  if (Test-Path $hkcuBuilds) {
    $hkcuRoot = Get-RegistryPropertyString $hkcuBuilds $engineAssociation
    if ($hkcuRoot) {
      Add-DiagnosticAttempt $attempts "HKCU Builds[$engineAssociation] -> '$hkcuRoot'"
      if (Test-EngineRoot $hkcuRoot) {
        Add-DiagnosticAttempt $attempts "HKCU Builds[$engineAssociation] validated"
        return $hkcuRoot
      }
      Add-DiagnosticAttempt $attempts "HKCU Builds[$engineAssociation] failed engine-root validation"
    }
    else {
      Add-DiagnosticAttempt $attempts "HKCU Builds[$engineAssociation] not present"
    }
  }
  else {
    Add-DiagnosticAttempt $attempts "HKCU Builds registry key missing"
  }

  $hklmCandidates = @(
    "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\EpicGames\Unreal Engine\$engineAssociation",
    "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\EpicGames\Unreal Engine\$engineAssociation"
  )
  foreach ($candidate in $hklmCandidates) {
    if (-not (Test-Path $candidate)) {
      Add-DiagnosticAttempt $attempts "HKLM candidate missing: $candidate"
      continue
    }

    $installedDirectory = Get-RegistryPropertyString $candidate "InstalledDirectory"
    if (-not $installedDirectory) {
      Add-DiagnosticAttempt $attempts "HKLM candidate has no InstalledDirectory: $candidate"
      continue
    }

    Add-DiagnosticAttempt $attempts "HKLM InstalledDirectory -> '$installedDirectory'"
    if (Test-EngineRoot $installedDirectory) {
      Add-DiagnosticAttempt $attempts "HKLM InstalledDirectory validated"
      return $installedDirectory
    }

    Add-DiagnosticAttempt $attempts "HKLM InstalledDirectory failed engine-root validation"
  }

  return $null
}

function Resolve-EngineRootForBuild([string]$workspacePathOverride, [string]$uprojectPath) {
  $projectContext = Get-ProjectContext `
    -RepoRoot $script:ResolvedRepoRoot `
    -UProjectPath $uprojectPath `
    -WorkspacePath $workspacePathOverride

  $attempts = [System.Collections.Generic.List[string]]::new()
  $workspaceRoot = Get-EngineRootFromWorkspaceContext `
    -ProjectContext $projectContext `
    -WorkspacePath $workspacePathOverride `
    -Attempts $attempts
  if (-not [string]::IsNullOrWhiteSpace($workspaceRoot)) {
    Info "Engine root resolved from workspace: $workspaceRoot"
    return $workspaceRoot
  }

  foreach ($envVar in @("UE_ENGINE_DIR", "UE_ENGINE_ROOT", "UNREAL_ENGINE_DIR")) {
    $candidate = [string](Get-Item -Path "Env:$envVar" -ErrorAction SilentlyContinue).Value
    if ([string]::IsNullOrWhiteSpace($candidate)) {
      Add-DiagnosticAttempt $attempts "$envVar is unset"
      continue
    }

    Add-DiagnosticAttempt $attempts "$envVar -> '$candidate'"
    if (Test-EngineRoot $candidate) {
      Info "Engine root resolved from ${envVar}: $candidate"
      return $candidate
    }

    Add-DiagnosticAttempt $attempts "$envVar failed engine-root validation"
  }

  if (-not [string]::IsNullOrWhiteSpace($projectContext.EngineAssociation)) {
    Add-DiagnosticAttempt $attempts ".uproject EngineAssociation='$($projectContext.EngineAssociation)'"
  }
  else {
    Add-DiagnosticAttempt $attempts ".uproject has no EngineAssociation value"
  }

  $registryRoot = Get-EngineRootFromRegistryAssociation `
    -EngineAssociation $projectContext.EngineAssociation `
    -Attempts $attempts
  if (-not [string]::IsNullOrWhiteSpace($registryRoot)) {
    Ok "Engine root resolved from registry using EngineAssociation '$($projectContext.EngineAssociation)': $registryRoot"
    return $registryRoot
  }

  $commonInstallRoot = Get-EngineRootFromCommonInstalls `
    -EngineAssociation $projectContext.EngineAssociation `
    -Attempts $attempts
  if (-not [string]::IsNullOrWhiteSpace($commonInstallRoot)) {
    Info "Engine root resolved from common install roots: $commonInstallRoot"
    return $commonInstallRoot
  }

  $attemptLines = if ($attempts.Count -gt 0) {
    $attempts | ForEach-Object { "- $_" }
  }
  else {
    @("- no discovery attempts were recorded")
  }
  $attemptText = $attemptLines -join "`n"

  throw @"
Could not resolve Unreal Engine install path for project-file fallback.

Attempted sources (in order):
$attemptText

Action:
- Re-generate the VS Code workspace in Unreal so it contains the UE install folder under folders[].
- Or set UE_ENGINE_DIR / UE_ENGINE_ROOT / UNREAL_ENGINE_DIR on this machine.
- Or ensure the .uproject EngineAssociation maps to an installed engine in registry.
"@
}

function Get-UProjectProgId {
  # Example: ".uproject=Unreal.ProjectFile" -> returns "Unreal.ProjectFile"
  $assoc = cmd /c assoc .uproject 2>$null
  if (-not $assoc) { return $null }
  ($assoc -replace '^.*=').Trim()
}

$script:LastUVSResolution = $null

function Resolve-UVSPathFromRegistry {
  # Optional explicit override for local troubleshooting or deterministic tests.
  $explicitUvs = [string]$env:UE_SYNC_UVS_PATH
  if (-not [string]::IsNullOrWhiteSpace($explicitUvs)) {
    $resolvedExplicit = Resolve-PathRelativeTo (Get-Location).Path $explicitUvs
    if (Test-Path $resolvedExplicit) {
      return [pscustomobject]@{
        Path    = $resolvedExplicit
        Source  = "UE_SYNC_UVS_PATH"
        Command = "<env override>"
      }
    }
  }

  # Reads the same command Explorer runs for right-click "Generate Visual Studio project files"
  # and extracts UnrealVersionSelector.exe path from it.
  $progId = Get-UProjectProgId
  $candidateShellRoots = @()

  if ($progId) {
    $candidateShellRoots += "Registry::HKEY_CLASSES_ROOT\$progId\shell"
  }
  # common fallback ProgID
  $candidateShellRoots += "Registry::HKEY_CLASSES_ROOT\Unreal.ProjectFile\shell"
  $candidateShellRoots += "Registry::HKEY_CLASSES_ROOT\.uproject\shell"

  foreach ($shellRoot in $candidateShellRoots | Select-Object -Unique) {
    if (-not (Test-Path $shellRoot)) { continue }

    foreach ($verbKey in Get-ChildItem $shellRoot -ErrorAction SilentlyContinue) {
      $cmdKey = Join-Path $verbKey.PSPath "command"
      if (-not (Test-Path $cmdKey)) { continue }

      $cmd = (Get-ItemProperty $cmdKey -ErrorAction SilentlyContinue).'(default)'
      if (-not $cmd) { continue }

      # We only care about verbs that run UnrealVersionSelector.exe /projectfiles.
      if ($cmd -match 'UnrealVersionSelector\.exe"\s+/projectfiles\s+"%1"' -or
        $cmd -match 'UnrealVersionSelector\.exe"\s+/projectfiles') {

        # Extract the exe path between quotes.
        if ($cmd -match '^"(?<exe>[^"]+UnrealVersionSelector\.exe)"') {
          $exe = $Matches.exe
          if (Test-Path $exe) {
            return [pscustomobject]@{
              Path    = $exe
              Source  = "$shellRoot\$($verbKey.PSChildName)"
              Command = $cmd
            }
          }
        }
      }
    }
  }

  return $null
}

function Get-UVSPathFromRegistry {
  $script:LastUVSResolution = Resolve-UVSPathFromRegistry
  if ($script:LastUVSResolution) {
    return [string]$script:LastUVSResolution.Path
  }
  return $null
}

function Resolve-RegenerateFallbackTool([string]$engineRoot) {
  $candidates = @(
    [pscustomobject]@{
      Name = "RunUBT.bat"
      Path = Join-Path $engineRoot "Engine\Build\BatchFiles\RunUBT.bat"
    },
    [pscustomobject]@{
      Name = "Build.bat"
      Path = Join-Path $engineRoot "Engine\Build\BatchFiles\Build.bat"
    }
  )

  foreach ($candidate in $candidates) {
    if (Test-Path $candidate.Path) {
      return [pscustomobject]@{
        Name       = $candidate.Name
        Path       = $candidate.Path
        Candidates = $candidates
      }
    }
  }

  return [pscustomobject]@{
    Name       = $null
    Path       = $null
    Candidates = $candidates
  }
}

function Get-ChangedFileRecords([string]$oldrev, [string]$newrev) {
  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Get-UEToolSuiteUnrealChangedFileRecords" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    return @(Get-UEToolSuiteUnrealChangedFileRecords -OldRev $oldrev -NewRev $newrev)
  }

  if ([string]::IsNullOrWhiteSpace($oldrev) -or [string]::IsNullOrWhiteSpace($newrev)) { return @() }

  $out = git diff --name-status $oldrev $newrev 2>$null
  if ($LASTEXITCODE -ne 0) { return @() }

  $records = @()
  foreach ($line in @($out)) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }

    $parts = @($line -split "`t")
    if ($parts.Count -lt 2) { continue }

    $status = [string]$parts[0]
    if (($status.StartsWith("R") -or $status.StartsWith("C")) -and $parts.Count -ge 3) {
      $records += [pscustomobject]@{
        Status = $status
        Path = [string]$parts[2]
        OldPath = [string]$parts[1]
      }
      continue
    }

    $records += [pscustomobject]@{
      Status = $status
      Path = [string]$parts[1]
      OldPath = $null
    }
  }

  return @($records)
}

function Test-IsUnrealCppPath([string]$Path) {
  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Test-UEToolSuiteUnrealCppPath" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    return (Test-UEToolSuiteUnrealCppPath -Path $Path)
  }

  if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
  return (
    $Path -match '^Source/.*\.(h|hpp|cpp|inl)$' -or
    $Path -match '^Plugins/.*\.(h|hpp|cpp|inl)$'
  )
}

function Test-IsUnrealProjectStructurePath([string]$Path) {
  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Test-UEToolSuiteUnrealProjectStructurePath" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    return (Test-UEToolSuiteUnrealProjectStructurePath -Path $Path)
  }

  if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
  return (
    $Path -match '\.Build\.cs$' -or
    $Path -match '\.Target\.cs$' -or
    $Path -match '\.uproject$' -or
    $Path -match '^Plugins/.*\.uplugin$'
  )
}

function Test-IsAddDeleteOrRenameStatus([string]$Status) {
  if ([string]::IsNullOrWhiteSpace($Status)) { return $false }
  return (
    $Status.StartsWith("A") -or
    $Status.StartsWith("D") -or
    $Status.StartsWith("R")
  )
}

function Test-IsWorkspaceTeamOverlayPath([string]$Path) {
  if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
  $normalized = $Path.Replace('\', '/')
  if ($normalized.StartsWith('./')) { $normalized = $normalized.Substring(2) }
  return $normalized -ieq '.ue-tools/workspace-settings/team.jsonc'
}

function Get-UnrealSyncActionPlan([object[]]$ChangedFileRecords) {
  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Get-UEToolSuiteUnrealSyncActionPlan" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    return (Get-UEToolSuiteUnrealSyncActionPlan -ChangedFileRecords $ChangedFileRecords)
  }

  if (-not $ChangedFileRecords -or $ChangedFileRecords.Count -eq 0) {
    return [pscustomobject]@{
      BuildTriggers = @()
      RegenTriggers = @()
      SettingsTriggers = @()
      ShouldBuild = $false
      ShouldRegen = $false
      ShouldSyncSettings = $false
    }
  }

  $buildTriggers = @()
  $regenTriggers = @()
  $settingsTriggers = @()

  foreach ($record in @($ChangedFileRecords)) {
    $paths = @($record.Path, $record.OldPath) |
      Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
      Sort-Object -Unique

    foreach ($path in $paths) {
      if (Test-IsWorkspaceTeamOverlayPath -Path $path) {
        $settingsTriggers += '.ue-tools/workspace-settings/team.jsonc'
        continue
      }

      if (Test-IsUnrealCppPath -Path $path) {
        $buildTriggers += $path
        if (Test-IsAddDeleteOrRenameStatus -Status $record.Status) {
          $regenTriggers += $path
        }
        continue
      }

      if (Test-IsUnrealProjectStructurePath -Path $path) {
        $buildTriggers += $path
        $regenTriggers += $path
      }
    }
  }

  $buildTriggers = @($buildTriggers | Sort-Object -Unique)
  $regenTriggers = @($regenTriggers | Sort-Object -Unique)
  $settingsTriggers = @($settingsTriggers | Sort-Object -Unique)

  return [pscustomobject]@{
    BuildTriggers = $buildTriggers
    RegenTriggers = $regenTriggers
    SettingsTriggers = $settingsTriggers
    ShouldBuild = ($buildTriggers.Count -gt 0)
    ShouldRegen = ($regenTriggers.Count -gt 0)
    ShouldSyncSettings = ($settingsTriggers.Count -gt 0)
  }
}

function Get-RebuildTriggers([string[]]$ChangedFiles) {
  if (-not $ChangedFiles -or $ChangedFiles.Count -eq 0) {
    return @()
  }

  $triggers = @()

  foreach ($f in $ChangedFiles) {
    if ((Test-IsUnrealCppPath -Path $f) -or (Test-IsUnrealProjectStructurePath -Path $f)) {
      $triggers += $f
      continue
    }
  }

  return ($triggers | Sort-Object -Unique)
}

function Show-UnrealSyncActionPlan($ActionPlan) {
  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Write-UEToolSuiteUnrealSyncActionPlan" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    Write-UEToolSuiteUnrealSyncActionPlan -ActionPlan $ActionPlan -WarnWriter {
      param([string]$Message)
      Warn $Message
    }
    return
  }

  if (-not $ActionPlan -or (-not $ActionPlan.ShouldBuild -and -not $ActionPlan.ShouldRegen -and -not $ActionPlan.ShouldSyncSettings)) {
    return
  }

  $actions = @()
  if ($ActionPlan.ShouldSyncSettings) { $actions += "synchronize VS Code workspace settings" }
  if ($ActionPlan.ShouldRegen) { $actions += "regenerate project files" }
  if ($ActionPlan.ShouldBuild) { $actions += "build the editor" }
  Warn "UE Sync action plan: $($actions -join ' and ')."

  if ($ActionPlan.RegenTriggers.Count -gt 0) {
    Warn "Project-file regeneration triggers:"
    foreach ($t in @($ActionPlan.RegenTriggers)) {
      Warn " - $t"
    }
  }

  if ($ActionPlan.BuildTriggers.Count -gt 0) {
    Warn "Build triggers:"
    foreach ($t in @($ActionPlan.BuildTriggers)) {
      Warn " - $t"
    }
  }

  if (@($ActionPlan.SettingsTriggers).Count -gt 0) {
    Warn "Workspace-settings triggers:"
    foreach ($t in @($ActionPlan.SettingsTriggers)) {
      Warn " - $t"
    }
  }
}

function Invoke-Regenerate-ProjectFiles(
  [string]$uprojectPath,
  [string]$engineRootForFallback,
  [string]$workspacePathOverride
) {
  $uvs = Get-UVSPathFromRegistry
  if (-not $uvs) {
    Warn "UVS not found via registry; using batch-file project-file fallback..."
  }
  else {
    $uvsArgs = @("/projectfiles", $uprojectPath)
    Info "Regenerating project files (context menu UVS)..."
    Text "UVS path: $uvs"
    if ($script:LastUVSResolution -and $script:LastUVSResolution.Source) {
      Text "UVS source: $($script:LastUVSResolution.Source)"
    }
    if ($script:LastUVSResolution -and $script:LastUVSResolution.Command) {
      Text "UVS command: $($script:LastUVSResolution.Command)"
    }
    Text "UVS args: $($uvsArgs -join ' ')"
    Text "UVS cwd : $((Get-Location).Path)"

    $maxAttempts = 2
    if ($env:UE_SYNC_UVS_MAX_ATTEMPTS -as [int]) {
      $maxAttempts = [int]$env:UE_SYNC_UVS_MAX_ATTEMPTS
    }
    if ($maxAttempts -lt 1) {
      $maxAttempts = 1
    }

    $uvsExitCode = -1
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
      try {
        $uvsProcess = Start-Process `
          -FilePath $uvs `
          -ArgumentList @("/projectfiles", "`"$uprojectPath`"") `
          -WorkingDirectory (Split-Path -Path $uprojectPath -Parent) `
          -Wait `
          -PassThru `
          -ErrorAction Stop
        $uvsExitCode = [int]$uvsProcess.ExitCode
      }
      catch {
        Warn "UVS invocation failed on attempt $attempt/${maxAttempts}: $($_.Exception.Message)"
        $uvsExitCode = -1
      }

      if ($uvsExitCode -eq 0) {
        Success "UVS project-file regeneration succeeded."
        return
      }

      if ($attempt -lt $maxAttempts) {
        Warn "UVS returned non-zero exit ($uvsExitCode) on attempt $attempt/$maxAttempts. Retrying..."
        Start-Sleep -Milliseconds 300
      }
    }

    Warn "UVS failed (exit $uvsExitCode) after $maxAttempts attempt(s). Falling back to batch-file project generation..."
  }

  if (-not $engineRootForFallback) {
    Warn "Engine root was not pre-resolved for fallback. Resolving now..."
    $engineRootForFallback = Resolve-EngineRootForBuild $workspacePathOverride $uprojectPath
  }
  Info "Engine (fallback): $engineRootForFallback"

  $fallbackTool = Resolve-RegenerateFallbackTool $engineRootForFallback
  if (-not $fallbackTool.Path) {
    $candidateText = $fallbackTool.Candidates | ForEach-Object { "- $($_.Name): $($_.Path)" }
    throw @"
Cannot run project-file fallback. No supported tool was found under engine root:
$engineRootForFallback

Checked:
$($candidateText -join "`n")
"@
  }

  $regenLogDir = Join-Path (Get-Location).Path "Intermediate\UnrealSync"
  New-Item -ItemType Directory -Force -Path $regenLogDir | Out-Null
  $regenLog = Join-Path $regenLogDir ("ProjectFiles-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))

  $fallbackArgs = @(
    "-projectfiles",
    "-vscode",
    "-project=$uprojectPath",
    "-game",
    "-engine",
    "-log=$regenLog"
  )
  if ($fallbackTool.Name -eq "RunUBT.bat") {
    $fallbackArgs += "-dotnet"
  }

  Info "Regenerating project files (fallback via $($fallbackTool.Name))..."
  Text "Fallback tool: $($fallbackTool.Path)"
  Text "Fallback args: $($fallbackArgs -join ' ')"
  & $fallbackTool.Path @fallbackArgs | Out-Host

  if ($LASTEXITCODE -ne 0) {
    throw "Project-file fallback failed via $($fallbackTool.Name) (exit $LASTEXITCODE). See log: $regenLog"
  }

  Success "Fallback project-file regeneration succeeded."
}


function Build-Target([string]$engineRoot, [string]$uprojectPath, [string]$target, [string]$platform, [string]$config) {
  $buildBat = Join-Path $engineRoot "Engine\Build\BatchFiles\Build.bat"
  if (-not (Test-Path $buildBat)) { throw "Build.bat not found: $buildBat" }

  Info "Building $target ($platform $config) using engine root: $engineRoot"
  & $buildBat $target $platform $config -Project="`"$uprojectPath`"" -WaitMutex | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "Build failed for $target ($platform $config), exit code $LASTEXITCODE." }
}

function Test-BlueprintOnlyProject {
  param([Parameter(Mandatory)]$ProjectContext)

  $declaredModules = @(
    @($ProjectContext.Modules) | Where-Object {
      $null -ne $_ -and
      $_.PSObject.Properties["Name"] -and
      -not [string]::IsNullOrWhiteSpace([string]$_.Name)
    }
  )
  if ($declaredModules.Count -gt 0) {
    return $false
  }

  $sourceRoot = Join-Path $ProjectContext.RepoRoot "Source"
  if (-not (Test-Path -LiteralPath $sourceRoot -PathType Container)) {
    return $true
  }

  $nativeBuildMarkers = @(
    Get-ChildItem -LiteralPath $sourceRoot -Recurse -File -Include "*.Target.cs", "*.Build.cs" -ErrorAction SilentlyContinue
  )
  if ($nativeBuildMarkers.Count -gt 0) {
    return $false
  }

  return $true
}

function Test-GitTrackedPath([string]$RelativePath) {
  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Test-UEToolSuiteUnrealGitTrackedPath" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    return (Test-UEToolSuiteUnrealGitTrackedPath -RelativePath $RelativePath)
  }

  if ([string]::IsNullOrWhiteSpace($RelativePath)) { return $false }
  & git ls-files --error-unmatch -- $RelativePath 2>$null | Out-Null
  return ($LASTEXITCODE -eq 0)
}

function Get-WorkspaceProtectionPaths {
  param(
    [Parameter(Mandatory)]$ProjectContext,
    [string]$WorkspacePathOverride
  )

  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "Get-UEToolSuiteUnrealWorkspaceProtectionPaths" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    return @(Get-UEToolSuiteUnrealWorkspaceProtectionPaths -ProjectContext $ProjectContext -WorkspacePathOverride $WorkspacePathOverride)
  }

  $paths = New-Object System.Collections.Generic.List[string]

  if (-not [string]::IsNullOrWhiteSpace($WorkspacePathOverride)) {
    [void]$paths.Add((Resolve-PathRelativeTo $ProjectContext.RepoRoot $WorkspacePathOverride))
  }

  if (-not [string]::IsNullOrWhiteSpace($ProjectContext.WorkspacePath)) {
    [void]$paths.Add($ProjectContext.WorkspacePath)
  }

  [void]$paths.Add((Join-Path $ProjectContext.RepoRoot "$($ProjectContext.ProjectName).code-workspace"))

  return @(
    $paths.ToArray() |
      Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
      ForEach-Object { [System.IO.Path]::GetFullPath($_) } |
      Sort-Object -Unique
  )
}

function New-ProjectFileArtifactSnapshot {
  param(
    [Parameter(Mandatory)]$ProjectContext,
    [string]$WorkspacePathOverride
  )

  [void](Import-UEToolSuiteCoreModule)
  $moduleFn = Get-Command -Name "New-UEToolSuiteUnrealProjectFileArtifactSnapshot" -ErrorAction SilentlyContinue
  if ($moduleFn) {
    return (New-UEToolSuiteUnrealProjectFileArtifactSnapshot -ProjectContext $ProjectContext -WorkspacePathOverride $WorkspacePathOverride)
  }

  $workspaceSnapshots = @()
  foreach ($workspacePath in @(Get-WorkspaceProtectionPaths -ProjectContext $ProjectContext -WorkspacePathOverride $WorkspacePathOverride)) {
    if (-not (Test-Path -LiteralPath $workspacePath -PathType Leaf)) { continue }

    $workspaceSnapshots += [pscustomobject]@{
      Path = $workspacePath
      Content = Get-Content -LiteralPath $workspacePath -Raw
    }
  }

  $ignorePath = Join-Path $ProjectContext.RepoRoot ".ignore"
  $ignoreExists = Test-Path -LiteralPath $ignorePath -PathType Leaf
  $ignoreTracked = Test-GitTrackedPath -RelativePath ".ignore"

  return [pscustomobject]@{
    WorkspaceSnapshots = @($workspaceSnapshots)
    IgnorePath = $ignorePath
    IgnoreExists = $ignoreExists
    IgnoreTracked = $ignoreTracked
    IgnoreContent = if ($ignoreExists) { Get-Content -LiteralPath $ignorePath -Raw } else { $null }
  }
}

function Restore-ProjectFileArtifactSnapshot {
  param(
    [Parameter(Mandatory)]$Snapshot,
    [Parameter(Mandatory)]$ProjectContext,
    [switch]$SkipSettingsSync
  )

  foreach ($workspaceSnapshot in @($Snapshot.WorkspaceSnapshots)) {
    if (-not $workspaceSnapshot.Existed) {
      if (-not (Test-Path -LiteralPath $workspaceSnapshot.Path -PathType Leaf)) { continue }
      if ($SkipSettingsSync) { Warn "Skipping VS Code workspace settings synchronization by explicit request."; continue }
      try {
        $generatedContent = Get-Content -LiteralPath $workspaceSnapshot.Path -Raw
        $generatedWorkspace = ConvertFrom-UEToolSuiteJsoncText -Text $generatedContent -SourceName $workspaceSnapshot.Path
        [void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $ProjectContext.RepoRoot -WorkspacePath $workspaceSnapshot.Path -PristineOverride $generatedWorkspace -PreviousWorkspaceContent $generatedContent -NonInteractive)
        if(Test-UEToolSuiteSourceControlStaging){Info "Prepared provenance for newly generated workspace; project transaction is still pending: $($workspaceSnapshot.Path)"}
        else{Warn "Initialized provenance for newly generated VS Code workspace: $($workspaceSnapshot.Path)"}
      }
      catch {
        Remove-Item -LiteralPath $workspaceSnapshot.Path -Force -ErrorAction SilentlyContinue
        throw
      }
      continue
    }
    if (-not (Test-Path -LiteralPath $workspaceSnapshot.Path -PathType Leaf)) {
      Write-Utf8NoBomFile -Path $workspaceSnapshot.Path -Content $workspaceSnapshot.Content
      Warn "Restored VS Code workspace file after project-file regeneration: $($workspaceSnapshot.Path)"
      throw "Unreal project-file regeneration removed the selected VS Code workspace instead of regenerating it."
    }

    if ($SkipSettingsSync) {
      Warn "Skipping VS Code workspace settings synchronization by explicit request."
      continue
    }

    try {
      $currentWorkspaceContent = Get-Content -LiteralPath $workspaceSnapshot.Path -Raw
      $generatedWorkspace = ConvertFrom-UEToolSuiteJsoncText -Text $currentWorkspaceContent -SourceName $workspaceSnapshot.Path
      [void](Invoke-UEToolSuiteWorkspaceSync `
        -RepoRoot $ProjectContext.RepoRoot `
        -WorkspacePath $workspaceSnapshot.Path `
        -PristineOverride $generatedWorkspace `
        -PreviousWorkspaceContent $workspaceSnapshot.Content `
        -NonInteractive)
      if(Test-UEToolSuiteSourceControlStaging){Info "Prepared workspace settings; project transaction is still pending: $($workspaceSnapshot.Path)"}
      else{Ok "Reconciled owned VS Code workspace settings after project-file regeneration: $($workspaceSnapshot.Path)"}
    }
    catch {
      Err "Could not reconcile VS Code workspace settings after project-file regeneration. Restoring the pre-regen workspace file and stopping before build."
      Write-Utf8NoBomFile -Path $workspaceSnapshot.Path -Content $workspaceSnapshot.Content
      if ($Snapshot.IgnoreExists) {
        Write-Utf8NoBomFile -Path $Snapshot.IgnorePath -Content $Snapshot.IgnoreContent
      }
      elseif ($Snapshot.IgnoreTracked -and (Test-Path -LiteralPath $Snapshot.IgnorePath -PathType Leaf)) {
        Remove-Item -LiteralPath $Snapshot.IgnorePath -Force
      }
      throw
    }
  }

  if ($Snapshot.IgnoreExists -and (Test-Path -LiteralPath $Snapshot.IgnorePath -PathType Leaf)) {
    $currentIgnoreContent = Get-Content -LiteralPath $Snapshot.IgnorePath -Raw
    if ($currentIgnoreContent -cne $Snapshot.IgnoreContent) {
      Write-Utf8NoBomFile -Path $Snapshot.IgnorePath -Content $Snapshot.IgnoreContent
      Text "Restored .ignore after project-file regeneration to avoid tracked file churn."
    }
  }
  elseif (-not $Snapshot.IgnoreExists -and $Snapshot.IgnoreTracked -and (Test-Path -LiteralPath $Snapshot.IgnorePath -PathType Leaf)) {
    Remove-Item -LiteralPath $Snapshot.IgnorePath -Force
    Info "Removed generated .ignore because it is tracked but did not exist before regeneration."
  }
}

# ---- Main ----
$script:ResolvedRepoRoot = Resolve-UnrealSyncRoot -ExplicitRepoRoot $RepoRoot
Set-Location $script:ResolvedRepoRoot

$manual = $Force -or $CleanGenerated -or $CleanSaved -or $CleanCache -or $NoRegen -or $NoBuild `
  -or ([string]::IsNullOrWhiteSpace($OldRev) -and [string]::IsNullOrWhiteSpace($NewRev))

# If invoked from hook, only run on branch checkouts.
if (-not $manual -and $Flag -ne 1) {
return
}

# Rebase can execute hooks at many internal steps. Keep hook execution silent there.
$reflogAction = [string]$env:GIT_REFLOG_ACTION
if (-not $manual -and $reflogAction -match 'rebase') {
return
}

# Skip silently during active merge/rebase contexts when running from hooks.
if (-not $manual) {
  $gitDirLine = (git rev-parse --git-dir 2>$null | Select-Object -First 1)
  $gitDir = if ($null -eq $gitDirLine) { $null } else { ([string]$gitDirLine).Trim() }
  if ([string]::IsNullOrWhiteSpace($gitDir)) { $gitDir = ".git" }
  if (-not [System.IO.Path]::IsPathRooted($gitDir)) {
    $gitDir = Join-Path (Get-Location).Path $gitDir
  }

  if (
      (Test-Path (Join-Path $gitDir "rebase-apply")) -or
      (Test-Path (Join-Path $gitDir "rebase-merge")) -or
      (Test-Path (Join-Path $gitDir "MERGE_HEAD")) -or
      (Test-Path (Join-Path $gitDir "CHERRY_PICK_HEAD")) -or
      (Test-Path (Join-Path $gitDir "REVERT_HEAD"))
    ) {
return
  }
}

$actionPlan = [pscustomobject]@{
  BuildTriggers = @()
  RegenTriggers = @()
  SettingsTriggers = @()
  ShouldBuild = $Force -and -not $NoBuild
  ShouldRegen = $Force -and -not $NoRegen
  ShouldSyncSettings = $false
}
if (-not $manual) {
  $changedRecords = Get-ChangedFileRecords $OldRev $NewRev
  $actionPlan = Get-UnrealSyncActionPlan $changedRecords
  if (-not $actionPlan.ShouldBuild -and -not $actionPlan.ShouldRegen -and -not $actionPlan.ShouldSyncSettings) {
    # No UE C++/project or Team workspace-settings trigger => no-op, keep hook output clean.
return
  }
}

$projectContext = Get-ProjectContext -RepoRoot $script:ResolvedRepoRoot -UProjectPath $UProjectPath -WorkspacePath $WorkspacePath
$uprojectPath = $projectContext.UProjectPath
$projectName = $projectContext.ProjectName

$shouldRunRegen = -not $NoRegen -and ($manual -or $actionPlan.ShouldRegen)
$shouldRunBuild = -not $NoBuild -and ($manual -or $actionPlan.ShouldBuild)
$settingsOnlyHook = -not $manual -and $actionPlan.ShouldSyncSettings -and -not $shouldRunRegen -and -not $shouldRunBuild

if (-not $SkipSettingsSync -and -not [string]::IsNullOrWhiteSpace([string]$projectContext.WorkspacePath)) {
  [void](Test-UEToolSuiteWorkspaceConfiguration -RepoRoot $projectContext.RepoRoot -WorkspacePath $projectContext.WorkspacePath)
}

if ($shouldRunBuild -and (Test-BlueprintOnlyProject -ProjectContext $projectContext)) {
  Warn "Blueprint-only project detected (no C++ modules/targets). Skipping build step."
  Warn "Add a C++ module first if you want ue-tools build to compile an editor target."
  $shouldRunBuild = $false
}

if ($shouldRunBuild) {
  $selectedBuild = Resolve-UEToolSuiteBuildSelection -RepoRoot $projectContext.RepoRoot -UProjectPath $uprojectPath -WorkspacePath $projectContext.WorkspacePath -Target $Target -Config $Config -Platform $Platform -UseSaved:$manual
  Info "Build selection: $($selectedBuild.Target) $($selectedBuild.Platform) $($selectedBuild.Config)"
}

Info "UProject Path: $uprojectPath"
if (-not $manual) {
  Text "Checking UE sync actions between $OldRev and $NewRev..."
  Show-UnrealSyncActionPlan $actionPlan
}

if (-not $manual) {
  $rootInteractive = Test-EnvTrue $env:UE_SYNC_ROOT_INTERACTIVE
  $hookHasTty = Test-EnvTrue $env:UE_SYNC_HOOK_HAS_TTY
  $isNonInteractive = $NonInteractive.IsPresent -or $settingsOnlyHook
  $promptRequested = $false
  if (-not $isNonInteractive) {
    if ($rootInteractive -and -not $hookHasTty) {
      Warn "Interactive root command detected but this hook has no terminal access. Skipping UE Sync to avoid an unconfirmed rebuild."
return
    }
    elseif ($rootInteractive) {
      # Hook layer captured the original git command as interactive.
      # Prefer prompting even if this child process has detached stdio.
      $promptRequested = $true
    }
    elseif (-not (Test-CanPrompt)) {
      $isNonInteractive = $true
    }
  }

  if (-not $isNonInteractive) {
    $actionDescription = if ($shouldRunRegen -and $shouldRunBuild) {
      "regenerating project files and building the editor"
    }
    elseif ($shouldRunRegen) {
      "regenerating project files"
    }
    elseif ($shouldRunBuild) {
      "building the editor"
    }
    else {
      "the selected UE sync action"
    }

    Info "Would you like to proceed with $actionDescription? (y/n)"
    try {
      $response = Read-Host
    }
    catch {
      if ($promptRequested) {
        Warn "Interactive root command detected but prompt could not be shown. Skipping UE Sync to avoid an unconfirmed rebuild."
return
      }
      $isNonInteractive = $true
      $response = $null
    }

    if ($promptRequested -and [string]::IsNullOrWhiteSpace([string]$response)) {
      Warn "Interactive root command detected but no input was received. Skipping UE Sync to avoid an unconfirmed rebuild."
return
    }
  }

  if (-not $isNonInteractive) {
    $responseText = ([string]$response).Trim()
    if ($responseText -ne 'y' -and $responseText -ne 'Y') {
      Warn "User chose not to proceed. Exiting."
return
    }
  }
  else {
    Warn "Non-interactive execution detected; proceeding without confirmation."
  }
}
else {
  $isNonInteractive = $NonInteractive.IsPresent
  if (-not $isNonInteractive) {
    $isNonInteractive = -not (Test-CanPrompt)
  }
}

if ($DryRun) {
  if (-not $SkipSettingsSync) {
    $settingsContext = if(-not [string]::IsNullOrWhiteSpace([string]$projectContext.WorkspacePath)){Resolve-UEToolSuiteWorkspaceSettingsContext -RepoRoot $projectContext.RepoRoot -WorkspacePath $projectContext.WorkspacePath}else{$null}
    if ($settingsContext -and (Test-Path -LiteralPath $settingsContext.Paths.State -PathType Leaf)) {
      [void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $projectContext.RepoRoot -WorkspacePath $projectContext.WorkspacePath -DryRun -NonInteractive)
    }
    else {
      Info "Workspace settings ledger is missing. Regeneration would initialize it only if the pre/post workspaces are semantically identical; otherwise the workspace would be restored and settings adopt required."
    }
  }
  else {
    Info "Workspace settings synchronization would be skipped by explicit request."
  }
  Info "DryRun enabled. Skipping cleanup/regeneration/build."
return
}

$isPerforce=(Get-UEToolSuiteSourceControlContext $script:ResolvedRepoRoot).Provider -eq 'Perforce'
if($isPerforce -and -not(Test-UEToolSuiteSourceControlStaging)){
  $generatedFolders=@()
  if($shouldRunBuild -or $shouldRunRegen -or $CleanGenerated){$generatedFolders+=@('Binaries','Intermediate','Plugins/.../Binaries','Plugins/.../Intermediate')}
  if($CleanSaved){$generatedFolders+='Saved'}
  if($CleanCache){$generatedFolders+='DerivedDataCache'}
  foreach($folder in $generatedFolders){
    $scope=(ConvertTo-UEToolSuiteP4FileSpec $script:ResolvedRepoRoot).TrimEnd('\','/')+'/'+$folder+'/...'
    $tracked=@(Invoke-UEToolSuiteP4 $script:ResolvedRepoRoot @('fstat','-T','depotFile,headAction,action',$scope) -AllowEmpty | Where-Object {($_.depotFile -and $_.headAction -notin @('delete','move/delete')) -or $_.action})
    if($tracked.Count){throw "Refusing to clean/build depot-tracked generated output under $folder. Review its Perforce tracking before continuing; no generated folders were deleted."}
  }
}

$shouldCleanGeneratedFolders = $shouldRunRegen -or $CleanGenerated -or $CleanSaved -or $CleanCache
if ($shouldCleanGeneratedFolders) {
  Text "Cleaning generated folders..."
  if ($shouldRunRegen -or $CleanGenerated) {
    [void](Remove-IfExists -Path "Binaries" -NonInteractive:$isNonInteractive)
    [void](Remove-IfExists -Path "Intermediate" -NonInteractive:$isNonInteractive)
  }
}
else {
  if ($settingsOnlyHook) {
    Info "Settings-only sync does not clean generated folders."
  }
  else {
    Info "Skipping generated folder cleanup for build-only sync."
  }
}

if ($CleanCache) { [void](Remove-IfExists -Path "DerivedDataCache" -NonInteractive:$isNonInteractive) }
if ($CleanSaved) { [void](Remove-IfExists -Path "Saved" -NonInteractive:$isNonInteractive) }

$engineRoot = $null
if ($shouldRunBuild) {
  $engineRoot = Resolve-EngineRootForBuild $WorkspacePath $uprojectPath
  Info "Engine (build): $engineRoot"
}

$artifactSnapshot = $null
if ($shouldRunRegen) {
  if($isPerforce -and -not(Test-UEToolSuiteSourceControlStaging)){
    $originalRoot=$script:ResolvedRepoRoot
    $relativeProject=[IO.Path]::GetRelativePath($originalRoot,$uprojectPath)
    $relativeWorkspace=if($WorkspacePath){[IO.Path]::GetRelativePath($originalRoot,(Resolve-PathRelativeTo $originalRoot $WorkspacePath))}else{$null}
    if($relativeWorkspace){[void](Resolve-UEToolSuiteContainedPath $originalRoot $relativeWorkspace)}
    $scopes=@(Get-UEToolSuiteUnrealStageScopes $originalRoot $projectName)
    if($relativeWorkspace){$scopes+=@($relativeWorkspace)}
    Invoke-UEToolSuiteStagedMutation -RepoRoot $originalRoot -RelativePaths $scopes -Action {
      param($stageRoot)
      $savedLocation=Get-Location
      try{
        $stagedArgs=@{RepoRoot=$stageRoot;UProjectPath=(Join-Path $stageRoot $relativeProject);Force=$true;NoBuild=$true;NonInteractive=$true;SkipSettingsSync=$SkipSettingsSync}
        if($relativeWorkspace){$stagedArgs.WorkspacePath=Join-Path $stageRoot $relativeWorkspace}
        Invoke-UEToolSuiteUnrealRuntime @stagedArgs
      }finally{$script:ResolvedRepoRoot=$originalRoot;Set-Location -LiteralPath $savedLocation}
    }
    if(-not $SkipSettingsSync){Ok "Applied generated project files and reconciled workspace settings in: $originalRoot"}
    else{Ok "Applied generated project files in: $originalRoot"}
  }else{
  $artifactSnapshot = New-ProjectFileArtifactSnapshot -ProjectContext $projectContext -WorkspacePathOverride $WorkspacePath
  Invoke-Regenerate-ProjectFiles $uprojectPath $engineRoot $WorkspacePath
  if($env:UE_TOOLS_WORKSPACE_DEBUG -eq '1'){Info "Generation staging: $(Test-UEToolSuiteSourceControlStaging); root=$($projectContext.RepoRoot); original=$(Get-UEToolSuiteOriginalPath $projectContext.RepoRoot)"}
  if(Test-UEToolSuiteSourceControlStaging){
    $actualRoot=Get-UEToolSuiteOriginalPath $projectContext.RepoRoot
    foreach($workspaceFile in @(Get-ChildItem -LiteralPath $projectContext.RepoRoot -Filter '*.code-workspace' -File)){
      $content=[IO.File]::ReadAllText($workspaceFile.FullName)
      $translated=Convert-UEToolSuiteStagedText $content $projectContext.RepoRoot $actualRoot
      if($translated -cne $content){[IO.File]::WriteAllText($workspaceFile.FullName,$translated,[Text.UTF8Encoding]::new($false))}
    }
  }
  if ($artifactSnapshot) {
    Restore-ProjectFileArtifactSnapshot -Snapshot $artifactSnapshot -ProjectContext $projectContext -SkipSettingsSync:$SkipSettingsSync
  }
  }
}
else {
  Warn "Skipping project file regeneration..."
  if (-not $SkipSettingsSync -and -not [string]::IsNullOrWhiteSpace([string]$projectContext.WorkspacePath)) {
    try {
      [void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $projectContext.RepoRoot -WorkspacePath $projectContext.WorkspacePath -NonInteractive:$isNonInteractive)
    }
    catch {
      if (-not $manual -and $actionPlan.ShouldSyncSettings) {
        Warn "Workspace settings synchronization failed; the workspace and provenance ledger were not changed."
        Warn "Run: ue settings status -WorkspacePath `"$($projectContext.WorkspacePath)`""
      }
      throw
    }
  }
}

if ($shouldRunBuild) {
  Build-Target $engineRoot $uprojectPath $selectedBuild.Target $selectedBuild.Platform $selectedBuild.Config
}
elseif (-not (Test-UEToolSuiteSourceControlStaging)) {
  Warn "Skipping build..."
}

if(Test-UEToolSuiteSourceControlStaging){Info 'Regeneration plan prepared; project transaction is still pending.'}
else{Success "Done."}
return
}

Export-ModuleMember -Function Invoke-UEToolSuiteUnrealRuntime
