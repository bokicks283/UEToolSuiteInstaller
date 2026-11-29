[CmdletBinding()]
param([switch]$FailFast)
$ErrorActionPreference='Stop'
$repoRoot=Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'TestSupport/UEProjectFixtures.ps1')
. (Join-Path $PSScriptRoot 'TestSupport/PerforceFixtures.ps1')
$scratch=New-TestScratchRoot -Prefix 'uetools perforce providers'
$saved=@{};$fixture=$null;$location=Get-Location
foreach($name in @('LOCALAPPDATA','PATH','P4CHARSET','P4PORT','P4USER','P4CLIENT','P4CONFIG','P4IGNORE','P4PASSWD','P4TICKETS','P4TRUST')){$saved[$name]=[Environment]::GetEnvironmentVariable($name,'Process')}
function Assert-ProviderFailure {param([scriptblock]$Action,[string]$Pattern);try{& $Action;throw 'Expected provider failure was not raised.'}catch{if($_.Exception.Message -notlike $Pattern){throw}}}
try{
  $fixture=New-TestPerforceFixture $scratch
  $env:LOCALAPPDATA=Join-Path $scratch 'Local App Data';New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force|Out-Null
  $env:P4CHARSET='utf8';$env:P4PORT=$fixture.Port;$env:P4USER=$fixture.User;$env:P4CLIENT=$fixture.ClientA;$env:P4CONFIG='.p4config';$env:P4IGNORE='.p4ignore';$env:P4PASSWD=$null
  $env:P4TICKETS=Join-Path $scratch 'tickets';$env:P4TRUST=Join-Path $scratch 'trust'
  Import-Module (Join-Path $repoRoot 'payload/Scripts/UETools/UEToolSuite.SourceControl.psm1') -Force -DisableNameChecking
  $project=New-TestUEProjectRepo -Root $fixture.RootA -Name 'Providers'
  Write-TestUtf8NoBomFile (Join-Path $project '.ue-tools/source-control.json') '{"schemaVersion":1,"provider":"Perforce"}'
  Copy-Item -LiteralPath (Join-Path $repoRoot 'payload/.p4ignore') -Destination (Join-Path $project '.p4ignore')
  Write-TestUtf8NoBomFile (Join-Path $project 'Read.txt') 'Before'
  Write-TestUtf8NoBomFile (Join-Path $project 'Conflict.txt') 'Base'
  Invoke-TestP4 $fixture @('add',(Join-Path $project '...'))|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Provider fixture baseline')|Out-Null
  Set-Location -LiteralPath $project
  foreach($relative in @('.ue-tools/local/probe.json','.ue-tools/state/probe.json','website/node_modules/probe.js','website/build/probe.html','website/static/ue-tools/editor-runtime.json','.ignore','website/.gitignore','website/.env.local','website/.cache-loader/cache','Plugins/Nested/Plugin/Binaries/Test.dll','Plugins/Nested/Plugin/Intermediate/Build.obj','Build/Receipts/Game.target','Game.pak','Game.pdb','Logs/session.log','ArtSource/Props/Test.blend1','desktop.ini','Config/DefaultEditorUserSettings.ini')){
    if(-not @(Invoke-UEToolSuiteP4 $project @('ignores','-i',(Join-Path $project $relative)) -AllowEmpty).Count){throw "Managed Perforce ignore policy did not ignore $relative"}
  }
  foreach($relative in @('Docs/Page.md','website/src/custom.ts','.ue-tools/workspace-settings/team.jsonc','.ue-tools/source-control.json','Build/Windows/Application.ico','Plugins/ThirdParty/Lib/Required.lib','Content/Test.uasset','Content/Test.umap','.vscode/settings.json','ArtSource/Props/Test.blend')){
    if(@(Invoke-UEToolSuiteP4 $project @('ignores','-i',(Join-Path $project $relative)) -AllowEmpty).Count){throw "Managed Perforce ignore policy hid authored file $relative"}
  }
  Write-Host '[PASS] Effective Perforce ignores exclude runtime outputs and retain authored/portable files'
  $previewRuntime=Join-Path $scratch 'Preview Runtime'
  $ignoreBefore=Get-UEToolSuiteFileHash (Join-Path $project '.p4ignore')
  $providerBefore=Get-UEToolSuiteFileHash (Join-Path $project '.ue-tools/source-control.json')
  $preview=@(& pwsh -NoLogo -NoProfile -File (Join-Path $repoRoot 'Install-UEToolSuite.ps1') -TargetRepoRoot $project -GlobalCliRoot $previewRuntime -SourceControlProvider Perforce -SkipDocs -SkipWebsite -WhatIf 2>&1) -join "`n"
  if($LASTEXITCODE -ne 0){throw "Perforce installer preview failed: $preview"}
  if((Test-Path -LiteralPath $previewRuntime) -or (Get-UEToolSuiteFileHash (Join-Path $project '.p4ignore')) -ne $ignoreBefore -or (Get-UEToolSuiteFileHash (Join-Path $project '.ue-tools/source-control.json')) -ne $providerBefore -or @(Invoke-UEToolSuiteP4 $project @('opened') -AllowEmpty).Count){throw 'Installer preview changed project bytes, global runtime or pending actions.'}
  Write-Host '[PASS] Installer WhatIf plans in scratch without applying project/runtime/provider changes'
  $clientForm=Invoke-TestP4 $fixture @('client','-o',$fixture.ClientA)
  Invoke-TestP4 $fixture @('client','-i') -InputText ($clientForm.Replace('noallwrite','allwrite'))|Out-Null
  Invoke-TestP4 $fixture @('sync','-f',(Join-Path $project 'Read.txt'))|Out-Null
  Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Read.txt';Bytes=[Text.Encoding]::UTF8.GetBytes('Allwrite update')})
  $number=(Get-UEToolSuiteP4PathState $project 'Read.txt').Change
  Invoke-UEToolSuiteP4Command $project @('changelist',$number)|Out-Null
  Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Reused.txt';Bytes=[Text.Encoding]::UTF8.GetBytes('Reused')})
  if((Get-UEToolSuiteP4PathState $project 'Reused.txt').Change -ne $number){throw 'Explicit pending changelist selection was not reused.'}
  Invoke-UEToolSuiteP4Command $project @('changelist','new')|Out-Null
  Write-Host '[PASS] Allwrite clients and explicit pending changelist selection preserve provider metadata'
  $readPath=Join-Path $project 'Read.txt'
  $readBytes=[IO.File]::ReadAllBytes($readPath)
  Assert-ProviderFailure {
    Invoke-UEToolSuiteStagedMutation $project @('Read.txt') -Action {param($stageRoot) [IO.File]::WriteAllText($readPath,'Concurrent no-op edit')}
  } '*Content conflict*'
  if([IO.File]::ReadAllText($readPath) -ne 'Concurrent no-op edit'){throw 'No-op conflict overwrote the concurrent edit.'}
  [IO.File]::WriteAllBytes($readPath,$readBytes)
  Write-Host '[PASS] No-op staged mutations still validate their read set and preserve concurrent edits'
  $pendingPath=Join-Path $project 'PendingRace.txt'
  Write-TestUtf8NoBomFile $pendingPath 'Original pending add'
  Invoke-TestP4 $fixture @('add',$pendingPath)|Out-Null
  $externalChange=& (Get-Module UEToolSuite.SourceControl) {param($root) New-UEToolSuiteP4Changelist (Get-UEToolSuiteSourceControlContext $root -Online)} $project
  Assert-ProviderFailure {
    Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='PendingRace.txt';Bytes=$null}) -AfterApply {
      Write-TestUtf8NoBomFile $pendingPath 'External replacement'
      Invoke-TestP4 $fixture @('add','-c',$externalChange,$pendingPath)|Out-Null
      throw 'Injected concurrent pending-state change'
    }
  } '*Rollback incomplete*'
  $pendingState=Get-UEToolSuiteP4PathState $project 'PendingRace.txt'
  if($pendingState.Action -ne 'add' -or $pendingState.Change -ne $externalChange -or [IO.File]::ReadAllText($pendingPath) -ne 'External replacement'){throw 'Rollback overwrote concurrent pending-add metadata or content.'}
  if(-not @(Get-ChildItem -LiteralPath (Join-Path $project '.ue-tools/local/transactions') -Directory).Count){throw 'Concurrent metadata recovery journal was discarded.'}
  Write-Host '[PASS] Concurrent pending-add replacement retains external bytes, changelist and recovery journal'
  $private=Join-Path $project '.ue-tools/local/tracked.json';Write-TestUtf8NoBomFile $private '{}'
  Invoke-TestP4 $fixture @('add','-I','-f',$private)|Out-Null
  Assert-ProviderFailure {Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='.ue-tools/local/tracked.json';Bytes=[Text.Encoding]::UTF8.GetBytes('Changed')})} '*Private/generated suite state is tracked*'
  if([IO.File]::ReadAllText($private) -ne '{}'){throw 'Tracked private state was overwritten.'}
  Write-Host '[PASS] Erroneously tracked private state fails before mutation'
  $excludedForm=$clientForm+"`n`t-//depot/Providers/Excluded/... //$($fixture.ClientA)/Providers/Excluded/...`n"
  Invoke-TestP4 $fixture @('client','-i') -InputText $excludedForm|Out-Null
  Assert-ProviderFailure {Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Excluded/Page.md';Bytes=[Text.Encoding]::UTF8.GetBytes('Unmapped')})} '*Perforce*'
  if(Test-Path -LiteralPath (Join-Path $project 'Excluded/Page.md')){throw 'An unmapped authored destination was written.'}
  Invoke-TestP4 $fixture @('client','-i') -InputText $clientForm|Out-Null
  Write-Host '[PASS] Excluded client mappings cannot receive authored writes'
  $mixed=Join-Path $scratch 'Mixed';New-Item -ItemType Directory -Path (Join-Path $mixed '.git') -Force|Out-Null
  Write-TestUtf8NoBomFile (Join-Path $mixed '.p4config') 'P4CLIENT=ambiguous'
  Assert-ProviderFailure {Get-UEToolSuiteSourceControlContext $mixed} '*Both Git and Perforce evidence*'
  if((Get-UEToolSuiteSourceControlContext $mixed -Provider Git).Provider -ne 'Git'){throw 'Explicit provider selection did not resolve ambiguity.'}
  Write-Host '[PASS] Ambiguous providers require explicit selection'
  $altRoot=Join-Path $scratch 'Alternate Root';$primary=Join-Path $scratch 'Primary Root'
  New-Item -ItemType Directory -Path $altRoot,$primary -Force|Out-Null
  $altClient='uetools_alt'
  $form="Client: $altClient`nOwner: $($fixture.User)`nRoot: $primary`nAltRoots:`n`t$altRoot`nView:`n`t//depot/... //$altClient/...`n"
  Invoke-TestP4 $fixture @('client','-i') -InputText $form|Out-Null
  $altProject=New-TestUEProjectRepo -Root $altRoot -Name 'Unicode_ÃƒÂ©'
  $env:P4CLIENT=$altClient
  $altContext=Get-UEToolSuiteSourceControlContext $altProject -Provider Perforce -Online
  if($altContext.ClientRoot -ne $altRoot){throw "Active alternate root was not resolved: $($altContext.ClientRoot)"}
  $env:P4CLIENT=$fixture.ClientA
  Write-Host '[PASS] Alternate client roots and Unicode project paths retain project/client separation'
  Invoke-TestP4 $fixture @('depot','-i') -InputText "Depot: ue_stream`nOwner: $($fixture.User)`nType: stream`nStreamDepth: 1`nMap: ue_stream/...`n"|Out-Null
  Invoke-TestP4 $fixture @('stream','-i') -InputText "Stream: //ue_stream/main`nOwner: $($fixture.User)`nName: main`nParent: none`nType: mainline`nParentView: inherit`nPaths:`n`tshare ...`n"|Out-Null
  $streamRoot=Join-Path $scratch 'Stream Client';New-Item -ItemType Directory -Path $streamRoot -Force|Out-Null
  Invoke-TestP4 $fixture @('client','-i') -InputText "Client: uetools_stream`nOwner: $($fixture.User)`nRoot: $streamRoot`nStream: //ue_stream/main`n"|Out-Null
  $streamProject=New-TestUEProjectRepo -Root $streamRoot -Name 'StreamGame'
  $env:P4CLIENT='uetools_stream'
  $streamContext=Get-UEToolSuiteSourceControlContext $streamProject -Provider Perforce -Online
  if($streamContext.Stream -ne '//ue_stream/main'){throw 'Stream client identity was lost.'}
  Invoke-UEToolSuiteFileTransaction -RepoRoot $streamProject -Provider Perforce -Changes @([pscustomobject]@{Path='StreamFile.txt';Bytes=[Text.Encoding]::UTF8.GetBytes('Stream data')})
  $env:P4CLIENT=$fixture.ClientA
  Write-Host '[PASS] Stream clients use their existing mappings for transactions'
  Invoke-TestP4 $fixture @('sync','//depot/...') -Client $fixture.ClientB|Out-Null
  $conflict=Join-Path $project 'Conflict.txt';$remote=Join-Path $fixture.RootB 'Providers/Conflict.txt'
  Invoke-TestP4 $fixture @('edit',$conflict)|Out-Null
  [IO.File]::WriteAllText($conflict,'Ours')
  Invoke-TestP4 $fixture @('edit',$remote) -Client $fixture.ClientB|Out-Null
  [IO.File]::WriteAllText($remote,'Theirs')
  Invoke-TestP4 $fixture @('submit','-d','Disposable conflict',$remote) -Client $fixture.ClientB|Out-Null
  Invoke-TestP4 $fixture @('sync',$conflict)|Out-Null
  Assert-ProviderFailure {Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Conflict.txt';Bytes=[Text.Encoding]::UTF8.GetBytes('Unsafe resolve')})} '*unresolved*'
  if([IO.File]::ReadAllText($conflict) -ne 'Ours'){throw 'Unresolved local work was overwritten.'}
  Write-Host '[PASS] Unresolved Perforce files fail without discarding local work'
  $pathBefore=$env:PATH;$p4Directory=Split-Path -Parent (Get-Command p4 -CommandType Application).Source
  try{
    $env:PATH=(@($env:PATH -split ';'|Where-Object {$_.TrimEnd('\') -ne $p4Directory.TrimEnd('\')}) -join ';')
    Assert-ProviderFailure {Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='MissingCli.txt';Bytes=[Text.Encoding]::UTF8.GetBytes('Missing')})} '*CLI (p4) is required*'
    $output=@(& pwsh -NoLogo -NoProfile -File (Join-Path $repoRoot 'payload/Scripts/ue-tools.ps1') -RepoRoot $project build choices) -join "`n"
    if($LASTEXITCODE -ne 0){throw "Local read-only command required the missing CLI: $output"}
  }finally{$env:PATH=$pathBefore}
  Write-Host '[PASS] Missing CLI blocks mutations but shared read-only commands still work'
  $stall=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0);$stall.Start()
  try{Assert-ProviderFailure {Invoke-UEToolSuiteP4 $project @('-p',"127.0.0.1:$($stall.LocalEndpoint.Port)",'info') -TimeoutSeconds 1} '*timed out*'}finally{$stall.Stop()}
  Write-Host '[PASS] Unresponsive Perforce commands are bounded by the process timeout'
  $password=[guid]::NewGuid().ToString('N')
  Invoke-TestP4 $fixture @('user','-i') -InputText "User: $($fixture.User)`nEmail: fixture@example.invalid`nFullName: Disposable fixture`nPassword: $password`n"|Out-Null
  Assert-ProviderFailure {Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Unauthenticated.txt';Bytes=[Text.Encoding]::UTF8.GetBytes('No ticket')})} '*Perforce*failed*'
  if(Test-Path -LiteralPath (Join-Path $project 'Unauthenticated.txt')){throw 'Unauthenticated operation wrote a file.'}
  Write-Host '[PASS] Missing authentication ticket fails before filesystem mutation'
  $fixture.Process.Kill($true);$fixture.Process.WaitForExit()
  Assert-ProviderFailure {Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Offline.txt';Bytes=[Text.Encoding]::UTF8.GetBytes('Offline')})} '*Perforce*failed*'
  $output=@(& pwsh -NoLogo -NoProfile -File (Join-Path $repoRoot 'payload/Scripts/ue-tools.ps1') -RepoRoot $project build choices) -join "`n"
  if($LASTEXITCODE -ne 0){throw "Offline local command failed: $output"}
  Write-Host '[PASS] Offline server blocks mutations while project discovery/read-only commands remain available'
}finally{
  Set-Location -LiteralPath $location
  Remove-TestPerforceFixture $fixture
  foreach($name in $saved.Keys){[Environment]::SetEnvironmentVariable($name,$saved[$name],'Process')}
  $prefix=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
  if(-not([IO.Path]::GetFullPath($scratch)).StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw 'Unsafe provider fixture cleanup path.'}
  Remove-Item -LiteralPath $scratch -Recurse -Force
}
