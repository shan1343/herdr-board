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
        # 2026-12-04: 카드 첫 줄이 "사용자 승인(...)"이면 현황판 제목이 전부 그 문장이 됨 → 바로 아래 # 제목을 씀
        if ($header.Count -ge 2 -and $first -match '^사용자 승인' -and $header[1] -match '^#\s+') { $first = $header[1] }
        # 2026-12-10: 카드 머리에 '- 원본:' 같은 자동 삽입 줄이 먼저 오면 처음 8줄 안의 # 제목을 쓴다.
        if ($first -notmatch '^#\s+') { $h8 = @(Get-Content -LiteralPath $path -Encoding UTF8 -TotalCount 8 -ErrorAction SilentlyContinue | Where-Object { $_ -match '^#\s+' } | Select-Object -First 1); if ($h8.Count -and $first -notmatch '^모델·강도·이유:') { $first = $h8[0] } }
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

$script:BoardCardTitleCache=@{}
function Get-BoardCardTitleCached([string]$LogRoot, [string]$Card, [string]$Fallback) {
    # Same result as Get-BoardCardTitle; reuse it while the card file's write time and size are unchanged.
    if (-not $Card) { return $Fallback }
    if (!$LogRoot) { return Get-BoardCardTitle $LogRoot $Card $Fallback }
    $file=[IO.FileInfo]::new((Join-Path $LogRoot "card-$Card.md"))
    if (!$file.Exists) { return Get-BoardCardTitle $LogRoot $Card $Fallback }
    $key="$($file.FullName)|$($file.LastWriteTimeUtc.Ticks)|$($file.Length)"
    if (!$script:BoardCardTitleCache.ContainsKey($key)) { $script:BoardCardTitleCache[$key]=Get-BoardCardTitle $LogRoot $Card $Fallback }
    $script:BoardCardTitleCache[$key]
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
    # Human backlog titles often use the visible card code, not the run ID:
    # MACRO-FILL or PERSONAL V20-C vs personal-v20c-audit-archive.
    if($Title -cmatch '^[A-Z0-9][A-Z0-9 -]*[ -][A-Z0-9]+'){
        $tokens=@($Matches[0].Trim() -split '[ -]+')
        $cards=@(Get-ChildItem -LiteralPath $LogRoot -Filter 'card-*.md' -File -ErrorAction SilentlyContinue)
        for($n=$tokens.Count;$n -ge 2;$n--){
            $code=($tokens[0..($n-1)] -join '').ToLowerInvariant()
            if($code.Length -lt 5){continue}
            $candidates=@($cards|Where-Object {
                $parts=$_.BaseName.Substring(5) -split '-'
                $prefixes=for($i=1;$i -le $parts.Count;$i++){($parts[0..($i-1)] -join '').ToLowerInvariant()}
                $code -in $prefixes
            })
            if($candidates.Count -eq 1){return $candidates[0].BaseName.Substring(5)}
            if($candidates.Count -gt 1){
                $exact=@($candidates|Where-Object {($_.BaseName.Substring(5) -replace '-','') -eq $code})
                if($exact.Count -eq 1){return $exact[0].BaseName.Substring(5)}
                return
            }
        }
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
    $jobRoom=if($Job.Session){$Job.Session}else{$Scope.Session}
    $roots=@($Scope.Roots.Keys | Where-Object {$Scope.Roots[$_] -eq $jobRoom})
    if($jobRoom -eq $Scope.Work){$roots+=@($Scope.SharedLogRoot)}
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

function Test-BoardCodexExec([string[]]$Flags){
    # Only the subcommand starts a worker. A prompt or tool argument named
    # "exec" after resume/app-server must never count as a second worker.
    for($i=0;$i -lt $Flags.Count;$i++){
        $arg=$Flags[$i]
        if($arg -in '-c','--config','-m','--model','-C','--cd','-p','--profile','-s','--sandbox','-a','--ask-for-approval','--enable','--disable','--add-dir'){$i++;continue}
        if($arg.StartsWith('-')){continue}
        return $arg -ceq 'exec'
    }
    return $false
}
function Get-BoardWorkingCardTitle([string]$Root,[string]$Agent,[string]$Account,[string]$Evidence){
    if(!$Root -or !$Evidence){return}
    $matchesFound=@(foreach($line in ((Read-BoardUsageText (Join-Path $Root 'backlog.md')) -split '\r?\n')){
        if($line -notmatch '^\|\s*\d+\s*\|\s*([^|]+?)\s*\|\s*([^|]+?)\s*\|\s*(?:working|진행)\s*\|'){continue}
        $title=$Matches[1]; $owner=$Matches[2]
        if($owner -notmatch ('^'+[regex]::Escape($Agent)+'(?:$|[\s(-])')){continue}
        if(($owner -match '\bEdu\b') -ne ($Account -eq 'edu')){continue}
        $key=($title -split '\s+')[0]
        if($Evidence.IndexOf($title,[StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            ($key -match '^(?=.*\d)[a-zA-Z][\w-]+$' -and $Evidence -match ('(?<![\w])'+[regex]::Escape($key)+'(?![\w])'))){$title}
    })
    if($matchesFound.Count -eq 1){$matchesFound[0]}
}
function Get-BoardWorkers([string]$LogRoot,[string]$ClaudeSessionsPath,$Scope,[string[]]$RoomKeys) {
    if (!$Scope) { $Scope=New-BoardWorkerScope -LogRoot $LogRoot -Session 'work-herdr' -SharedLogRoot $LogRoot }
    # A single process snapshot supplies counts, elapsed times and log correlation.
    $available=$true
    $snapshotAt=[DateTimeOffset]::Now
    try { $processes = @(Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,Name,CommandLine,CreationDate -ErrorAction Stop) }
    catch { $processes=@(); $available=$false }
    $byId = @{}
    foreach ($proc in $processes) { $byId[[long]$proc.ProcessId] = $proc }
    $processIndex=if($available){$byId}
    $jobIndex=@(Get-BoardWorkerLogIndex $Scope $processIndex $snapshotAt)
    $allRooms=($RoomKeys.Count -gt 0)
    $owned=@($jobIndex | Where-Object { if($allRooms){$_.Session -in $RoomKeys}else{$_.Session -eq $Scope.Session} } | Group-Object { "$($_.Session)|$($_.Card)" } | ForEach-Object {
        $_.Group | Sort-Object @{Expression={if($_.Lifecycle){0}elseif(($allRooms -and ($Scope.Roots[$_.Root] -eq $_.Session -or ($_.Session -eq $Scope.Work -and $_.Root -eq $Scope.SharedLogRoot))) -or (!$allRooms -and $_.Root -eq $Scope.LogRoot)){1}else{2}}},Root | Select-Object -First 1
    })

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
            'codex.exe'  { if (Test-BoardCodexExec $flags) { 'codex' } }
            'claude.exe' { if ($flags -match '^(?:-p|--print|--bg-pty-host)(?:=|$)') { 'claude' } }
            'agy.exe'    { if ($flags -match '^(?:-p|--prompt|--headless|--background)(?:=|$)') { 'agy' } }
        }
        $session=$null
        if ($proc.Name -eq 'claude.exe' -and $ClaudeSessionsPath -and
            ($owner -or $flags -match '^--model(?:=|$)')){
            $session=Read-BoardClaudeWorkerSession $ClaudeSessionsPath $proc.ProcessId $proc.CreationDate
            if (!$owner -and $session.kind -eq 'bg' -and $session.status -eq 'working'){$owner='claude'}
        }
        if (-not $owner) { continue }
        $parent = $byId[[long]$proc.ParentProcessId]
        if ($owner -eq 'claude' -and $parent.Name -eq $proc.Name -and
            $parent.CreationDate -le $proc.CreationDate -and $parent.CommandLine -match '\s--bg-pty-host(?:\s|$)') { continue }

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
        for ($depth = 0; $ancestor -and $depth -lt 12; $depth++) {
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
        # A cardless child can inherit a room from its launching Claude session
        # or a Herdr ancestor even when Windows CIM cannot supply its cwd.
        if (!$card -and (!$launchRoom -or $launchRoom -eq '?')) {
            foreach($ancestorId in @($ancestorIds | Select-Object -Skip 1)){
                $ancestorProc=$byId[[long]$ancestorId]
                if($ancestorProc.Name -eq 'claude.exe' -and $ClaudeSessionsPath){
                    $ancestorSession=Read-BoardClaudeWorkerSession $ClaudeSessionsPath $ancestorId $ancestorProc.CreationDate
                    $launchRoom=Resolve-BoardRoom $Scope $ancestorSession.herdr_session
                    if(!$launchRoom){$launchRoom=Find-BoardProjectSession $Scope.Rooms $ancestorSession.cwd}
                }
                if(!$launchRoom -and $ancestorProc.Name -eq 'herdr.exe' -and $ancestorProc.CommandLine -match '\s--session[=\s]+["'']?([A-Za-z0-9-]+)'){
                    $launchRoom=Resolve-BoardRoom $Scope $Matches[1]
                }
                if($launchRoom -and $launchRoom -ne '?'){break}
            }
            if($launchRoom -eq '?'){$launchRoom=$null}
        }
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
            if(!$lifecycle -or $lifecycle.state -eq 'stopped' -or [int]$lifecycle.wrapperPid -notin $ancestorIds){return $false}
            $wrapper=$byId[[long]$lifecycle.wrapperPid]
            $start=ConvertTo-BoardUsageDate $lifecycle.wrapperStartedAt
            if(!$start){$start=ConvertTo-BoardUsageDate $lifecycle.startedAt}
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
        if($allRooms -and !$card -and $room -notin $RoomKeys){$room=$Scope.Work}
        if (($allRooms -and $room -notin $RoomKeys) -or (!$allRooms -and $room -ne $Scope.Session)) { continue }
        $job=if ($direct.Count -eq 1) { $direct[0] } else { $owned | Where-Object { $_.Card -eq $card -and $_.Session -eq $room } | Select-Object -First 1 }
        if($job){$canonical=$owned | Where-Object { $_.Card -eq $job.Card -and $_.Session -eq $room } | Select-Object -First 1; if($canonical){$job=$canonical}}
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
        $account=if ($owner -eq 'codex' -and (($job -and $job.Lifecycle -and $job.Lifecycle.account -eq 'edu'))) { 'edu' } else { $null }
        if($job){
            $observedJobs["$($job.Session)|$($job.Card)"]=[pscustomobject]@{Model=$actualModel;Effort=$actualEffort;Pid=$proc.ProcessId;Device=(Get-BoardCardDevice $cardRoot $job.CardId $argumentText)}
            $result=Get-BoardDeclaredResult $Scope $job $proc.CreationDate
            if($result){$resultJobs["$($job.Session)|$($job.Card)"]=[pscustomobject]@{File=$result;Started=$proc.CreationDate;Pid=$proc.ProcessId}}
            if($result -or ($job.Lifecycle -and $job.Lifecycle.state -in 'done','failed','blocked','stopped')){continue}
        }
        $activeJobs[$jobKey]=$true
        # 카드 없는 agy -p 실행은 프롬프트 첫 줄을 제목으로 쓴다(예: "[리포트] 자료 요약 요청").
        $promptTitle=$null
        if(!$cardRoot -and !$card){
            for($pi=1;$pi -lt $argv.Count-1;$pi++){ if($argv[$pi] -in '-p','--print'){ $promptTitle=(([string]$argv[$pi+1]) -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1); break } }
            if($promptTitle -like '-*'){$promptTitle=$null}
            # In piped calls the wrapper (not the model argv) names the task.
            # Read the filename only, never the prompt file or its contents.
            $wrapper=$byId[[long]$proc.ParentProcessId]
            $filePattern='(?i)\bGet-Content\s+(?:-(?:LiteralPath|Path|Raw)\s+)*["'']([^"'']+\.(?:txt|md))["'']'
            if($wrapper.Name -in 'pwsh.exe','powershell.exe' -and $wrapper.CreationDate -le $proc.CreationDate -and $wrapper.CommandLine -match $filePattern){
                $promptTitle=[IO.Path]::GetFileNameWithoutExtension($Matches[1]) -replace '(?i)[-_]prompt$',''
            }
            $roomRoot=if($room -eq $Scope.Session){$Scope.LogRoot}elseif($room -eq $Scope.Work){$Scope.SharedLogRoot}else{$Scope.Roots.Keys | Where-Object {$Scope.Roots[$_] -eq $room} | Select-Object -First 1}
            $matchedTitle=Get-BoardWorkingCardTitle $roomRoot $owner $account "$promptTitle $command"
            if($matchedTitle){$promptTitle=$matchedTitle}
            if($promptTitle){$promptTitle=$promptTitle.Trim(); if($promptTitle.Length -gt 100){$promptTitle=$promptTitle.Substring(0,100)}}
        }
        [pscustomobject]@{
            Agent=$owner
            Account=$account
            Model=$model
            Effort=$effort
            Card=$card
            CardId=$job.CardId
            RoomKey=$room
            Title=$(if ($cardRoot) { Get-BoardCardTitleCached $cardRoot $job.CardId '백그라운드 작업' } elseif ($card) { $card } elseif ($promptTitle) { $promptTitle } else { '백그라운드 작업' })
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
        if($resultJobs.ContainsKey("$($job.Session)|$($job.Card)")){continue}
        $wrapper=$byId[[long]$state.wrapperPid]
        $started=ConvertTo-BoardUsageDate $state.startedAt
        if (!$wrapper -or !$wrapper.CreationDate) { continue }
        $result=Get-BoardDeclaredResult $Scope $job $started.LocalDateTime
        if($result){$resultJobs["$($job.Session)|$($job.Card)"]=[pscustomobject]@{File=$result;Started=$started.LocalDateTime;Pid=[int]$state.wrapperPid};continue}
        $activeJobs[$key]=$true
        $log=if($job.EventLog){$job.EventLog}else{$job.Files | Sort-Object LastWriteTime -Descending | Select-Object -First 1}
        [pscustomobject]@{Agent='codex';Account=$(if($state.account -eq 'edu'){'edu'}else{$null});Model=$state.model;Effort=$state.effort;Card=$job.Card;CardId=$job.CardId;RoomKey=$job.Session;Title=(Get-BoardCardTitleCached $job.CardRoot $job.CardId $job.Card);Device=(Get-BoardCardDevice $job.CardRoot $job.CardId '');LogPath=$log.FullName;LogKind=$(if($log){$log.Extension.TrimStart('.')}else{$null});Root=$job.Root;CardRoot=$job.CardRoot;Minutes=[Math]::Max(0,[Math]::Floor(($now-$started.LocalDateTime).TotalMinutes));State='working';Pid=[int]$state.wrapperPid}
    })

    $finished=@(foreach($job in $owned){
        if ((!$job.Files.Count -and !$job.Lifecycle) -or $activeJobs.ContainsKey("$($job.Root)|$($job.Card)")) { continue }
        $log=if($job.EventLog){$job.EventLog}else{$job.Files | Sort-Object LastWriteTime -Descending | Select-Object -First 1}
        $state=$job.Lifecycle
        if($state -and $state.state -eq 'working'){continue}
        # Historical event streams cannot contribute to the recent 24h list.
        if(!$state -and !$resultJobs.ContainsKey("$($job.Session)|$($job.Card)") -and $log -and $log.LastWriteTimeUtc -lt [DateTime]::UtcNow.AddHours(-24)){continue}
        $completed=$null; $started=$null; $status='ended'; $estimated=$true
        $detail='현재 프로세스 없음 · 종료 코드 미확인'
        $reason=$null
        $residual=$observedJobs["$($job.Session)|$($job.Card)"]
        if($state -and $state.state -in 'done','failed','blocked'){
            $completed=ConvertTo-BoardUsageDate $state.finishedAt
            $started=ConvertTo-BoardUsageDate $state.startedAt
            $status=$state.state; $estimated=$false
            $detail=if($status -eq 'done'){'종료 코드 0'}elseif($status -eq 'blocked'){'입력 필요'}else{'실행 실패 · 종료 코드 확인됨'}
        }elseif($state -and $state.state -eq 'stopped'){
            if(!$available){continue}
            $started=ConvertTo-BoardUsageDate $state.startedAt
            # Last observed activity is a lower bound on an unknown exit time.
            $completed=$started
            if($log -and [DateTimeOffset]$log.LastWriteTime -gt $started){$completed=[DateTimeOffset]$log.LastWriteTime}
            $status='stopped'; $detail='실행 셸 종료 · 종료 코드 미확인'
        }elseif($resultJobs.ContainsKey("$($job.Session)|$($job.Card)")){
            $result=$resultJobs["$($job.Session)|$($job.Card)"]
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
        [pscustomobject]@{Card=$job.Card;CardId=$job.CardId;RoomKey=$job.Session;Title=(Get-BoardCardTitleCached $job.CardRoot $job.CardId $job.Card);Agent='codex';State=$status;Model=$(if($residual.Model){$residual.Model}elseif($state.model){$state.model}else{'—'});Effort=$(if($residual.Effort){$residual.Effort}elseif($state.effort){$state.effort}else{'—'});Device=$(if($residual.Device){$residual.Device}else{Get-BoardCardDevice $job.CardRoot $job.CardId ''});Reason=$reason;ResidualPid=$(if($resultJobs.ContainsKey("$($job.Session)|$($job.Card)")){$resultJobs["$($job.Session)|$($job.Card)"].Pid}elseif($residual){$residual.Pid}else{$null});Minutes=[Math]::Max(0,[Math]::Floor(($completed-$started).TotalMinutes));MinutesEstimated=$estimated;CompletedAt=$completed;Detail=$detail;Root=$job.Root;CardRoot=$job.CardRoot;LogKind=$(if($log){$log.Extension.TrimStart('.')}else{$null});LogPath=$log.FullName}
    })
    $finished=@($finished | Sort-Object CompletedAt -Descending)

    $activeCards = @($active | Where-Object Card | ForEach-Object Card)
    $reviewLogs = @($owned | ForEach-Object Files |
        Where-Object { $_.Extension -eq '.log' -or $_.Length -gt 0 } |
        Sort-Object LastWriteTime -Descending)
    $seen = @{}
    # Index once per call: the first owned job per root|card and the cardless Codex runs.
    $ownedByRootCard=@{}
    foreach ($ownedJob in $owned) { $ownedKey="$($ownedJob.Root)|$($ownedJob.Card)"; if (!$ownedByRootCard.ContainsKey($ownedKey)) { $ownedByRootCard[$ownedKey]=$ownedJob } }
    $cardlessCodex=@($active | Where-Object { $_.Agent -eq 'codex' -and -not $_.Card })
    $pending = @(foreach ($log in $reviewLogs) {
        $card = $log.BaseName.Substring(5)
        $jobRoot=$log.DirectoryName
        $reviewedPath=Join-Path $jobRoot "exec-$card.reviewed"
        if ($seen[$card] -or $card -in $activeCards -or
            [IO.File]::Exists($reviewedPath) -or [IO.Directory]::Exists($reviewedPath)) { continue }
        $seen[$card] = $true
        $stderrPath = if ($log.Extension -eq '.jsonl') { Join-Path $jobRoot "exec-$card.err" } else { "$($log.FullName).err" }
        $stderr = if ([IO.File]::Exists($stderrPath)) { [IO.FileInfo]::new($stderrPath) } elseif ([IO.Directory]::Exists($stderrPath)) { [IO.DirectoryInfo]::new($stderrPath) }
        $lastWrite = $log.LastWriteTime
        if ($stderr -and $stderr.LastWriteTime -gt $lastWrite) { $lastWrite = $stderr.LastWriteTime }
        # Some wrappers provide no card name. Defer a potential match while its process is alive.
        if ($cardlessCodex.Count -and ($cardlessCodex | Where-Object { $now.AddMinutes(-($_.Minutes + 1)) -le $lastWrite })) { continue }
        $pendingJob=$ownedByRootCard["$jobRoot|$card"]
        [pscustomobject]@{ Title=(Get-BoardCardTitleCached $pendingJob.CardRoot $pendingJob.CardId $card) }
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
