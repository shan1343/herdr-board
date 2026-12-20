param([ValidateRange(1,3600)][int]$Refresh=5,[ValidateRange(1,3600)][int]$IdleRefresh=15,[switch]$Once,[int]$Width,[int]$Height,[string]$LogRoot,[switch]$Demo,
      [string]$Session,[string]$SharedLogRoot,[string]$ProjectPath,[string]$CodexSessionsPath)
# Read-only background work and recent results for the current room.
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
if(!$Once){ $Host.UI.RawUI.WindowTitle='백그라운드' }
. (Join-Path $PSScriptRoot 'board-workers.ps1')
. (Join-Path $PSScriptRoot 'board-usage.ps1')
. (Join-Path $PSScriptRoot 'board-render.ps1')
. (Join-Path $PSScriptRoot 'board-demo.ps1')
. (Join-Path $PSScriptRoot 'board-remote.ps1')
$workerScope=if (!$Demo) { New-BoardWorkerScope $LogRoot $Session $SharedLogRoot $ProjectPath $CodexSessionsPath }
$claudeSessions=Join-Path ([Environment]::GetFolderPath('UserProfile')) '.claude\sessions'
$e=[char]27; $cB="$e[1m"; $cC="$e[36m"; $cG="$e[32m"; $cM="$e[90m"; $cX="$e[0m"
# Keep this view read-only. Only use cards already matched to this room by board-scope.
function Get-BackgroundResult($Job,$Started,$Scope){
  if(!$Job.CardPath -or !$Started){return}
  $card=Read-BoardUsageText $Job.CardPath
  if($card -notmatch '(?m)^[ \t]*-?[ \t]*끝 조건[ \t]*:[ \t]*(.+)$'){return}
  $condition=$Matches[1].Trim().Trim([char]96,'"')
  if($condition -match '^(?![a-z]:|[/\\])[^<>:"|?*]+\.(md|txt|json|csv)$'){$condition=Join-Path $Job.CardRoot $condition}
  $roots=@($Job.CardRoot,$Scope.LogRoot,$Scope.SharedLogRoot,$Scope.Rooms[$Scope.Session].Path)
  foreach($m in [regex]::Matches($condition,'(?i)[a-z]:[\\/][^<>:"|?*\r\n]+?\.(?:md|txt|json|csv)(?=[\s"'',;)\]\x60]|$)')){
    $path=ConvertTo-BoardPath $m.Value
    if(!$path -or !($roots | Where-Object { $_ -and $path.StartsWith("$_\",[StringComparison]::OrdinalIgnoreCase) })){continue}
    $file=Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
    if(!$file -or $file.PSIsContainer -or !$file.Length -or $file.LastWriteTimeUtc -lt $Started.UtcDateTime -or $file.LastWriteTimeUtc -gt [datetime]::UtcNow.AddMinutes(1)){continue}
    # Read the beginning, never the tail of a long report. Allow the writer to keep its handle.
    try{
      $stream=[IO.File]::Open($path,'Open','Read',([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
      try{
        $bytes=[byte[]]::new(65536)
        $body=[Text.Encoding]::UTF8.GetString($bytes,0,$stream.Read($bytes,0,$bytes.Length)).TrimStart([char]0xfeff)
      }finally{$stream.Dispose()}
    }catch{continue}
    $summary=''
    foreach($line in ($body -split '\r?\n')){
      if(!$line.Trim() -or $line -match '^\s*(?:모델|사용한 스킬)\s*[:·]'){continue}
      $summary=Clean-BoardText ($line -replace '^\s*#+\s*','' -replace '\*\*','' -replace '\[([^\]]+)\]\([^)]+\)','$1')
      if($summary){break}
    }
    $url=[regex]::Match($body,'(?i)https?://(?:localhost|127\.0\.0\.1|\[::1\])(?=[:/\s]|$)(?::\d+)?(?:[/#?][^\s<>''"\x60)\]]*)?').Value
    if(!$url -and $body -match '(?im)^.*?(?:미리\s*보기|preview|데모)[^\r\n]*?(https?://[^\s<>''"\x60)\]]+)'){$url=$Matches[1]}
    if($url){$summary=$summary.Replace($url,'').Trim()}
    return [pscustomobject]@{Summary=$summary;Url=(Clean-BoardText $url)}
  }
}

function Test-BackgroundFinal([string]$Path){
  foreach($line in ((Read-BoardUsageText $Path 262144) -split '\r?\n')){
    if($line -notmatch '"phase"\s*:\s*"final_answer"'){continue}
    try{$record=ConvertFrom-Json -InputObject $line -ErrorAction Stop}catch{continue}
    $msg=if($record.item){$record.item}elseif($record.payload){$record.payload}else{$record}
    if($msg.phase -eq 'final_answer' -and ($msg.type -eq 'agent_message' -or ($msg.type -eq 'message' -and $msg.role -eq 'assistant'))){return $true}
  }
  return $false
}

function Get-BackgroundRollout($Log,$Scope){
  # A redirected exec stream can end in the middle of a line. Match the exact thread only.
  $thread=(Read-BoardWorkerLaunch $Log.FullName).Thread
  if(!$thread){return}
  if($Scope.Rollouts[$thread].Path){return Get-Item -LiteralPath $Scope.Rollouts[$thread].Path -ErrorAction SilentlyContinue}
  foreach($day in @($Log.CreationTime,$Log.CreationTimeUtc,$Log.LastWriteTime) | ForEach-Object {$_.ToString('yyyy\\MM\\dd')} | Select-Object -Unique){
    $folder=Join-Path $Scope.CodexSessionsPath $day
    $file=Get-ChildItem -LiteralPath $folder -Filter "rollout-*-$thread.jsonl" -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if($file){return $file}
  }
}

function Get-BackgroundRow($Worker,$Job,[bool]$Live){
  $log=if($Worker.LogPath -and !$Worker.Remote){Get-Item -LiteralPath $Worker.LogPath -ErrorAction SilentlyContinue}
  $start=ConvertTo-BoardUsageDate $Job.Lifecycle.startedAt
  if(!$start -and $log){$start=[DateTimeOffset]$log.CreationTime}
  $result=Get-BackgroundResult $Job $start $workerScope
  $last=if($log){$log.LastWriteTimeUtc}elseif($start){$start.UtcDateTime}
  $ready=[bool]$result -or $Worker.Reason -eq '결과'
  if($Live -and !$ready -and $log.Extension -eq '.jsonl'){
    $ready=Test-BackgroundFinal $log.FullName
    if(!$ready){
      $rollout=Get-BackgroundRollout $log $workerScope
      if($rollout){
        $ready=Test-BackgroundFinal $rollout.FullName
        if($rollout.LastWriteTimeUtc -gt $last){$last=$rollout.LastWriteTimeUtc}
      }
    }
  }
  $age=if($last){[Math]::Max(0.0,($now.UtcDateTime-$last).TotalMinutes)}
  $minutes=if($null -ne $age){[math]::Floor($age)}
  $state=if($ready){'결과 나옴·창 안 닫힘'}elseif($age -gt 30){'멈춤 의심'}else{'일하는 중'}
  $title=Clean-BoardText $Worker.Title
  if($Job.CardPath){
    $heading=Get-Content -LiteralPath $Job.CardPath -TotalCount 12 -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object {$_ -match '^#\s+'} | Select-Object -First 1
    if($heading){$title=Clean-BoardText ($heading -replace '^#\s*(?:카드(?:\s+[\w-]+)?\s*:\s*)?','')}
  }
  $run=if($Worker.Card -match '(?:^|-)(run\d+)$'){$Matches[1]}elseif($Worker.Card -and $Worker.Card -ne $title -and ($Worker.Remote -or $Worker.Card -match '-run$' -or $Worker.Card -ne $Worker.CardId)){$Worker.Card}
  $owner=Format-BoardTaskIdentity $Worker.Agent $(if($Worker.Remote){'원격'}elseif($Worker.Device.Name){$Worker.Device.Name}) -WorkerRun
  [pscustomobject]@{Worker=$Worker;Title=$title;Run=(Clean-BoardText $run);Owner=$owner;State=$state;Age=$minutes;Result=$result;Ready=$ready}
}

function Format-BackgroundLive($Row,[int]$Width){
  $worker=$Row.Worker
  $badge=$Row.State
  $color=if($Row.Ready){$cG}elseif($badge -eq '멈춤 의심'){"$e[1;33m"}else{$cC}
  if(!$Row.Ready -and $null -ne $Row.Age){
    if($Width -ge 48){$badge+="(마지막 기록 $($Row.Age)분 전)"}
    elseif($Width -ge 32){$badge+=" $($Row.Age)분 전"}
  }
  $tail=''
  if($Width -ge 80){
    $elapsed=Format-BoardElapsed $worker.Minutes
    $model=Format-BoardModelColored $worker.Model $worker.Effort $worker.Agent
    $owner=Format-BoardCompactIdentity $Row.Owner $Width -Done
    $tail=if($Row.State -eq '일하는 중'){" $cM| working |$cX $elapsed"}else{" $cM|$cX $elapsed"}
    if($Width -ge 95){$tail+="  $model"}
    if($Width -ge 119 -or $worker.Remote){$tail+="  $cM$owner$cX"}
  }elseif($Row.State -eq '일하는 중'){
    # Keep a visible state column even in a 30-cell terminal.
    $badge=Fit-BoardLine (Format-BoardCompactIdentity $Row.Owner $Width -Done) ([Math]::Min(14,[Math]::Max(4,$Width-24)))
    $tail=" $cM| working |$cX $(Format-BoardElapsed $worker.Minutes)"
  }elseif($worker.Remote){$tail=" ${cM}원격$cX"}
  if($Row.Run -and $Width -ge 42){$tail=" $cM$($Row.Run)$cX$tail"}
  $space=$Width-(Get-BoardTextWidth "$badge  $tail")
  $label=Fit-BoardLine $Row.Title ([math]::Max(1,$space))
  $pad=' '*[math]::Max(0,$space-(Get-BoardTextWidth $label))
  "$color$badge$cX  $label$pad$tail"
}

function Format-BackgroundResult($Result,[int]$Width){
  $url=if($Result.Url){"$cC$($Result.Url)$cX"}else{''}
  $room=$Width-5-(Get-BoardTextWidth $url)
  if(!$Result.Summary -or $room -lt 4){return "   $url"}
  "   $cM$(Fit-BoardLine $Result.Summary $room)$cX  $url"
}
function Read-WorkerEvents($Log){
  foreach($line in ((Read-BoardUsageText $Log 200000) -split '\r?\n')){
    if(!$line.Trim()){ continue }
    try{ $line | ConvertFrom-Json -ErrorAction Stop }catch{}
  }
}
function Get-WorkerStep($Event){
  $item=$Event.item
  if($Event.type -in 'turn.failed','error' -or ($null -ne $item.exit_code -and $item.exit_code -ne 0)){
    return "$e[31m오류 처리 중$cX"
  }
  switch($item.type){
    'reasoning' { return '생각 중' }
    'file_change' {
      $file=Clean-BoardText (([string]($item.changes | Select-Object -First 1).path -split '[/\\]')[-1])
      if($file){ return "고치는 중($file)" }
      return '고치는 중'
    }
    'command_execution' {
      $command=[string]$item.command
      if($command -match '(?i)\bherdr(?:\.exe)?\s+.*?\bpane\s+(?:read|capture)\b|\b(?:screenshot|capture-pane)\b'){ return '화면 확인 중' }
      if($command -match '(?i)\b(?:apply_patch|Set-Content|Add-Content|write_text|WriteAllText)\b'){ return '고치는 중' }
      $read=[regex]::Match($command,'(?i)\b(?:Get-Content|Select-String|rg|cat|read_text|type)\b')
      if($read.Success){
        $file=[regex]::Match($command.Substring($read.Index+$read.Length),'[\w가-힣.-]+\.(?:ps1|mjs|js|py|md|jsonl?|toml|txt|yaml|yml)\b').Value
        if($file){ return "파일 읽는 중($file)" }
        return '파일 읽는 중'
      }
      if($command -match '(?i)\b(?:verify|test|pytest|check|lint|build|assert)[-\w]*\b'){ return '검사 중' }
      return '작업 중'
    }
  }
  if($Event.type -eq 'turn.completed'){ return '정리 중' }
  '작업 중'
}
while($true){
  $now=[DateTimeOffset]::Now
  $refreshAt=$now.UtcDateTime.AddSeconds($Refresh)
  $size=$Host.UI.RawUI.WindowSize
  $cols=if($Width){$Width}elseif($size.Width -gt 0){$size.Width}else{100}
  $w=[Math]::Max(1,$cols-1)
  $limit=[Math]::Max(1, $(if($Height){$Height}else{$size.Height})-1)
  $out=[Collections.Generic.List[string]]::new()
  $out.Add("$e[1;97;48;2;233;84;32m  백그라운드  $($now.ToString('HH:mm:ss'))  v2.13  $cX")
  $finished=@(); $remoteSnapshot=$null
  if($Demo){ $running=@((Get-BoardDemo $now).Workers.Active) }
  else{
    $snapshot=Get-BoardWorkers $workerScope.LogRoot $claudeSessions $workerScope
    $running=@($snapshot.Active | Where-Object { $_ })
    $finished=@($snapshot.Finished | Where-Object { $_ })
    $remoteSnapshot=Get-BoardRemoteWorkers $workerScope
    if($remoteSnapshot.Enabled -and $remoteSnapshot.Available -and !$remoteSnapshot.Stale){
      $running=@($remoteSnapshot.Active | Where-Object {$_})+@($running)
      $finished=@($finished)+@($remoteSnapshot.Finished | Where-Object {$_})
    }
    $finished=@($finished | Where-Object { $_.CompletedAt } | Sort-Object CompletedAt -Descending)
  }
  $jobs=@{}
  $seen=@{}
  if(!$Demo){
    foreach($job in $snapshot.Jobs){$jobs[$job.Card]=$job}
    # Get-BoardWorkers omits live wrappers with a declared result from Active.
    # Retain those rows here only, after board-scope has checked the wrapper.
    $liveIds=@($running | Where-Object {!$_.Remote} | ForEach-Object Card)
    if($snapshot.Available){
      foreach($job in $snapshot.Jobs){
        if($job.Lifecycle.state -ne 'working' -or $job.Card -in $liveIds){continue}
        $started=ConvertTo-BoardUsageDate $job.Lifecycle.startedAt
        if(!$started -or !(Get-BoardDeclaredResult $workerScope $job $started.LocalDateTime)){continue}
        $running+=[pscustomobject]@{Card=$job.Card;CardId=$job.CardId;Agent='codex';Title=$job.CardId;Model=$job.Lifecycle.model
          Effort=$job.Lifecycle.effort;LogPath=$job.EventLog.FullName;Minutes=($now-$started).TotalMinutes;Reason='결과'}
      }
    }
    $running+=@($finished | Where-Object {$_.Reason -eq '결과' -and $_.ResidualPid})
    $finished=@($finished | Where-Object {!($_.Reason -eq '결과' -and $_.ResidualPid)})
  }
  $rows=@(foreach($worker in $running){
    $job=if(!$worker.Remote -and $worker.Card){$jobs[$worker.Card]}
    # An orphan can still mention the card with no new log or validated run.
    # That reference alone must not hide the stopped wrapper.
    if($job.CardPath -and ($job.Lifecycle -or $worker.LogPath)){$seen[$job.CardPath]=$true}
    Get-BackgroundRow $worker $job $true
  })
  $rows=@($rows | Sort-Object @{Expression={if($_.State -eq '멈춤 의심'){0}elseif($_.Ready){1}else{2}}},@{Expression={$_.Worker.Minutes};Descending=$true})
  # Fold retries before taking the five most recent cards, without merging live processes.
  $doneCount=0
  $recentFinished=@(foreach($worker in $finished){
    $job=if(!$worker.Remote -and $worker.Card){$jobs[$worker.Card]}
    if($job.CardPath){
      if($seen[$job.CardPath]){continue}
      $seen[$job.CardPath]=$true
    }
    Get-BackgroundRow $worker $job $false
    if(++$doneCount -ge 5){break}
  })
  $total=$rows.Count+$recentFinished.Count
  $remoteNote=if($remoteSnapshot.Enabled){
    if($remoteSnapshot.Available -and !$remoteSnapshot.Stale){$rr=@($remoteSnapshot.Active|Where-Object{$_}).Count; if($rr -gt 0){" · 원격 $rr 실행"}else{''}}
    elseif($remoteSnapshot.Pending -and !$remoteSnapshot.Error){' · 원격 조회 중'}
    else{' · 원격 조회 지연/실패'}
  }else{''}
  if(!$Demo -and !$snapshot.Available -and !$total){ $out.Add("  로컬 일꾼 상태 조회 실패$remoteNote") }
  elseif($total){
    $localWarning=if(!$Demo -and !$snapshot.Available){' · 로컬 조회 실패'}else{''}
    $ready=@($rows | Where-Object Ready).Count
    $suspect=@($rows | Where-Object State -eq '멈춤 의심').Count
    $out.Add("  작업 $($rows.Count)$remoteNote · 결과 나옴 $ready · 멈춤 의심 $suspect · 최근 끝낸 일 $($recentFinished.Count)$localWarning")
  }
  elseif($remoteNote){ $out.Add("  $($remoteNote -replace '^\s*·\s*','')") }
  $slots=[Math]::Max(0,$limit-$out.Count)
  $visible=if($rows.Count -gt $slots){[Math]::Max(0,$slots-1)}else{$rows.Count}
  $hidden=$rows.Count-$visible
  $extra=[Math]::Max(0,$slots-$visible-[int]($hidden -gt 0))
  $shown=@($rows | Select-Object -First $visible)
  $readyCount=@($shown | Where-Object { $_.Result }).Count
  $detailSlots=[Math]::Max(0,$extra-$readyCount-$recentFinished.Count-1)
  foreach($row in $shown){
    $out.Add((Format-BackgroundLive $row $w))
    if($row.Result -and $extra -gt 0){
      $out.Add((Format-BackgroundResult $row.Result $w))
      $extra--
    }elseif($detailSlots -gt 0 -and $row.State -eq '일하는 중'){
      $worker=$row.Worker
      $step=if($worker.Remote){ '원격 상태 확인' }elseif($worker.LogKind -match '(^|\.)log$'){ '텍스트 로그 실행 중' }elseif($worker.LogPath){ Get-WorkerStep (Read-WorkerEvents $worker.LogPath | Select-Object -Last 1) }
      if($step -and $step -ne '작업 중'){
        $out.Add("    $cM$step$cX")
        $detailSlots--
      }
    }
  }
  if($hidden -gt 0 -and $slots -gt 0){$out.Add("  $cM… 외 ${hidden}개 실행 중 (창 확대)$cX")}
  if($recentFinished.Count -and $limit-$out.Count -ge 2){
    $out.Add("${cB}끝낸 일 $($recentFinished.Count)$cX")
    $details=$limit-$out.Count-$recentFinished.Count
    foreach($row in $recentFinished){
      if($out.Count -ge $limit){break}
      $worker=$row.Worker
      $suffix=if($row.Run -and $w -ge 50){" $cM$($row.Run)$cX"}else{''}
      $out.Add((Format-BoardDoneLine $row.Owner $row.Title $worker.CompletedAt $worker.State ($w-(Get-BoardTextWidth $suffix)))+$suffix)
      if($details -gt 0 -and $row.Result){
        $out.Add((Format-BackgroundResult $row.Result $w))
        $details--
      }
    }
  }
  if(!$total -and ($Demo -or $snapshot.Available) -and !$remoteSnapshot.Enabled -and $out.Count -lt $limit){ $out.Add("  $cM"+"백그라운드 작업 없음$cX") }
  $frame=@($out | ForEach-Object { Fit-BoardLine $_ $w })
  if($Once){ [Console]::Write(($frame -join [Environment]::NewLine)); break }
  Write-BoardFrame $frame
  $waitSeconds=if($running.Count){ $Refresh }else{ [Math]::Max($Refresh,$IdleRefresh) }
  $refreshAt=$now.UtcDateTime.AddSeconds($waitSeconds)
  while([DateTime]::UtcNow -lt $refreshAt){
    Start-Sleep -Milliseconds 100
    $current=$Host.UI.RawUI.WindowSize
    if($current.Width -ne $size.Width -or $current.Height -ne $size.Height){ break }
  }
}
