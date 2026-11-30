# Provider selection and project-file transactions. No submit, sync, trust, login,
# server administration, or workspace-wide reconcile is performed here.
$script:UEToolSuiteSourceControlStageDepth = 0
$script:UEToolSuiteStageMappings = [Collections.Generic.List[object]]::new()

function Get-UEToolSuiteOriginalPath {
  param([Parameter(Mandatory)][string]$Path)
  for($i=$script:UEToolSuiteStageMappings.Count-1;$i -ge 0;$i--){
    $mapping=$script:UEToolSuiteStageMappings[$i]
    if($Path -eq $mapping.Stage){return $mapping.Original}
    if($Path.StartsWith($mapping.Stage+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){return $mapping.Original+$Path.Substring($mapping.Stage.Length)}
  }
  return $Path
}

function Convert-UEToolSuiteStagedText {
  param([AllowEmptyString()][string]$Text,[string]$StageRoot,[string]$OriginalRoot)
  $jsonStage=ConvertTo-Json -InputObject $StageRoot -Compress
  $jsonOriginal=ConvertTo-Json -InputObject $OriginalRoot -Compress
  $escapedStage=$jsonStage.Substring(1,$jsonStage.Length-2)
  $escapedOriginal=$jsonOriginal.Substring(1,$jsonOriginal.Length-2)
  return $Text.Replace($escapedStage,$escapedOriginal).Replace($StageRoot,$OriginalRoot).Replace($StageRoot.Replace([char]92,[char]47),$OriginalRoot.Replace([char]92,[char]47))
}

function Test-UEToolSuiteGeneratedLocalFile {
  param([string]$RelativePath)
  return ($RelativePath.Replace('\','/') -match '(^[^/]+\.(code-workspace|sln|slnx)$|^\.ignore$|^\.vscode/c_cpp_properties\.json$|^\.vscode/.*(\.rsp$|compileCommands.*\.json$))')
}

function Resolve-UEToolSuiteTransactionPath {
  param([string]$RepoRoot,[string]$RelativePath)
  if($RelativePath.StartsWith('@user/',[StringComparison]::Ordinal)){
    if($RelativePath -notmatch '^@user/profiles/[A-Za-z0-9][A-Za-z0-9._-]{0,63}\.jsonc$'){throw 'Invalid external user-profile transaction path.'}
    $localData=if($env:LOCALAPPDATA){$env:LOCALAPPDATA}else{[Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)}
    return (Resolve-UEToolSuiteContainedPath $localData ('UEToolSuite/workspace-settings/'+$RelativePath.Substring(6)))
  }
  return (Resolve-UEToolSuiteContainedPath $RepoRoot $RelativePath)
}

function Register-UEToolSuiteStagedUserWrite {
  param([string]$Path,[byte[]]$Bytes)
  if(-not $script:UEToolSuiteStageMappings.Count){throw 'No staged transaction is active.'}
  $relative='@user/profiles/'+[IO.Path]::GetFileName($Path)
  $expectedPath=Resolve-UEToolSuiteTransactionPath '' $relative
  if(-not [string]::Equals([IO.Path]::GetFullPath($Path),$expectedPath,[StringComparison]::OrdinalIgnoreCase)){throw "Staged operation attempted an unsupported external write: $Path"}
  $mapping=$script:UEToolSuiteStageMappings[$script:UEToolSuiteStageMappings.Count-1]
  $hash=if($mapping.ExternalChanges.Contains($relative)){$mapping.ExternalChanges[$relative].ExpectedHash}else{Get-UEToolSuiteFileHash $Path}
  $mapping.ExternalChanges[$relative]=[pscustomobject]@{Path=$relative;Bytes=$Bytes;ExpectedHash=$hash}
}

function Assert-UEToolSuiteStagedWritePath {
  param([string]$Path)
  if($script:UEToolSuiteSourceControlStageDepth -and (Get-UEToolSuiteOriginalPath ([IO.Path]::GetFullPath($Path))) -eq [IO.Path]::GetFullPath($Path)){throw "Planning attempted a write outside its staged tree: $Path"}
}

function Invoke-UEToolSuiteP4 {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [Parameter(Mandatory)][string[]]$Arguments,
    [string]$InputText,
    [int]$TimeoutSeconds = 30,
    [switch]$AllowEmpty
  )
  $command = Get-Command p4 -CommandType Application -ErrorAction SilentlyContinue
  if (-not $command) { throw 'Perforce CLI (p4) is required. Install it and authenticate locally with p4 login.' }
  $start = [Diagnostics.ProcessStartInfo]::new($command.Source)
  $start.WorkingDirectory = $RepoRoot
  $start.UseShellExecute = $false
  $start.CreateNoWindow = $true
  $start.RedirectStandardOutput = $true
  $start.RedirectStandardError = $true
  $start.RedirectStandardInput = $true
  $start.StandardInputEncoding = [Text.UTF8Encoding]::new($false)
  $formInput = $PSBoundParameters.ContainsKey('InputText')
  # Forms and the local-only ignores command do not emit JSON records.
  $plainOutput = $formInput -or $Arguments[0] -eq 'ignores'
  $globalArguments = if ($plainOutput) { @('-ztag', '-vnet.maxwait=10') } else { @('-Mj', '-ztag', '-vnet.maxwait=10') }
  foreach ($arg in $globalArguments + $Arguments) { [void]$start.ArgumentList.Add($arg) }
  $process = [Diagnostics.Process]::new()
  $process.StartInfo = $start
  try {
    [void]$process.Start()
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if ($PSBoundParameters.ContainsKey('InputText')) { $process.StandardInput.Write($InputText) }
    $process.StandardInput.Close()
    if (-not $process.WaitForExit($TimeoutSeconds * 1000)) {
      $process.Kill($true)
      $process.WaitForExit()
      throw "Perforce command timed out: $($Arguments[0]). No automatic retry was attempted."
    }
    $records = if ($plainOutput) { $plain=$stdout.GetAwaiter().GetResult(); if($plain.Trim()){@(@{data=$plain})}else{@()} } else { @(
      foreach ($line in ($stdout.GetAwaiter().GetResult() -split '\r?\n')) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { ConvertFrom-Json -InputObject $line -AsHashtable -ErrorAction Stop }
        catch { throw "Perforce returned invalid structured output for '$($Arguments[0])'." }
      }
    ) }
    $errors = @($records | Where-Object { $_.ContainsKey('severity') -and [int]$_.severity -ge 3 })
    $unexpected = @($errors | Where-Object { -not ($AllowEmpty -and [int]$_.generic -eq 17) })
    if ($unexpected.Count -or ($process.ExitCode -ne 0 -and -not ($AllowEmpty -and $errors.Count -and -not $unexpected.Count))) {
      # Do not echo environment, config contents, tickets, stdin, or raw stderr.
      $details = @($unexpected | ForEach-Object { ([string]$_.data).Trim() }) -join ' '
      if (-not $details) { $details = 'Check the selected client, mapping, server connection, TLS trust and local p4 login.' }
      throw "Perforce $($Arguments[0]) failed: $details"
    }
    return @($records | Where-Object { -not ($_.ContainsKey('severity') -and [int]$_.severity -ge 3) })
  }
  finally { $process.Dispose() }
}

function Get-UEToolSuiteSourceControlContext {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [ValidateSet('Auto','Git','Perforce','None')][string]$Provider = 'Auto',
    [switch]$Online
  )
  $root = (Resolve-Path -LiteralPath $RepoRoot -ErrorAction Stop).Path
  if(-not(Test-Path -LiteralPath $root -PathType Container)){throw "Project root must be a directory: $root"}
  $configPath = Join-Path $root '.ue-tools/source-control.json'
  $declared = 'Auto'
  if (Test-Path -LiteralPath $configPath -PathType Leaf) {
    $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
    if(-not($config -is [Collections.IDictionary])){throw "Invalid source-control configuration object: $configPath"}
    if ([int]$config.schemaVersion -ne 1 -or $config.provider -notin @('Git','Perforce','None')) {
      throw "Invalid source-control configuration: $configPath"
    }
    if(@($config.Keys|Where-Object {$_ -notin @('schemaVersion','provider')}).Count){throw 'Portable source-control configuration may contain only schemaVersion and provider. Keep connection settings and credentials local.'}
    $declared = [string]$config.provider
  }
  $gitRoot = $null
  $p4Evidence = $false
  $candidate = $root
  $configNames = @('.p4config','p4config.txt')
  if ($env:P4CONFIG) { $configNames += $env:P4CONFIG }
  # Registry-based P4CONFIG is local configuration, not a network probe.
  $p4 = Get-Command p4 -CommandType Application -ErrorAction SilentlyContinue
  if ($p4 -and -not $env:P4CONFIG) {
    $setting = (& $p4.Source set -q P4CONFIG 2>$null | Select-Object -First 1)
    if ($setting -match '^P4CONFIG=(.+?)(?:\s+\(.*\))?$') { $configNames += $Matches[1] }
  }
  while ($candidate) {
    if (-not $gitRoot -and (Test-Path -LiteralPath (Join-Path $candidate '.git'))) { $gitRoot = $candidate }
    foreach ($name in $configNames) {
      $configCandidate=if($name -and [IO.Path]::IsPathRooted($name)){$name}elseif($name){Join-Path $candidate $name}else{$null}
      if ($configCandidate -and (Test-Path -LiteralPath $configCandidate -PathType Leaf)) { $p4Evidence = $true }
    }
    $parent = Split-Path -Path $candidate -Parent
    if (-not $parent -or $parent -eq $candidate) { break }
    $candidate = $parent
  }
  if ($Provider -eq 'Auto') {
    if ($declared -ne 'Auto') { $Provider = $declared }
    elseif ($gitRoot -and $p4Evidence) { throw 'Both Git and Perforce evidence found. Select -SourceControlProvider Git or Perforce explicitly.' }
    elseif ($gitRoot) { $Provider = 'Git' }
    elseif ($p4Evidence) { $Provider = 'Perforce' }
    else { $Provider = 'None' }
  }
  $context = [ordered]@{ Provider=$Provider; ProjectRoot=$root; GitRoot=$gitRoot; Client=$null; ClientRoot=$null; User=$null; Stream=$null; ServerVersion=$null; Online=$false }
  if ($Online -and $Provider -eq 'Perforce') {
    $info = @(Invoke-UEToolSuiteP4 -RepoRoot $root -Arguments @('info')) | Where-Object { $_.ContainsKey('clientName') } | Select-Object -First 1
    if (-not $info -or -not $info.clientRoot -or $info.clientName -eq '*unknown*') { throw 'No usable Perforce client is selected. Configure P4CONFIG/P4CLIENT locally.' }
    $context.Client = [string]$info.clientName
    $context.ClientRoot = [string]$info.clientRoot
    $context.User = [string]$info.userName
    $context.Stream = [string]$info.clientStream
    $context.ServerVersion = [string]$info.serverVersion
    if($context.ServerVersion -match '/(?<year>20\d\d)\.(?<release>\d+)/' -and ([int]$Matches.year -lt 2025)) { throw 'Perforce support requires a 2025.1 or newer server and CLI.' }
    $context.Online = $true
    [void](Invoke-UEToolSuiteP4 -RepoRoot $root -Arguments @('login','-s'))
  }
  return [pscustomobject]$context
}

