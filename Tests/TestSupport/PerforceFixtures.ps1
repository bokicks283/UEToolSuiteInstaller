function New-TestPerforceFixture {
  param([string]$Root)
  $p4d = Get-Command p4d -CommandType Application -ErrorAction SilentlyContinue
  $p4dPath = if ($p4d) { $p4d.Source } elseif ($env:UE_TOOLS_TEST_P4D) { $env:UE_TOOLS_TEST_P4D } else { Join-Path $env:TEMP 'uetools-perforce-test-tools/p4d.exe' }
  if (-not (Test-Path -LiteralPath $p4dPath -PathType Leaf)) { throw 'Real Perforce tests require p4d. Set UE_TOOLS_TEST_P4D to a test server executable; production servers are never used.' }
  $portProbe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
  $portProbe.Start(); $port=$portProbe.LocalEndpoint.Port; $portProbe.Stop()
  $serverRoot=Join-Path $Root 'server'; New-Item -ItemType Directory -Path $serverRoot -Force | Out-Null
  & $p4dPath -r $serverRoot -xi | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'Could not initialize isolated Unicode test server.' }
  $start=[Diagnostics.ProcessStartInfo]::new($p4dPath)
  $start.UseShellExecute=$false; $start.CreateNoWindow=$true; $start.WindowStyle='Hidden'
  foreach($arg in @('-r',$serverRoot,'-p',"127.0.0.1:$port",'-L',(Join-Path $Root 'server.log'),'-J',(Join-Path $Root 'journal'))) { [void]$start.ArgumentList.Add($arg) }
  $process=[Diagnostics.Process]::Start($start)
  $fixture=[pscustomobject]@{Root=$Root;Port="127.0.0.1:$port";Process=$process;User='uetools_test';ClientA='uetools_a';ClientB='uetools_b';RootA=(Join-Path $Root 'Client A');RootB=(Join-Path $Root 'Client B')}
  try {
    $ready=$false
    for($i=0;$i -lt 60;$i++) {
      $tcp=[Net.Sockets.TcpClient]::new()
      try { $tcp.Connect('127.0.0.1',$port); $ready=$true; break } catch { Start-Sleep -Milliseconds 100 } finally { $tcp.Dispose() }
    }
    if(-not $ready) { throw 'Disposable p4d did not start.' }
    foreach($entry in @(@($fixture.ClientA,$fixture.RootA),@($fixture.ClientB,$fixture.RootB))) {
      New-Item -ItemType Directory -Path $entry[1] -Force | Out-Null
      $form="Client: $($entry[0])`nOwner: $($fixture.User)`nRoot: $($entry[1])`nOptions: noallwrite noclobber nocompress unlocked nomodtime normdir`nLineEnd: local`nView:`n`t//depot/... //$($entry[0])/...`n"
      Invoke-TestP4 $fixture @('client','-i') -InputText $form | Out-Null
      [IO.File]::WriteAllText((Join-Path $entry[1] '.p4config'),"P4PORT=$($fixture.Port)`nP4USER=$($fixture.User)`nP4CLIENT=$($entry[0])`nP4IGNORE=.p4ignore`n",[Text.UTF8Encoding]::new($false))
    }
    return $fixture
  } catch { if(-not $process.HasExited){$process.Kill($true);$process.WaitForExit()};$process.Dispose();throw }
}

function Invoke-TestP4 {
  param($Fixture,[string[]]$Arguments,[string]$Client,[string]$InputText)
  if(-not $Client){$Client=$Fixture.ClientA}
  $p4=(Get-Command p4 -CommandType Application -ErrorAction Stop).Source
  $start=[Diagnostics.ProcessStartInfo]::new($p4);$start.UseShellExecute=$false;$start.CreateNoWindow=$true
  $start.StandardInputEncoding=[Text.UTF8Encoding]::new($false);$start.RedirectStandardInput=$true;$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
  foreach($arg in @('-C','utf8','-p',$Fixture.Port,'-u',$Fixture.User,'-c',$Client)+$Arguments){[void]$start.ArgumentList.Add($arg)}
  $process=[Diagnostics.Process]::Start($start)
  try {
    $output=$process.StandardOutput.ReadToEndAsync();$errorOutput=$process.StandardError.ReadToEndAsync()
    if($InputText){$process.StandardInput.Write($InputText)};$process.StandardInput.Close()
    if(-not $process.WaitForExit(30000)){$process.Kill($true);$process.WaitForExit();throw 'Fixture p4 command timed out.'}
    $text=$output.GetAwaiter().GetResult();$errors=$errorOutput.GetAwaiter().GetResult()
    if($process.ExitCode -ne 0){throw "Fixture p4 $($Arguments[0]) failed: $text $errors"}
    return $text
  }finally{$process.Dispose()}
}

function Remove-TestPerforceFixture {
  param($Fixture)
  if($Fixture -and -not $Fixture.Process.HasExited){
    try{Invoke-TestP4 $Fixture @('admin','stop')|Out-Null;$Fixture.Process.WaitForExit(10000)|Out-Null}catch{}
    if(-not $Fixture.Process.HasExited){$Fixture.Process.Kill($true);$Fixture.Process.WaitForExit()}
  }
  if($Fixture){$Fixture.Process.Dispose()}
}
