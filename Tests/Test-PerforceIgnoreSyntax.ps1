[CmdletBinding()]
param([switch]$FailFast)
$ErrorActionPreference='Stop'
$repoRoot=Split-Path -Parent $PSScriptRoot
$scratch=Join-Path ([IO.Path]::GetTempPath()) ('uetools-ignore-syntax-'+[guid]::NewGuid().ToString('N'))
$beforeIgnore=$env:P4IGNORE
$beforeConfig=$env:P4CONFIG
$beforeLocation=Get-Location
try {
  [IO.Directory]::CreateDirectory($scratch)|Out-Null
  Set-Location -LiteralPath $scratch
  $ignoreFile=Join-Path $scratch '.p4ignore'
  $env:P4IGNORE='.p4ignore'
  $env:P4CONFIG='.uetools-unused-ignore-test-config'
  $patterns=@(Get-Content (Join-Path $repoRoot 'payload/.p4ignore')|Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') })
  $checked=0
  foreach($pattern in $patterns){
    if($pattern.Contains('...')){throw "Depot wildcard is invalid in P4IGNORE: $pattern"}
    [IO.File]::WriteAllText($ignoreFile,$pattern+"`n",[Text.UTF8Encoding]::new($false))
    # Explicit /**/ requires an intervening directory. Unanchored basename
    # rules cover the root and nested directories without a leading **/.
    $variants=if($pattern.Contains('**')){@('Nested/Deep/')}elseif(-not $pattern.TrimEnd('/').Contains('/')){@('','Nested/Deep/')}else{@('')}
    foreach($recursivePath in $variants){
      $sample=$pattern.Replace('**/',$recursivePath).Replace('**',$recursivePath).Replace('*','Probe')
      if(-not $pattern.Contains('**') -and $recursivePath){$sample=$recursivePath+$sample}
      if($sample.EndsWith('/')){$sample+='Probe.txt'}
      $path=Join-Path $scratch $sample
      [IO.Directory]::CreateDirectory((Split-Path -Parent $path))|Out-Null
      [IO.File]::WriteAllText($path,'Disposable ignore witness')
      $result=@(& p4 -d $scratch ignores -i -v $path 2>&1) -join "`n"
      if($LASTEXITCODE -ne 0 -or -not $result.Contains($ignoreFile+':1:')){throw "P4IGNORE rule did not match its witness: '$pattern' -> '$sample': $result"}
      $checked++
    }
  }
  Copy-Item -LiteralPath (Join-Path $repoRoot 'payload/.p4ignore') -Destination $ignoreFile -Force
  foreach($sample in @('ArtSource/Probe.blend1','ArtSource/Nested/Deep/Probe.blend1','ArtSource/Probe.blend2','ArtSource/Probe_autosave.blend','ArtSource/~$Probe.blend','ArtSource/Nested/~$Probe.blend')){
    $result=@(& p4 -d $scratch ignores -i (Join-Path $scratch $sample) 2>&1)
    if(-not $result.Count){throw "Combined policy missed root/nested DCC recovery file: $sample"}
  }
  # Confirm the supported tokens independently, including scope and negation.
  [IO.File]::WriteAllText($ignoreFile,"# ignored comment`n/root-only.tmp`n*.audit`n!Keep.audit`nOnlyDirectory/`n",[Text.UTF8Encoding]::new($false))
  foreach($case in @(@('root-only.tmp',$true),@('Nested/root-only.tmp',$false),@('Other.audit',$true),@('Keep.audit',$false),@('OnlyDirectory',$false),@('OnlyDirectory/Child.txt',$true))){
    $witness=Join-Path $scratch $case[0]
    [IO.Directory]::CreateDirectory((Split-Path -Parent $witness))|Out-Null
    [IO.File]::WriteAllText($witness,'Disposable token witness')
    $result=@(& p4 -d $scratch ignores -i ([string]$case[0]) 2>&1)
    if([bool]$result.Count -ne $case[1]){$mappings=@(& p4 -d $scratch ignores -v $witness) -join "`n";throw "P4IGNORE token scope/negation mismatch: $($case[0]); expected=$($case[1]); count=$($result.Count); output=$($result -join ' '); mappings=$mappings"}
    [IO.File]::Delete($witness)
  }
  Write-Host "[PASS] All $($patterns.Count) payload rules matched $checked isolated root/nested witnesses using the real P4 CLI; comments, anchoring, directory matching and negation checked"
} finally {
  $env:P4IGNORE=$beforeIgnore
  $env:P4CONFIG=$beforeConfig
  Set-Location -LiteralPath $beforeLocation.Path
  $tempRoot=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
  if(-not([IO.Path]::GetFullPath($scratch)).StartsWith($tempRoot,[StringComparison]::OrdinalIgnoreCase)){throw 'Unsafe ignore fixture cleanup path.'}
  if(Test-Path -LiteralPath $scratch){Remove-Item -LiteralPath $scratch -Recurse -Force}
}
