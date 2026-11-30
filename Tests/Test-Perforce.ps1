[CmdletBinding()]
param([switch]$FailFast)
$ErrorActionPreference='Stop'
$repoRoot=Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'TestSupport/UEProjectFixtures.ps1')
. (Join-Path $PSScriptRoot 'TestSupport/PerforceFixtures.ps1')
$scratch=New-TestScratchRoot -Prefix 'uetools perforce integration'
$fixture=$null;$apiProcess=$null;$savedEnvironment=@{};$location=Get-Location;$testCompleted=$false
foreach($name in @('LOCALAPPDATA','P4CHARSET','P4PORT','P4USER','P4CLIENT','P4CONFIG','P4IGNORE','P4PASSWD','P4TICKETS','P4TRUST','UE_TOOLS_GLOBAL_CLI_ROOT','UE_SYNC_UVS_PATH','UE_ENGINE_DIR','UE_TOOLS_DOCS_EDITOR_DEBUG')){$savedEnvironment[$name]=[Environment]::GetEnvironmentVariable($name,'Process')}
try {
  $fixture=New-TestPerforceFixture $scratch
  $env:LOCALAPPDATA=Join-Path $scratch 'Local App Data';New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force|Out-Null
  $env:P4CHARSET='utf8';$env:P4PORT=$fixture.Port;$env:P4USER=$fixture.User;$env:P4CLIENT=$fixture.ClientA;$env:P4CONFIG='.p4config';$env:P4IGNORE='.p4ignore';$env:P4PASSWD=$null
  $env:P4TICKETS=Join-Path $scratch 'tickets';$env:P4TRUST=Join-Path $scratch 'trust'
  $project=New-TestUEProjectRepo -Root $fixture.RootA -Name 'PortableP4' -WithSourceModule
  Set-Location -LiteralPath $project
  Write-TestUtf8NoBomFile (Join-Path $project '.ue-tools/source-control.json') '{"schemaVersion":1,"provider":"Perforce"}'
  Write-TestUtf8NoBomFile (Join-Path $project 'Docs/Start.md') "# Before`n"
  $originalIgnorePolicy="# Project rules`nPrivateExtra/`n.gitignore`n.gitattributes`n"
  $originalIgnorePolicy+="# >>> ue tool suite git ignore >>>`n# Unreal Engine GitIgnore`n# Git LFS files (Handled by .gitattributes)`n# NOTE: Do NOT add *.uasset or *.umap here - put that in .gitattributes instead.`nProjectCache/`n# <<< ue tool suite git ignore <<<`n"
  $expectedIgnorePolicy="# Project rules`nPrivateExtra/`n.gitignore`n.gitattributes`n# >>> ue tool suite perforce legacy ignore >>>`n# Unreal Engine Perforce Ignore`n# Unreal assets (Perforce file types)`n# Keep *.uasset and *.umap addable; configure their Perforce file types separately.`nProjectCache/`n# <<< ue tool suite perforce legacy ignore <<<`n"
  Write-TestUtf8NoBomFile (Join-Path $project '.p4ignore') $originalIgnorePolicy
  foreach($name in @('Move','Delete','Rollback')){Write-TestUtf8NoBomFile (Join-Path $project "Docs/$name.md") "# $name`n"}
  Write-TestUtf8NoBomFile (Join-Path $project 'Content/Lock.uasset') 'Disposable binary fixture'
  Invoke-TestP4 $fixture @('add',(Join-Path $project '...'))|Out-Null
  Invoke-TestP4 $fixture @('reopen','-t','binary+l',(Join-Path $project 'Content/Lock.uasset'))|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable baseline')|Out-Null
  $page=Join-Path $project 'Docs/Start.md'
  $blocked=$false
  try{[IO.File]::WriteAllText($page,'Unsafe direct write')}catch{$blocked=$true}
  if(-not $blocked){throw 'Fixture did not reproduce read-only tracked file failure.'}
  Write-Host '[PASS] Reproduced existing direct-write failure on a real read-only Perforce file'
  Import-Module (Join-Path $repoRoot 'payload/Scripts/UETools/UEToolSuite.SourceControl.psm1') -Force -DisableNameChecking
  $context=Get-UEToolSuiteSourceControlContext $project -Online
  if($context.Provider -ne 'Perforce' -or $context.Client -ne $fixture.ClientA -or $context.ProjectRoot -eq $context.ClientRoot){throw 'Perforce project/client identity was not resolved correctly.'}
  $bytes=[Text.Encoding]::UTF8.GetBytes("# After`n")
  Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Docs/Start.md';Bytes=$bytes;ExpectedHash=(Get-UEToolSuiteFileHash $page)})
  if([IO.File]::ReadAllText($page) -ne "# After`n"){throw 'Tracked edit did not persist.'}
  $opened=Invoke-TestP4 $fixture @('opened')
  if($opened -notlike '*Start.md*edit change*'){throw "Tracked edit was not pending: $opened"}
  Write-Host '[PASS] Real Perforce transaction checks out a read-only file in a numbered pending changelist'
  $originalOpened=$opened
  try{Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Docs/Start.md';Bytes=[Text.Encoding]::UTF8.GetBytes('Failed change')}) -AfterApply {throw 'Injected failure'};throw 'Failure injection was not reached.'}
  catch{if($_.Exception.Message -ne 'Injected failure'){throw}}
  if([IO.File]::ReadAllText($page) -ne "# After`n" -or (Invoke-TestP4 $fixture @('opened')) -ne $originalOpened){throw 'Rollback lost existing bytes or pending changelist membership.'}
  Write-Host '[PASS] Rollback preserves previously opened file and changelist membership'
  Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Docs/New #@%.md';Bytes=[Text.Encoding]::UTF8.GetBytes('New page')})
  $special=Get-UEToolSuiteP4PathState $project 'Docs/New #@%.md'
  if($special.Action -ne 'add'){throw 'Special-character authored file was not added under its literal name.'}
  Write-Host '[PASS] New authored file with Perforce-special characters is opened for add'
  $openedBefore=Invoke-TestP4 $fixture @('opened')
  Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Docs/Start.md';Bytes=[IO.File]::ReadAllBytes($page)})
  if((Invoke-TestP4 $fixture @('opened')) -ne $openedBefore){throw 'No-op opened additional files.'}
  $dry=@(Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Docs/Dry.md';Bytes=[Text.Encoding]::UTF8.GetBytes('Dry run')}) -DryRun)
  if($dry.Count -ne 1 -or (Test-Path -LiteralPath (Join-Path $project 'Docs/Dry.md')) -or (Invoke-TestP4 $fixture @('opened')) -ne $openedBefore){throw 'Dry run mutated files or pending state.'}
  $beforeHash=Get-UEToolSuiteFileHash $page
  try{Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Docs/Start.md';Bytes=[Text.Encoding]::UTF8.GetBytes('Ours');ExpectedHash=$beforeHash}) -BeforeApply {[IO.File]::WriteAllText($page,'Concurrent external edit')};throw 'Concurrent edit was accepted.'}
  catch{if($_.Exception.Message -notlike '*Content conflict*'){throw}}
  if([IO.File]::ReadAllText($page) -ne 'Concurrent external edit'){throw 'A conflict rollback overwrote external content.'}
  Write-Host '[PASS] No-op and dry run preserve pending state; preflight conflict preserves external edits'
  $rollbackPath=Join-Path $project 'Docs/Rollback.md';$rollbackHash=Get-UEToolSuiteFileHash $rollbackPath
  try{Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Docs/Rollback.md';Bytes=[Text.Encoding]::UTF8.GetBytes('Rollback')},[pscustomobject]@{Path='Docs/FailNew.md';Bytes=[byte[]]@()}) -AfterApply {throw 'Injected checkout rollback'};throw 'Rollback failure injection was not reached.'}
  catch{if($_.Exception.Message -ne 'Injected checkout rollback'){throw}}
  if((Get-UEToolSuiteFileHash $rollbackPath) -ne $rollbackHash -or (Test-Path -LiteralPath (Join-Path $project 'Docs/FailNew.md')) -or (Get-UEToolSuiteP4PathState $project 'Docs/Rollback.md').Action){throw 'Checkout/add rollback did not restore original state.'}
  Write-Host '[PASS] Rollback restores bytes, read-only state and newly opened metadata, including empty files'
  $moveBytes=[IO.File]::ReadAllBytes((Join-Path $project 'Docs/Move.md'))
  Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Docs/Move.md';Bytes=$null},[pscustomobject]@{Path='Docs/Moved.md';Bytes=$moveBytes}) -Moves @{'Docs/Move.md'='Docs/Moved.md'}
  if((Get-UEToolSuiteP4PathState $project 'Docs/Moved.md').Action -ne 'move/add' -or (Test-Path -LiteralPath (Join-Path $project 'Docs/Move.md'))){throw 'Perforce move history was not preserved.'}
  Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Docs/Delete.md';Bytes=$null})
  $deleteState=Get-UEToolSuiteP4PathState $project 'Docs/Delete.md'
  if($deleteState.Action -ne 'delete'){throw "Tracked delete was not opened for delete: $($deleteState|ConvertTo-Json -Depth 5) $(Invoke-TestP4 $fixture @('opened'))"}
  Write-Host '[PASS] Tracked move and delete retain Perforce actions'
  Invoke-TestP4 $fixture @('sync','//depot/...') -Client $fixture.ClientB|Out-Null
  Invoke-TestP4 $fixture @('edit',(Join-Path $fixture.RootB 'PortableP4/Content/Lock.uasset')) -Client $fixture.ClientB|Out-Null
  try{Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Content/Lock.uasset';Bytes=[Text.Encoding]::UTF8.GetBytes('Locked')});throw 'Exclusive checkout was ignored.'}
  catch{if($_.Exception.Message -notlike '*exclusively opened*'){throw}}
  Invoke-TestP4 $fixture @('revert',(Join-Path $fixture.RootB 'PortableP4/Content/Lock.uasset')) -Client $fixture.ClientB|Out-Null
  Write-Host '[PASS] Exclusive checkout in the second client fails before local mutation'
  $globalRoot=Join-Path $scratch 'shared runtime'
  $env:UE_TOOLS_GLOBAL_CLI_ROOT=$globalRoot
  $installOutput=@(& pwsh -NoLogo -NoProfile -File (Join-Path $repoRoot 'Install-UEToolSuite.ps1') -TargetRepoRoot $project -GlobalCliRoot $globalRoot -SourceControlProvider Perforce -SkipWebsite -SkipDocs -RunInit -InitNonInteractive -SkipShellAliases -SkipOptionalToolSetup -SkipUnrealSync) -join "`n"
  if($LASTEXITCODE -ne 0){throw "Perforce install/init failed: $installOutput"}
  foreach($path in @('.git','.githooks','.gitignore','.gitattributes','Scripts/git-hooks')){if(Test-Path -LiteralPath (Join-Path $project $path)){throw "Perforce install created Git-only path: $path"}}
  if(-not(Test-Path -LiteralPath (Join-Path $project '.p4ignore'))){throw 'Perforce ignore policy was not installed.'}
  $help=@(& pwsh -NoLogo -NoProfile -File (Join-Path $project 'Scripts/ue-tools.ps1') p4 status) -join "`n"
  if($LASTEXITCODE -ne 0 -or $help -notlike '*Provider: Perforce*'){throw "Installed Perforce status failed: $help"}
  Write-Host '[PASS] Real Perforce install/init excludes Git assets and exposes installed provider status'
  $installOutput=@(& pwsh -NoLogo -NoProfile -File (Join-Path $repoRoot 'Install-UEToolSuite.ps1') -TargetRepoRoot $project -GlobalCliRoot $globalRoot -SourceControlProvider Perforce) -join "`n"
  if($LASTEXITCODE -ne 0){throw "Full Perforce docs/website installation failed: $installOutput"}
  if(Test-Path -LiteralPath (Join-Path $project 'website/.gitignore')){throw 'Perforce website installation created a Git-only ignore file.'}
  if(-not [IO.File]::ReadAllText((Join-Path $project '.p4ignore')).StartsWith($expectedIgnorePolicy,[StringComparison]::Ordinal)){throw 'Perforce installation changed project rules or retained incorrect Git boilerplate.'}
  Invoke-TestP4 $fixture @('reopen','-c','default',(Join-Path $project '...'))|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable installed baseline')|Out-Null
  Write-Host '[PASS] Full installer stages authored website/docs and private ledgers, then submits only in the disposable fixture'
  $payloadVersion=(Get-Content (Join-Path $repoRoot 'payload/ue-tool-suite.manifest.json') -Raw|ConvertFrom-Json).payloadVersion
  $docsModule=Join-Path $globalRoot ('versions/'+$payloadVersion+'/Scripts/UETools/UEToolSuite.Docs.psm1')
  $apiScript=Join-Path $globalRoot ('versions/'+$payloadVersion+'/Scripts/UETools/DocsEditorApiHost.ps1')
  $portProbe=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0);$portProbe.Start();$apiPort=$portProbe.LocalEndpoint.Port;$portProbe.Stop()
  $start=[Diagnostics.ProcessStartInfo]::new((Get-Command pwsh).Source);$start.UseShellExecute=$false;$start.CreateNoWindow=$true;$start.WindowStyle='Hidden';$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
  foreach($arg in @('-NoLogo','-NoProfile','-File',$apiScript,'-RepoRoot',$project,'-DocsModulePath',$docsModule,'-Port',"$apiPort")){[void]$start.ArgumentList.Add($arg)}
  $env:UE_TOOLS_DOCS_EDITOR_DEBUG='1'
  $apiProcess=[Diagnostics.Process]::Start($start);$apiStdout=$apiProcess.StandardOutput.ReadToEndAsync();$apiStderr=$apiProcess.StandardError.ReadToEndAsync()
  $baseUrl="http://127.0.0.1:$apiPort"
  $ready=$false
  for($i=0;$i -lt 30;$i++){
    if($apiProcess.HasExited){throw "Docs API failed to start: $($apiStderr.GetAwaiter().GetResult())"}
    try{$null=Invoke-RestMethod "$baseUrl/health" -TimeoutSec 1;$ready=$true;break}catch{Start-Sleep -Milliseconds 100}
  }
  if(-not $ready){throw 'Docs API did not become ready.'}
  function Invoke-P4DocsPost {param([string]$Path,$Body);Invoke-RestMethod -Uri ($baseUrl+$Path) -Method Post -ContentType 'application/json' -Body ($Body|ConvertTo-Json -Depth 10) -TimeoutSec 60}
  $content=Invoke-RestMethod "$baseUrl/api/content?path=Start"
  $saved=Invoke-P4DocsPost '/api/content' @{path='Start';content="# Saved through API`n";expectedHash=$content.content.hash}
  if(-not $saved.ok -or [IO.File]::ReadAllText($page) -ne "# Saved through API`n" -or (Get-UEToolSuiteP4PathState $project 'Docs/Start.md').Action -ne 'edit'){throw 'API save did not check out and update the read-only file.'}
  $openedAfterSave=Invoke-TestP4 $fixture @('opened')
  $null=Invoke-P4DocsPost '/api/content' @{path='Start';content="# Saved through API`n";expectedHash=$saved.result.hash}
  if((Invoke-TestP4 $fixture @('opened')) -ne $openedAfterSave){throw 'API no-op changed pending state.'}
  try{Invoke-P4DocsPost '/api/content' @{path='Start';content='Stale write';expectedHash=$content.content.hash}|Out-Null;throw 'Stale API hash was accepted.'}catch{if($_.Exception.Message -eq 'Stale API hash was accepted.'){throw};if($_.Exception.Response.StatusCode -ne 409){throw}}
  Write-Host '[PASS] Real HTTP/API/filesystem save, no-op and stale-hash conflict with Perforce checkout'
  $moved=Invoke-P4DocsPost '/api/move' @{sourcePath='Start.md';destinationDomainPath='ProjectDocs';destinationParentPath='ProjectDocs';newName='MovedStart';insertIndex=0}
  $movedPath='Docs/ProjectDocs/MovedStart.md'
  if(-not $moved.ok -or (Get-UEToolSuiteP4PathState $project $movedPath).Action -ne 'move/add' -or (Test-Path -LiteralPath $page)){throw 'API move did not preserve Perforce move history.'}
  $newPage=Invoke-P4DocsPost '/api/create/page' @{domainPath='ProjectDocs';sectionPath='ProjectDocs';pageName='Temporary';title='Temporary'}
  if(-not $newPage.ok){throw 'API page creation failed.'}
  $null=Invoke-P4DocsPost '/api/delete' @{path='ProjectDocs/Temporary.md'}
  if(Test-Path -LiteralPath (Join-Path $project 'Docs/ProjectDocs/Temporary.md')){throw 'API delete could not cancel its own pending add.'}
  Write-Host '[PASS] API move retains history; API delete cancels a pending add without submission'
  $cliOutput=@(& pwsh -NoLogo -NoProfile -File (Join-Path $project 'Scripts/ue-tools.ps1') docs new-page 'ProjectDocs' 'CliPage' -Title 'CLI page' -NoToc) -join "`n"
  if($LASTEXITCODE -ne 0 -or -not(Test-Path -LiteralPath (Join-Path $project 'Docs/ProjectDocs/Cli-Page.md'))){throw "Perforce docs CLI failed: $cliOutput"}
  if((Get-UEToolSuiteP4PathState $project 'Docs/ProjectDocs/Cli-Page.md').Action -ne 'add'){throw 'CLI-authored page was not pending add.'}
  Write-Host '[PASS] Installed docs CLI stages and adds authored pages'
  $null=Invoke-P4DocsPost '/api/create/section' @{domainPath='ProjectDocs';parentPath='ProjectDocs';sectionName='p4-section';title='P4 section';linkType='generated-index';generatedIndexSlug='/p4-section'}
  $null=Invoke-P4DocsPost '/api/create/page' @{domainPath='ProjectDocs';sectionPath='ProjectDocs/p4-section';pageName='Nested';title='Nested'}
  Invoke-TestP4 $fixture @('reopen','-c','default',(Join-Path $project '...'))|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable authored structure')|Out-Null
  $null=Invoke-P4DocsPost '/api/rename' @{sourcePath='ProjectDocs/p4-section';newName='p4-renamed'}
  if((Get-UEToolSuiteP4PathState $project 'Docs/ProjectDocs/p4-renamed/Nested.md').Action -ne 'move/add' -or (Test-Path -LiteralPath (Join-Path $project 'Docs/ProjectDocs/p4-section'))){throw 'Section rename did not retain move history and remove the old empty directory.'}
  Invoke-TestP4 $fixture @('reopen','-c','default',(Join-Path $project '...'))|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable renamed structure')|Out-Null
  $null=Invoke-P4DocsPost '/api/delete' @{path='ProjectDocs/p4-renamed'}
  if(Test-Path -LiteralPath (Join-Path $project 'Docs/ProjectDocs/p4-renamed')){throw 'Deleted section directory survived the staged transaction.'}
  $null=Invoke-P4DocsPost '/api/site/theme' @{themeId='violet'}
  $null=Invoke-P4DocsPost '/api/site/overrides' @{path='website/src/css/custom.css';mode='Project'}
  if((Get-UEToolSuiteP4PathState $project 'website/theme-presets/active-theme.css').Action -ne 'edit'){throw 'Theme apply did not check out the tracked theme stylesheet.'}
  Write-Host '[PASS] HTTP section rename/delete and theme/override updates preserve tracked structure and site files'
  $privateSentinel='.ue-tools/state/workspace-sync/private-sentinel.json'
  Write-TestUtf8NoBomFile (Join-Path $project $privateSentinel) '{}'
  $rollbackPage=Join-Path $project 'Docs/Rollback.md'
  Invoke-TestP4 $fixture @('edit',$rollbackPage)|Out-Null
  $oldRollbackBytes=[IO.File]::ReadAllBytes($rollbackPage)
  try{Invoke-UEToolSuiteFileTransaction $project @([pscustomobject]@{Path='Docs/Rollback.md';Bytes=[Text.Encoding]::UTF8.GetBytes('Our intermediate write')}) -AfterApply {[IO.File]::WriteAllText($rollbackPage,'External edit during rollback');throw 'Injected concurrent rollback'};throw 'Expected incomplete rollback was not raised.'}
  catch{if($_.Exception.Message -notlike '*Rollback incomplete*Recovery journal*'){throw}}
  if([IO.File]::ReadAllText($rollbackPage) -ne 'External edit during rollback' -or -not @(Get-ChildItem -LiteralPath (Join-Path $project '.ue-tools/local/transactions') -Directory).Count){throw 'Incomplete rollback lost external bytes or its recovery journal.'}
  [IO.File]::WriteAllBytes($rollbackPage,$oldRollbackBytes)
  Write-Host '[PASS] Concurrent rollback preserves external content and retains an actionable recovery journal'
  $customCss=Join-Path $project 'website/src/css/custom.css'
  Invoke-TestP4 $fixture @('edit',$customCss)|Out-Null
  [IO.File]::AppendAllText($customCss,"`n/* Perforce project customization */`n")
  $stylesheet=Get-UEToolSuiteFileHash $customCss
  $existingGitIgnore=Join-Path $project 'website/.gitignore'
  Write-TestUtf8NoBomFile $existingGitIgnore "# Existing project-owned Git metadata`nProjectCache/`n"
  Invoke-TestP4 $fixture @('add','-I','-f',$existingGitIgnore)|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable existing Git metadata',$existingGitIgnore)|Out-Null
  $existingGitIgnoreHash=Get-UEToolSuiteFileHash $existingGitIgnore
  $upgrade=@(& pwsh -NoLogo -NoProfile -File (Join-Path $repoRoot 'Install-UEToolSuite.ps1') -TargetRepoRoot $project -GlobalCliRoot $globalRoot -SourceControlProvider Perforce) -join "`n"
  if($LASTEXITCODE -ne 0 -or (Get-UEToolSuiteFileHash (Join-Path $project 'website/src/css/custom.css')) -ne $stylesheet){throw "Perforce upgrade lost project-owned website customization: $upgrade"}
  if([IO.File]::ReadAllText((Join-Path $project '.p4ignore')) -notlike '*PrivateExtra/*'){throw 'Managed ignore update lost project rules.'}
  if((Get-UEToolSuiteFileHash $existingGitIgnore) -ne $existingGitIgnoreHash -or (Get-UEToolSuiteP4PathState $project 'website/.gitignore').Action){throw 'Perforce upgrade modified or deleted existing Git-only metadata.'}
  Invoke-TestP4 $fixture @('reopen','-c','default',(Join-Path $project '...'))|Out-Null
  Invoke-TestP4 $fixture @('submit','-d','Disposable upgraded suite')|Out-Null
  Invoke-TestP4 $fixture @('sync','//depot/...') -Client $fixture.ClientB|Out-Null
  $secondProject=Join-Path $fixture.RootB 'PortableP4';$secondGlobal=Join-Path $scratch 'Second User Runtime'
  $firstLocal=$env:LOCALAPPDATA;$firstClient=$env:P4CLIENT;$firstUser=$env:P4USER
  Invoke-TestP4 $fixture @('user','-f','-i') -InputText "User: uetools_teammate`nEmail: teammate@example.invalid`nFullName: Disposable teammate`n"|Out-Null
  try{
    $env:LOCALAPPDATA=Join-Path $scratch 'Second User Data';New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force|Out-Null
    $env:P4CLIENT=$fixture.ClientB;$env:P4USER='uetools_teammate'
    $second=@(& pwsh -NoLogo -NoProfile -File (Join-Path $repoRoot 'Install-UEToolSuite.ps1') -TargetRepoRoot $secondProject -GlobalCliRoot $secondGlobal -RunInit -InitNonInteractive -SkipShellAliases -SkipOptionalToolSetup -SkipUnrealSync) -join "`n"
    if($LASTEXITCODE -ne 0 -or (Test-Path -LiteralPath (Join-Path $secondProject '.git')) -or (Test-Path -LiteralPath (Join-Path $secondProject $privateSentinel))){throw "Fresh teammate bootstrap copied private identity/state or failed: $second"}
  }finally{$env:LOCALAPPDATA=$firstLocal;$env:P4CLIENT=$firstClient;$env:P4USER=$firstUser}
  Write-Host '[PASS] Perforce upgrade preserves customization; a second user/client initializes from submitted portable assets'
  $testCompleted=$true
}finally{
  if($apiProcess){if(-not $apiProcess.HasExited){$apiProcess.Kill($true);$apiProcess.WaitForExit()};if(-not $testCompleted){Write-Host ($apiStdout.GetAwaiter().GetResult());Write-Host ($apiStderr.GetAwaiter().GetResult())};$apiProcess.Dispose()}
  Set-Location -LiteralPath $location
  Remove-TestPerforceFixture $fixture
  foreach($name in $savedEnvironment.Keys){[Environment]::SetEnvironmentVariable($name,$savedEnvironment[$name],'Process')}
  $tempRoot=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
  if(-not ([IO.Path]::GetFullPath($scratch)).StartsWith($tempRoot,[StringComparison]::OrdinalIgnoreCase)){throw 'Unsafe test cleanup path.'}
  Remove-Item -LiteralPath $scratch -Recurse -Force
}
