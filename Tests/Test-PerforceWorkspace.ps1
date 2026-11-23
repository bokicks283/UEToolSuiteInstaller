[CmdletBinding()]
param([switch]$FailFast)
$ErrorActionPreference='Stop'
$repoRoot=Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'TestSupport/UEProjectFixtures.ps1')
. (Join-Path $PSScriptRoot 'TestSupport/PerforceFixtures.ps1')
$scratch=New-TestScratchRoot -Prefix 'uetools perforce workspace'
$saved=@{};$fixture=$null;$location=Get-Location
foreach($name in @('LOCALAPPDATA','P4CHARSET','P4PORT','P4USER','P4CLIENT','P4CONFIG','P4IGNORE','P4PASSWD','P4TICKETS','P4TRUST','UE_SYNC_UVS_PATH','UE_ENGINE_DIR','UE_TOOLS_WORKSPACE_DEBUG')){$saved[$name]=[Environment]::GetEnvironmentVariable($name,'Process')}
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
  Write-TestUtf8NoBomFile (Join-Path $project '.ue-tools/source-control.json') '{"schemaVersion":1,"provider":"Perforce"}'
  Copy-Item -LiteralPath (Join-Path $repoRoot 'payload/.p4ignore') -Destination (Join-Path $project '.p4ignore')
  Invoke-TestP4 $fixture @('add',(Join-Path $project '...'))|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Workspace fixture baseline')|Out-Null
  Set-Location -LiteralPath $project
  $fakeEngine=Join-Path $scratch 'Fake Engine'
  Write-TestUtf8NoBomFile (Join-Path $fakeEngine 'Engine/Build/BatchFiles/Build.bat') "@echo off`r`nexit /b 0`r`n"
  $env:UE_ENGINE_DIR=$fakeEngine
  $worker=Join-Path $scratch 'Generate.ps1'
  Write-TestUtf8NoBomFile $worker @'
param([string]$ProjectPath)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $ProjectPath
$name=[IO.Path]::GetFileNameWithoutExtension($ProjectPath)
$workspace=@{folders=@(@{name=$name;path='.'},@{name='Engine';path=$env:UE_ENGINE_DIR});settings=@{'fixture.generatedRoot'=$root};tasks=@{version='2.0.0';tasks=@()};launch=@{version='0.2.0';configurations=@()};extensions=@{recommendations=@()}}
[IO.File]::WriteAllText((Join-Path $root "$name.code-workspace"),(($workspace|ConvertTo-Json -Depth 10)+"`n"),[Text.UTF8Encoding]::new($false))
$projectFiles=Join-Path $root 'Intermediate/ProjectFiles'
[IO.Directory]::CreateDirectory($projectFiles)|Out-Null
[IO.File]::WriteAllText((Join-Path $projectFiles "$name.vcxproj"),"<Project><Root>$root</Root></Project>")
'@
  $uvs=Join-Path $scratch 'Generate.cmd'
  Write-TestUtf8NoBomFile $uvs "@echo off`r`npwsh -NoLogo -NoProfile -File `"%~dp0Generate.ps1`" `"%~2`"`r`nexit /b %ERRORLEVEL%`r`n"
  $env:UE_SYNC_UVS_PATH=$uvs
  & pwsh -NoLogo -NoProfile -File $worker (Join-Path $project 'PortableP4.uproject')
  if($LASTEXITCODE -ne 0){throw 'Could not initialize synthetic workspace.'}
  $workspace=Join-Path $project 'PortableP4.code-workspace'
  Invoke-TestP4 $fixture @('add','-I','-f',$workspace)|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable tracked workspace',$workspace)|Out-Null
  $buildOutput=@(& pwsh -NoLogo -NoProfile -File $entrypoint build -NoBuild -NonInteractive) -join "`n"
  if($LASTEXITCODE -ne 0){throw "Perforce staged regeneration failed: $buildOutput"}
  if([IO.File]::ReadAllText($workspace) -like '*uetools-plan-*'){throw 'Staged paths leaked into generated workspace.'}
  $generatedProject=Join-Path $project 'Intermediate/ProjectFiles/PortableP4.vcxproj'
  if(-not(Test-Path -LiteralPath $generatedProject) -or [IO.File]::ReadAllText($generatedProject) -like '*uetools-plan-*' -or (Get-UEToolSuiteP4PathState $project 'Intermediate/ProjectFiles/PortableP4.vcxproj').Action){throw 'Generated project references were lost, leaked staged paths or entered Perforce.'}
  Import-Module (Join-Path $repoRoot 'payload/Scripts/UETools/UEToolSuite.Settings.psm1') -Force -DisableNameChecking
  $storage=Get-UEToolSuiteWorkspaceStoragePaths $project $workspace
  if(-not(Test-Path -LiteralPath $storage.State)){throw 'Regeneration did not preserve original workspace provenance identity.'}
  $status=@(& pwsh -NoLogo -NoProfile -File $entrypoint settings status -WorkspacePath $workspace) -join "`n"
  if($LASTEXITCODE -ne 0){throw "Generated provenance state is not valid: $status"}
  Write-Host '[PASS] Perforce regeneration runs in a staged tree, translates paths and retains workspace provenance identity'
  Invoke-TestP4 $fixture @('edit',$workspace)|Out-Null
  $workspaceData=Get-Content -LiteralPath $workspace -Raw|ConvertFrom-Json -AsHashtable
  $workspaceData.settings['editor.wordWrap']='on'
  [IO.File]::WriteAllText($workspace,(($workspaceData|ConvertTo-Json -Depth 20)+"`n"),[Text.UTF8Encoding]::new($false))
  $capture=@(& pwsh -NoLogo -NoProfile -File $entrypoint settings capture -WorkspacePath $workspace -Scope Team -Path '/settings/editor.wordWrap' -NonInteractive) -join "`n"
  if($LASTEXITCODE -ne 0 -or (Get-UEToolSuiteP4PathState $project '.ue-tools/workspace-settings/team.jsonc').Action -ne 'add'){throw "Perforce Team capture failed: $capture"}
  $buildOutput=@(& pwsh -NoLogo -NoProfile -File $entrypoint build -NoBuild -NonInteractive) -join "`n"
  if($LASTEXITCODE -ne 0 -or (Get-Content -LiteralPath $workspace -Raw|ConvertFrom-Json).settings.'editor.wordWrap' -ne 'on'){throw "Team settings were lost across regeneration: $buildOutput"}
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
}finally{
  Set-Location -LiteralPath $location
  Remove-TestPerforceFixture $fixture
  foreach($name in $saved.Keys){[Environment]::SetEnvironmentVariable($name,$saved[$name],'Process')}
  $prefix=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
  if(-not([IO.Path]::GetFullPath($scratch)).StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw 'Unsafe workspace fixture cleanup path.'}
  Remove-Item -LiteralPath $scratch -Recurse -Force
}
