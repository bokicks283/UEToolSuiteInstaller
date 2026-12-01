[CmdletBinding()]
param([switch]$NoCleanup,[switch]$FailFast)

$ErrorActionPreference='Stop'
$repoRoot=Split-Path -Parent $PSScriptRoot
$modulePath=Join-Path $repoRoot 'payload\Scripts\UETools\UEToolSuite.Settings.psm1'
$unrealModulePath=Join-Path $repoRoot 'payload\Scripts\UETools\UEToolSuite.Unreal.psm1'
$resultRoot=Join-Path $PSScriptRoot 'Test-WorkspaceSettingsResults'
$scratch=Join-Path $resultRoot ('run-'+[guid]::NewGuid().ToString('N'))
$passed=0;$failed=0

function Assert-True([string]$Name,[bool]$Condition,[string]$Detail=''){
  if($Condition){$script:passed++;Write-Host "PASS: $Name" -ForegroundColor Green;return}
  $script:failed++;Write-Host "FAIL: $Name $Detail" -ForegroundColor Red;if($FailFast){throw "Assertion failed: $Name"}
}
function Write-JsonFile([string]$Path,$Value){$parent=Split-Path -Parent $Path;if(-not(Test-Path $parent)){New-Item -ItemType Directory -Force -Path $parent|Out-Null};[IO.File]::WriteAllText($Path,(($Value|ConvertTo-Json -Depth 100)+"`n"),[Text.UTF8Encoding]::new($false))}
function Invoke-SettingsCli([string]$RepoRoot,[string[]]$Arguments){
  $launcher=Join-Path $script:repoRoot 'payload\Scripts\ue-tools.ps1'
  $output=& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File $launcher -RepoRoot $RepoRoot settings @Arguments 2>&1|Out-String
  return [pscustomobject]@{ExitCode=$LASTEXITCODE;Output=$output}
}
function Invoke-SettingsCliWithInput([string]$RepoRoot,[string[]]$Arguments,[string[]]$InputLines){
  $startInfo=[Diagnostics.ProcessStartInfo]::new()
  $startInfo.FileName=(Get-Command pwsh).Source
  $startInfo.UseShellExecute=$false;$startInfo.RedirectStandardInput=$true;$startInfo.RedirectStandardOutput=$true;$startInfo.RedirectStandardError=$true;$startInfo.CreateNoWindow=$true
  foreach($argument in @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $script:repoRoot 'payload\Scripts\ue-tools.ps1'),'-RepoRoot',$RepoRoot,'settings')+@($Arguments)){[void]$startInfo.ArgumentList.Add([string]$argument)}
  $process=[Diagnostics.Process]::Start($startInfo);foreach($line in @($InputLines)){$process.StandardInput.WriteLine($line)};$process.StandardInput.Close();$stdout=$process.StandardOutput.ReadToEnd();$stderr=$process.StandardError.ReadToEnd();$process.WaitForExit()
  return [pscustomobject]@{ExitCode=$process.ExitCode;Output=($stdout+$stderr)}
}
function New-Fixture([string]$Name,[string]$Engine='D:\UE_5.8'){
  $root=Join-Path $scratch $Name;New-Item -ItemType Directory -Force -Path $root|Out-Null
  Write-JsonFile (Join-Path $root 'Game.uproject') ([ordered]@{FileVersion=3;EngineAssociation='5.8';Modules=@([ordered]@{Name='Game';Type='Runtime'})})
  $workspace=Join-Path $root 'Game.code-workspace';Write-JsonFile $workspace ([ordered]@{folders=@([ordered]@{path='.'},[ordered]@{path=$Engine});settings=[ordered]@{'ue.generated'='old'};tasks=[ordered]@{tasks=@([ordered]@{label='Generated';type='shell';command='old'})};launch=[ordered]@{configurations=@();compounds=@()};inputs=@()})
  return [pscustomobject]@{Root=$root;Workspace=$workspace}
}

