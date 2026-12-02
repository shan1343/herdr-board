. "$PSScriptRoot/board-scope.ps1"

function Format-BoardElapsed([int]$Minutes,[switch]$Stale) {
    $esc=[char]27
    if($Stale){ return "$esc[33m멈춤?$esc[0m" }
    $elapsed=if($Minutes -lt 60){"$($Minutes)m"}else{"$([int][Math]::Floor($Minutes/60))h$($Minutes%60)m"}
    "$esc[36m$elapsed$esc[0m"
}

function Format-BoardModel([string]$Model,[string]$Effort,[string]$Kind) {
    $esc=[char]27; $reset="$esc[0m"; $muted="$esc[90m"
    $Model=($Model -replace '[\x00-\x1f\x7f-\x9f]',' ').Trim()
    $Effort=($Effort -replace '[\x00-\x1f\x7f-\x9f]',' ').Trim()
    if($Model -match '\s+\((low|medium|high|xhigh|max|ultra)\)$'){
        if(!$Effort){ $Effort=$Matches[1] }
        $Model=$Model.Substring(0,$Model.Length-$Matches[0].Length)
    }
    $Model=$Model -replace '^(Claude\s+|Gemini\s+\d+(?:\.\d+)?\s+)',''
    if(!$Model -or $Model -eq '?'){ return "$muted—$reset" }
    $mColor=if($Model -match '(?i)(?:gpt-[\d.]+-)?sol\b'){"$esc[36m"}
        elseif($Model -match '(?i)(?:gpt-[\d.]+-)?astra\b'){"$esc[35m"}
        elseif($Model -match '(?i)Neon|gemini|agy' -or $Kind -eq 'agy'){"$esc[32m"}
        else{"$esc[36m"}
    $detail="$mColor$Model$reset"
    if($Effort){
        $ef=$Effort.ToLowerInvariant()
        $efColor=switch($ef){
            'high'  {"$esc[33m"}
            'xhigh' {"$esc[31m"}
            'max'   {"$esc[31m"}
            'ultra' {"$esc[31m"}
            default {$muted}
        }
        $detail+=" $efColor$ef$reset"
    }
    $detail
}

function Get-BoardCodexDefaults {
    $codexHome=if($env:CODEX_HOME){$env:CODEX_HOME}else{Join-Path ([Environment]::GetFolderPath("UserProfile")) '.codex'}
    $defaults=@{}
    foreach($line in ((Read-BoardUsageText (Join-Path $codexHome 'config.toml')) -split '\r?\n')){
        if($line -match '^\s*\['){ break }
        if($line -match '^\s*(model|model_reasoning_effort)\s*=\s*["'']([\w./:-]+)["'']\s*(?:#.*)?$'){
            $defaults[$Matches[1]]=$Matches[2]
        }
    }
    $defaults
}

function Get-BoardCardTitle([string]$LogRoot, [string]$Card, [string]$Fallback) {
    if (-not $Card) { return $Fallback }
    $path = Join-Path $LogRoot "card-$Card.md"
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $header = @(Get-Content -LiteralPath $path -Encoding UTF8 -TotalCount 2 -ErrorAction SilentlyContinue)
        $first = $header[0]
        if ($header.Count -ge 2 -and $first -match '^모델·강도·이유:' -and $header[1] -match '^작업실:') {
            foreach ($line in (Get-Content -LiteralPath $path -Encoding UTF8 -ErrorAction SilentlyContinue | Select-Object -Skip 2)) {
                if ($line -match '^#\s+' -or $line -match '^제목\s*:') {
                    $title = ($line -replace '^제목\s*:\s*', '' -replace '^#\s*(?:카드(?:\s+[\w-]+)?\s*:\s*)?', '' -replace '\s*\(.*$', '').Trim()
                    if ($title) { return $title }
                }
            }
            return $Card
        }
        if ($first) { return ($first -replace '^#\s*(?:카드(?:\s+[\w-]+)?\s*:\s*)?', '' -replace '\s*\(.*$', '').Trim() }
    }
    return $Card
}

function Get-BoardCardDevice([string]$LogRoot,[string]$Card,[string]$Arguments){
    $cardText=''
    if($Card -match '^[\w-]+$'){
        $path=Join-Path $LogRoot "card-$Card.md"
        $cardText=Read-BoardUsageText $path
        if($cardText -match '(?m)^기기[ \t]*:[ \t]*([^\r\n]+)'){ return [pscustomobject]@{Name=$Matches[1].Trim()} }
    }
    [pscustomobject]@{Hints=$Arguments}
}

