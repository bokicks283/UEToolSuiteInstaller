[CmdletBinding()]
param([switch]$FailFast)
$ErrorActionPreference='Stop'
$repoRoot=Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'TestSupport/UEProjectFixtures.ps1')
. (Join-Path $PSScriptRoot 'TestSupport/PerforceFixtures.ps1')
$scratch=New-TestScratchRoot -Prefix 'uetools perforce workspace'
$saved=@{};$fixture=$null;$location=Get-Location
foreach($name in @('LOCALAPPDATA','P4CHARSET','P4PORT','P4USER','P4CLIENT','P4CONFIG','P4IGNORE','P4PASSWD','P4TICKETS','P4TRUST','UE_SYNC_UVS_PATH','UE_ENGINE_DIR','UE_TOOLS_WORKSPACE_DEBUG','UE_TOOLS_TEST_GENERATE_IGNORED_AUTHOR','UE_TOOLS_TEST_FAIL_GENERATION')){$saved[$name]=[Environment]::GetEnvironmentVariable($name,'Process')}
try{
  $settingsModule=Import-Module (Join-Path $repoRoot 'payload/Scripts/UETools/UEToolSuite.Settings.psm1') -Force -DisableNameChecking -PassThru
  $same=& $settingsModule {Test-UEToolSuiteWorkspaceValueEqual ([ordered]@{a=1;b=[ordered]@{x=$false;y=@()}}) ([ordered]@{b=[ordered]@{y=@();x=$false};a=1})}
  if(-not $same){throw 'Workspace equality treated JSON object property order as a customization.'}
  $different=& $settingsModule {(Test-UEToolSuiteWorkspaceValueEqual @(1,2) @(2,1)) -or (Test-UEToolSuiteWorkspaceValueEqual $false 'false') -or (Test-UEToolSuiteWorkspaceValueEqual @() $null)}
  if($different){throw 'Workspace equality lost array ordering or distinct JSON values.'}
  Write-Host '[PASS] Workspace comparison ignores only object-key ordering and preserves arrays/value types'
  $fixture=New-TestPerforceFixture $scratch
  $env:UE_TOOLS_WORKSPACE_DEBUG='1'
  $env:LOCALAPPDATA=Join-Path $scratch 'Local App Data';New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force|Out-Null
  $env:P4CHARSET='utf8';$env:P4PORT=$fixture.Port;$env:P4USER=$fixture.User;$env:P4CLIENT=$fixture.ClientA;$env:P4CONFIG='.p4config';$env:P4IGNORE='.p4ignore';$env:P4PASSWD=$null
  $env:P4TICKETS=Join-Path $scratch 'tickets';$env:P4TRUST=Join-Path $scratch 'trust'
  $entrypoint=Join-Path $repoRoot 'payload/Scripts/ue-tools.ps1'
  Import-Module (Join-Path $repoRoot 'payload/Scripts/UETools/UEToolSuite.SourceControl.psm1') -Force -DisableNameChecking
  $project=New-TestUEProjectRepo -Root $fixture.RootA -Name 'PortableP4' -WithSourceModule
  Write-TestUtf8NoBomFile (Join-Path $project 'Scripts/ue-tools.ps1') '# Disposable project shim presence for generated task reconciliation'
  Write-TestUtf8NoBomFile (Join-Path $project '.ue-tools/source-control.json') '{"schemaVersion":1,"provider":"Perforce"}'
  Copy-Item -LiteralPath (Join-Path $repoRoot 'payload/.p4ignore') -Destination (Join-Path $project '.p4ignore')
  Add-Content -LiteralPath (Join-Path $project '.p4ignore') -Value '.vscode/'
  Invoke-TestP4 $fixture @('add',(Join-Path $project '...'))|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Workspace fixture baseline')|Out-Null
  Set-Location -LiteralPath $project
  $providerModule=Get-Module -All UEToolSuite.SourceControl|Select-Object -First 1
  & $providerModule { function script:Test-UEToolSuiteGeneratedLocalFile {param([string]$RelativePath) return $false} }
  & $entrypoint -RepoRoot $project help | Out-Null
  $providerModule=Get-Module -All UEToolSuite.SourceControl|Select-Object -First 1
  $freshClassifier=& $providerModule {Test-UEToolSuiteGeneratedLocalFile '.vscode/c_cpp_properties.json'}
  if(-not $freshClassifier){throw 'CLI startup retained a stale provider dependency from the previous shell command.'}
  $translated=@(Invoke-UEToolSuiteStagedMutation -RepoRoot ($project.Replace('\','/')) -RelativePaths @('.ue-tools/source-control.json') -DryRun -Action {
    param($stageRoot)
    Convert-UEToolSuiteStagedText ($stageRoot+'\Generated.txt') $stageRoot (Get-UEToolSuiteOriginalPath $stageRoot)
  }) -join "`n"
  if($translated -cne (Join-Path $project 'Generated.txt')){throw "Staged original root is not canonical Windows syntax: $translated"}
  Invoke-UEToolSuiteStagedMutation -RepoRoot $project -RelativePaths @('.ue-tools/source-control.json') -DryRun -Action {
    param($stageRoot)
    $original=Get-UEToolSuiteOriginalPath $stageRoot
    & $entrypoint -RepoRoot $stageRoot help | Out-Null
    if(-not(Test-UEToolSuiteSourceControlStaging) -or (Get-UEToolSuiteOriginalPath $stageRoot) -cne $original){throw 'Nested CLI startup discarded the active staging context.'}
  }
  foreach($failPlanning in @($false,$true)){
    $stageMarker=Join-Path $scratch 'stage-path.txt'
    try{
      Invoke-UEToolSuiteStagedMutation -RepoRoot $project -RelativePaths @('.ue-tools/source-control.json') -DryRun -Action {
        param($stageRoot)
        [IO.File]::WriteAllText($stageMarker,(Split-Path -Parent $stageRoot))
        if($failPlanning){throw 'Synthetic planning failure'}
      }
      if($failPlanning){throw 'Expected planning failure'}
    }catch{if(-not $failPlanning -or $_.Exception.Message -ne 'Synthetic planning failure'){throw}}
    if(Test-Path -LiteralPath ([IO.File]::ReadAllText($stageMarker))){throw 'Disposable stage survived completion or planning failure'}
  }
  Write-Host '[PASS] Repeated in-process CLI calls reload the provider; staging canonicalizes forward-slash project roots'
  $fakeEngine=Join-Path $scratch 'Fake Engine'
  Write-TestUtf8NoBomFile (Join-Path $fakeEngine 'Engine/Build/BatchFiles/Build.bat') "@echo off`r`nif `"%UE_TOOLS_TEST_FAIL_GENERATION%`"==`"1`" exit /b 1`r`nexit /b 0`r`n"
  $env:UE_ENGINE_DIR=$fakeEngine
  $worker=Join-Path $scratch 'Generate.ps1'
  Write-TestUtf8NoBomFile $worker @'
param([string]$ProjectPath)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $ProjectPath
$name=[IO.Path]::GetFileNameWithoutExtension($ProjectPath)
$workspace=@{folders=@(@{name=$name;path='.'},@{name='Engine';path=$env:UE_ENGINE_DIR});settings=@{'fixture.generatedRoot'=$root};tasks=@{version='2.0.0';tasks=@()};launch=@{version='0.2.0';configurations=@()};extensions=@{recommendations=@()}}
[IO.File]::WriteAllText((Join-Path $root "$name.code-workspace"),(($workspace|ConvertTo-Json -Depth 10)+"`n"),[Text.UTF8Encoding]::new($false))
$workspace.tasks.tasks=@(@{label="$($name)Editor Win64 Development Build";type='shell';command=(Join-Path $env:UE_ENGINE_DIR 'Engine/Build/BatchFiles/Build.bat');args=@("$($name)Editor",'Win64','Development',$ProjectPath)})
[IO.File]::WriteAllText((Join-Path $root "$name.code-workspace"),(($workspace|ConvertTo-Json -Depth 10)+"`n"),[Text.UTF8Encoding]::new($false))
$projectFiles=Join-Path $root 'Intermediate/ProjectFiles'
[IO.Directory]::CreateDirectory($projectFiles)|Out-Null
[IO.File]::WriteAllText((Join-Path $projectFiles "$name.vcxproj"),"<Project><Root>$root</Root></Project>")
$vscode=Join-Path $root '.vscode'
[IO.Directory]::CreateDirectory($vscode)|Out-Null
[IO.File]::WriteAllText((Join-Path $vscode 'c_cpp_properties.json'),(@{version=4;configurations=@(@{name='Win64';includePath=@($root)})}|ConvertTo-Json -Depth 10))
if($env:UE_TOOLS_TEST_GENERATE_IGNORED_AUTHOR -eq '1'){[IO.File]::WriteAllText((Join-Path $vscode 'authored-test.json'),'{}')}
if($env:UE_TOOLS_TEST_FAIL_GENERATION -eq '1'){throw 'Synthetic generator failure after workspace write'}
'@
  $uvs=Join-Path $scratch 'Generate.cmd'
  Write-TestUtf8NoBomFile $uvs "@echo off`r`npwsh -NoLogo -NoProfile -File `"%~dp0Generate.ps1`" `"%~2`"`r`nexit /b %ERRORLEVEL%`r`n"
  $env:UE_SYNC_UVS_PATH=$uvs
  & pwsh -NoLogo -NoProfile -File $worker (Join-Path $project 'PortableP4.uproject')
  if($LASTEXITCODE -ne 0){throw 'Could not initialize synthetic workspace.'}
  # Ensure the reporting witness actually changes after normalization; an
  # already-current generated file must not be reported as an applied edit.
  Write-TestUtf8NoBomFile (Join-Path $project '.vscode/c_cpp_properties.json') '{"version":4,"configurations":[]}'
  $workspace=Join-Path $project 'PortableP4.code-workspace'
  Invoke-TestP4 $fixture @('add','-I','-f',$workspace)|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable tracked workspace',$workspace)|Out-Null
  $buildOutput=@(& pwsh -NoLogo -NoProfile -File $entrypoint build -NoBuild -NonInteractive) -join "`n"
  if($LASTEXITCODE -ne 0){throw "Perforce staged regeneration failed: $buildOutput"}
  if(([regex]::Matches($buildOutput,'\[UE Sync\] Skipping build\.\.\.')).Count -ne 1){throw 'NoBuild must report skipping compilation once, outside the staged regeneration pass.'}
  $compileOutput=@(& pwsh -NoLogo -NoProfile -File $entrypoint build -NonInteractive) -join "`n"
  if($LASTEXITCODE -ne 0 -or $compileOutput -like '*Skipping build...*' -or $compileOutput -notlike '*Building PortableP4Editor*'){
    throw "A compiling command must not report that compilation was skipped: $compileOutput"
  }
  if($buildOutput -notmatch 'P4 edit .*PortableP4.code-workspace.*changelist' -or $buildOutput -notmatch 'LOCAL edit .*c_cpp_properties.json' -or $buildOutput -notmatch 'Nothing was submitted'){
    throw "Transaction report must distinguish exact pending Perforce paths/changelists from local generated files: $buildOutput"
  }
  foreach($match in [regex]::Matches($buildOutput,'[A-Z]:\\[^\r\n]*?\\uetools-plan-[a-f0-9]{32}')){
    if(Test-Path -LiteralPath $match.Value){throw "Successful regeneration left its staging tree: $($match.Value)"}
  }

  if([IO.File]::ReadAllText($workspace) -like '*uetools-plan-*'){throw 'Staged paths leaked into generated workspace.'}
  $effectiveWorkspace=Read-UEToolSuiteWorkspaceJsonFile $workspace
  $generatedTask=$effectiveWorkspace.tasks.tasks[0]
  if($generatedTask.command -ne 'pwsh' -or (Join-Path $project 'Scripts/ue-tools.ps1') -notin $generatedTask.args -or $generatedTask.options.cwd -cne $project){throw 'Staged task reconciliation failed to use the real project shim and paths.'}
  $cppProperties=Join-Path $project '.vscode/c_cpp_properties.json'
  if(-not(Test-Path -LiteralPath $cppProperties) -or [IO.File]::ReadAllText($cppProperties) -like '*uetools-plan-*' -or (Get-UEToolSuiteP4PathState $project '.vscode/c_cpp_properties.json').Action){throw 'Ignored generated C++ properties were lost, leaked staging paths or opened for add.'}
  $generatedProject=Join-Path $project 'Intermediate/ProjectFiles/PortableP4.vcxproj'
  if(-not(Test-Path -LiteralPath $generatedProject) -or [IO.File]::ReadAllText($generatedProject) -like '*uetools-plan-*' -or (Get-UEToolSuiteP4PathState $project 'Intermediate/ProjectFiles/PortableP4.vcxproj').Action){throw 'Generated project references were lost, leaked staged paths or entered Perforce.'}
  Import-Module (Join-Path $repoRoot 'payload/Scripts/UETools/UEToolSuite.Settings.psm1') -Force -DisableNameChecking
  $storage=Get-UEToolSuiteWorkspaceStoragePaths $project $workspace
  if(-not(Test-Path -LiteralPath $storage.State)){throw 'Regeneration did not preserve original workspace provenance identity.'}
  $status=@(& pwsh -NoLogo -NoProfile -File $entrypoint settings status -WorkspacePath $workspace) -join "`n"
  if($LASTEXITCODE -ne 0){throw "Generated provenance state is not valid: $status"}
  Write-Host '[PASS] Perforce regeneration runs in a staged tree, translates paths and retains workspace provenance identity'
  $workspaceBeforeFailure=Get-UEToolSuiteFileHash $workspace
  $stateBeforeFailure=Get-UEToolSuiteFileHash $storage.State
  try{
    $env:UE_TOOLS_TEST_GENERATE_IGNORED_AUTHOR='1'
    $failedBuild=@(& pwsh -NoLogo -NoProfile -File $entrypoint build -NoBuild -NonInteractive) -join "`n"
    if($LASTEXITCODE -eq 0 -or $failedBuild -notlike '*New authored file is ignored by Perforce*'){throw "Expected a post-planning commit rejection: $failedBuild"}
    foreach($match in [regex]::Matches($failedBuild,'[A-Z]:\\[^\r\n]*?\\uetools-plan-[a-f0-9]{32}')){
      if(Test-Path -LiteralPath $match.Value){throw "Failed transaction left its staging tree: $($match.Value)"}
    }
    if($failedBuild -notlike '*Prepared workspace settings*' -or $failedBuild -like '*Reconciled owned VS Code workspace settings*' -or $failedBuild -like '*Applied generated project files*' -or $failedBuild -match '\[UE Sync\] Done\.'){throw "Planning advertised committed success before a failed transaction: $failedBuild"}
    if((Get-UEToolSuiteFileHash $workspace) -ne $workspaceBeforeFailure -or (Get-UEToolSuiteFileHash $storage.State) -ne $stateBeforeFailure){throw 'Rejected regeneration changed the live workspace or ledger.'}
  }finally{$env:UE_TOOLS_TEST_GENERATE_IGNORED_AUTHOR=$null}
  Write-Host '[PASS] Failed project commit reports planning only and preserves workspace/provenance bytes'
  [IO.File]::WriteAllText($cppProperties,'{"version":3}')
  Invoke-TestP4 $fixture @('add','-I','-f',$cppProperties)|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable tracked C++ properties',$cppProperties)|Out-Null
  try {
    Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='.vscode/project-notes.json';Bytes=[Text.Encoding]::UTF8.GetBytes('{}')})
    throw 'Ignored authored JSON was incorrectly accepted.'
  } catch {if($_.Exception.Message -notlike '*New authored file is ignored by Perforce*'){throw}}
  if(Test-Path -LiteralPath (Join-Path $project '.vscode/project-notes.json')){throw 'Ignored authored JSON was written before validation.'}
  Invoke-TestP4 $fixture @('edit',$workspace)|Out-Null
  $workspaceData=Get-Content -LiteralPath $workspace -Raw|ConvertFrom-Json -AsHashtable
  $workspaceData.settings['editor.wordWrap']='on'
  [IO.File]::WriteAllText($workspace,(($workspaceData|ConvertTo-Json -Depth 20)+"`n"),[Text.UTF8Encoding]::new($false))
  $capture=@(& pwsh -NoLogo -NoProfile -File $entrypoint settings capture -WorkspacePath $workspace -Scope Team -Path '/settings/editor.wordWrap' -NonInteractive) -join "`n"
  if($LASTEXITCODE -ne 0 -or (Get-UEToolSuiteP4PathState $project '.ue-tools/workspace-settings/team.jsonc').Action -ne 'add'){throw "Perforce Team capture failed: $capture"}
  $buildOutput=@(& pwsh -NoLogo -NoProfile -File $entrypoint build -NoBuild -NonInteractive) -join "`n"
  if($LASTEXITCODE -ne 0 -or (Get-Content -LiteralPath $workspace -Raw|ConvertFrom-Json).settings.'editor.wordWrap' -ne 'on'){throw "Team settings were lost across regeneration: $buildOutput"}
  if((Get-Content -LiteralPath $cppProperties -Raw|ConvertFrom-Json).version -ne 4 -or (Get-UEToolSuiteP4PathState $project '.vscode/c_cpp_properties.json').Action -ne 'edit'){throw 'Existing tracked C++ properties were not regenerated through checkout.'}
  Write-Host '[PASS] Generated C++ properties stay local when new, use checkout when tracked, and do not bypass ignored authored-file validation'
  $savedState=Read-UEToolSuiteWorkspaceJsonFile $storage.State
  [IO.File]::WriteAllText($workspace,(ConvertTo-Json -InputObject $savedState.pristine -Depth 100),[Text.UTF8Encoding]::new($false))
  $syncOutput=@(& pwsh -NoLogo -NoProfile -File $entrypoint settings sync -WorkspacePath $workspace -NonInteractive) -join "`n"
  $restoredWorkspace=Read-UEToolSuiteWorkspaceJsonFile $workspace
  if($LASTEXITCODE -ne 0 -or $restoredWorkspace.settings.'editor.wordWrap' -ne 'on' -or $restoredWorkspace.tasks.tasks[0].command -ne 'pwsh'){throw "Settings sync did not restore saved settings after a reset to Unreal defaults: $syncOutput"}
  $effectiveHash=Get-UEToolSuiteFileHash $workspace;$ledgerHash=Get-UEToolSuiteFileHash $storage.State
  $null=& pwsh -NoLogo -NoProfile -File $entrypoint settings sync -WorkspacePath $workspace -NonInteractive
  if($LASTEXITCODE -ne 0 -or (Get-UEToolSuiteFileHash $workspace) -ne $effectiveHash -or (Get-UEToolSuiteFileHash $storage.State) -ne $ledgerHash){throw 'A second settings sync rewrote an already restored workspace or ledger.'}
  Write-Host '[PASS] Settings sync restores Team settings and task wrappers from Unreal defaults, then becomes a byte-preserving no-op'
  Remove-Item -LiteralPath $storage.State
  $workspaceData=Get-Content -LiteralPath $workspace -Raw|ConvertFrom-Json -AsHashtable
  $workspaceData.settings['editor.minimap.enabled']=$false
  [IO.File]::WriteAllText($workspace,(($workspaceData|ConvertTo-Json -Depth 20)+"`n"),[Text.UTF8Encoding]::new($false))
  $adoption=@(& pwsh -NoLogo -NoProfile -File $entrypoint settings adopt -WorkspacePath $workspace -Scope User -Path '/settings/editor.minimap.enabled' -NonInteractive) -join "`n"
  if($LASTEXITCODE -ne 0 -or -not(Test-Path -LiteralPath $storage.User)){throw "Perforce staged User adoption failed: $adoption"}
  if([IO.File]::ReadAllText($storage.User) -like '*uetools-plan-*'){throw 'Staged paths leaked into the User settings profile.'}
  $status=@(& pwsh -NoLogo -NoProfile -File $entrypoint settings status -WorkspacePath $workspace) -join "`n"
  if($LASTEXITCODE -ne 0){throw "Adopted state is not valid: $status"}
  Write-Host '[PASS] Team capture survives regeneration and User adoption commits profile/workspace/provenance together'
  $trackedOutput=Join-Path $project 'Intermediate/Keep.txt'
  Write-TestUtf8NoBomFile $trackedOutput 'Tracked output must survive cleanup'
  Invoke-TestP4 $fixture @('add','-I','-f',$trackedOutput)|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable tracked generated output',$trackedOutput)|Out-Null
  $workspaceHash=Get-UEToolSuiteFileHash $workspace
  $blocked=@(& pwsh -NoLogo -NoProfile -File $entrypoint build -NoBuild -NonInteractive) -join "`n"
  if($LASTEXITCODE -eq 0 -or $blocked -notlike '*depot-tracked generated output*' -or -not(Test-Path -LiteralPath $trackedOutput) -or (Get-UEToolSuiteFileHash $workspace) -ne $workspaceHash){throw "Tracked generated cleanup was not safely rejected: $blocked"}
  Write-Host '[PASS] Depot-tracked generated output stops cleanup without changing workspace or tracked bytes'
  Invoke-TestP4 $fixture @('delete',$trackedOutput)|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Remove disposable root output',$trackedOutput)|Out-Null
  $pluginOutput=Join-Path $project 'Plugins/Nested/TestPlugin/Binaries/Keep.dll'
  Write-TestUtf8NoBomFile $pluginOutput 'Tracked plugin output'
  Invoke-TestP4 $fixture @('add','-I','-f',$pluginOutput)|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable tracked plugin output',$pluginOutput)|Out-Null
  $blocked=@(& pwsh -NoLogo -NoProfile -File $entrypoint build -NoBuild -NonInteractive) -join "`n"
  if($LASTEXITCODE -eq 0 -or $blocked -notlike '*depot-tracked generated output*' -or -not(Test-Path -LiteralPath $pluginOutput)){throw "Tracked plugin output was not protected: $blocked"}
  Write-Host '[PASS] Nested plugin generated output is protected before generation or compilation'
  foreach($provider in @('Git','Perforce')){
    $bootstrap=New-TestUEProjectRepo -Root $fixture.RootA -Name "Bootstrap$provider" -WithSourceModule -WithGit:($provider -eq 'Git')
    $bootstrapWorkspace=Join-Path $bootstrap "Bootstrap$provider.code-workspace"
    Write-TestUtf8NoBomFile (Join-Path $bootstrap '.ue-tools/source-control.json') (@{schemaVersion=1;provider=$provider}|ConvertTo-Json)
    Write-TestUtf8NoBomFile (Join-Path $bootstrap 'Scripts/ue-tools.ps1') '# Fixture shim'
    & pwsh -NoLogo -NoProfile -File $worker (Join-Path $bootstrap "Bootstrap$provider.uproject")
    $defaults=Read-UEToolSuiteWorkspaceJsonFile $bootstrapWorkspace
    $defaults.settings['fixture.generatedRoot']='older Unreal default'
    Write-TestUtf8NoBomFile $bootstrapWorkspace ($defaults|ConvertTo-Json -Depth 20)
    $teamPath=Join-Path $bootstrap '.ue-tools/workspace-settings/team.jsonc'
    Write-TestUtf8NoBomFile $teamPath '{"schemaVersion":1,"scope":"Team","operations":[{"op":"set","path":"/settings/editor.wordWrap","value":"on"}]}'
    $bootstrapStorage=Get-UEToolSuiteWorkspaceStoragePaths $bootstrap $bootstrapWorkspace
    $originalHash=Get-UEToolSuiteFileHash $bootstrapWorkspace
    $teamHash=Get-UEToolSuiteFileHash $teamPath
    $cachedOutput=Join-Path $bootstrap 'Intermediate/Build/keep.obj'
    Write-TestUtf8NoBomFile $cachedOutput 'Existing compiled output'
    $cachedHash=Get-UEToolSuiteFileHash $cachedOutput
    $preview=@(& pwsh -NoLogo -NoProfile -File $entrypoint -RepoRoot $bootstrap settings initialize -WorkspacePath $bootstrapWorkspace -DryRun -NonInteractive) -join "`n"
    if($LASTEXITCODE -ne 0 -or $preview -notlike '*saved*' -or (Get-UEToolSuiteFileHash $bootstrapWorkspace) -ne $originalHash -or (Test-Path -LiteralPath $bootstrapStorage.State)){throw "First-time setup preview failed for ${provider}: $preview"}
    try{
      $env:UE_TOOLS_TEST_FAIL_GENERATION='1'
      $rejected=@(& pwsh -NoLogo -NoProfile -File $entrypoint -RepoRoot $bootstrap settings initialize -WorkspacePath $bootstrapWorkspace -NonInteractive) -join "`n"
      if($LASTEXITCODE -eq 0 -or (Get-UEToolSuiteFileHash $bootstrapWorkspace) -ne $originalHash -or (Get-UEToolSuiteFileHash $teamPath) -ne $teamHash -or (Test-Path -LiteralPath $bootstrapStorage.State) -or (Test-Path -LiteralPath (Join-Path $bootstrap '.ue-tools/local/workspace-initialization'))){throw "Failed initialization changed the original project for ${provider}: $rejected"}
    }finally{$env:UE_TOOLS_TEST_FAIL_GENERATION=$null}
    $setup=@(& pwsh -NoLogo -NoProfile -File $entrypoint -RepoRoot $bootstrap settings initialize -WorkspacePath $bootstrapWorkspace -NonInteractive) -join "`n"
    if($LASTEXITCODE -ne 0){throw "First-time setup failed for ${provider}: $setup"}
    if((Get-UEToolSuiteFileHash $cachedOutput) -ne $cachedHash){throw 'Initialization removed existing compilation outputs'}
    $effective=Read-UEToolSuiteWorkspaceJsonFile $bootstrapWorkspace
    $ledger=Read-UEToolSuiteWorkspaceJsonFile $bootstrapStorage.State
    $backups=@(Get-ChildItem -LiteralPath (Join-Path $bootstrap '.ue-tools/local/workspace-initialization') -File -Recurse)
    if($effective.settings['editor.wordWrap'] -ne 'on' -or $ledger.pristine.settings.Contains('editor.wordWrap') -or $effective.settings['fixture.generatedRoot'] -ne $bootstrap -or (Get-UEToolSuiteFileHash $teamPath) -ne $teamHash -or $backups.Count -ne 1 -or (Get-UEToolSuiteFileHash $backups[0].FullName) -ne $originalHash){throw "First-time setup lost saved settings, baseline or original backup for $provider"}
    $effectiveHash=Get-UEToolSuiteFileHash $bootstrapWorkspace
    $stateHash=Get-UEToolSuiteFileHash $bootstrapStorage.State
    $repeat=@(& pwsh -NoLogo -NoProfile -File $entrypoint -RepoRoot $bootstrap settings initialize -WorkspacePath $bootstrapWorkspace -NonInteractive) -join "`n"
    if($LASTEXITCODE -eq 0 -or $repeat -notlike '*ledger already exists*'){throw 'First-time setup overwrote existing provenance'}
    & pwsh -NoLogo -NoProfile -File $entrypoint -RepoRoot $bootstrap settings sync -WorkspacePath $bootstrapWorkspace -NonInteractive | Out-Null
    if($LASTEXITCODE -ne 0 -or (Get-UEToolSuiteFileHash $bootstrapWorkspace) -ne $effectiveHash -or (Get-UEToolSuiteFileHash $bootstrapStorage.State) -ne $stateHash){throw 'Post-initialization sync was not byte-preserving'}
    Write-Host "[PASS] $provider first-time setup applies saved Team settings to a fresh baseline, backs up defaults, and preserves provenance"
  }
}finally{
  Set-Location -LiteralPath $location
  Remove-TestPerforceFixture $fixture
  foreach($name in $saved.Keys){[Environment]::SetEnvironmentVariable($name,$saved[$name],'Process')}
  $prefix=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
  if(-not([IO.Path]::GetFullPath($scratch)).StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw 'Unsafe workspace fixture cleanup path.'}
  Remove-Item -LiteralPath $scratch -Recurse -Force
}