$oldLocal=$env:LOCALAPPDATA;$oldEngine=$env:UE_ENGINE_ROOT
try{
  New-Item -ItemType Directory -Force -Path $scratch|Out-Null;$env:LOCALAPPDATA=Join-Path $scratch 'localappdata'
  $engine=Join-Path $scratch 'UE_5.8';New-Item -ItemType Directory -Force -Path (Join-Path $engine 'Engine\Build\BatchFiles')|Out-Null;New-Item -ItemType File -Force -Path (Join-Path $engine 'Engine\Build\BatchFiles\Build.bat')|Out-Null;$env:UE_ENGINE_ROOT=$engine
  Import-Module $modulePath -Force

  $jsonc=ConvertFrom-UEToolSuiteJsoncText -SourceName test -Text "{ // comment`n `"url`": `"https://example/a//b`", /* block */ `"value`": 2 }"
  Assert-True 'JSONC parser preserves comment markers inside strings' ($jsonc.url -eq 'https://example/a//b' -and $jsonc.value -eq 2)

  $f=New-Fixture 'precedence' $engine;$ctx=Resolve-UEToolSuiteWorkspaceSettingsContext $f.Root $f.Workspace
  $wholeBefore=[ordered]@{settings=[ordered]@{generated=$true}};$wholeAfter=Copy-UEToolSuiteWorkspaceValue $wholeBefore;$wholeAfter.settings['custom']=$true;$wholeOps=Get-UEToolSuiteWorkspaceCaptureOperations $wholeBefore $wholeAfter @('') $ctx
  Assert-True 'empty JSON Pointer captures whole-workspace changes for interactive workflows' (@($wholeOps|Where-Object{$_.op -eq 'set' -and $_.path -eq '/settings/custom'}).Count -eq 1)
  $badPointerRejected=$false;try{[void](Get-UEToolSuiteWorkspaceCaptureOperations $wholeBefore $wholeAfter @('/settings/bad~2escape') $ctx)}catch{$badPointerRejected=$_.Exception.Message -match "must be '~0' or '~1'"}
  Assert-True 'invalid JSON Pointer escapes are rejected with guidance' $badPointerRejected

  $keyedBefore=[ordered]@{launch=[ordered]@{configurations=@([ordered]@{name='Game Debug';type='cppdbg';program='S:\Private\Game.exe';preLaunchTask='Old Build'})}}
  $keyedAfter=Copy-UEToolSuiteWorkspaceValue $keyedBefore;$keyedAfter.launch.configurations[0].preLaunchTask='New Build'
  $keyedOps=@(Get-UEToolSuiteWorkspaceCaptureOperations $keyedBefore $keyedAfter @('/launch/configurations') $ctx)
  Assert-True 'capture owns only a changed property of a named configuration' ($keyedOps.Count -eq 1 -and $keyedOps[0].op -eq 'setKeyedProperty' -and $keyedOps[0].identityValue -eq 'Game Debug' -and $keyedOps[0].propertyPath -eq '/preLaunchTask' -and $keyedOps[0].value -eq 'New Build' -and -not (($keyedOps|ConvertTo-Json -Depth 20) -match 'Private'))
  $keyedLayer=[pscustomobject]@{Scope='Team';Path='test';Overlay=[ordered]@{schemaVersion=1;scope='Team';operations=$keyedOps}}
  $keyedPlan=Get-UEToolSuiteWorkspacePlan $keyedBefore $keyedBefore @($keyedLayer) $ctx
  Assert-True 'keyed property overlay preserves generated sibling fields' (-not $keyedPlan.HasConflicts -and $keyedPlan.Effective.launch.configurations[0].program -eq 'S:\Private\Game.exe' -and $keyedPlan.Effective.launch.configurations[0].preLaunchTask -eq 'New Build')
  $keyedRegenerated=Copy-UEToolSuiteWorkspaceValue $keyedBefore;$keyedRegenerated.launch.configurations[0].program='D:\Other\Game.exe'
  $keyedRegenPlan=Get-UEToolSuiteWorkspacePlan $keyedRegenerated $keyedBefore @($keyedLayer) $ctx
  Assert-True 'unowned keyed sibling can regenerate without conflict' (-not $keyedRegenPlan.HasConflicts -and $keyedRegenPlan.Effective.launch.configurations[0].program -eq 'D:\Other\Game.exe')
  $keyedRegenerated.launch.configurations[0].preLaunchTask='Engine New Build'
  $keyedConflict=Get-UEToolSuiteWorkspacePlan $keyedRegenerated $keyedBefore @($keyedLayer) $ctx
  Assert-True 'regenerated owned keyed property conflicts' $keyedConflict.HasConflicts ((@($keyedConflict.Conflicts)|ConvertTo-Json -Depth 10)+" before=$($keyedBefore.launch.configurations[0].preLaunchTask) after=$($keyedRegenerated.launch.configurations[0].preLaunchTask)")
  $keyedMissing=[ordered]@{launch=[ordered]@{configurations=@()}};$missingRejected=$false
  try{$missingRejected=(Get-UEToolSuiteWorkspacePlan $keyedMissing $keyedBefore @($keyedLayer) $ctx).HasConflicts}catch{$missingRejected=$_.Exception.Message -match 'missing'}
  Assert-True 'missing keyed item stops application' $missingRejected
  $keyedOverlap=[pscustomobject]@{Scope='Team';Path='test';Overlay=[ordered]@{schemaVersion=1;scope='Team';operations=@($keyedOps[0],[ordered]@{op='upsertKeyedItem';path='/launch/configurations';identityKey='name';identityValue='Game Debug';value=$keyedAfter.launch.configurations[0]})}}
  $overlapRejected=$false;try{Assert-UEToolSuiteWorkspaceLayersValid @($keyedOverlap)}catch{$overlapRejected=$_.Exception.Message -match 'Overlapping keyed ownership'}
  Assert-True 'whole item and keyed property ownership cannot overlap' $overlapRejected

  $oldNoAutorun=$env:UE_TOOLS_UNREAL_RUNTIME_NO_AUTORUN
  try{
    $env:UE_TOOLS_UNREAL_RUNTIME_NO_AUTORUN='1';$unrealModule=Import-Module $unrealModulePath -Force -DisableNameChecking -PassThru
    $buildFixture=New-Fixture 'build selection' $engine
    $sourceDir=Join-Path $buildFixture.Root 'Source';New-Item -ItemType Directory -Force -Path $sourceDir|Out-Null
    foreach($name in @('Game','GameEditor')){[IO.File]::WriteAllText((Join-Path $sourceDir "$name.Target.cs"),'// test target',[Text.UTF8Encoding]::new($false))}
    $scriptDir=Join-Path $buildFixture.Root 'Scripts';New-Item -ItemType Directory -Force -Path $scriptDir|Out-Null
    [IO.File]::WriteAllText((Join-Path $scriptDir 'ue-tools.ps1'),'# test launcher',[Text.UTF8Encoding]::new($false))
    $original=Get-Content -LiteralPath $buildFixture.Workspace -Raw
    $generatedBuild=ConvertFrom-UEToolSuiteJsoncText $original $buildFixture.Workspace
    $generatedBuild.tasks.tasks=@([ordered]@{label='GameEditor Win64 DebugGame Build';type='shell';command='Engine\Build\BatchFiles\Build.bat';args=@('GameEditor','Win64','DebugGame',(Join-Path $buildFixture.Root 'Game.uproject'),'-waitmutex');problemMatcher='$msCompile';options=[ordered]@{cwd=$engine}},[ordered]@{label='GameEditor Win64 Development Build';type='shell';command='Engine\Build\BatchFiles\Build.bat';args=@('GameEditor','Win64','Development',(Join-Path $buildFixture.Root 'Game.uproject'),'-waitmutex');problemMatcher='$msCompile';options=[ordered]@{cwd=$engine}})
    $generatedBuild.launch.configurations=@([ordered]@{name='Debug Game';preLaunchTask='GameEditor Win64 DebugGame Build'})
    Write-JsonFile $buildFixture.Workspace $generatedBuild
    $generatedText=Get-Content -LiteralPath $buildFixture.Workspace -Raw
    [void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $buildFixture.Root -WorkspacePath $buildFixture.Workspace -PristineOverride $generatedBuild -PreviousWorkspaceContent $generatedText -NonInteractive)
    $adapted=Read-UEToolSuiteWorkspaceJsonFile $buildFixture.Workspace
    $task=$adapted.tasks.tasks[0]
    Assert-True 'generated debug task uses suite build and preserves launch label' ($task.command -eq 'pwsh' -and $task.args -contains 'DebugGame' -and $task.args -contains 'GameEditor' -and $task.args -contains '-NoRegen' -and $adapted.launch.configurations[0].preLaunchTask -eq $task.label)
    $selected=Set-UEToolSuiteBuildSelection -RepoRoot $buildFixture.Root -Target GameEditor -Config DebugGame
    $saved=Resolve-UEToolSuiteBuildSelection -RepoRoot $buildFixture.Root -UseSaved
    $override=Resolve-UEToolSuiteBuildSelection -RepoRoot $buildFixture.Root -Config Development -UseSaved
    $hookDefault=Resolve-UEToolSuiteBuildSelection -RepoRoot $buildFixture.Root
    Assert-True 'saved selection persists and one-run override leaves it intact' ($selected.Config -eq 'DebugGame' -and $saved.Config -eq 'DebugGame' -and $override.Config -eq 'Development' -and (Get-UEToolSuiteBuildSelection $buildFixture.Root).config -eq 'DebugGame')
    Assert-True 'hook selection ignores private saved default' ($hookDefault.Target -eq 'GameEditor' -and $hookDefault.Config -eq 'Development')
    $invalidRejected=$false;try{[void](Resolve-UEToolSuiteBuildSelection -RepoRoot $buildFixture.Root -Target Missing -Config DebugGame)}catch{$invalidRejected=$_.Exception.Message -match 'Available targets'}
    Assert-True 'unknown target reports available choices' $invalidRejected
    $invalidConfigRejected=$false;try{[void](Resolve-UEToolSuiteBuildSelection -RepoRoot $buildFixture.Root -Target GameEditor -Config Shipping)}catch{$invalidConfigRejected=$_.Exception.Message -match 'Available: DebugGame, Development'}
    Assert-True 'generated Editor choices reject unavailable configuration' $invalidConfigRejected
    $launcher=Join-Path $script:repoRoot 'payload\Scripts\ue-tools.ps1'
    $choiceOutput=(& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File $launcher -RepoRoot $buildFixture.Root build choices 2>&1 | Out-String);$choiceCode=$LASTEXITCODE
    Assert-True 'public build choices lists project targets' ($choiceCode -eq 0 -and $choiceOutput -match 'GameEditor:') $choiceOutput
    $useOutput=(& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File $launcher -RepoRoot $buildFixture.Root build use -Target Game -Config DebugGame 2>&1 | Out-String);$useCode=$LASTEXITCODE
    $showOutput=(& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File $launcher -RepoRoot $buildFixture.Root build show 2>&1 | Out-String);$showCode=$LASTEXITCODE
    Assert-True 'public build use persists selection and show reports it' ($useCode -eq 0 -and $showCode -eq 0 -and $showOutput -match 'Game Win64 DebugGame') ($useOutput+$showOutput)
    $teamPath='.ue-tools/workspace-settings/team.jsonc'
    $teamPlans=@(
      Get-UEToolSuiteUnrealSyncActionPlan @([pscustomobject]@{Status='A';Path=$teamPath;OldPath=$null})
      Get-UEToolSuiteUnrealSyncActionPlan @([pscustomobject]@{Status='M';Path=$teamPath;OldPath=$null})
      Get-UEToolSuiteUnrealSyncActionPlan @([pscustomobject]@{Status='D';Path=$teamPath;OldPath=$null})
      Get-UEToolSuiteUnrealSyncActionPlan @([pscustomobject]@{Status='R100';Path='archive/team.jsonc';OldPath=$teamPath})
    )
    $unrelatedPlan=Get-UEToolSuiteUnrealSyncActionPlan @([pscustomobject]@{Status='M';Path='README.md';OldPath=$null})
    $teamTriggerContract=@($teamPlans|Where-Object{-not$_.ShouldSyncSettings-or$_.ShouldBuild-or$_.ShouldRegen-or@($_.SettingsTriggers).Count-ne1}).Count-eq0-and-not$unrelatedPlan.ShouldSyncSettings
    Assert-True 'Team overlay create, modify, delete, and rename are settings-only hook triggers' $teamTriggerContract
  }
  finally{if([string]::IsNullOrEmpty($oldNoAutorun)){Remove-Item Env:UE_TOOLS_UNREAL_RUNTIME_NO_AUTORUN -ErrorAction SilentlyContinue}else{$env:UE_TOOLS_UNREAL_RUNTIME_NO_AUTORUN=$oldNoAutorun}}
  Write-JsonFile $ctx.Paths.Team ([ordered]@{schemaVersion=1;scope='Team';operations=@([ordered]@{op='set';path='/settings/editor.formatOnSave';value=$true},[ordered]@{op='addStringItem';path='/extensions/recommendations';value='team.extension'},[ordered]@{op='upsertKeyedItem';path='/launch/compounds';identityKey='name';identityValue='Team Compound';value=[ordered]@{name='Team Compound';configurations=@('Team Launch')}},[ordered]@{op='upsertKeyedItem';path='/inputs';identityKey='id';identityValue='teamInput';value=[ordered]@{id='teamInput';type='promptString'}},[ordered]@{op='removeSemantic';path='/folders';selector='activeUnrealEngineRoot'},[ordered]@{op='removeKeyedItem';path='/tasks/tasks';identityKey='label';identityValue='Generated'})})
  Write-JsonFile $ctx.Paths.User ([ordered]@{schemaVersion=1;scope='User';operations=@([ordered]@{op='set';path='/settings/editor.fontSize';value=15})})
  Write-JsonFile $ctx.Paths.Project ([ordered]@{schemaVersion=1;scope='Project';operations=@([ordered]@{op='set';path='/settings/editor.fontSize';value=17})})
  $before=Get-Content $f.Workspace -Raw;[void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $f.Root -WorkspacePath $f.Workspace -PreviousWorkspaceContent $before -NonInteractive)
  $effective=Read-UEToolSuiteWorkspaceJsonFile $f.Workspace
  Assert-True 'team/user/project precedence applies' ($effective.settings.'editor.formatOnSave' -eq $true -and $effective.settings.'editor.fontSize' -eq 17)
  Assert-True 'semantic Engine removal removes only Engine folder' (@($effective.folders).Count -eq 1 -and $effective.folders[0].path -eq '.')
  Assert-True 'keyed removal tombstone applies' (@($effective.tasks.tasks).Count -eq 0)
  Assert-True 'string arrays, compounds, and inputs use identity-aware operations' (@($effective.extensions.recommendations) -contains 'team.extension' -and @($effective.launch.compounds|Where-Object name -eq 'Team Compound').Count -eq 1 -and @($effective.inputs|Where-Object id -eq 'teamInput').Count -eq 1)
  $state=Read-UEToolSuiteWorkspaceJsonFile $ctx.Paths.State;Assert-True 'ledger stores pristine and effective snapshots' ($state.pristine.folders.Count -eq 2 -and $state.effective.folders.Count -eq 1)

  $regenerated=Copy-UEToolSuiteWorkspaceValue $state.pristine;$regenerated['future']=[ordered]@{nested=42};$regenerated.settings.Remove('ue.generated');$regenerated.tasks.tasks=@([ordered]@{label='Generated';type='shell';command='new'},[ordered]@{label='Future';type='shell';command='future'})
  [void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $f.Root -WorkspacePath $f.Workspace -PristineOverride $regenerated -PreviousWorkspaceContent (Get-Content $f.Workspace -Raw) -NonInteractive)
  $afterRegen=Read-UEToolSuiteWorkspaceJsonFile $f.Workspace
  Assert-True 'new UE fields and array entries survive while obsolete unowned fields disappear' ($afterRegen.future.nested -eq 42 -and -not $afterRegen.settings.Contains('ue.generated') -and @($afterRegen.tasks.tasks|Where-Object label -eq Future).Count -eq 1)
  Assert-True 'removal tombstones reapply without conflict' (@($afterRegen.tasks.tasks|Where-Object label -eq Generated).Count -eq 0 -and @($afterRegen.folders).Count -eq 1)

  $sameBytes=[IO.File]::ReadAllBytes($f.Workspace);$sameStateBytes=[IO.File]::ReadAllBytes($ctx.Paths.State);[void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $f.Root -WorkspacePath $f.Workspace -NonInteractive);$sameBytes2=[IO.File]::ReadAllBytes($f.Workspace);$sameStateBytes2=[IO.File]::ReadAllBytes($ctx.Paths.State)
  Assert-True 'idempotent semantic no-op does not rewrite workspace or state' ([Convert]::ToBase64String($sameBytes) -eq [Convert]::ToBase64String($sameBytes2) -and [Convert]::ToBase64String($sameStateBytes) -eq [Convert]::ToBase64String($sameStateBytes2))

  $conflict=Copy-UEToolSuiteWorkspaceValue $regenerated;$conflict.settings['editor.formatOnSave']=$false;$threw=$false;try{[void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $f.Root -WorkspacePath $f.Workspace -PristineOverride $conflict -PreviousWorkspaceContent (Get-Content $f.Workspace -Raw) -NonInteractive)}catch{$threw=$_.Exception.Message -match 'conflict'}
  Assert-True 'UE change to owned value produces no-write conflict' $threw

  if(Test-Path -LiteralPath $ctx.Paths.User){Remove-Item -LiteralPath $ctx.Paths.User -Force}
  $capture=New-Fixture 'capture' $engine;$captureBefore=Get-Content $capture.Workspace -Raw;[void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $capture.Root -WorkspacePath $capture.Workspace -PreviousWorkspaceContent $captureBefore -NonInteractive);$live=Read-UEToolSuiteWorkspaceJsonFile $capture.Workspace;$live.folders=@($live.folders|Where-Object{$_.path -eq '.'});Write-JsonFile $capture.Workspace $live;$captureCtx=Resolve-UEToolSuiteWorkspaceSettingsContext $capture.Root $capture.Workspace
  $interactiveCapture=Invoke-SettingsCliWithInput $capture.Root @('capture','-WorkspacePath','.\Game.code-workspace','-Scope','Team','-DryRun') @('all')
  Assert-True 'interactive whole-workspace capture detects a removed Engine folder' ($interactiveCapture.ExitCode -eq 0 -and $interactiveCapture.Output -match 'REMOVAL removeSemantic /folders' -and $interactiveCapture.Output -match 'Capture \[Team\]: removeSemantic /folders' -and -not(Test-Path $captureCtx.Paths.Team)) $interactiveCapture.Output
  Invoke-UEToolSuiteWorkspaceCapture -RepoRoot $capture.Root -WorkspacePath $capture.Workspace -Scope Team -Path /folders -NonInteractive;$capturedOverlay=Read-UEToolSuiteWorkspaceJsonFile $captureCtx.Paths.Team
  Assert-True 'capture records portable Engine removal rather than absolute path' (@($capturedOverlay.operations|Where-Object{$_.op -eq 'removeSemantic' -and $_.selector -eq 'activeUnrealEngineRoot'}).Count -eq 1 -and (Get-Content $captureCtx.Paths.Team -Raw) -notmatch [regex]::Escape($engine))

  $launchCapture=New-Fixture 'launch-capture' $engine
  $launchPristine=Read-UEToolSuiteWorkspaceJsonFile $launchCapture.Workspace
  $launchPristine.launch.configurations=@([ordered]@{name='Game Debug';type='cppdbg';program='S:\Private\Game.exe';preLaunchTask='Old Build'})
  Write-JsonFile $launchCapture.Workspace $launchPristine
  [void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $launchCapture.Root -WorkspacePath $launchCapture.Workspace -PreviousWorkspaceContent (Get-Content -LiteralPath $launchCapture.Workspace -Raw) -NonInteractive)
  $launchEdited=Read-UEToolSuiteWorkspaceJsonFile $launchCapture.Workspace;$launchEdited.launch.configurations[0].preLaunchTask='New Build';Write-JsonFile $launchCapture.Workspace $launchEdited
  Invoke-UEToolSuiteWorkspaceCapture -RepoRoot $launchCapture.Root -WorkspacePath $launchCapture.Workspace -Scope Team -Path /launch/configurations -NonInteractive
  $launchContext=Resolve-UEToolSuiteWorkspaceSettingsContext $launchCapture.Root $launchCapture.Workspace
  $launchOverlay=Read-UEToolSuiteWorkspaceJsonFile $launchContext.Paths.Team
  $launchEffective=Read-UEToolSuiteWorkspaceJsonFile $launchCapture.Workspace
  Assert-True 'Team capture persists only named launch property through public workflow' (@($launchOverlay.operations).Count -eq 1 -and $launchOverlay.operations[0].op -eq 'setKeyedProperty' -and $launchEffective.launch.configurations[0].preLaunchTask -eq 'New Build' -and (Get-Content -LiteralPath $launchContext.Paths.Team -Raw) -notmatch 'S:\\Private')

  $private=New-Fixture 'privacy' $engine;$privateCtx=Resolve-UEToolSuiteWorkspaceSettingsContext $private.Root $private.Workspace;Write-JsonFile $privateCtx.Paths.Team ([ordered]@{schemaVersion=1;scope='Team';operations=@([ordered]@{op='set';path='/settings/tool.path';value='C:\Private\tool.exe'})});$rejected=$false;try{Assert-UEToolSuiteWorkspaceLayersValid (Get-UEToolSuiteWorkspaceLayers $privateCtx)}catch{$rejected=$true};Assert-True 'team layer rejects machine absolute path' $rejected
  Write-JsonFile $privateCtx.Paths.Team ([ordered]@{schemaVersion=1;scope='Team';operations=@()});Write-JsonFile $privateCtx.Paths.User ([ordered]@{schemaVersion=1;scope='User';operations=@([ordered]@{op='set';path='/settings/tool.path';value='C:\Private\tool.exe'})});$accepted=$true;try{Assert-UEToolSuiteWorkspaceLayersValid (Get-UEToolSuiteWorkspaceLayers $privateCtx)}catch{$accepted=$false};Assert-True 'user layer permits machine absolute path' $accepted

  $unknownRejected=$false;try{Get-UEToolSuiteWorkspaceCaptureOperations ([ordered]@{custom=@([ordered]@{x=1})}) ([ordered]@{custom=@([ordered]@{x=2})}) @('/custom') $privateCtx|Out-Null}catch{$unknownRejected=$true};Assert-True 'unknown object-array shape requires explicit strategy' $unknownRejected

  Write-JsonFile $privateCtx.Paths.Team ([ordered]@{schemaVersion=1;scope='Team';operations=@([ordered]@{op='set';path='/settings/editor';value='team'})});Write-JsonFile $privateCtx.Paths.User ([ordered]@{schemaVersion=1;scope='User';operations=@([ordered]@{op='set';path='/settings/editor/fontSize';value=14})});$overlapRejected=$false;try{Assert-UEToolSuiteWorkspaceLayersValid (Get-UEToolSuiteWorkspaceLayers $privateCtx)}catch{$overlapRejected=$true};Assert-True 'overlapping incompatible property ownership is rejected' $overlapRejected

  $adoptBefore=[ordered]@{folders=@([ordered]@{path='.'},[ordered]@{path=$engine});settings=[ordered]@{generated='old'};tasks=[ordered]@{tasks=@([ordered]@{label='Generated';command='old'})}}
  $adoptAfter=[ordered]@{folders=@([ordered]@{path='.'});settings=[ordered]@{generated='custom';added=$true};tasks=[ordered]@{tasks=@()}}
  $adoptOps=Get-UEToolSuiteWorkspaceCaptureOperations $adoptBefore $adoptAfter @('/folders','/settings','/tasks/tasks') $privateCtx
  Assert-True 'adoption diff detects additions, modifications, and keyed removals' (@($adoptOps|Where-Object op -eq 'removeSemantic').Count -eq 1 -and @($adoptOps|Where-Object{$_.op -eq 'set' -and $_.path -eq '/settings/generated'}).Count -eq 1 -and @($adoptOps|Where-Object{$_.op -eq 'set' -and $_.path -eq '/settings/added'}).Count -eq 1 -and @($adoptOps|Where-Object op -eq 'removeKeyedItem').Count -eq 1)

  $adoptDry=New-Fixture 'adopt-dry-run' $engine;$adoptDryCtx=Resolve-UEToolSuiteWorkspaceSettingsContext $adoptDry.Root $adoptDry.Workspace;$adoptDryBytes=[IO.File]::ReadAllBytes($adoptDry.Workspace);$adoptDryUserBytes=if(Test-Path $adoptDryCtx.Paths.User){[IO.File]::ReadAllBytes($adoptDryCtx.Paths.User)}else{$null};Invoke-UEToolSuiteWorkspaceAdopt -RepoRoot $adoptDry.Root -WorkspacePath $adoptDry.Workspace -Scope User -Path /settings -DryRun -NonInteractive|Out-Null
  $adoptDryUserUnchanged=if($null-eq$adoptDryUserBytes){-not(Test-Path $adoptDryCtx.Paths.User)}else{[Convert]::ToBase64String($adoptDryUserBytes)-eq[Convert]::ToBase64String([IO.File]::ReadAllBytes($adoptDryCtx.Paths.User))};Assert-True 'adoption dry run does not change workspace, overlay, or ledger' ([Convert]::ToBase64String($adoptDryBytes) -eq [Convert]::ToBase64String([IO.File]::ReadAllBytes($adoptDry.Workspace)) -and $adoptDryUserUnchanged -and -not(Test-Path $adoptDryCtx.Paths.State))

  Write-JsonFile $privateCtx.Paths.Team ([ordered]@{schemaVersion=1;scope='Team';operations=@()});Write-JsonFile $privateCtx.Paths.User ([ordered]@{schemaVersion=1;scope='User';operations=@()})
  $relative=New-Fixture 'relative-case' '..\UE_5.8\ENGINE\';$relativeCtx=Resolve-UEToolSuiteWorkspaceSettingsContext $relative.Root $relative.Workspace;Write-JsonFile $relativeCtx.Paths.Team ([ordered]@{schemaVersion=1;scope='Team';operations=@([ordered]@{op='removeSemantic';path='/folders';selector='activeUnrealEngineRoot'})});$relativeBefore=Get-Content $relative.Workspace -Raw;[void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $relative.Root -WorkspacePath $relative.Workspace -PreviousWorkspaceContent $relativeBefore -NonInteractive);$relativeLive=Read-UEToolSuiteWorkspaceJsonFile $relative.Workspace
  Assert-True 'Engine selector normalizes relative paths, case, separators, and trailing separators' (@($relativeLive.folders).Count -eq 1)

  $ambiguous=New-Fixture 'ambiguous' $engine;$ambiguousLive=Read-UEToolSuiteWorkspaceJsonFile $ambiguous.Workspace;$ambiguousLive.folders+= [ordered]@{path=(Join-Path $engine 'Engine')};Write-JsonFile $ambiguous.Workspace $ambiguousLive;$ambiguousCtx=Resolve-UEToolSuiteWorkspaceSettingsContext $ambiguous.Root $ambiguous.Workspace;Write-JsonFile $ambiguousCtx.Paths.Team ([ordered]@{schemaVersion=1;scope='Team';operations=@([ordered]@{op='removeSemantic';path='/folders';selector='activeUnrealEngineRoot'})});$ambiguousThrew=$false;try{[void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $ambiguous.Root -WorkspacePath $ambiguous.Workspace -PreviousWorkspaceContent (Get-Content $ambiguous.Workspace -Raw) -NonInteractive)}catch{$ambiguousThrew=$_.Exception.Message -match 'matched 2'};Assert-True 'ambiguous Engine selector stops before write' $ambiguousThrew

  if(Test-Path $ctx.Paths.User){Remove-Item $ctx.Paths.User -Force};$externalState=Read-UEToolSuiteWorkspaceJsonFile $ctx.Paths.State;$externalWorkspace=Copy-UEToolSuiteWorkspaceValue $externalState.pristine;Write-JsonFile $f.Workspace $externalWorkspace
  $noRegenOutput=& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'payload\Scripts\ue-tools.ps1') -RepoRoot $f.Root build -NoRegen -NoBuild -NonInteractive -WorkspacePath $f.Workspace 2>&1|Out-String;$afterNoRegen=Read-UEToolSuiteWorkspaceJsonFile $f.Workspace
  Assert-True '-NoRegen still synchronizes workspace settings' ($LASTEXITCODE -eq 0 -and @($afterNoRegen.folders).Count -eq 1) $noRegenOutput
  Write-JsonFile $f.Workspace $externalWorkspace;$skipOutput=& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'payload\Scripts\ue-tools.ps1') -RepoRoot $f.Root build -NoRegen -NoBuild -NonInteractive -SkipSettingsSync -WorkspacePath $f.Workspace 2>&1|Out-String;$afterSkip=Read-UEToolSuiteWorkspaceJsonFile $f.Workspace
  Assert-True '-SkipSettingsSync is the explicit opt-out' ($LASTEXITCODE -eq 0 -and @($afterSkip.folders).Count -eq 2) $skipOutput

  $helpOutput=& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'payload\Scripts\ue-tools.ps1') -RepoRoot $f.Root settings sync help 2>&1 | Out-String
  Assert-True 'command-first settings help dispatches' ($LASTEXITCODE -eq 0 -and $helpOutput -match 'Usage: ue settings sync') $helpOutput

  $settingsOverview=& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'payload\Scripts\ue-tools.ps1') -RepoRoot $f.Root help settings 2>&1 | Out-String
  Assert-True 'settings overview help lists every command and supported help form' ($LASTEXITCODE -eq 0 -and $settingsOverview -match 'Commands:' -and $settingsOverview -match 'sync' -and $settingsOverview -match 'capture' -and $settingsOverview -match 'adopt' -and $settingsOverview -match 'status' -and $settingsOverview -match 'ue help settings <command>') $settingsOverview

  foreach($helpCommand in @('sync','capture','adopt','initialize','status')){
    $nestedHelp=& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'payload\Scripts\ue-tools.ps1') -RepoRoot $f.Root help settings $helpCommand 2>&1 | Out-String;$nestedExit=$LASTEXITCODE
    $settingsHelp=& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'payload\Scripts\ue-tools.ps1') -RepoRoot $f.Root settings help $helpCommand 2>&1 | Out-String;$settingsHelpExit=$LASTEXITCODE
    $commandHelp=& pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'payload\Scripts\ue-tools.ps1') -RepoRoot $f.Root settings $helpCommand help 2>&1 | Out-String;$commandExit=$LASTEXITCODE
    $completeHelp=$nestedExit-eq0-and$settingsHelpExit-eq0-and$commandExit-eq0-and$nestedHelp-match[regex]::Escape("Usage: ue settings $helpCommand")-and$nestedHelp-match'What it does:'-and$nestedHelp-match'Options:'-and$nestedHelp-match'Examples:'-and$nestedHelp.Trim()-eq$settingsHelp.Trim()-and$nestedHelp.Trim()-eq$commandHelp.Trim()
    Assert-True "all help routes are complete for settings $helpCommand" $completeHelp ($nestedHelp+$settingsHelp+$commandHelp)
  }

  $cli=New-Fixture 'public-cli' $engine;$cliCtx=Resolve-UEToolSuiteWorkspaceSettingsContext $cli.Root $cli.Workspace;Write-JsonFile $cliCtx.Paths.Team ([ordered]@{schemaVersion=1;scope='Team';operations=@([ordered]@{op='removeSemantic';path='/folders';selector='activeUnrealEngineRoot'})});$cliBefore=Get-Content $cli.Workspace -Raw;[void](Invoke-UEToolSuiteWorkspaceSync -RepoRoot $cli.Root -WorkspacePath $cli.Workspace -PreviousWorkspaceContent $cliBefore -NonInteractive);$cliState=Read-UEToolSuiteWorkspaceJsonFile $cliCtx.Paths.State;Write-JsonFile $cli.Workspace $cliState.pristine
  $publicSync=Invoke-SettingsCli $cli.Root @('sync','-WorkspacePath','.\Game.code-workspace','-NonInteractive');$publicSyncWorkspace=Read-UEToolSuiteWorkspaceJsonFile $cli.Workspace
  Assert-True 'public settings sync accepts WorkspacePath without leaking capture-only Path' ($publicSync.ExitCode -eq 0 -and @($publicSyncWorkspace.folders).Count -eq 1) $publicSync.Output

  $publicStatus=Invoke-SettingsCli $cli.Root @('status','-WorkspacePath','.\Game.code-workspace')
  Assert-True 'public settings status accepts a relative WorkspacePath' ($publicStatus.ExitCode -eq 0 -and $publicStatus.Output -match 'Drift: none' -and $publicStatus.Output -match 'Conflicts: 0') $publicStatus.Output

  $cliLive=Read-UEToolSuiteWorkspaceJsonFile $cli.Workspace;$cliLive.settings['public.one']=$true;$cliLive.settings['public.two']=2;Write-JsonFile $cli.Workspace $cliLive
  $publicCapture=Invoke-SettingsCli $cli.Root @('capture','-WorkspacePath','.\Game.code-workspace','-Scope','Project','-Path','/settings/public.one','-Path','/settings/public.two','-DryRun','-NonInteractive')
  Assert-True 'public settings capture accepts repeated Path options' ($publicCapture.ExitCode -eq 0 -and $publicCapture.Output -match '/settings/public.one' -and $publicCapture.Output -match '/settings/public.two' -and -not(Test-Path $cliCtx.Paths.Project)) $publicCapture.Output

  $invalidSyncOption=Invoke-SettingsCli $cli.Root @('sync','-WorkspacePath','.\Game.code-workspace','-Path','/folders')
  Assert-True 'public settings commands reject options with command-specific guidance' ($invalidSyncOption.ExitCode -eq 1 -and $invalidSyncOption.Output -match "Option '-Path' is not valid for 'settings sync'" -and $invalidSyncOption.Output -notmatch 'parameter cannot be found') $invalidSyncOption.Output

  $publicAdoptFixture=New-Fixture 'public-adopt' $engine;$publicAdopt=Invoke-SettingsCli $publicAdoptFixture.Root @('adopt','-WorkspacePath','.\Game.code-workspace','-Scope','User','-Path','/settings','-DryRun','-NonInteractive')
  Assert-True 'public settings adopt dry run binds all documented options' ($publicAdopt.ExitCode -eq 0 -and $publicAdopt.Output -match 'Adoption scope: User' -and $publicAdopt.Output -match 'Dry run did not regenerate') $publicAdopt.Output

  $initializeEmpty=New-Fixture 'initialize-without-saved' $engine
  Write-JsonFile (Join-Path $initializeEmpty.Root '.ue-tools/local/workspace-profile.json') ([ordered]@{profileId='empty-init-fixture'})
  $initializeContext=Resolve-UEToolSuiteWorkspaceSettingsContext $initializeEmpty.Root $initializeEmpty.Workspace
  $initializeLayers=Get-UEToolSuiteWorkspaceLayers $initializeContext
  foreach($layer in $initializeLayers){if(Test-Path -LiteralPath $layer.Path){throw 'Expected isolated empty initialization layers'}}
  $initializeResult=Invoke-SettingsCli $initializeEmpty.Root @('initialize','-DryRun','-NonInteractive')
  Assert-True 'initialization refuses to discard defaults without saved operations' ($initializeResult.ExitCode -ne 0 -and $initializeResult.Output -match 'No saved workspace operations') $initializeResult.Output

  $malformedStateFixture=New-Fixture 'malformed-state' $engine;$malformedStateCtx=Resolve-UEToolSuiteWorkspaceSettingsContext $malformedStateFixture.Root $malformedStateFixture.Workspace;Write-JsonFile $malformedStateCtx.Paths.State ([ordered]@{schemaVersion=1;workspaceId=$malformedStateCtx.Paths.WorkspaceId;workspacePath=$malformedStateCtx.WorkspacePath});$malformedStateRejected=$false;try{Invoke-UEToolSuiteWorkspaceStatus -RepoRoot $malformedStateFixture.Root -WorkspacePath $malformedStateFixture.Workspace|Out-Null}catch{$malformedStateRejected=$_.Exception.Message -match "'pristine' must be a workspace object"}
  Assert-True 'malformed provenance ledger fails with actionable field guidance' $malformedStateRejected

  $staleStateFixture=New-Fixture 'stale-state' $engine;$staleStateCtx=Resolve-UEToolSuiteWorkspaceSettingsContext $staleStateFixture.Root $staleStateFixture.Workspace;Write-JsonFile $staleStateCtx.Paths.State ([ordered]@{schemaVersion=1;workspaceId='wrong-workspace';workspacePath=$staleStateCtx.WorkspacePath;pristine=[ordered]@{};effective=[ordered]@{}});$staleStateRejected=$false;try{Invoke-UEToolSuiteWorkspaceStatus -RepoRoot $staleStateFixture.Root -WorkspacePath $staleStateFixture.Workspace|Out-Null}catch{$staleStateRejected=$_.Exception.Message -match 'workspaceId does not match' -and $_.Exception.Message -match 'settings adopt'}
  Assert-True 'stale provenance ledger fails with recovery guidance' $staleStateRejected
}
finally{$env:LOCALAPPDATA=$oldLocal;$env:UE_ENGINE_ROOT=$oldEngine;if(-not$NoCleanup -and (Test-Path $scratch)){Remove-Item -LiteralPath $scratch -Recurse -Force}}

Write-Host "PASS=$passed FAIL=$failed"
if($failed -gt 0){exit 1}