function Get-BoardBacklogCard([string]$LogRoot,[string]$Id,[string]$Title){
    if($Title -match '(?i)\bcard-([\w-]+)\.md\b'){ return $Matches[1] }
    if(Test-Path -LiteralPath (Join-Path $LogRoot "card-$Id.md") -PathType Leaf){ return $Id }
    if($Title -match '(?i)\b([A-Z]+\d+)\b'){
        $matches=@(Get-ChildItem -LiteralPath $LogRoot -Filter "card-$($Matches[1])-*.md" -File -ErrorAction SilentlyContinue)
        if($matches.Count -eq 1){ return $matches[0].BaseName.Substring(5) }
    }
}

function Resolve-BoardDevice($Source,$Labels,$Machines){
    if(!$Source){ return }
    foreach($machine in $Machines.PSObject.Properties){
        $key=$machine.Name
        $hostName=[string]$machine.Value
        if(!$hostName){ continue }
        $label=if($Labels.$key){ $Labels.$key }else{ $key }
        if(($Source.Name -and $Source.Name -in @($key,$hostName,$label)) -or
           (!$Source.Name -and $Source.Hints -match "(?i)(?:\bssh\s+$([regex]::Escape($key))(?![\w-])|(?<![\w-])$([regex]::Escape($hostName))(?![\w-]))")){
            if($hostName -ne [Environment]::MachineName){ return $label }
            return
        }
    }
    if($Source.Name -and $Source.Name -ne [Environment]::MachineName){ return $Source.Name }
}

