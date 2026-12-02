$ErrorActionPreference='Stop'
. "$PSScriptRoot\board-remote.ps1"
$env:HERDR_BOARD_REMOTE_ALIAS='example-remote'
$env:HERDR_BOARD_REMOTE_HOST='FIXTURE-REMOTE'
$passed=0
function Assert($Condition,[string]$Name){if(!$Condition){throw "FAIL: $Name"};$script:passed++}
$temp=Join-Path ([IO.Path]::GetTempPath()) ('board-remote-'+[Guid]::NewGuid().ToString('N'))
try{
    $logs=New-Item -ItemType Directory -Path (Join-Path $temp 'logs') -Force
    $root=New-Item -ItemType Directory -Path (Join-Path $temp 'cards') -Force
    $batch=New-Item -ItemType Directory -Path (Join-Path $root.FullName 'O1-batch') -Force
    $card=Join-Path $batch.FullName 'card-O1-S1b.md'
    [IO.File]::WriteAllText($card,"# Fixture title`nPRIVATE PROMPT NEVER RETURN")
    $hash=(Get-FileHash $card -Algorithm SHA256).Hash
    $now=[DateTimeOffset]::Now
    $receipt=@{host='example-remote';card='S1b';cardSha=$hash;time=$now.AddMinutes(-2).ToString('o');model='fixture-model';effort='high'}
    $receiptPath=Join-Path $logs.FullName 'O1-S1b-dispatch.json'
    $receipt|ConvertTo-Json|Set-Content $receiptPath -Encoding UTF8
    $scope=[pscustomobject]@{Session='space-fixture';LogRoot=$logs.FullName}
    $rs=@(Get-BoardRemoteReceipts $scope)
    Assert ($rs.Count -eq 1 -and $rs[0].Id -eq 'O1-S1b') 'valid current room dispatch'
    $request=[pscustomobject]@{Session=$scope.Session;Machine='FIXTURE-REMOTE';Receipts=$rs}
    $start=$now.AddMinutes(-2).LocalDateTime
    $processes=@([pscustomobject]@{ProcessId=100;Name='pwsh.exe';CreationDate=$start;CommandLine=('pwsh -File "'+(Join-Path $batch.FullName 'run-O1.ps1')+'" -Card S1b')},[pscustomobject]@{ProcessId=101;ParentProcessId=100;Name='codex.exe';CreationDate=$start.AddSeconds(1);CommandLine='codex.exe exec -m fixture'})
    $snapshot=Invoke-BoardRemoteProbe $request $root.FullName $processes 'FIXTURE-REMOTE'
    Assert ($snapshot.Rows.Count -eq 1 -and $snapshot.Rows[0].State -eq 'working' -and $snapshot.Rows[0].Pid -eq 101) 'legacy exact script and child'
    Assert (($snapshot|ConvertTo-Json -Depth 5) -notmatch 'PRIVATE|CommandLine|cardPath') 'only minimal metadata returned'
    $processes[1].CommandLine='codex.exe exec --sandbox read-only --add-dir "C:\fixture path" -C "C:\fixture work" -m actual-model -c service_tier=fast -c model_reasoning_effort="xhigh" -- "PRIVATE -m poisoned-model"'
    $explicit=(Invoke-BoardRemoteProbe $request $root.FullName $processes 'FIXTURE-REMOTE').Rows[0]
    Assert ($explicit.Model -eq 'actual-model' -and $explicit.Effort -eq 'xhigh' -and ($explicit|ConvertTo-Json) -notmatch 'PRIVATE|poisoned') 'live explicit argv overrides receipt without prompt leakage'
    $processes[1].CommandLine='codex.exe exec --model=inline-model --config=model_reasoning_effort=low'
    $inline=(Invoke-BoardRemoteProbe $request $root.FullName $processes 'FIXTURE-REMOTE').Rows[0]
    Assert ($inline.Model -eq 'inline-model' -and $inline.Effort -eq 'low') 'inline model config flags'
    $processes[1].CommandLine='codex.exe exec "PRIVATE -m poisoned-model -c model_reasoning_effort=ultra"'
    $promptOnly=(Invoke-BoardRemoteProbe $request $root.FullName $processes 'FIXTURE-REMOTE').Rows[0]
    Assert ($promptOnly.Model -eq 'fixture-model' -and $promptOnly.Effort -eq 'high') 'prompt model flags never parsed'
    $processes[1].CommandLine='codex.exe --prompt "text exec text"'
    Assert ((Invoke-BoardRemoteProbe $request $root.FullName $processes 'FIXTURE-REMOTE').Rows[0].State -eq 'ended') 'prompt exec token cannot assert active'
    $processes[1].CommandLine='codex.exe exec -m fixture'
    $badProcesses=@([pscustomobject]@{ProcessId=100;Name='pwsh.exe';CreationDate=$start;CommandLine='pwsh -File C:\other\run-O1.ps1 -Card S1b'},$processes[1])
    Assert ((Invoke-BoardRemoteProbe $request $root.FullName $badProcesses 'FIXTURE-REMOTE').Rows[0].State -eq 'ended') 'other path cannot assert active'
    $statePath=Join-Path $batch.FullName 'exec-O1-S1b.state.json'
    $state=@{schema=1;session=$scope.Session;card='O1-S1b';cardPath=$card;wrapperPid=100;startedAt=$now.AddMinutes(-2).ToString('o');finishedAt=$now.ToString('o');state='done';exitCode=0;machine='FIXTURE-REMOTE'}
    $state|ConvertTo-Json|Set-Content $statePath -Encoding UTF8
    Assert ((Invoke-BoardRemoteProbe $request $root.FullName @() 'FIXTURE-REMOTE').Rows[0].State -eq 'done') 'validated terminal success'
    $state.model='terminal-model';$state.effort='medium';$state|ConvertTo-Json|Set-Content $statePath -Encoding UTF8
    $terminal=(Invoke-BoardRemoteProbe $request $root.FullName @() 'FIXTURE-REMOTE').Rows[0]
    Assert ($terminal.Model -eq 'terminal-model' -and $terminal.Effort -eq 'medium') 'terminal explicit optional metadata'
    $state.model='unsafe model prompt';$state.effort='invented';$state|ConvertTo-Json|Set-Content $statePath -Encoding UTF8
    $invalid=(Invoke-BoardRemoteProbe $request $root.FullName @() 'FIXTURE-REMOTE').Rows[0]
    Assert ($invalid.Model -eq 'fixture-model' -and $invalid.Effort -eq 'high') 'unsafe terminal metadata rejected'
    $state.state='failed';$state.exitCode=4;$state|ConvertTo-Json|Set-Content $statePath -Encoding UTF8
    Assert ((Invoke-BoardRemoteProbe $request $root.FullName @() 'FIXTURE-REMOTE').Rows[0].State -eq 'failed') 'validated terminal failure'
    $state.state='working';$state.finishedAt=$null;$state.exitCode=$null;$state|ConvertTo-Json|Set-Content $statePath -Encoding UTF8
    Assert ((Invoke-BoardRemoteProbe $request $root.FullName $processes 'FIXTURE-REMOTE').Rows[0].State -eq 'working') 'sidecar process identity'
    $state.startedAt=$now.AddHours(-2).ToString('o');$state|ConvertTo-Json|Set-Content $statePath -Encoding UTF8
    Assert ((Invoke-BoardRemoteProbe $request $root.FullName $processes 'FIXTURE-REMOTE').Rows[0].State -eq 'ended') 'PID reuse excluded'
    $state.session='space-other';$state.state='done';$state.exitCode=0;$state.finishedAt=$now.ToString('o');$state|ConvertTo-Json|Set-Content $statePath -Encoding UTF8
    Assert ((Invoke-BoardRemoteProbe $request $root.FullName @() 'FIXTURE-REMOTE').Rows[0].State -eq 'ended') 'other room state rejected'
    $rejected=$false;try{Invoke-BoardRemoteProbe $request $root.FullName @() 'WRONG-HOST'|Out-Null}catch{$rejected=$true}
    Assert $rejected 'hostname rejected'
    [IO.File]::AppendAllText($card,'changed')
    Assert ((Invoke-BoardRemoteProbe $request $root.FullName @() 'FIXTURE-REMOTE').Rows.Count -eq 0) 'card hash mismatch omitted'
    $altCard=Join-Path $batch.FullName 'card-O1-B3D.md';[IO.File]::WriteAllText($altCard,'# Alternate fixture')
    $alt=@{card='B3D';cardSha=(Get-FileHash $altCard -Algorithm SHA256).Hash;date=$now.ToString('o');remote='O1-batch'}
    $altPath=Join-Path $logs.FullName 'O1-B3D-dispatch.json';$alt|ConvertTo-Json|Set-Content $altPath -Encoding UTF8
    $altRequest=[pscustomobject]@{Session=$scope.Session;Machine='FIXTURE-REMOTE';Receipts=@(Get-BoardRemoteReceipts $scope|Where-Object Id -eq 'O1-B3D')}
    $processes[0].CommandLine='pwsh -File "'+(Join-Path $batch.FullName 'run-B3D.ps1')+'"'
    Assert ((Invoke-BoardRemoteProbe $altRequest $root.FullName $processes 'FIXTURE-REMOTE').Rows[0].State -eq 'working') 'explicit hostless batch date exact script and hash'
    $altRequest.Receipts[0].Batch='other-batch'
    Assert ((Invoke-BoardRemoteProbe $altRequest $root.FullName $processes 'FIXTURE-REMOTE').Rows.Count -eq 0) 'hostless batch cannot search other folders'
    $alt.remote='../O1-batch';$alt|ConvertTo-Json|Set-Content $altPath -Encoding UTF8
    Assert (@(Get-BoardRemoteReceipts $scope|Where-Object Id -eq 'O1-B3D').Count -eq 0) 'hostless traversal receipt rejected'
    $alt.Remove('remote');$alt|ConvertTo-Json|Set-Content $altPath -Encoding UTF8
    Assert (@(Get-BoardRemoteReceipts $scope|Where-Object Id -eq 'O1-B3D').Count -eq 0) 'hostless receipt without batch rejected'
    # Replace only the process launcher. No external commands in this suite.
    $script:launches=0;$script:fakeProcess=[pscustomobject]@{HasExited=$false;ExitCode=0}
    $script:fakeProcess|Add-Member ScriptMethod Dispose {}
    function Start-BoardRemoteQuery($Request){$script:launches++;[pscustomobject]@{Process=$script:fakeProcess;Out=[pscustomobject]@{IsCompleted=$false;Result=$null};Err=[pscustomobject]@{IsCompleted=$false};Started=[DateTimeOffset]::Now}}
    $emptyScope=[pscustomobject]@{Session='space-other';LogRoot=(Join-Path $temp 'absent')}
    Assert (!(Get-BoardRemoteWorkers $emptyScope).Enabled -and $script:launches -eq 0) 'unrelated room never connects'
    $timer=[Diagnostics.Stopwatch]::StartNew();$first=Get-BoardRemoteWorkers $scope;$timer.Stop()
    Assert ($first.Pending -and !$first.Stale -and !$first.Error -and $timer.Elapsed.TotalSeconds -lt 1) 'nonblocking first poll is pending without stale warning'
    $second=Get-BoardRemoteWorkers $scope
    Assert ($second.Pending -and $script:launches -eq 1) 'no overlapping queries'
    $key=$scope.Session+'|'+[IO.Path]::GetFullPath($scope.LogRoot);$cache=$script:BoardRemoteCache[$key]
    $cache.Job.Started=[DateTimeOffset]::Now.AddMinutes(-1)
    $timed=Get-BoardRemoteWorkers $scope
    Assert ($timed.Stale -and $timed.Error -and $script:launches -eq 1 -and $timed.Active.Count -eq 0) 'timeout excludes active without replacement'
    $script:fakeProcess.HasExited=$true;$cache.Job.Out.IsCompleted=$true;$cache.Job.Err.IsCompleted=$true
    $cache.Job.Out.Result=(@{Machine='FIXTURE-REMOTE';Session=$scope.Session;Rows=@(@{Card='O1-S1b';Title='fixture';State='working';Pid=101},@{Card='OTHER';State='working'})}|ConvertTo-Json -Depth 5)
    $late=Get-BoardRemoteWorkers $scope
    Assert (!$late.Available -and $late.Stale -and !$late.Pending -and $late.Active.Count -eq 0 -and $late.Error -eq 'Remote query timeout') 'late successful response rejected and exited SSH released'
    $cache.Last=[DateTimeOffset]::Now.AddSeconds(-31)
    $retry=Get-BoardRemoteWorkers $scope
    Assert ($retry.Pending -and $script:launches -eq 2) 'retry only after expired SSH actually exits and cooldown'
    $cache.Job.Out.IsCompleted=$true;$cache.Job.Err.IsCompleted=$true
    $cache.Job.Out.Result=(@{Machine='FIXTURE-REMOTE';Session=$scope.Session;Rows=@(@{Card='O1-S1b';Title='fixture';State='working';Pid=101},@{Card='OTHER';State='working'})}|ConvertTo-Json -Depth 5)
    $complete=Get-BoardRemoteWorkers $scope
    Assert ($complete.Available -and $complete.Active.Count -eq 1 -and $complete.Active[0].Remote) 'completed query filters room and decorates rows'
    Get-BoardRemoteWorkers $scope|Out-Null
    Assert ($script:launches -eq 2) '30 second cache'
    $cache.Last=[DateTimeOffset]::Now.AddSeconds(-31);Get-BoardRemoteWorkers $scope|Out-Null
    $cache.Job.Out.IsCompleted=$true;$cache.Job.Err.IsCompleted=$true;$cache.Job.Out.Result='{"Machine":"WRONG","Session":"space-fixture","Rows":[]}'
    $wrong=Get-BoardRemoteWorkers $scope
    Assert (!$wrong.Available -and $wrong.Stale -and !$wrong.Active.Count) 'client host rejection fails closed'
    # Incremental dispatch identities: adding a receipt while a query is pending
    # must preserve unrelated validated rows without accepting unqueried rows.
    $script:BoardRemoteCache=@{};$script:launches=0;$script:fakeProcess.HasExited=$false
    Get-BoardRemoteWorkers $scope|Out-Null
    $key=$scope.Session+'|'+[IO.Path]::GetFullPath($scope.LogRoot);$cache=$script:BoardRemoteCache[$key]
    $receipt2=$receipt.Clone();$receipt2.card='S2'
    $receipt2Path=Join-Path $logs.FullName 'O1-S2-dispatch.json';$receipt2|ConvertTo-Json|Set-Content $receipt2Path -Encoding UTF8
    $adding=Get-BoardRemoteWorkers $scope
    Assert ($adding.Pending -and !$adding.Stale -and !$adding.Error -and $script:launches -eq 1) 'addition during query neither fails nor overlaps'
    $script:fakeProcess.HasExited=$true;$cache.Job.Out.IsCompleted=$true;$cache.Job.Err.IsCompleted=$true
    $cache.Job.Out.Result=(@{Machine='FIXTURE-REMOTE';Session=$scope.Session;Rows=@(@{Card='O1-S1b';State='working';Pid=101},@{Card='O1-S2';State='working';Pid=999},@{Card='FOREIGN';State='working'})}|ConvertTo-Json -Depth 5)
    $partial=Get-BoardRemoteWorkers $scope
    Assert ($partial.Available -and $partial.Pending -and !$partial.Stale -and !$partial.Error -and $partial.Active.Count -eq 1 -and $partial.Active[0].Card -eq 'O1-S1b') 'query result binds exact unchanged receipt and ignores unqueried addition'
    Get-BoardRemoteWorkers $scope|Out-Null
    Assert ($script:launches -eq 1) 'receipt churn respects 30 second cooldown'
    $receipt3=$receipt.Clone();$receipt3.card='S3';$receipt3Path=Join-Path $logs.FullName 'O1-S3-dispatch.json';$receipt3|ConvertTo-Json|Set-Content $receipt3Path -Encoding UTF8
    $more=Get-BoardRemoteWorkers $scope
    Assert ($more.Active.Count -eq 1 -and !$more.Error -and $script:launches -eq 1) 'multiple additions preserve validated existing row'
    $receipt.cardSha=('0'*64);$receipt|ConvertTo-Json|Set-Content $receiptPath -Encoding UTF8
    $changed=Get-BoardRemoteWorkers $scope
    Assert ($changed.Active.Count -eq 0 -and $changed.Pending -and !$changed.Error -and $script:launches -eq 1) 'changed hash invalidates cached row immediately without forced query'
    Remove-Item -LiteralPath $receiptPath
    $cache.Last=[DateTimeOffset]::Now.AddSeconds(-31);Get-BoardRemoteWorkers $scope|Out-Null
    Assert ($script:launches -eq 2 -and $cache.QueryBindings.ContainsKey('O1-S2') -and !$cache.QueryBindings.ContainsKey('O1-S1b')) 'next rate limited query binds only current receipts'
    Remove-Item -LiteralPath $receipt2Path
    $receipt3.date='ignored';$receipt3.time=$now.AddSeconds(1).ToString('o');$receipt3|ConvertTo-Json|Set-Content $receipt3Path -Encoding UTF8
    $cache.Job.Out.IsCompleted=$true;$cache.Job.Err.IsCompleted=$true
    $cache.Job.Out.Result=(@{Machine='FIXTURE-REMOTE';Session=$scope.Session;Rows=@(@{Card='O1-S2';State='working';Pid=102},@{Card='O1-S3';State='working';Pid=103})}|ConvertTo-Json -Depth 5)
    $removed=Get-BoardRemoteWorkers $scope
    Assert ($removed.Available -and $removed.Pending -and !$removed.Error -and $removed.Active.Count -eq 0 -and $removed.Finished.Count -eq 0) 'removed and changed in flight identities never reappear'
    Write-Output "PASS board remote: $passed checks; no SSH calls"
}finally{
    # Only remove the unique fixture directory created by this invocation.
    if($temp -and [IO.Path]::GetFullPath($temp).StartsWith([IO.Path]::GetTempPath(),[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue}
}