function ConvertTo-UEToolSuiteP4FileSpec {
  param([Parameter(Mandatory)][string]$Path)
  if ($Path.Contains('...') -or $Path.Contains('*')) { throw "Perforce wildcard paths are not allowed in file transactions: $Path" }
  return $Path.Replace('%','%25').Replace('#','%23').Replace('@','%40')
}

function Test-UEToolSuitePrivatePath {
  param([Parameter(Mandatory)][string]$RelativePath)
  $path = $RelativePath.Replace('\','/')
  if($path.StartsWith('@user/')){return $true}
  if($path.StartsWith('Docs/',[StringComparison]::OrdinalIgnoreCase)){return $false}
  return ($path -match '^(Binaries|Intermediate|Saved|DerivedDataCache)(/|$)' -or
    $path -match '^Plugins/(?:.*/)?(Binaries|Intermediate)(/|$)' -or $path -match '(^|/)node_modules(/|$)' -or
    $path -match '^website/(\.docusaurus|build|build-debug|\.cache)(/|$)' -or $path -match '^\.ue-tools/(local|state)(/|$)' -or
    $path -match '^\.ue-tools-installer-(backups|updates)(/|$)' -or $path -match '^\.[^/]+-local(/|$)' -or
    $path -match '(^|/)[^/]*Results(/|$)' -or $path -match '^website/static/ue-tools/editor-runtime\.json$')
}

function Get-UEToolSuiteFileHash {
  param([Parameter(Mandatory)][string]$Path)
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Resolve-UEToolSuiteContainedPath {
  param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][string]$RelativePath)
  $root = [IO.Path]::GetFullPath($RepoRoot).TrimEnd('\','/')
  $path = [IO.Path]::GetFullPath((Join-Path $root $RelativePath))
  if (-not $path.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { throw "Path is outside project: $RelativePath" }
  $probe = $path
  while ($probe -and $probe -ne $root) {
    if (Test-Path -LiteralPath $probe) {
      if ((Get-Item -LiteralPath $probe -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse paths are not supported by source-control transactions: $probe" }
    }
    $probe = Split-Path -Parent $probe
  }
  return $path
}

function Get-UEToolSuiteP4PathState {
  param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][string]$RelativePath)
  $path = Resolve-UEToolSuiteContainedPath $RepoRoot $RelativePath
  $spec = ConvertTo-UEToolSuiteP4FileSpec $path
  $where = @(Invoke-UEToolSuiteP4 $RepoRoot @('where',$spec) -AllowEmpty)
  $mapped = @($where | Where-Object { $_.ContainsKey('path') -and -not $_.ContainsKey('unmap') -and ([IO.Path]::GetFullPath([string]$_.path) -eq $path) })
  if (-not $mapped.Count) {
    if (Test-UEToolSuitePrivatePath $RelativePath) { return @{Path=$path; Spec=$spec; Tracked=$false; Action=''; Change=''; Mapped=$false} }
    throw "Perforce path is not mapped in the selected client: $RelativePath"
  }
  $stats = @(Invoke-UEToolSuiteP4 $RepoRoot @('fstat','-Or',$spec) -AllowEmpty)
  $stat = $stats | Where-Object { $_.ContainsKey('depotFile') } | Select-Object -First 1
  if ($stat -and ($stat.ContainsKey('unresolved') -or @($stat.Keys|Where-Object {$_ -match '^otherLock'}).Count -or ($stat.ContainsKey('otherOpen') -and [string]$stat.headType -match '\+.*l'))) {
    throw "Perforce file is unresolved or exclusively opened by another client: $RelativePath"
  }
  $tracked = ($null -ne $stat -and $stat.headAction -notin @('delete','move/delete') -and $stat.ContainsKey('headRev'))
  if ((Test-UEToolSuitePrivatePath $RelativePath) -and ($tracked -or ($stat -and $stat.action))) { throw "Private/generated suite state is tracked in Perforce; remove it from depot tracking before continuing: $RelativePath" }
  return @{Path=$path; Spec=$spec; Tracked=$tracked; Action=[string]$stat.action; Change=[string]$stat.change; Type=[string]$stat.type; Mapped=$true; Stat=$stat}
}

function New-UEToolSuiteP4Changelist {
  param([Parameter(Mandatory)]$Context, [string]$Description='UE Tool Suite file operation')
  $form = "Change: new`nClient: $($Context.Client)`nUser: $($Context.User)`nDescription:`n`t$Description`n"
  $records = @(Invoke-UEToolSuiteP4 $Context.ProjectRoot @('change','-i') -InputText $form)
  $text = ($records | ForEach-Object { $_.data }) -join ' '
  if ($text -notmatch 'Change (\d+) created') { throw 'Could not identify the new Perforce pending changelist.' }
  return $Matches[1]
}

function Invoke-UEToolSuiteFileTransaction {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Changes,
    [System.Collections.IDictionary]$ReadSet = @{},
    [System.Collections.IDictionary]$Moves = @{},
    [ValidateSet('Auto','Git','Perforce','None')][string]$Provider = 'Auto',
    [switch]$DryRun,
    [scriptblock]$BeforeApply,
    [scriptblock]$AfterApply
  )
  foreach ($relative in $ReadSet.Keys) {
    if ((Get-UEToolSuiteFileHash (Resolve-UEToolSuiteContainedPath $RepoRoot $relative)) -ne $ReadSet[$relative]) { throw "Content conflict detected before source-control write: $relative" }
  }
  if ($Changes.Count -eq 0) { if($AfterApply){& $AfterApply}; return }
  $effective = [Collections.Generic.List[object]]::new()
  foreach ($change in $Changes) {
    $currentHash = Get-UEToolSuiteFileHash (Resolve-UEToolSuiteTransactionPath $RepoRoot ([string]$change.Path))
    if ($change.PSObject.Properties['ExpectedHash'] -and $currentHash -ne $change.ExpectedHash) { throw "Content conflict detected before source-control write: $($change.Path)" }
    $nextHash = if ($null -ne $change.Bytes) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$change.Bytes)) } else { $null }
    if ($nextHash -ne $currentHash) { [void]$effective.Add($change) }
  }
  $Changes = @($effective.ToArray())
  if (-not $Changes.Count) { if($AfterApply){& $AfterApply}; return }
  $context = Get-UEToolSuiteSourceControlContext $RepoRoot -Provider $Provider
  if ($context.Provider -eq 'Perforce') { $context = Get-UEToolSuiteSourceControlContext $RepoRoot -Provider Perforce -Online }
  $states = @{}; $original = @{}; $attributes = @{}; $touched = [Collections.Generic.List[string]]::new()
  $applied = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  $preparedMetadata=@{}
  $blockedRollback=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  $rememberMetadata={param($relative);$state=Get-UEToolSuiteP4PathState $RepoRoot $relative;$preparedMetadata[$relative]=@{Action=$state.Action;Change=$state.Change;Type=$state.Type}}
  $createdDirectories = [Collections.Generic.List[string]]::new()
  $changeNumber = $null; $newChange = $false
  $journalRoot = $null
  foreach ($change in $Changes) {
    $relative = [string]$change.Path
    if ($states.ContainsKey($relative)) { throw "Duplicate transaction path: $relative" }
    $path = Resolve-UEToolSuiteTransactionPath $RepoRoot $relative
    $original[$relative] = if (Test-Path -LiteralPath $path -PathType Leaf) { ,([IO.File]::ReadAllBytes($path)) } else { $null }
    $attributes[$relative] = if (Test-Path -LiteralPath $path) { [IO.File]::GetAttributes($path) } else { $null }
    if ($context.Provider -eq 'Perforce' -and -not $relative.StartsWith('@user/')) {
      $state = Get-UEToolSuiteP4PathState $RepoRoot $relative
      if ($state.Action -and $state.Action -notin @('edit','add') -and -not($state.Action -eq 'move/add' -and $null -ne $change.Bytes -and -not $Moves.Contains($relative))) { throw "Incompatible pending Perforce action '$($state.Action)' on $relative. Resolve it explicitly first." }
      if (-not $state.Tracked -and -not $state.Action -and $null -eq $change.Bytes -and -not (Test-Path -LiteralPath $path)) { throw "Missing transaction delete path: $relative" }
      if (-not $state.Tracked -and -not $state.Action -and -not (Test-UEToolSuitePrivatePath $relative) -and -not (Test-UEToolSuiteGeneratedLocalFile $relative) -and $null -ne $change.Bytes) {
        $ignored = @(Invoke-UEToolSuiteP4 $RepoRoot @('ignores','-i',$state.Path) -AllowEmpty)
        if ($ignored.Count) { throw "New authored file is ignored by Perforce: $relative. Review the effective P4IGNORE rules." }
      }
      $states[$relative] = $state
    }
    else { $states[$relative] = @{Path=$path; Tracked=$false; Action=''; Change=''} }
  }
  $assertUnchanged = {
    foreach ($relative in $ReadSet.Keys) {
      $path = Resolve-UEToolSuiteContainedPath $RepoRoot $relative
      if ((Get-UEToolSuiteFileHash $path) -ne $ReadSet[$relative]) { throw "Content conflict detected before source-control write: $relative" }
    }
    foreach ($change in $Changes) {
      if ($change.PSObject.Properties['ExpectedHash'] -and (Get-UEToolSuiteFileHash $states[$change.Path].Path) -ne $change.ExpectedHash) { throw "Content conflict detected before source-control write: $($change.Path)" }
    }
  }
  & $assertUnchanged
  if ($DryRun) { return @($Changes | ForEach-Object { [pscustomobject]@{Path=$_.Path; Action=$(if ($null -eq $_.Bytes) {'delete'} elseif ($null -eq $original[$_.Path]) {'add'} else {'edit'})} }) }
  # A durable journal is created before any provider mutation. Original bytes
  # and pending metadata remain available if either filesystem or P4 rollback fails.
  if ($context.Provider -eq 'Perforce') {
    $journalRoot = Resolve-UEToolSuiteContainedPath $RepoRoot ('.ue-tools/local/transactions/' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $journalRoot -Force | Out-Null
    $journal = @(); $index = 0
    foreach ($change in $Changes) {
      $relative = [string]$change.Path
      if ($null -ne $original[$relative]) { [IO.File]::WriteAllBytes((Join-Path $journalRoot "$index.bin"), $original[$relative]) }
      $journal += @{Path=$relative; Backup="$index.bin"; Existed=($null -ne $original[$relative]); Action=$states[$relative].Action; Change=$states[$relative].Change; Type=$states[$relative].Type}
      $index++
    }
    @{schemaVersion=1; Client=$context.Client; User=$context.User; Files=$journal} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $journalRoot 'journal.json') -Encoding utf8NoBOM
  }
  try {
    $movedDestinations=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $needsOpen = @($Changes | Where-Object { -not (Test-UEToolSuitePrivatePath $_.Path) -and -not $states[$_.Path].Action -and ($states[$_.Path].Tracked -or -not(Test-UEToolSuiteGeneratedLocalFile $_.Path)) })
    if ($context.Provider -eq 'Perforce' -and $needsOpen.Count) {
      $localConfigPath = Join-Path $RepoRoot '.ue-tools/local/source-control.json'
      if (Test-Path -LiteralPath $localConfigPath) {
        $localConfig = Get-Content -LiteralPath $localConfigPath -Raw | ConvertFrom-Json -AsHashtable
        if(-not($localConfig -is [Collections.IDictionary]) -or [int]$localConfig.schemaVersion -ne 1){throw 'Unsupported local Perforce changelist configuration.'}
        $changeNumber = [string]$localConfig.changelist
        if ($changeNumber -notmatch '^[1-9][0-9]*$') { throw 'The local Perforce changelist must be a numbered pending changelist.' }
        $pending = @(Invoke-UEToolSuiteP4 $RepoRoot @('change','-o',$changeNumber)) | Select-Object -First 1
        if ($pending.Status -ne 'pending' -or $pending.Client -ne $context.Client -or $pending.User -ne $context.User) { throw 'The selected changelist must be pending and owned by the current user/client.' }
      }
      else { $changeNumber = New-UEToolSuiteP4Changelist $context; $newChange = $true }
    }
    if($journalRoot){
      @{schemaVersion=1;Client=$context.Client;User=$context.User;TransactionChange=$changeNumber;Moves=$Moves;Files=$journal}|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $journalRoot 'journal.json') -Encoding utf8NoBOM
    }
    if ($BeforeApply) { & $BeforeApply }
    & $assertUnchanged
    if ($context.Provider -eq 'Perforce') {
      foreach ($change in $Changes) {
        $relative = [string]$change.Path; $state = $states[$relative]
        if (Test-UEToolSuitePrivatePath $relative) { continue }
        if ($state.Tracked -and -not $state.Action -and ($null -ne $change.Bytes -or $Moves.Contains($relative))) {
          [void]$touched.Add($relative)
          [void](Invoke-UEToolSuiteP4 $RepoRoot @('edit','-c',$changeNumber,$state.Spec))
          & $rememberMetadata $relative
        }
      }
      foreach ($source in $Moves.Keys) {
        $destination = [string]$Moves[$source]
        if (-not $states.ContainsKey($source) -or -not $states.ContainsKey($destination) -or -not $states[$source].Tracked) { continue }
        if ($states[$destination].Tracked -or $states[$destination].Action) { throw "Perforce move destination is already tracked/opened: $destination" }
        if (-not $touched.Contains($source)) { [void]$touched.Add($source) }
        [void]$touched.Add($destination)
        $moveChange = if ($states[$source].Change) { $states[$source].Change } else { $changeNumber }
        [void](Invoke-UEToolSuiteP4 $RepoRoot @('move','-k','-c',$moveChange,$states[$source].Spec,$states[$destination].Spec))
        & $rememberMetadata $source
        & $rememberMetadata $destination
        [void]$movedDestinations.Add($destination)
      }
      foreach ($change in $Changes) {
        $relative = [string]$change.Path; $state = $states[$relative]
        if ($null -eq $change.Bytes -and $state.Tracked -and -not $Moves.Contains($relative)) {
          if (-not $touched.Contains($relative)) { [void]$touched.Add($relative) }
          $deleteChange = if ($state.Change) { $state.Change } else { $changeNumber }
          if($state.Action -eq 'edit'){[void](Invoke-UEToolSuiteP4 $RepoRoot @('revert','-k',$state.Spec))}
          [void](Invoke-UEToolSuiteP4 $RepoRoot @('delete','-k','-c',$deleteChange,$state.Spec))
          & $rememberMetadata $relative
        }
        elseif($null -eq $change.Bytes -and $state.Action -eq 'add'){
          [void]$touched.Add($relative)
          [void](Invoke-UEToolSuiteP4 $RepoRoot @('revert','-k',$state.Spec))
          & $rememberMetadata $relative
        }
      }
    }
    & $assertUnchanged
    foreach ($change in $Changes) {
      $path = $states[$change.Path].Path
      if ($null -eq $change.Bytes) {
        if($context.Provider -eq 'Perforce' -and $states[$change.Path].Tracked -and -not $Moves.Contains([string]$change.Path)){
          if((Get-UEToolSuiteP4PathState $RepoRoot $change.Path).Action -ne 'delete'){throw "Perforce did not open the requested delete: $($change.Path)"}
          # delete -k deliberately preserves the local read-only file. Force is
          # used only after confirming its pending delete, never as a checkout.
          Remove-Item -LiteralPath $path -Force
        }else{[IO.File]::Delete($path)}
        [void]$applied.Add([string]$change.Path); continue
      }
      $parent = Split-Path -Parent $path
      $missing = [Collections.Generic.List[string]]::new()
      $probe = $parent
      while (-not (Test-Path -LiteralPath $probe)) { [void]$missing.Add($probe); $probe = Split-Path -Parent $probe }
      for ($i=$missing.Count-1; $i -ge 0; $i--) { New-Item -ItemType Directory -Path $missing[$i] | Out-Null; [void]$createdDirectories.Add($missing[$i]) }
      $temp = Join-Path $parent ('.uetools-' + [guid]::NewGuid().ToString('N') + '.tmp')
      try { [IO.File]::WriteAllBytes($temp, [byte[]]$change.Bytes); [IO.File]::Move($temp,$path,$true); [void]$applied.Add([string]$change.Path) }
      finally { if (Test-Path -LiteralPath $temp) { [IO.File]::Delete($temp) } }
    }
    if ($context.Provider -eq 'Perforce') {
      foreach ($change in $Changes) {
        $relative=[string]$change.Path; $state=$states[$relative]
        if ($null -ne $change.Bytes -and -not $state.Tracked -and -not $state.Action -and -not (Test-UEToolSuitePrivatePath $relative) -and -not (Test-UEToolSuiteGeneratedLocalFile $relative) -and -not $movedDestinations.Contains($relative)) {
          [void]$touched.Add($relative)
          $addChange=$changeNumber
          foreach($source in $Moves.Keys){if($Moves[$source] -eq $relative -and $states[$source].Action -eq 'add'){$addChange=$states[$source].Change}}
          [void](Invoke-UEToolSuiteP4 $RepoRoot @('add','-f','-c',$addChange,$state.Path))
          & $rememberMetadata $relative
        }
      }
      $reportStates=@{}
      foreach($change in $Changes){
        $relative=[string]$change.Path
        if(Test-UEToolSuitePrivatePath $relative){continue}
        $state=$states[$relative]
        $expected=if($Moves.Contains($relative) -and $state.Tracked){'move/delete'}elseif($movedDestinations.Contains($relative)){'move/add'}elseif($null -eq $change.Bytes){if($state.Tracked){'delete'}else{''}}elseif($state.Action){$state.Action}elseif($state.Tracked){'edit'}elseif(Test-UEToolSuiteGeneratedLocalFile $relative){''}else{'add'}
        $reportStates[$relative]=Get-UEToolSuiteP4PathState $RepoRoot $relative
        if($reportStates[$relative].Action -ne $expected){throw "Perforce did not prepare the requested action '$expected' for $relative"}
      }
    }
    if ($AfterApply) { & $AfterApply }
    if($newChange){
      try{
        $pendingFiles=@(Invoke-UEToolSuiteP4 $RepoRoot @('opened','-c',$changeNumber) -AllowEmpty)
        if(-not $pendingFiles.Count){[void](Invoke-UEToolSuiteP4 $RepoRoot @('change','-d',$changeNumber));$newChange=$false;$changeNumber=$null}
      }catch{Write-Warning "File operation completed; could not clean up its empty changelist $changeNumber."}
    }
    if ($journalRoot) { try { Remove-Item -LiteralPath $journalRoot -Recurse -Force } catch { Write-Warning "Operation completed; recovery journal cleanup failed: $journalRoot" } }
    if ($context.Provider -eq 'Perforce') {
      Write-Host ("[SourceControl] Applied {0} file change(s). Nothing was submitted." -f $Changes.Count)
      foreach($change in $Changes | Sort-Object Path){
        $relative=[string]$change.Path
        $operation=if($null -eq $change.Bytes){'delete'}elseif($null -eq $original[$relative]){'add'}else{'edit'}
        $pending=$reportStates[$relative]
        if($pending -and $pending.Action){
          Write-Host "[SourceControl] P4 $($pending.Action) $relative (changelist $($pending.Change))"
        }elseif($states[$relative].Action -eq 'add' -and $null -eq $change.Bytes){
          Write-Host "[SourceControl] P4 cancel-add $relative (removed from changelist $($states[$relative].Change))"
        }else{
          Write-Host "[SourceControl] LOCAL $operation $relative (not opened in Perforce)"
        }
      }
    }
  }
  catch {
    $failure = $_; $rollbackErrors = [Collections.Generic.List[string]]::new()
    if ($context.Provider -eq 'Perforce') {
      foreach ($relative in @($touched | Select-Object -Unique)) {
        try {
          $current=Get-UEToolSuiteP4PathState $RepoRoot $relative
          $initial=$states[$relative]
          if($current.Action -eq $initial.Action -and $current.Change -eq $initial.Change -and $current.Type -eq $initial.Type){continue}
          if($preparedMetadata.ContainsKey($relative)){
            $prepared=$preparedMetadata[$relative]
            if($current.Action -ne $prepared.Action -or $current.Change -ne $prepared.Change -or $current.Type -ne $prepared.Type){[void]$blockedRollback.Add($relative);throw "Concurrent pending-state change prevents rollback of $relative"}
          }elseif(-not($newChange -and $current.Change -eq $changeNumber) -and -not($initial.Action -eq 'edit' -and -not $current.Action)){
            [void]$blockedRollback.Add($relative);throw "Cannot prove ownership of pending-state change for $relative"
          }
          [void](Invoke-UEToolSuiteP4 $RepoRoot @('revert','-k',$states[$relative].Spec) -AllowEmpty)
          if ($states[$relative].Action -eq 'edit') { [void](Invoke-UEToolSuiteP4 $RepoRoot @('edit','-t',$states[$relative].Type,'-c',$states[$relative].Change,$states[$relative].Spec)) }
        } catch { [void]$rollbackErrors.Add("Pending state $relative : $($_.Exception.Message)") }
      }
    }
    foreach ($change in $Changes) {
      $relative=[string]$change.Path; $path=$states[$relative].Path
      try {
        if($blockedRollback.Contains($relative)){throw "Pending-state concurrency prevents file rollback of $relative"}
        if (-not $applied.Contains($relative)) {
          # A preflight conflict must never overwrite another process's edit.
          # Restore permissions only when provider preparation changed them and
          # the original content is still present.
          if ($touched.Contains($relative) -and $null -ne $attributes[$relative] -and (Test-Path -LiteralPath $path)) { [IO.File]::SetAttributes($path,$attributes[$relative]) }
          continue
        }
        $expectedAppliedHash = if ($null -ne $change.Bytes) { [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([byte[]]$change.Bytes)) } else { $null }
        if ((Get-UEToolSuiteFileHash $path) -ne $expectedAppliedHash) { throw "Concurrent external edit prevents rollback of $relative" }
        if ($null -eq $original[$relative]) { [IO.File]::Delete($path) }
        else {
          [IO.Directory]::CreateDirectory((Split-Path -Parent $path)) | Out-Null
          # P4 may restore read-only status while rolling metadata back.
          if (Test-Path -LiteralPath $path) { [IO.File]::SetAttributes($path,[IO.FileAttributes]::Normal) }
          [IO.File]::WriteAllBytes($path,$original[$relative])
          [IO.File]::SetAttributes($path,$attributes[$relative])
        }
      } catch { [void]$rollbackErrors.Add("File $relative : $($_.Exception.Message)") }
    }
    for ($i=$createdDirectories.Count-1; $i -ge 0; $i--) {
      try { if (-not @(Get-ChildItem -LiteralPath $createdDirectories[$i] -Force).Count) { [IO.Directory]::Delete($createdDirectories[$i]) } } catch { [void]$rollbackErrors.Add($_.Exception.Message) }
    }
    if ($newChange) { try { [void](Invoke-UEToolSuiteP4 $RepoRoot @('change','-d',$changeNumber)) } catch { [void]$rollbackErrors.Add($_.Exception.Message) } }
    if($context.Provider -eq 'Perforce'){
      foreach($relative in @($touched|Select-Object -Unique)){
        if($states[$relative].Action -eq 'add' -and -not $blockedRollback.Contains($relative)){
          try{[void](Invoke-UEToolSuiteP4 $RepoRoot @('add','-f','-t',$states[$relative].Type,'-c',$states[$relative].Change,$states[$relative].Path))}catch{[void]$rollbackErrors.Add($_.Exception.Message)}
        }
      }
    }
    if ($rollbackErrors.Count) { throw "$($failure.Exception.Message) Rollback incomplete. Recovery journal: $journalRoot. $($rollbackErrors -join ' ')" }
    if ($journalRoot) { Remove-Item -LiteralPath $journalRoot -Recurse -Force }
    throw $failure
  }
}