function Get-BoardDeclaredResult($Scope,$Job,[DateTime]$Started) {
    if(!$Job.CardPath -or $Started -eq [DateTime]::MinValue){return}
    $code=$Job.CardId
    if($code -match '^([A-Za-z]+\d+[A-Za-z]?)(?:-|$)'){$code=$Matches[1]}
    $roots=@($Scope.Roots.Keys | Where-Object {$Scope.Roots[$_] -eq $Scope.Session})
    if($Scope.Session -eq $Scope.Work){$roots+=@($Scope.SharedLogRoot)}
    $candidates=@(foreach($line in ((Read-BoardUsageText $Job.CardPath) -split '\r?\n')){
        if($line -notmatch '^[ \t]*(?:-[ \t]*)?끝 조건[ \t]*:[ \t]*(.+)$'){continue}
        foreach($match in [regex]::Matches($Matches[1],'(?i)([A-Z]:[\\/][^`"<>|\r\n]*?\.(?:md|txt|json|csv))(?=[\s`"'',;)\]]|$)')){
            $path=ConvertTo-BoardPath $match.Groups[1].Value
            $name=[IO.Path]::GetFileName($path)
            if($name -notmatch ('(?i)^'+[regex]::Escape($code)+'(?:[-_.]|$)') -or $name -match '(?i)(?:^|[-_])(?:input|prompt|source)(?:[-_.]|$)'){continue}
            $allowed=@($roots | Where-Object {$path.StartsWith((ConvertTo-BoardPath $_)+'\',[StringComparison]::OrdinalIgnoreCase)})
            if(!$allowed.Count){continue}
            $file=Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
            if($file -and !$file.PSIsContainer -and $file.Length -gt 0 -and $file.LastWriteTimeUtc -ge $Started.ToUniversalTime() -and $file.LastWriteTimeUtc -le [DateTime]::UtcNow.AddMinutes(1)){$file}
        }
    })
    $candidates=@($candidates | Sort-Object FullName -Unique)
    if($candidates.Count -eq 1){$candidates[0]}
}

function Get-BoardFailureReason($Job){
    if($Job.Lifecycle -and $Job.Lifecycle.reason){return [string]$Job.Lifecycle.reason}
    $paths=@((Join-Path $Job.Root "exec-$($Job.Card).err"),(Join-Path $Job.Root "exec-$($Job.Card).log.err"))
    $text=(@($paths | ForEach-Object {Read-BoardUsageText $_ 16384}) -join "`n")
    if($text -match '스킬 미사용/무작업'){return '스킬 미사용/무작업'}
    if($text -match '(?i)not inside a trusted directory|not a trusted directory|safe\.directory'){return '신뢰폴더'}
    if($text -match '(?i)\bTLS\b|\bSSL\b|timed?\s*out|timeout|connection (?:reset|refused)|network (?:error|unreachable)'){return '네트워크'}
    if($text -match '(?i)permission denied|access (?:is )?denied|unauthorized|forbidden|EACCES'){return '권한'}
    '실패'
}

function Get-BoardWorkers([string]$LogRoot,[string]$ClaudeSessionsPath,$Scope) {
    if (!$Scope) { $Scope=New-BoardWorkerScope -LogRoot $LogRoot -Session 'work-herdr' -SharedLogRoot $LogRoot }
    $jobIndex=@(Get-BoardWorkerLogIndex $Scope)
    $owned=@($jobIndex | Where-Object Session -eq $Scope.Session | Group-Object Card | ForEach-Object {
        $_.Group | Sort-Object @{Expression={if($_.Lifecycle){0}elseif($_.Root -eq $Scope.LogRoot){1}else{2}}},Root | Select-Object -First 1
    })
    # A single process snapshot supplies counts, elapsed times and log correlation.
    $available=$true
    try { $processes = @(Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,Name,CommandLine,CreationDate -ErrorAction Stop) }
    catch { $processes=@(); $available=$false }
    $byId = @{}
    foreach ($proc in $processes) { $byId[[long]$proc.ProcessId] = $proc }

    $now = Get-Date
    $defaults = Get-BoardCodexDefaults
    $activeJobs=@{}
    $resultJobs=@{}
    $observedJobs=@{}
    $active = @(foreach ($proc in $processes) {
        $command = $proc.CommandLine
        if (-not $command -or $proc.Name -notmatch '^(codex|claude|agy)\.exe$') { continue }
        # Inspect whole argv tokens so options embedded in a quoted prompt cannot create a worker.
        $argv = @([regex]::Matches($command, '(?:[^\s"]|"(?:\\.|[^"\\])*")+') | ForEach-Object {$_.Value.Trim('"')})
        $flags = @(for($i=1; $i -lt $argv.Count -and $argv[$i] -ne '--'; $i++){ $argv[$i] })
        $owner = switch ($proc.Name) {
            'codex.exe'  { if ('exec' -in $flags) { 'codex' } }
            'claude.exe' { if ($flags -match '^(?:-p|--print|--bg-pty-host)(?:=|$)') { 'claude' } }
            'agy.exe'    { if ($flags -match '^(?:-p|--prompt|--headless|--background)(?:=|$)') { 'agy' } }
        }
        if (-not $owner) { continue }
        $parent = $byId[[long]$proc.ParentProcessId]
        if ($owner -eq 'claude' -and $parent.Name -eq $proc.Name -and
            $parent.CreationDate -le $proc.CreationDate -and $parent.CommandLine -match '\s--bg-pty-host(?:\s|$)') { continue }

        $session=$null
        if ($owner -eq 'claude' -and $ClaudeSessionsPath) {
            $session=Read-BoardClaudeWorkerSession $ClaudeSessionsPath $proc.ProcessId $proc.CreationDate
        }
        if ($owner -eq 'claude' -and $command -match '\s--bg-pty-host(?:\s|$)') {
            # A detached interactive session can retain a host process while idle.
            $child = $processes | Where-Object { $_.ParentProcessId -eq $proc.ProcessId -and $_.Name -eq $proc.Name } | Select-Object -First 1
            if ($child -and $ClaudeSessionsPath) {
                $childSession=Read-BoardClaudeWorkerSession $ClaudeSessionsPath $child.ProcessId $child.CreationDate
                if ($childSession) { $session=$childSession }
                if ($session.kind -eq 'bg' -and $session.status -in 'idle','done','shell') { continue }
            }
        }

        $card = ''
        $arguments = @()
        $ancestorIds=@()
        $ancestor = $proc
        for ($depth = 0; $ancestor -and $depth -lt 5; $depth++) {
            $arguments += $ancestor.CommandLine
            $ancestorIds+=$ancestor.ProcessId
            if (!$card -and $ancestor.CommandLine -match '(?:^|[/\\\s"''])(?:card-([\w-]+)\.md|exec-([\w-]+)\.(?:jsonl|log))(?=[\s"'';>]|$)') {
                $card = $Matches[1] + $Matches[2]
            }
            $parent = $byId[[long]$ancestor.ParentProcessId]
            if ($parent -and $parent.CreationDate -gt $ancestor.CreationDate) { break }
            $ancestor = $parent
        }
        $launchRoom=Resolve-BoardRoom $Scope $session.herdr_session
        $cwd=if ($session.cwd) { $session.cwd } elseif ($proc.Cwd) { $proc.Cwd } else { Get-BoardLaunchCwd $flags }
        if (!$launchRoom) { $launchRoom=Find-BoardProjectSession $Scope.Rooms $cwd }
        $argumentText=$arguments -join "`n"
        $windowsArguments=$argumentText.Replace('/','\')
        # Prefer the wrapper's exact log path over a card reference embedded in
        # the prompt (short IDs and retries intentionally share a card).
        $logMatches=@($jobIndex | Where-Object {
            $entry=$_
            @($entry.Files | Where-Object { $windowsArguments -match ('(?i)(?<![\w\\:])'+[regex]::Escape($_.FullName.Replace('/','\'))+'(?=[\s`"'';>]|$)') }).Count -gt 0
        })
        if ($logMatches.Count -eq 1) { $card=$logMatches[0].Card }
        $stateMatches=@($jobIndex | Where-Object {
            $lifecycle=$_.Lifecycle
            if(!$lifecycle -or [int]$lifecycle.wrapperPid -notin $ancestorIds){return $false}
            $wrapper=$byId[[long]$lifecycle.wrapperPid]
            $start=ConvertTo-BoardUsageDate $lifecycle.startedAt
            $wrapper -and $wrapper.CreationDate -and [Math]::Abs(($wrapper.CreationDate-$start.LocalDateTime).TotalSeconds) -le 10
        })
        if($stateMatches.Count -eq 1){$card=$stateMatches[0].Card}
        $candidates=@($jobIndex | Where-Object Card -eq $card)
        $direct=@($candidates | Where-Object {
            $paths=@($_.Files.FullName)+@($_.CardPath)
            $paths | Where-Object {
                $_ -and $windowsArguments.IndexOf($_.Replace('/','\'),[StringComparison]::OrdinalIgnoreCase) -ge 0
            } | Select-Object -First 1
        })
        if($stateMatches.Count -eq 1){$direct=@($stateMatches[0])}
        $candidateRooms=@($candidates.Session | Sort-Object -Unique)
        $tagged=$candidates | Where-Object Tag | Select-Object -First 1
        $room=if ($direct.Count -eq 1) { $direct[0].Session }
        elseif ($candidateRooms.Count -gt 1) { if ($launchRoom) { $launchRoom } else { '?' } }
        elseif ($tagged) { $tagged.Tag }
        elseif ($launchRoom) { $launchRoom }
        elseif ($candidateRooms.Count) { $candidateRooms[0] }
        else { $Scope.Work }
        if ($room -ne $Scope.Session) { continue }
        $job=if ($direct.Count -eq 1) { $direct[0] } else { $owned | Where-Object Card -eq $card | Select-Object -First 1 }
        if($job){$canonical=$owned | Where-Object Card -eq $job.Card | Select-Object -First 1; if($canonical){$job=$canonical}}
        $cardRoot=if ($job) { $job.CardRoot } else { $null }
        $jobKey=if ($job) { "$($job.Root)|$($job.Card)" } else { "pid|$($proc.ProcessId)" }
        if ($activeJobs.ContainsKey($jobKey)) { continue }
        $log=if ($job.EventLog) { $job.EventLog } else { $job.Files | Sort-Object LastWriteTime -Descending | Select-Object -First 1 }

        $model = $null
        $effort = $null
        for ($index = 1; $index -lt $argv.Count; $index++) {
            $token = $argv[$index]
            if ($token -eq '--') { break }
            if ($token -match '^(?:--model|-m)=([\w./:-]+)$') { $model = $Matches[1] }
            if ($token -match '^--effort=([\w-]+)$') { $effort = $Matches[1] }
            $value = $null
            if ($index + 1 -lt $argv.Count) { $value = $argv[$index+1] }
            if ($token -in '--model','-m' -and $value -match '^[\w./:-]+$') { $model = $value }
            if ($token -eq '--effort' -and $value -match '^[\w-]+$') { $effort = $value }
            if ($owner -ne 'codex') { continue }
            $override = if ($token -in '-c','--config') { $value } elseif ($token -match '^--config=(.*)$') { $Matches[1] }
            if ($override -match '^(model|model_reasoning_effort)\s*=\s*[\\''"]*([\w./:-]+)[\\''"]*$') {
                if ($Matches[1] -eq 'model') { $model = $Matches[2] } else { $effort = $Matches[2] }
            }
        }
        $actualModel=$model; $actualEffort=$effort
        if($job.Lifecycle){
            if(!$model){$model=$job.Lifecycle.model}
            if(!$effort){$effort=$job.Lifecycle.effort}
        }
        if ($owner -eq 'codex') {
            if (!$model) { $model = $defaults.model }
            if (!$effort) { $effort = $defaults.model_reasoning_effort }
        }
        # Edu Codex workers are launched through run-edu-exec.ps1 or with CODEX_HOME=~\.codex-edu in an ancestor command line.
        $account=if ($owner -eq 'codex' -and $argumentText -match '(?i)run-edu-exec\.ps1|\.codex-edu') { 'edu' } else { $null }
        if($job){
            $observedJobs[$job.Card]=[pscustomobject]@{Model=$actualModel;Effort=$actualEffort;Pid=$proc.ProcessId;Device=(Get-BoardCardDevice $cardRoot $job.CardId $argumentText)}
            $result=Get-BoardDeclaredResult $Scope $job $proc.CreationDate
            if($result){$resultJobs[$job.Card]=[pscustomobject]@{File=$result;Started=$proc.CreationDate;Pid=$proc.ProcessId}}
            if($result -or ($job.Lifecycle -and $job.Lifecycle.state -in 'done','failed','blocked')){continue}
        }
        $activeJobs[$jobKey]=$true
        [pscustomobject]@{
            Agent=$owner
            Account=$account
            Model=$model
            Effort=$effort
            Card=$card
            Title=$(if ($cardRoot) { Get-BoardCardTitle $cardRoot $job.CardId '백그라운드 작업' } elseif ($card) { $card } else { '백그라운드 작업' })
            Device=(Get-BoardCardDevice $cardRoot $(if ($cardRoot) { $job.CardId }) $argumentText)
            LogPath=$log.FullName
            LogKind=$(if($log){$log.Extension.TrimStart('.')}else{$null})
            State='working'
            Pid=$proc.ProcessId
            Root=$job.Root
            CardRoot=$cardRoot
            Minutes=[Math]::Max(0, [Math]::Floor(($now - $proc.CreationDate).TotalMinutes))
        }
    })

    # Lifecycle metadata is local-only and its wrapper must still exist with
    # the recorded creation time. A stale PID or remote machine is not liveness.
    $active+=@(foreach ($job in $owned) {
        $state=$job.Lifecycle
        $key="$($job.Root)|$($job.Card)"
        if (!$state -or $state.state -ne 'working' -or $activeJobs.ContainsKey($key)) { continue }
        if($resultJobs.ContainsKey($job.Card)){continue}
        $wrapper=$byId[[long]$state.wrapperPid]
        $started=ConvertTo-BoardUsageDate $state.startedAt
        if (!$wrapper -or !$wrapper.CreationDate -or [Math]::Abs(($wrapper.CreationDate-$started.LocalDateTime).TotalSeconds) -gt 10) { continue }
        $result=Get-BoardDeclaredResult $Scope $job $started.LocalDateTime
        if($result){$resultJobs[$job.Card]=[pscustomobject]@{File=$result;Started=$started.LocalDateTime;Pid=[int]$state.wrapperPid};continue}
        $activeJobs[$key]=$true
        $log=if($job.EventLog){$job.EventLog}else{$job.Files | Sort-Object LastWriteTime -Descending | Select-Object -First 1}
        [pscustomobject]@{Agent='codex';Account=$null;Model=$state.model;Effort=$state.effort;Card=$job.Card;Title=(Get-BoardCardTitle $job.CardRoot $job.CardId $job.Card);Device=(Get-BoardCardDevice $job.CardRoot $job.CardId '');LogPath=$log.FullName;LogKind=$(if($log){$log.Extension.TrimStart('.')}else{$null});Root=$job.Root;CardRoot=$job.CardRoot;Minutes=[Math]::Max(0,[Math]::Floor(($now-$started.LocalDateTime).TotalMinutes));State='working';Pid=[int]$state.wrapperPid}
    })

    $finished=@(foreach($job in $owned){
        if ((!$job.Files.Count -and !$job.Lifecycle) -or $activeJobs.ContainsKey("$($job.Root)|$($job.Card)")) { continue }
        $log=if($job.EventLog){$job.EventLog}else{$job.Files | Sort-Object LastWriteTime -Descending | Select-Object -First 1}
        $state=$job.Lifecycle
        $completed=$null; $started=$null; $status='ended'; $estimated=$true
        $detail='현재 프로세스 없음 · 종료 코드 미확인'
        $reason=$null
        $residual=$observedJobs[$job.Card]
        if($state -and $state.state -in 'done','failed','blocked'){
            $completed=ConvertTo-BoardUsageDate $state.finishedAt
            $started=ConvertTo-BoardUsageDate $state.startedAt
            $status=$state.state; $estimated=$false
            $detail=if($status -eq 'done'){'종료 코드 0'}elseif($status -eq 'blocked'){'입력 필요'}else{'실행 실패 · 종료 코드 확인됨'}
        }elseif($resultJobs.ContainsKey($job.Card)){
            $result=$resultJobs[$job.Card]
            $completed=[DateTimeOffset]$result.File.LastWriteTime
            $started=[DateTimeOffset]$result.Started
            $reason='결과'; $detail='결과 · 잔여 PID '+$result.Pid
        }else{
            # No process snapshot means absence cannot establish legacy exit.
            if(!$available -or !$log){ continue }
            $completed=[DateTimeOffset]$log.LastWriteTime
            $started=[DateTimeOffset]$log.CreationTime
            if($job.EventLog){
                $lastTerminal=$null
                foreach($line in ((Read-BoardUsageText $job.EventLog.FullName 65536) -split '\r?\n')){
                    try{$event=ConvertFrom-Json -InputObject $line -ErrorAction Stop}catch{continue}
                    if($event.type -eq 'turn.started'){ $lastTerminal=$null }
                    if($event.type -in 'turn.completed','turn.failed'){ $lastTerminal=$event.type }
                }
                if($lastTerminal -eq 'turn.completed'){ $status='done'; $detail='완료 이벤트 확인 · 종료 코드 미확인' }
                if($lastTerminal -eq 'turn.failed'){ $status='failed'; $detail='실패 이벤트 확인' }
            }
        }
        if($status -eq 'failed'){$reason=Get-BoardFailureReason $job; $detail=$reason}
        if($residual -and $reason -ne '결과'){$detail+=' · 잔여 PID '+$residual.Pid}
        if(!$completed -or $completed -lt [DateTimeOffset]::Now.AddHours(-24) -or $completed -gt [DateTimeOffset]::Now.AddMinutes(1)){continue}
        [pscustomobject]@{Card=$job.Card;Title=(Get-BoardCardTitle $job.CardRoot $job.CardId $job.Card);Agent='codex';State=$status;Model=$(if($residual.Model){$residual.Model}elseif($state.model){$state.model}else{'—'});Effort=$(if($residual.Effort){$residual.Effort}elseif($state.effort){$state.effort}else{'—'});Device=$(if($residual.Device){$residual.Device}else{Get-BoardCardDevice $job.CardRoot $job.CardId ''});Reason=$reason;ResidualPid=$(if($resultJobs.ContainsKey($job.Card)){$resultJobs[$job.Card].Pid}elseif($residual){$residual.Pid}else{$null});Minutes=[Math]::Max(0,[Math]::Floor(($completed-$started).TotalMinutes));MinutesEstimated=$estimated;CompletedAt=$completed;Detail=$detail;Root=$job.Root;CardRoot=$job.CardRoot;LogKind=$(if($log){$log.Extension.TrimStart('.')}else{$null});LogPath=$log.FullName}
    })
    $finished=@($finished | Sort-Object CompletedAt -Descending)

    $activeCards = @($active | Where-Object Card | ForEach-Object Card)
    $reviewLogs = @($owned | ForEach-Object Files |
        Where-Object { $_.Extension -eq '.log' -or $_.Length -gt 0 } |
        Sort-Object LastWriteTime -Descending)
    $seen = @{}
    $pending = @(foreach ($log in $reviewLogs) {
        $card = $log.BaseName.Substring(5)
        $jobRoot=$log.DirectoryName
        if ($seen[$card] -or $card -in $activeCards -or
            (Test-Path -LiteralPath (Join-Path $jobRoot "exec-$card.reviewed"))) { continue }
        $seen[$card] = $true
        $stderrPath = if ($log.Extension -eq '.jsonl') { Join-Path $jobRoot "exec-$card.err" } else { "$($log.FullName).err" }
        $stderr = Get-Item -LiteralPath $stderrPath -ErrorAction SilentlyContinue
        $lastWrite = $log.LastWriteTime
        if ($stderr -and $stderr.LastWriteTime -gt $lastWrite) { $lastWrite = $stderr.LastWriteTime }
        # Some wrappers provide no card name. Defer a potential match while its process is alive.
        if ($active | Where-Object { $_.Agent -eq 'codex' -and -not $_.Card -and $now.AddMinutes(-($_.Minutes + 1)) -le $lastWrite }) { continue }
        $pendingJob=$owned | Where-Object { $_.Root -eq $jobRoot -and $_.Card -eq $card } | Select-Object -First 1
        [pscustomobject]@{ Title=(Get-BoardCardTitle $pendingJob.CardRoot $pendingJob.CardId $card) }
    })
    $localOwners=@{}
    foreach ($entry in ($jobIndex | Where-Object Root -eq $Scope.LogRoot)) { $localOwners[$entry.Card]=$entry.Session }
    [pscustomobject]@{ Active=$active; Finished=$finished; Pending=$pending; Jobs=$owned; LocalOwners=$localOwners; Available=$available }
}

function Test-BoardStale([string]$Root,[string]$Card,[DateTimeOffset]$Now){
    if(!$Card){ return $false }
    $log=@(foreach($extension in 'jsonl','log'){Get-Item -LiteralPath (Join-Path $Root "exec-$Card.$extension") -ErrorAction SilentlyContinue}) | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    [bool]($log -and ($Now.UtcDateTime-$log.LastWriteTimeUtc).TotalMinutes -gt 10)
}
function Test-BoardReportedDone([string]$Root,[string]$Card,[string]$Title,[string]$OwnerKind,[string]$RoomKey,[int]$OwnerWorkingCount=1){
    if(!$Root){ return $false }
    $codes=[Collections.Generic.List[string]]::new()
    if($Card){ $codes.Add($Card) }
    if($Title -match '(?i)\b([A-Z]+\d+)\b'){
        $short=$Matches[1]
        if($short -notin $codes){ $codes.Add($short) }
    }
    $flagDirs=[Collections.Generic.List[string]]::new()
    $flagDirs.Add($Root)
    if($RoomKey -match '^space-(.+)$'){
        $spaceName=$Matches[1]
        $effText=Read-BoardUsageText (Join-Path $PSScriptRoot "spaces\$spaceName\effective-space.json")
        $projectPath=$null
        if($effText){ try{ $projectPath=(ConvertFrom-Json -InputObject $effText -ErrorAction Stop).ProjectPath }catch{} }
        if($projectPath){
            $flagDirs.Add($projectPath)
            $flagDirs.Add((Join-Path $projectPath 'work'))
        }else{
            $umbrella=Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
            $guessed=Join-Path $umbrella $spaceName
            if(Test-Path -LiteralPath $guessed -PathType Container){
                $flagDirs.Add($guessed)
                $flagDirs.Add((Join-Path $guessed 'work'))
            }
        }
    }
    foreach($code in $codes){
        foreach($dir in $flagDirs){
            if(Test-Path -LiteralPath (Join-Path $dir "$code-done.flag") -PathType Leaf){ return $true }
            if(Test-Path -LiteralPath (Join-Path $dir "done-$code.flag") -PathType Leaf){ return $true }
        }
    }
    $backlogFile=Get-Item -LiteralPath (Join-Path $Root 'backlog.md') -ErrorAction SilentlyContinue
    $backlogUtc=if($backlogFile){ $backlogFile.LastWriteTimeUtc }else{ [DateTime]::MinValue }
    if($Card){
        $execLog=Get-Item -LiteralPath (Join-Path $Root "exec-$Card.jsonl") -ErrorAction SilentlyContinue
        if($execLog -and $execLog.LastWriteTimeUtc -ge $backlogUtc){
            $tail=Read-BoardUsageText $execLog.FullName 16384
            if($tail -and $tail -match '"type"\s*:\s*"turn\.completed"'){ return $true }
        }
    }
    if($OwnerKind){
        $relayFiles=@(Get-ChildItem -LiteralPath $Root -Filter "relay-$OwnerKind*.jsonl" -File -ErrorAction SilentlyContinue)
        foreach($rf in $relayFiles){
            if($rf.LastWriteTimeUtc -lt $backlogUtc){ continue }
            $raw=Read-BoardUsageText $rf.FullName 65536
            if(!$raw){ continue }
            $lines=$raw -split '\r?\n'
            for($i=$lines.Count-1; $i -ge 0; $i--){
                $line=$lines[$i]
                if(!$line -or $line -notmatch '"submitted-and-settled"'){ continue }
                try{ $entry=ConvertFrom-Json -InputObject $line -ErrorAction Stop }catch{ continue }
                if($entry.status -ne 'submitted-and-settled'){ continue }
                $at=ConvertTo-BoardUsageDate $entry.at
                if(!$at -or $at.UtcDateTime -lt $backlogUtc){ continue }
                $msg=[string]$entry.message
                $isFinal=($msg -match '(?i)done\.flag|최종\s*종료|루프\s*종료|감사\s*완료|작업\s*완료|완료\s*보고') -or
                         ($msg -match '완료' -and $msg -notmatch '(?:진행|예정)\s*[.!?]?\s*$')
                if(!$isFinal){ continue }
                if($OwnerWorkingCount -le 1){ return $true }
                foreach($code in $codes){
                    if($msg -match ("(?i)(?<![A-Za-z0-9_-])$([regex]::Escape($code))(?![A-Za-z0-9_-])")){ return $true }
                }
            }
        }
    }
    $false
}
function Write-BoardFrame($Lines){
    $esc=[char]27
    [Console]::Write("$esc[H"+($Lines -join ("$esc[K"+[Environment]::NewLine))+"$esc[K$esc[J")
}
function Send-BoardBlockedAlerts([string]$LogRoot,$BlockedItems,[string]$HerdrCommand,[string[]]$HerdrArgs,[DateTimeOffset]$Now,[int]$WindowMinutes=10,[int]$MaxPerWindow=3){
    if(!$LogRoot -or !$BlockedItems -or !@($BlockedItems).Count -or !$HerdrCommand){ return @() }
    if((Test-Path -LiteralPath (Join-Path $PSScriptRoot 'STOP') -PathType Leaf) -or
       (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $LogRoot) 'STOP') -PathType Leaf)){ return @() }
    $statePath=Join-Path $LogRoot 'board-blocked-alerts.json'
    $sentKeys=@{}
    $recentAt=[Collections.Generic.List[string]]::new()
    if(Test-Path -LiteralPath $statePath -PathType Leaf){
        try{
            $raw=Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
            if($raw.sentKeys){
                foreach($p in $raw.sentKeys.PSObject.Properties){ $sentKeys[$p.Name]=[string]$p.Value }
            }
            if($raw.recentAt){
                foreach($ts in @($raw.recentAt)){
                    $parsed=ConvertTo-BoardUsageDate ([string]$ts)
                    if($parsed -and $parsed -ge $Now.AddMinutes(-$WindowMinutes) -and $parsed -le $Now.AddMinutes(1)){
                        $recentAt.Add($parsed.ToString('o'))
                    }
                }
            }
        }catch{}
    }
    $dispatched=[Collections.Generic.List[string]]::new()
    $dirty=$false
    foreach($item in @($BlockedItems)){
        if(!$item -or !$item.AlertKey){ continue }
        if($item.Kind -eq 'claude'){ continue }
        if($sentKeys.ContainsKey($item.AlertKey)){ continue }
        if($recentAt.Count -ge $MaxPerWindow){ break }
        $cardLabel=(([string]$item.CardLabel) -replace '[\x00-\x1f\x7f-\x9f]',' ').Trim()
        $reason=(([string]$item.Reason) -replace '[\x00-\x1f\x7f-\x9f]',' ').Trim()
        if(!$cardLabel){ $cardLabel='작업' }
        if(!$reason){ $reason='판단 필요' }
        $msg="[from board] blocked: $cardLabel · $reason"
        $ok=$false
        try{
            $global:LASTEXITCODE=0
            if($HerdrArgs -and $HerdrArgs.Count){
                & $HerdrCommand @HerdrArgs agent prompt claude $msg 2>$null | Out-Null
            }else{
                & $HerdrCommand agent prompt claude $msg 2>$null | Out-Null
            }
            $ok=($LASTEXITCODE -eq 0)
        }catch{ $ok=$false }
        $nowIso=$Now.ToString('o')
        $recentAt.Add($nowIso)
        if($ok){
            $sentKeys[$item.AlertKey]=$nowIso
            $dispatched.Add($msg)
        }
        $dirty=$true
    }
    if($dirty){
        try{
            $utf8=[Text.UTF8Encoding]::new($false)
            $payload=@{sentKeys=$sentKeys;recentAt=@($recentAt)} | ConvertTo-Json -Depth 4 -Compress
            [IO.File]::WriteAllText($statePath,$payload,$utf8)
        }catch{}
    }
    @($dispatched)
}