function Get-UEToolSuiteScopedFiles {
  param([string]$RepoRoot, [string[]]$RelativePaths)
  $files = @{}
  foreach ($relative in $RelativePaths) {
    $path = Resolve-UEToolSuiteContainedPath $RepoRoot $relative
    if (-not (Test-Path -LiteralPath $path)) { continue }
    $pending = [Collections.Generic.Stack[string]]::new(); $pending.Push($path)
    while ($pending.Count) {
      $item = Get-Item -LiteralPath $pending.Pop() -Force
      $rel = [IO.Path]::GetRelativePath($RepoRoot,$item.FullName).Replace('\','/')
      if ($rel -match '^(website/(node_modules|\.docusaurus|build|build-debug|\.cache)|\.git|Binaries|Saved|DerivedDataCache)(/|$)') { continue }
      if ($rel -match '^Intermediate(/|$)' -and $rel -notmatch '^Intermediate/ProjectFiles(/|$)') { continue }
      if ($rel -match '^\.ue-tools/(local/transactions|state/docs-server|state/docs-editor)(/|$)' -or $rel -eq 'website/static/ue-tools/editor-runtime.json') { continue }
      if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse paths cannot be staged: $rel" }
      if ($item.PSIsContainer) { foreach ($child in Get-ChildItem -LiteralPath $item.FullName -Force) { $pending.Push($child.FullName) } }
      else { $files[$rel] = $item.FullName }
    }
  }
  return $files
}

function Invoke-UEToolSuiteStagedMutation {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$RepoRoot,
    [Parameter(Mandatory)][string[]]$RelativePaths,
    [Parameter(Mandatory)][scriptblock]$Action,
    [scriptblock]$GetMoves,
    [scriptblock]$BeforeApply,
    [ValidateSet('Auto','Git','Perforce','None')][string]$Provider = 'Auto',
    [switch]$DryRun
  )
  # The plan runs only in a disposable tree, even when the caller requested
  # WhatIf. The resulting transaction, not the planner, controls actual writes.
  $WhatIfPreference = $false
  $RepoRoot = (Resolve-Path -LiteralPath $RepoRoot -ErrorAction Stop).Path
  $stage = Join-Path ([IO.Path]::GetTempPath()) ('uetools-plan-' + [guid]::NewGuid().ToString('N'))
  $stageRoot = Join-Path $stage (Split-Path -Leaf $RepoRoot)
  $originalLocation = Get-Location
  try {
    New-Item -ItemType Directory -Path $stageRoot -Force | Out-Null
    foreach($relative in $RelativePaths){if(Test-Path -LiteralPath (Resolve-UEToolSuiteContainedPath $RepoRoot $relative) -PathType Container){[IO.Directory]::CreateDirectory((Resolve-UEToolSuiteContainedPath $stageRoot $relative))|Out-Null}}
    $before = Get-UEToolSuiteScopedFiles $RepoRoot $RelativePaths
    $readSet = @{}
    foreach ($relative in $before.Keys) {
      $readSet[$relative] = Get-UEToolSuiteFileHash $before[$relative]
      $destination = Resolve-UEToolSuiteContainedPath $stageRoot $relative
      [IO.Directory]::CreateDirectory((Split-Path -Parent $destination)) | Out-Null
      [IO.File]::Copy($before[$relative],$destination)
      [IO.File]::SetAttributes($destination,[IO.FileAttributes]::Normal)
    }
    $script:UEToolSuiteSourceControlStageDepth++
    $mapping=@{Stage=$stageRoot;Original=(Get-UEToolSuiteOriginalPath $RepoRoot);ExternalChanges=[ordered]@{}}
    [void]$script:UEToolSuiteStageMappings.Add($mapping)
    try { $output = @(& $Action $stageRoot) }
    finally { $script:UEToolSuiteSourceControlStageDepth--; $script:UEToolSuiteStageMappings.RemoveAt($script:UEToolSuiteStageMappings.Count-1) }
    $after = Get-UEToolSuiteScopedFiles $stageRoot $RelativePaths
    foreach($relative in $after.Keys) {
      if([IO.Path]::GetExtension($relative) -in @('.json','.jsonc','.md','.mdx','.ps1','.ts','.tsx','.txt','.code-workspace','.rsp','.sln','.slnx','.vcxproj','.filters','.props','.targets')) {
        $text=[IO.File]::ReadAllText($after[$relative])
        $translated=Convert-UEToolSuiteStagedText $text $stageRoot $RepoRoot
        if($translated -cne $text){[IO.File]::WriteAllText($after[$relative],$translated,[Text.UTF8Encoding]::new($false))}
      }
      $oldName=if($before.ContainsKey($relative)){[IO.Path]::GetRelativePath($RepoRoot,$before[$relative]).Replace('\','/')}else{$null}
      if($oldName -and $oldName -cne $relative){throw 'Case-only Perforce renames require an explicit intermediate name; no files were changed.'}
    }
    $changes = @(
      foreach ($relative in @(@($before.Keys) + @($after.Keys) | Sort-Object -Unique)) {
        $newHash = if ($after.ContainsKey($relative)) { Get-UEToolSuiteFileHash $after[$relative] } else { $null }
        if ($newHash -eq $readSet[$relative]) { continue }
        $bytes = if ($after.ContainsKey($relative)) { ,([IO.File]::ReadAllBytes($after[$relative])) } else { $null }
        [pscustomobject]@{Path=$relative; Bytes=$bytes; ExpectedHash=$readSet[$relative]}
      }
    )
    foreach($external in $mapping.ExternalChanges.Values){
      $text=[Text.Encoding]::UTF8.GetString($external.Bytes)
      $external.Bytes=[Text.Encoding]::UTF8.GetBytes((Convert-UEToolSuiteStagedText $text $stageRoot $RepoRoot))
      $changes+=@($external)
    }
    $moves = if ($GetMoves) { & $GetMoves $stageRoot $output $changes } else { @{} }
    # Recheck the complete read set, including newly introduced siblings, before
    # committing reference-aware edits planned from a whole Docs tree.
    $current = Get-UEToolSuiteScopedFiles $RepoRoot $RelativePaths
    if ((@($before.Keys | Sort-Object) -join "`0") -cne (@($current.Keys | Sort-Object) -join "`0")) { throw 'Content conflict detected: the staged file set changed during planning.' }
    Invoke-UEToolSuiteFileTransaction -RepoRoot $RepoRoot -Changes $changes -ReadSet $readSet -Moves $moves -BeforeApply $BeforeApply -Provider $Provider -DryRun:$DryRun
    if(-not $DryRun){
      $oldDirectories=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
      foreach($relative in $before.Keys){$parent=Split-Path -Parent $relative;while($parent){[void]$oldDirectories.Add($parent);$parent=Split-Path -Parent $parent}}
      foreach($relative in @($oldDirectories | Sort-Object Length -Descending)){
        if(-not(Test-Path -LiteralPath (Join-Path $stageRoot $relative) -PathType Container)){
          $directory=Resolve-UEToolSuiteContainedPath $RepoRoot $relative
          if((Test-Path -LiteralPath $directory -PathType Container) -and -not @(Get-ChildItem -LiteralPath $directory -Force).Count){[IO.Directory]::Delete($directory)}
        }
      }
    }
    foreach($item in $output){if($item -is [string]){$item.Replace($stageRoot,$RepoRoot)}else{$item}}
  }
  finally {
    $restoreLocation=if(Test-Path -LiteralPath $originalLocation.Path -PathType Container){$originalLocation.Path}else{$RepoRoot}
    try { Set-Location -LiteralPath $restoreLocation }
    finally {
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    if (-not ([IO.Path]::GetFullPath($stage)).StartsWith($tempRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe stage cleanup path.' }
    if(Test-Path -LiteralPath $stage){
      try { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction Stop }
      catch { Write-Warning "Temporary staging cleanup failed; remove this directory after the command finishes: $stage. $($_.Exception.Message)" }
    }
    }
  }
}

function Test-UEToolSuiteSourceControlStaging { return ($script:UEToolSuiteSourceControlStageDepth -gt 0) }

function Get-UEToolSuiteUnrealStageScopes {
  param([string]$RepoRoot,[string]$ProjectName)
  $scopes=[Collections.Generic.List[string]]::new()
  foreach($path in @('Source','Config','.vscode','Intermediate/ProjectFiles','.ignore','.ue-tools/source-control.json','.ue-tools/workspace-settings','.ue-tools/local/workspace-settings.jsonc','.ue-tools/local/workspace-profile.json','.ue-tools/state/workspace-sync',"$ProjectName.code-workspace")){[void]$scopes.Add($path)}
  foreach($file in Get-ChildItem -LiteralPath $RepoRoot -File){if($file.Extension -in @('.uproject','.uprojectdirs','.code-workspace','.sln','.slnx')){[void]$scopes.Add($file.Name)}}
  $plugins=Join-Path $RepoRoot 'Plugins'
  if(Test-Path -LiteralPath $plugins -PathType Container){
    $queue=[Collections.Generic.Stack[string]]::new();$queue.Push($plugins)
    while($queue.Count){
      $directory=$queue.Pop()
      foreach($item in Get-ChildItem -LiteralPath $directory -Force){
        if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Cannot stage a plugin through a reparse path: $($item.FullName)"}
        if($item.PSIsContainer){
          if($item.Name -in @('Source','Config')){[void]$scopes.Add([IO.Path]::GetRelativePath($RepoRoot,$item.FullName))}
          elseif($item.Name -notin @('Content','Resources','Binaries','Intermediate','Saved','DerivedDataCache','.git','node_modules')){$queue.Push($item.FullName)}
        }elseif($item.Extension -eq '.uplugin'){[void]$scopes.Add([IO.Path]::GetRelativePath($RepoRoot,$item.FullName))}
      }
    }
  }
  return @($scopes.ToArray() | Sort-Object -Unique)
}

function Get-UEToolSuiteP4Help {
  @(
    'Usage: ue p4 <status|doctor|changelist <number|new>|help>'
    'status: show the selected project, client and pending project changes.'
    'doctor: check mapping, authentication, ignore rules and Unreal binary types.'
    'changelist <number>: use an existing numbered pending changelist owned by this user/client.'
    'changelist new: use a new dedicated changelist for each operation (the default).'
    'Existing opened files keep their changelist. Changes are never automatically submitted.'
    'Sync/switch streams using Perforce, then run ue build or ue settings sync explicitly.'
    'Git may still be required to download suite releases from GitHub.'
  )
}

function Invoke-UEToolSuiteP4Command {
  param([Parameter(Mandatory)][string]$RepoRoot, [string[]]$CommandArguments=@())
  $command = if ($CommandArguments.Count) { $CommandArguments[0].ToLowerInvariant() } else { 'help' }
  if ($command -in @('help','--help','-h','/?')) { Get-UEToolSuiteP4Help; return }
  if ($command -notin @('status','doctor','changelist')) { throw "Unknown Perforce command '$command'. Run 'ue p4 help'." }
  $context=Get-UEToolSuiteSourceControlContext $RepoRoot -Online
  if ($context.Provider -ne 'Perforce') { throw 'This command requires a Perforce-backed project. Select Perforce during installation or in .ue-tools/source-control.json.' }
  if ($command -eq 'changelist') {
    if ($CommandArguments.Count -ne 2 -or $CommandArguments[1] -notmatch '^(new|[1-9][0-9]*)$') { throw 'Usage: ue p4 changelist <number|new>' }
    $path=Join-Path $RepoRoot '.ue-tools/local/source-control.json'
    $bytes=$null
    if ($CommandArguments[1] -ne 'new') {
      $number=$CommandArguments[1]
      $pending=@(Invoke-UEToolSuiteP4 $RepoRoot @('change','-o',$number)) | Select-Object -First 1
      if ($pending.Status -ne 'pending' -or $pending.Client -ne $context.Client -or $pending.User -ne $context.User) { throw 'Changelist must be pending and owned by the current user/client.' }
      $bytes=[Text.Encoding]::UTF8.GetBytes((@{schemaVersion=1;changelist=$number}|ConvertTo-Json)+"`n")
    }
    Invoke-UEToolSuiteFileTransaction $RepoRoot @([pscustomobject]@{Path='.ue-tools/local/source-control.json';Bytes=$bytes;ExpectedHash=(Get-UEToolSuiteFileHash $path)})
    Write-Output "Perforce changelist selection: $($CommandArguments[1])."
    return
  }
  if ($CommandArguments.Count -gt 1) { throw "Unexpected arguments for ue p4 $command." }
  Write-Output "Provider: Perforce`nProject: $($context.ProjectRoot)`nClient: $($context.Client)`nClient root: $($context.ClientRoot)`nUser: $($context.User)"
  if ($context.Stream) { Write-Output "Stream: $($context.Stream)" }
  $spec=(ConvertTo-UEToolSuiteP4FileSpec $RepoRoot).TrimEnd('\','/')+'/...'
  if ($command -eq 'status') {
    foreach ($record in @(Invoke-UEToolSuiteP4 $RepoRoot @('opened',$spec) -AllowEmpty)) {
      if ($record.depotFile) { Write-Output "$($record.action) $($record.depotFile) (change $($record.change))" }
    }
    return
  }
  foreach ($file in @(Get-ChildItem -LiteralPath $RepoRoot -Filter '*.uproject' -File)) { [void](Get-UEToolSuiteP4PathState $RepoRoot $file.Name) }
  foreach ($sample in @('.ue-tools/local/ignore-probe.json','.ue-tools/state/ignore-probe.json','website/node_modules/ignore-probe.js','website/build/ignore-probe.html','website/static/ue-tools/editor-runtime.json')) {
    $ignored=@(Invoke-UEToolSuiteP4 $RepoRoot @('ignores','-i',(Join-Path $RepoRoot $sample)) -AllowEmpty)
    if (-not $ignored.Count) { Write-Warning "Private/generated path is not ignored by the effective P4IGNORE rules: $sample" }
  }
  foreach ($record in @(Invoke-UEToolSuiteP4 $RepoRoot @('fstat','-T','depotFile,headType',$spec) -AllowEmpty)) {
    if ($record.depotFile -match '\.(uasset|umap)$' -and ([string]$record.headType -notmatch '^binary\+.*l')) {
      Write-Warning "Recommend binary+l for $($record.depotFile); current type is $($record.headType). No server typemap or file type was changed."
    }
  }
  Write-Output 'Perforce mapping and authentication checks passed. Review any ignore/type warnings above.'
}

Export-ModuleMember -Function Invoke-UEToolSuiteP4, Get-UEToolSuiteSourceControlContext, ConvertTo-UEToolSuiteP4FileSpec, Test-UEToolSuitePrivatePath, Get-UEToolSuiteFileHash, Resolve-UEToolSuiteContainedPath, Get-UEToolSuiteP4PathState, Invoke-UEToolSuiteFileTransaction, Invoke-UEToolSuiteStagedMutation, Get-UEToolSuiteScopedFiles, Test-UEToolSuiteSourceControlStaging, Get-UEToolSuiteP4Help, Invoke-UEToolSuiteP4Command, Get-UEToolSuiteOriginalPath, Get-UEToolSuiteUnrealStageScopes, Assert-UEToolSuiteStagedWritePath, Register-UEToolSuiteStagedUserWrite, Convert-UEToolSuiteStagedText
