param(
    [ValidateRange(1,3600)][int]$Refresh=5,
    [ValidateRange(1,3600)][int]$SlowRefresh=30,
    [string]$ConfigPath=(Join-Path $PSScriptRoot 'board.config.json'),
    [ValidateRange(1,1000)][int]$Width,
    [ValidateRange(1,1000)][int]$Height,
    [switch]$Demo,
    [switch]$Once
)

$Version='v2.13'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
. "$PSScriptRoot\board-demo.ps1"
. "$PSScriptRoot\board-render.ps1"
. "$PSScriptRoot\board-workers.ps1"
. "$PSScriptRoot\board-usage.ps1"
. "$PSScriptRoot\board-remote.ps1"

$configFile=Get-Item -LiteralPath $ConfigPath -ErrorAction Stop
$config=Get-Content -LiteralPath $configFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
foreach($key in 'LogRoot','SharedLogRoot','ProjectPath','ClaudeUsageFile','ClaudeSessionsPath','AgyUsageFile','CodexSessionsPath','CodexEduSessionsPath','HerdrSocketPath'){
    if(!$config.$key){ continue }
    $path=[Environment]::ExpandEnvironmentVariables([string]$config.$key)
    if(![IO.Path]::IsPathRooted($path)){ $path=Join-Path $configFile.DirectoryName $path }
    $config.$key=$path
}
$boardSession=$config.Session
$herdrArgs=@()
$context=$null
$workerScope=$null
$hasConfiguredAgents=$null -ne $config.PSObject.Properties['Agents']
$logRoot=$config.LogRoot
if (!$Demo) {
    $fromConfig=Get-BoardSocketSession $config.HerdrSocketPath
    if (!$boardSession -and !$env:HERDR_SESSION -and !$env:HERDR_SOCKET_PATH -and $fromConfig -ne 'work-herdr') {
        $boardSession=$fromConfig
    }
    if ($configFile.FullName -eq (Join-Path $PSScriptRoot 'board.config.json') -and
        !$config.Session -and !$hasConfiguredAgents) { $logRoot=$null }
    $workerScope=New-BoardWorkerScope $logRoot $boardSession $config.SharedLogRoot $config.ProjectPath $config.CodexSessionsPath
    $logRoot=$workerScope.LogRoot

    if (!$env:HERDR_SOCKET_PATH -and $config.HerdrSocketPath -and (!$fromConfig -or $fromConfig -eq $workerScope.Session)) {
        $env:HERDR_SOCKET_PATH=$config.HerdrSocketPath
    }
    if (!$hasConfiguredAgents) {
        . "$PSScriptRoot/session-context.ps1"
        . "$PSScriptRoot/session-registry.ps1"
        $context=if ($boardSession -or (!$env:HERDR_SESSION -and !$env:HERDR_SOCKET_PATH)) {
            Get-WorkHerdrContext -Session $workerScope.Session
        } else { Get-WorkHerdrContext }
    }
    if ($boardSession -or $context -or $env:HERDR_SESSION) { $herdrArgs=@('--session',$workerScope.Session) }
}
# The room state is the parent of its resolved logs directory, not the project cwd.
# Resolve once, but read direction.md on every frame so editing it does not restart the board.
$directionPath=if(!$Demo -and $logRoot -and (Split-Path -Leaf $logRoot) -ieq 'logs'){
    Join-Path (Split-Path -Parent $logRoot) 'direction.md'
}
if(!$Once){ $Host.UI.RawUI.WindowTitle=$config.BoardTitle }
$esc=[char]27
$reset="$esc[0m"
$bold="$esc[1m"
$muted="$esc[90m"
$tagColor="$esc[38;2;218;196;139m"
$agentColors=@{
    claude="$esc[38;2;250;179;135m"
    codex="$esc[38;2;137;180;250m"
    agy="$esc[38;2;166;227;161m"
    you="$esc[38;2;233;84;32m"
}
$agentNames=@{claude='Claude';codex='Codex';agy='agy';you='You'}
$taskStatuses=@{
    '진행'='working';'working'='working'
    '내 차례'='to do';'to do'='to do'
    '대기'='queued';'queued'='queued'
    '막힘'='blocked';'실패'='blocked';'blocked'='blocked'
}
$stateColors=@{
    working="$esc[36m";idle=$muted;'to do'="$esc[33m";queued=$muted
    blocked="$esc[31m";done="$esc[32m";failed="$esc[31m";ended=$muted;cancelled=$muted
}
$nameWidth=7
$middleWidth=10
$separator=" $muted│$reset "
$taskOrder=@{'working'=0;'to do'=2;'queued'=3;'blocked'=1;'cancelled'=2}

function Format-BoardColumn([string]$Value,[int]$Limit){
    $clipped=Fit-BoardLine (Clean-BoardText $Value) $Limit
    $width=Get-BoardTextWidth ($clipped -replace '\x1b\[[0-9;]*m','')
    $clipped+(' '*($Limit-$width))
}
function Format-BoardRow([string]$Name,[string]$Kind,[string]$Middle,[string]$MiddleColor,[string]$Content){
    $nameColor=if($Kind){$agentColors[$Kind]}
    " $nameColor$(Format-BoardColumn $Name $nameWidth)$reset$separator$MiddleColor$(Format-BoardColumn $Middle $middleWidth)$reset$separator$Content"
}
function Get-BoardWorkingMinutes([string]$Key){
    $firstSeen=$startedWorking[$Key]
    if(!$firstSeen){ $firstSeen=$now }
    $workingThisFrame[$Key]=$firstSeen
    [int][Math]::Floor([Math]::Max(0,($now-$firstSeen).TotalMinutes))
}
function Format-BoardQuota($Left,$ResetAt,[DateTimeOffset]$Now,[switch]$Weekly){
    if($null -eq $Left -or $Left -lt 0 -or $Left -gt 100 -or ($ResetAt -and $ResetAt -le $Now)){ return '—' }
    $duration=''
    if($ResetAt){
        $minutes=[int][Math]::Ceiling(($ResetAt-$Now).TotalMinutes)
        $hours=[int][Math]::Floor($minutes/60)
        if($Weekly -and $hours -ge 24){ $duration=" ($([int][Math]::Floor($hours/24))d$($hours%24)h)" }
        elseif($hours -or $Weekly){ $duration=" ($($hours)h$($minutes%60)m)" }
        else{ $duration=" ($($minutes)m)" }
    }
    if($duration){
        $threshold=if($Weekly){1440}else{60}
        $resetColor=if(($ResetAt-$Now).TotalMinutes -le $threshold){"$esc[33m"}else{$muted}
        $duration="$resetColor$duration$reset"
    }
    $percent=[Math]::Round([double]$Left)
    $color=if($percent -ge 50){32}elseif($percent -ge 20){33}else{31}
    "$esc[${color}m$percent% left$reset$duration"
}
function Get-BoardHerdrList([string]$Resource){
    $response=& $config.HerdrCommand @herdrArgs $Resource list 2>$null | Out-String | ConvertFrom-Json -ErrorAction Stop
    if($LASTEXITCODE -ne 0 -or !$response.result){ throw "Herdr $Resource list failed." }
    $response.result
}
function Get-BoardRooms {
    # Every work room's backlog: Work (logs) plus each defined space. The current room is excluded by the caller.
    $labels=$config.RoomLabels
    $workLabel=if($labels -and $labels.'work-herdr'){$labels.'work-herdr'}else{'Work'}
    [pscustomobject]@{Key='work-herdr';Label=$workLabel;Root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'logs'))}
    foreach($definition in @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'spaces') -Filter '*.json' -File -ErrorAction SilentlyContinue)){
        $name=$definition.BaseName
        if($name -match '^(test|roles-|h\d+-|g3-plan-)'){ continue }
        $root=Join-Path $PSScriptRoot "spaces\$name\logs"
        if(!(Test-Path -LiteralPath (Join-Path $root 'backlog.md')) -and !(Test-Path -LiteralPath (Join-Path $root 'backlog-done.md'))){ continue }
        $d=$null
        try{ $d=Get-Content -LiteralPath $definition.FullName -Raw -Encoding UTF8 | ConvertFrom-Json }catch{}
        if($d -and $d.Fixture -eq $true){ continue }
        $label=if($labels -and $labels.$name){$labels.$name}elseif($d -and $d.Label){$d.Label}else{$name}
        [pscustomobject]@{Key="space-$name";Label=$label;Root=[IO.Path]::GetFullPath($root)}
    }
}
function Get-BoardRoomLeads {
    # Live lead (지휘) of every other running room, shown as a working row tagged with the room label.
    $labels=$config.RoomLabels
    $rooms=@([pscustomobject]@{Key='work-herdr';Label=$(if($labels -and $labels.'work-herdr'){$labels.'work-herdr'}else{'Work'});Registry=(Join-Path $PSScriptRoot 'logs\sessions.json')})
    foreach($definition in @(Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'spaces') -Filter '*.json' -File -ErrorAction SilentlyContinue)){
        $name=$definition.BaseName
        if($name -match '^(test|roles-|h\d+-|g3-plan-)'){ continue }
        $registry=Join-Path $PSScriptRoot "spaces\$name\logs\sessions.json"
        if(!(Test-Path -LiteralPath $registry)){ continue }
        $d=$null
        try{ $d=Get-Content -LiteralPath $definition.FullName -Raw -Encoding UTF8 | ConvertFrom-Json }catch{}
        if($d -and $d.Fixture -eq $true){ continue }
        $label=if($labels -and $labels.$name){$labels.$name}elseif($d -and $d.Label){$d.Label}else{$name}
        $rooms+=[pscustomobject]@{Key="space-$name";Label=$label;Registry=$registry}
    }
    foreach($room in $rooms){
        if($workerScope -and $room.Key -eq $workerScope.Session){ continue }
        if(!(Test-Path -LiteralPath (Join-Path $env:APPDATA "herdr\sessions\$($room.Key)\herdr.sock"))){ continue }
        try{
            $plan=Get-Content -LiteralPath $room.Registry -Raw -Encoding UTF8 | ConvertFrom-Json
            $lead=$plan.Sessions | Where-Object { $_.Id -eq $plan.Lead -and $_.Active -and $_.Pane } | Select-Object -First 1
            if(!$lead){ continue }
            $response=& $config.HerdrCommand --session $room.Key agent list 2>$null | Out-String | ConvertFrom-Json -ErrorAction Stop
            $live=@($response.result.agents) | Where-Object { $_.pane_id -eq $lead.Pane -and $_.agent -eq $lead.Kind } | Select-Object -First 1
            if(!$live -or $live.agent_status -notin 'working','blocked'){ continue }
            $title=[string]$live.terminal_title_stripped
            if(!$title -or $title -match '^(관리자|Administrator)?:?\s*[A-Z]:\\'){ $title='작업 중' }
            $state=$live.agent_status
            [pscustomobject]@{Kind=$lead.Kind;Owner=$agentNames[$lead.Kind];State=$state;SourceState=$state;Title="$($lead.Role) · $title";Minutes=$(if($state -eq 'working'){Get-BoardWorkingMinutes "lead:$($room.Key)"});Room=$room.Label;Order=0}
        }catch{ Write-Verbose "Room lead $($room.Key): $_" }
    }
}
function Get-BoardTaskCancellation([string]$Root,[string]$Card,[string]$Title,[string]$RoomKey){
    if(!$Root -or !$RoomKey){return $false}
    $ids=@($Card)
    if(!$Card -and $Title -match '^([A-Za-z0-9][A-Za-z0-9_-]*)(?:\s|·|$)'){$ids+=@($Matches[1])}
    foreach($id in ($ids|Where-Object {$_ -match '^[A-Za-z0-9][A-Za-z0-9_-]{0,95}$'}|Select-Object -Unique)){
        try{$record=Read-BoardUsageText (Join-Path $Root "task-$id.state.json") 4096|ConvertFrom-Json -ErrorAction Stop}catch{continue}
        $at=ConvertTo-BoardUsageDate $record.at
        if($record.schema -eq 1 -and $record.session -eq $RoomKey -and $record.card -eq $id -and $record.state -eq 'cancelled' -and $at -and $at -le [DateTimeOffset]::Now.AddMinutes(1)){return $true}
    }
    $false
}
function Get-BoardTaskRows([string]$Backlog,$Workers,$Sessions,$UsageRows,[switch]$Completed,[string]$Room,[string]$RoomRoot,[string]$RoomKey){
    $ordinal=0
    if(!$Completed -and !$Room){
        foreach($worker in $Workers.Active){
            $ordinal++
            [pscustomobject]@{Kind=$worker.Agent;Owner=$(if($worker.Account -eq 'edu'){'Edu'}else{$agentNames[$worker.Agent]});State='working';Title=$worker.Title;Minutes=$worker.Minutes;Model=$worker.Model;Effort=$worker.Effort;Device=$worker.Device;Card=$worker.Card;Root=$worker.Root;Remote=$worker.Remote;Stale=$worker.Stale;WorkerRun=$true;Order=$ordinal}
        }
    }
    $backlogLines=@($Backlog -split '\r?\n')
    $ownerWorkingCounts=@{}
    if(!$Completed){
        foreach($line in $backlogLines){
            if($line -notmatch '^\|\s*\d+\s*\|'){ continue }
            $cells=@($line.Trim().Trim('|') -split '\|' | ForEach-Object Trim)
            if($cells.Count -ne 4){ continue }
            $rowState=if($taskStatuses.ContainsKey($cells[3])){$taskStatuses[$cells[3]]}else{$cells[3]}
            if($rowState -ne 'working'){ continue }
            $rowKind=if($cells[2] -match '^(claude|codex|agy|you)(?:-\d+|\(bg\))?$'){$Matches[1].ToLowerInvariant()}elseif($cells[2] -eq '일꾼'){'codex'}else{$null}
            if($rowKind){ $ownerWorkingCounts[$rowKind]=1+[int]$ownerWorkingCounts[$rowKind] }
        }
    }
    foreach($line in $backlogLines){
        if($line -notmatch '^\|\s*(\d+)\s*\|'){ continue }
        $cells=@($line.Trim().Trim('|') -split '\|' | ForEach-Object Trim)
        $completedAt=$null
        if($Completed){
            if($cells.Count -ne 5){ continue }
            $completedAt=ConvertTo-BoardUsageDate $cells[4]
            if(!$completedAt -or $completedAt -lt $now.AddHours(-24) -or $completedAt -gt $now){ continue }
        }elseif($cells.Count -ne 4){ continue }
        if(!$Completed -and $cells[3] -in 'done','완료'){ continue }
        $state=if($Completed){'done'}else{$taskStatuses[$cells[3]]}
        if(!$state){ $state=$cells[3] }
        $owner=$cells[2]
        $sublead=$owner -eq 'O1'
        $delegated=$owner -match '^O1-[A-Za-z0-9_-]+$'
        $kind=$null
        $session=$Sessions | Where-Object { $owner -in @($_.Id,$_.ProfileId,$_.Role) } | Select-Object -First 1
        if($session){ $kind=$session.Kind }
        elseif($owner -match '^(claude|codex|agy|you)(?:-\d+|\(bg\))?$'){ $kind=$Matches[1].ToLowerInvariant() }
        elseif($owner -like '사용자*'){ $kind='you' }
        elseif($owner -eq '일꾼' -or $sublead -or $delegated){ $kind='codex' }
        if($kind){ $owner=$agentNames[$kind] }
        $cardRoot=if($RoomRoot){$RoomRoot}else{$logRoot}
        $card=if(!$Demo){ Get-BoardBacklogCard $cardRoot $cells[0] $cells[1] }
        if($delegated -and !$card){ $card=$cells[2] }
        if(!$Demo -and !$Completed -and (Get-BoardTaskCancellation $cardRoot $card $cells[1] $RoomKey)){$state='cancelled'}
        if ($card -and !$Room) {
            $cardRoom=if ($Workers.LocalOwners) { $Workers.LocalOwners[$card] }
            if ($cardRoom -and $cardRoom -ne $workerScope.Session) { continue }
        }
        if(!$Room -and $state -eq 'working' -and ($Workers.Active | Where-Object {
            ($_.Card -and ($_.Card -eq $card -or ($_.Remote -and ($cells[2] -eq $_.Card -or $cells[1] -match ('^'+[regex]::Escape($_.Card)+'(?:\s|·|$)'))))) -or ($_.Title -eq $cells[1] -and $_.Agent -eq $kind)
        })){ continue }
        $ordinal++
        $usage=$null
        if(!$Room -and $state -eq 'working' -and $kind -and !$sublead -and !$delegated){
            if(!$session){
                $platformSessions=@($Sessions | Where-Object Kind -eq $kind)
                if($platformSessions.Count -eq 1){ $session=$platformSessions[0] }
            }
            if($session){ $usage=$UsageRows | Where-Object Id -eq $session.Id | Select-Object -First 1 }
        }
        $reportedDone=$false
        if(!$Demo -and !$Completed -and $state -eq 'working'){
            $effRoomKey=if($RoomKey){$RoomKey}elseif($workerScope){$workerScope.Session}else{'work-herdr'}
            $owCount=if($kind -and $ownerWorkingCounts.ContainsKey($kind)){[int]$ownerWorkingCounts[$kind]}else{1}
            $reportedDone=Test-BoardReportedDone $cardRoot $card $cells[1] $(if(!$delegated -and !$sublead){$kind}) $effRoomKey $owCount
        }
        $minutes=if($state -eq 'working' -and !$reportedDone){Get-BoardWorkingMinutes "task:$Room$($cells[0])"}
        $device=if($card){ Get-BoardCardDevice $cardRoot $card }
        $assignedModel=$null; $assignedEffort=$null
        if($delegated -and !$Demo){
            $card=$cells[2]
            # Find declared metadata from the room card or its shared card directory.
            $cardRoots=@($cardRoot)
            $explicitRoom=$false
            if(!$Room -and $workerScope.SharedLogRoot){
                $sharedCard=Join-Path $workerScope.SharedLogRoot "card-$card.md"
                if(Test-Path -LiteralPath $sharedCard -PathType Leaf){
                    $declared=(Get-Content -LiteralPath $sharedCard -Encoding UTF8 -TotalCount 4) -join "`n"
                    if($declared -match '(?im)^공간\s*:\s*([^\r\n]+)'){
                        $explicitRoom=(ConvertTo-BoardPath $Matches[1]) -eq (ConvertTo-BoardPath (Split-Path -Parent $cardRoot))
                    }
                }
            }
            if(!$Room -and $workerScope.SharedLogRoot -and (
                $explicitRoom -or
                (Get-BoardCardRoom $workerScope $workerScope.SharedLogRoot $card) -eq $workerScope.Session -or
                @($Workers.Jobs | Where-Object CardId -eq $card).Count -gt 0 -or
                @($Workers.Finished | Where-Object {$_.Remote -and $_.Card -eq $card}).Count -gt 0)){
                $cardRoots+=@($workerScope.SharedLogRoot)
            }
            foreach($root in $cardRoots | Where-Object {$_} | Select-Object -Unique){
                $path=Join-Path $root "card-$card.md"
                if(!(Test-Path -LiteralPath $path -PathType Leaf)){continue}
                $header=(Get-Content -LiteralPath $path -Encoding UTF8 -TotalCount 4) -join "`n"
                if($header -match '(?im)^기기\s*:\s*([^\r\n]+)' -or $header -match '(?im)^(원격|로컬)\s+gpt-'){$device=[pscustomobject]@{Name=$Matches[1]}}
                if($header -match '(?i)(gpt-[0-9.]+-(?:sol|astra|luna))\s+(low|medium|high|xhigh|max|ultra)\b'){$assignedModel=$Matches[1];$assignedEffort=$Matches[2]}
                break
            }
            $observed=@($Workers.Finished | Where-Object Card -eq $card | Sort-Object CompletedAt -Descending | Select-Object -First 1)
            if($observed.Count -and $observed[0].Remote){$device=[pscustomobject]@{Name='원격'}}
        }
        [pscustomobject]@{Kind=$kind;Owner=$owner;State=$state;Title=$cells[1];SourceState=$cells[3];Minutes=$minutes;ModelAssigned=[bool]$assignedModel;Model=$(if($assignedModel){$assignedModel}else{$usage.Model});Effort=$(if($assignedEffort){$assignedEffort}else{$usage.Effort});Device=$device;Card=$card;Sublead=$sublead;Delegated=$delegated;CompletedAt=$completedAt;Order=$ordinal;Room=$Room;Root=$RoomRoot;ReportedDone=$reportedDone}
    }
}
function Format-BoardTask($Task){
    $device=if($Task.Remote){'원격'}elseif($Task.Device.Name){$Task.Device.Name}else{Resolve-BoardDevice $Task.Device $config.MachineLabels $machines}
    $identity=if($Task.Kind -or $Task.Sublead){Format-BoardTaskIdentity $Task.Kind $device -Lead:([bool]$Task.Sublead) -WorkerRun:([bool]$Task.WorkerRun -or (!$Task.Delegated -and $Task.Kind -eq 'codex'))}else{$Task.Owner}
    $color=if($Task.ReportedDone){"$esc[33m"}else{$stateColors[$Task.State]}
    $state=$Task.State
    $elapsed='—'
    if($Task.State -eq 'working'){
        $elapsed=Format-BoardElapsed $Task.Minutes
        if($Task.ReportedDone){$state=if($w -ge 95){'보고됨 · 확인 필요'}else{'확인?'}}
        else{
            $activityRoot=if($Task.Root){$Task.Root}else{$logRoot}
            $stale=if($Task.Remote){[bool]$Task.Stale}else{Test-BoardStale $activityRoot $Task.Card $now}
            if($stale){$state+=' · 멈춤?'}
        }
    }elseif($Task.WorkerRun -and $Task.State -in 'done','failed','ended'){
        $estimate=if($Task.MinutesEstimated){'~'}else{''}
        $elapsed="$estimate$(Format-BoardElapsed $Task.Minutes)"
        if($Task.State -eq 'failed' -and $Task.Reason -and $Task.Reason -ne '실패'){$state+=" · $(Clean-BoardText $Task.Reason)"}
        if($Task.State -eq 'ended'){$state+=" · $(if($Task.Reason -eq '결과'){'결과'}else{'미확인'})"}
    }elseif($Task.State -eq 'blocked' -and $Task.SourceState -ne '실패'){$state+=' · 입력 필요'}
    $title=if($Task.Room){"[$($Task.Room)] $($Task.Title)"}else{$Task.Title}
    Format-BoardTaskLine "$color$state$reset" $identity $Task $title $elapsed $w
}

$lastSessions=@()
$lastAgents=@()
$herdrMisses=0
$slowCache=$null
$roomLeadsCache=$null
$startedWorking=@{}
$machines=$null
while($true){
    $size=$Host.UI.RawUI.WindowSize
    $cols=if($Width){$Width}else{$size.Width}
    $rows=if($Height){$Height}else{$size.Height}
    if($cols -le 0){ $cols=100 }
    $w=[Math]::Max(1,$cols-1)
    $now=[DateTimeOffset]::Now
    $workingThisFrame=@{}

    if($Demo){ $data=Get-BoardDemo $now }
    else{
        $agents=@()
        $herdrOk=$false
        try{ $agents=@((Get-BoardHerdrList 'agent').agents | Where-Object pane_id); $herdrOk=$true; $herdrMisses=0 }
        catch{ $herdrMisses++ }
        $sessions=@()
        if(!$herdrOk -and $lastSessions.Count -and $herdrMisses -lt 3){
            $agents=$lastAgents
            $sessions=$lastSessions
        }elseif($agents.Count){
            $lastAgents=$agents
            if($hasConfiguredAgents){
                $sessions=@(foreach($entry in $config.Agents){
                    $live=$agents | Where-Object pane_id -eq $entry.Pane | Select-Object -First 1
                    if(!$live -or $entry.Key -notin 'claude','codex','agy','edu'){ continue }
                    $kind=if($entry.Key -eq 'edu'){'codex'}else{$entry.Key}
                    [pscustomobject]@{Id=$entry.Pane;ProfileId=$entry.Key;Kind=$kind;Name=$entry.Name;Role=$entry.Role;Pane=$entry.Pane;Conversation=$live.agent_session.value}
                })
            }else{
                $registry=$null
                try{
                    $panes=@((Get-BoardHerdrList 'pane').panes)
                    $registry=Read-WorkRegistry $context
                    $plan=Get-WorkSessionPlan $context $agents $panes
                    $activeRows=@($plan.Sessions | Where-Object Active)
                    $retiredPanes=@($plan.Sessions | Where-Object { !$_.Active -and $_.Pane } | ForEach-Object Pane)
                    $usedPanes=@{}
                    foreach($p in $retiredPanes){ $usedPanes[$p]=$true }
                    $matchedRows=@($activeRows | Where-Object { $_.Pane -and $_.Pane -in $agents.pane_id })
                    foreach($m in $matchedRows){ $usedPanes[$m.Pane]=$true }
                    $unmatchedRows=@($activeRows | Where-Object { !$_.Pane -or $_.Pane -notin $agents.pane_id })
                    $rescued=@{}
                    foreach($u in $unmatchedRows){
                        $pool=@($agents | Where-Object { $_.agent -eq $u.Kind -and !$usedPanes[$_.pane_id] })
                        $picked=$pool | Where-Object { $_.name -and $_.name -in @($u.Id,$u.ProfileId) } | Select-Object -First 1
                        if(!$picked -and $pool.Count -eq 1 -and @($unmatchedRows | Where-Object Kind -eq $u.Kind).Count -eq 1){ $picked=$pool[0] }
                        if($picked){
                            $usedPanes[$picked.pane_id]=$true
                            $rescued[$u.Id]=$picked
                        }
                    }
                    $sessions=@(foreach($row in $activeRows){
                        if($row.Pane -and $row.Pane -in $agents.pane_id){ $row }
                        elseif($rescued.ContainsKey($row.Id)){
                            $pick=$rescued[$row.Id]
                            [pscustomobject]@{Id=$row.Id;ProfileId=$row.ProfileId;Kind=$row.Kind;Name=$row.Name;Role=$row.Role;Pane=$pick.pane_id;TerminalId=$pick.terminal_id;Conversation=$pick.agent_session.value}
                        }else{
                            [pscustomobject]@{Id=$row.Id;ProfileId=$row.ProfileId;Kind=$row.Kind;Name=$row.Name;Role=$row.Role;Pane=$null;TerminalId=$row.TerminalId;Conversation=$row.Conversation;Offline=$true}
                        }
                    })
                    $lastSessions=$sessions
                    $moved=@($matchedRows | Where-Object {
                        $id=$_.Id
                        $pane=$_.Pane
                        $registry.Sessions | Where-Object { $_.Active -and $_.Id -eq $id -and $_.Pane -ne $pane }
                    })
                    if($moved.Count){ Save-WorkSessionPlan $context $plan }
                }catch{
                    Write-Verbose "Session refresh: $_"
                    $sessions=@($lastSessions | Where-Object {
                        $previous=$_
                        $agents | Where-Object { $_.pane_id -eq $previous.Pane -and $_.terminal_id -eq $previous.TerminalId }
                    })
                    if(!$sessions.Count){
                        $sessions=@(foreach($live in $agents){
                            $saved=if($registry){ $registry.Sessions | Where-Object { $_.Active -and ($_.Pane -eq $live.pane_id -or ($_.Kind -eq $live.agent -and $_.Id -eq $live.name)) } | Select-Object -First 1 }
                            $role=if($saved -and $saved.Role){$saved.Role}else{'실행 중'}
                            $id=if($saved){$saved.Id}elseif($live.name){$live.name}else{$live.pane_id}
                            [pscustomobject]@{Id=$id;ProfileId=$saved.ProfileId;Kind=$live.agent;Name=$saved.Name;Role=$role;Pane=$live.pane_id;TerminalId=$live.terminal_id;Conversation=$live.agent_session.value}
                        })
                    }
                }
            }
        }
        # Agent states are cheap (herdr socket) and refresh every frame; background workers, quota and catalog scans are slow, so reuse them for $SlowRefresh seconds.
        if(!$slowCache -or [DateTime]::UtcNow -ge $slowCache.At.AddSeconds($SlowRefresh) -or (@($sessions.Id) -join ',') -ne $slowCache.Ids){
            $cachedMachines=$machines
            try{ if($context){ $cachedMachines=(Read-WorkJson (Get-WorkCatalogPath $context)).machines } }
            catch{ Write-Verbose "Machine catalog refresh: $_" }
            $slowCache=[pscustomobject]@{
                At=[DateTime]::UtcNow; Ids=(@($sessions.Id) -join ',')
                Workers=(Get-BoardWorkers $logRoot $config.ClaudeSessionsPath $workerScope)
                Usage=@(Get-BoardUsage $config @($sessions | Where-Object { !$_.Offline }))
                Machines=$cachedMachines
            }
        }
        $machines=$slowCache.Machines
        $data=[pscustomobject]@{
            Sessions=$sessions; Agents=$agents
            Workers=$slowCache.Workers
            Backlog=(Read-BoardUsageText (Join-Path $logRoot 'backlog.md'))
            Done=(Read-BoardUsageText (Join-Path $logRoot 'backlog-done.md'))
            Usage=$slowCache.Usage
        }
    }

    # Remote polling is independent from the slow local snapshot. Merge a new object;
    # never append into the cached worker object on every frame.
    $remoteSnapshot=$null
    if(!$Demo){
        $remoteSnapshot=Get-BoardRemoteWorkers $workerScope
        if($remoteSnapshot.Enabled -and $remoteSnapshot.Available -and !$remoteSnapshot.Stale){
            $localWorkers=$data.Workers
            $data.Workers=[pscustomobject]@{
                Active=@($remoteSnapshot.Active | Where-Object {$_})+@($localWorkers.Active | Where-Object {$_})
                Finished=@($localWorkers.Finished | Where-Object {$_})+@($remoteSnapshot.Finished | Where-Object {$_})
                Pending=$localWorkers.Pending;Jobs=$localWorkers.Jobs;LocalOwners=$localWorkers.LocalOwners;Available=$localWorkers.Available
            }
        }
    }
    $header="현황판  $($now.ToString('HH:mm'))"
    $gap=$w-(Get-BoardTextWidth $header)-$Version.Length
    $versionLabel=if($gap -gt 0){(' '*$gap)+"$muted$Version$reset"}
    $lines=[Collections.Generic.List[string]]::new()
    $lines.Add("$esc[1;97;48;2;233;84;32m$header$reset$versionLabel")
    $lines.Add('')
    $lines.Add("${bold}에이전트$reset")
    $agentStart=$lines.Count
    $accounts=@{}
    $backgroundCounts=@{}
    foreach($worker in $data.Workers.Active){ $backgroundCounts[$worker.Agent]++ }
    $shownPlatforms=@{}
    foreach($session in $data.Sessions){
        $live=if(!$session.Offline){ $data.Agents | Where-Object pane_id -eq $session.Pane | Select-Object -First 1 }
        if($session.Offline -or !$live){
            # A configured but never-started slot is not an agent window.
            if(!$session.Conversation){continue}
            $activity="$esc[31m꺼짐$reset"
            $name=if($session.Name){ $session.Name }else{ $agentNames[$session.Kind] }
            $lines.Add((Format-BoardRow $name $session.Kind $session.Role '' $activity))
            $lines.Add("   $muted—$reset")
            continue
        }
        $state=if($live.agent_status -in 'working','blocked','done'){$live.agent_status}else{'idle'}
        $activity="$($stateColors[$state])$state$reset"
        $backgroundCount=$backgroundCounts[$session.Kind]
        if($backgroundCount -and !$shownPlatforms[$session.Kind]){
            $activity="$($stateColors.working)working$reset · bg $backgroundCount"
        }elseif($state -eq 'working'){
            $activity+=" · $(Format-BoardElapsed (Get-BoardWorkingMinutes "agent:$($session.Pane)"))"
        }
        if($state -eq "blocked"){ $activity="$esc[31m입력 필요$reset" }
        $shownPlatforms[$session.Kind]=$true
        $name=if($session.Name){ $session.Name }else{ $agentNames[$session.Kind] }
        $lines.Add((Format-BoardRow $name $session.Kind $session.Role '' $activity))
        $usage=$data.Usage | Where-Object Id -eq $session.Id | Select-Object -First 1
        $account=$usage.Account
        if(!$account -and $session.Kind -eq 'codex'){ $account='codex-default' }
        $detail=Format-BoardModel $usage.Model $usage.Effort $session.Kind
        if(!$account -or !$accounts[$account]){
            if($account){ $accounts[$account]=$true }
            $five=Format-BoardQuota $usage.FiveLeft $usage.FiveReset $now
            $week=Format-BoardQuota $usage.WeekLeft $usage.WeekReset $now -Weekly
            $detail+=" · 5h $five · wk $week"
        }
        $lines.Add("   $detail")
    }
    # Global Edu credit history is not evidence of a session in this room.
    $eduWorkers=@($data.Workers.Active | Where-Object Account -eq 'edu').Count
    $eduSessionLive=@($data.Sessions | Where-Object { !$_.Offline -and $_.Pane -in $data.Agents.pane_id -and ($_.ProfileId -eq 'edu' -or $_.Id -match '^edu(?:-|$)' -or $_.Role -match '^(교육|Edu)$') }).Count
    if(!$Demo -and $config.CodexEduSessionsPath -and $eduWorkers -gt 0 -and !$eduSessionLive){
        $edu=Get-BoardCodexEduCredits $config.CodexEduSessionsPath
        if($edu){
            $credit=if($edu.Unlimited){'무제한'}elseif($null -ne $edu.Balance){"잔액 $([Math]::Floor($edu.Balance))"}elseif($edu.HasCredits){'있음'}else{"$esc[31m소진$reset"}
            $seen=if($edu.CapturedAt){" · $($edu.CapturedAt.ToLocalTime().ToString('MM-dd HH:mm')) 기준"}else{''}
            $eduActivity="$($stateColors.working)working$reset · bg $eduWorkers"
            $lines.Add((Format-BoardRow 'Codex' 'codex' 'Edu 계정' '' $eduActivity))
            $lines.Add("   $(Format-BoardModel $edu.Model $edu.Effort) · 크레딧 $credit$muted$seen$reset")
        }
    }
    $agentRows=$lines.Count-$agentStart
    if($directionPath){
        $orderLines=@((Read-BoardUsageText $directionPath) -split '\r?\n' | ForEach-Object { Clean-BoardText $_ } | Where-Object { $_ -match '^순서\s*:' })
        if($orderLines.Count){
            $lines.Add('')
            $lines.Add("${bold}순서$reset")
            $orderText=($orderLines[0] -replace '^순서\s*:\s*','').Trim()
            if(!$orderText){ $orderText=$orderLines[0] }
            if((Get-BoardTextWidth "  $orderText") -le $w){
                $lines.Add("  $orderText")
            }else{
                $parts=@($orderText -split '\s*→\s*')
                $cur='  '+$parts[0]
                $wrapped=[Collections.Generic.List[string]]::new()
                for($pi=1;$pi -lt $parts.Count;$pi++){
                    $cand="$cur → $($parts[$pi])"
                    if((Get-BoardTextWidth $cand) -le $w){ $cur=$cand }
                    else{ $wrapped.Add($cur); $cur="  → $($parts[$pi])" }
                }
                $wrapped.Add($cur)
                foreach($wl in ($wrapped | Select-Object -First 2)){ $lines.Add($wl) }
            }
        }
    }
    $roomLeads=@()
    if(!$Demo -and $config.ShareRooms -eq $true){
        $leadsTtl=[Math]::Min($SlowRefresh,15)
        if(!$roomLeadsCache -or [DateTime]::UtcNow -ge $roomLeadsCache.At.AddSeconds($leadsTtl)){
            $roomLeadsCache=[pscustomobject]@{At=[DateTime]::UtcNow;Rows=@(Get-BoardRoomLeads)}
        }
        $roomLeads=@($roomLeadsCache.Rows | Where-Object { $_ -and $_.State -eq 'working' })
    }
    $currentRoomKey=if($workerScope){$workerScope.Session}else{'work-herdr'}
    $liveTasks=@(
        foreach($worker in @($data.Workers.Active | Where-Object { $_ })){
            if(!$Demo -and !$worker.Remote -and !$worker.Pid){ continue }
            $kind=if($worker.Agent -in 'claude','codex','agy'){$worker.Agent}else{'codex'}
            [pscustomobject]@{Kind=$kind;Owner=$(if($worker.Account -eq 'edu'){'Edu'}else{$agentNames[$kind]});State='working';Title=$worker.Title;Minutes=$worker.Minutes;Model=$worker.Model;Effort=$worker.Effort;Device=$worker.Device;Card=$worker.Card;Root=$worker.Root;Remote=$worker.Remote;Stale=$worker.Stale;Pid=$worker.Pid;WorkerRun=$true;Order=0}
        }
    )+$roomLeads

    $workerFinished=@($data.Workers.Finished | Where-Object { $_ })
    $activeCardSet=@{}
    foreach($lt in $liveTasks){ if($lt.Card){ $activeCardSet[$lt.Card]=$true } }
    $latestByCard=@{}
    foreach($wf in $workerFinished){
        if(!$wf.Card){ continue }
        if(!$latestByCard.ContainsKey($wf.Card) -or ($wf.CompletedAt -and (!$latestByCard[$wf.Card].CompletedAt -or $wf.CompletedAt -gt $latestByCard[$wf.Card].CompletedAt))){
            $latestByCard[$wf.Card]=$wf
        }
    }

    # Collect ONLY new blocked items requiring human judgment; hide stale/superseded ones.
    $blockedCutoff=$now.AddMinutes(-30)
    $newBlocked=[Collections.Generic.List[object]]::new()
    $seenBlocked=@{}
    foreach($session in $data.Sessions){
        if($session.Offline){ continue }
        $live=$data.Agents | Where-Object pane_id -eq $session.Pane | Select-Object -First 1
        if($live -and $live.agent_status -eq 'blocked'){
            $aKey="agent:$($session.Pane)"
            if(!$seenBlocked.ContainsKey($aKey)){
                $seenBlocked[$aKey]=$true
                $aName=if($session.Name){$session.Name}else{$agentNames[$session.Kind]}
                $newBlocked.Add([pscustomobject]@{AlertKey=$aKey;Kind=$session.Kind;CardLabel="$aName ($($session.Role))";Reason='입력 필요'})
            }
        }
    }
    foreach($wf in $workerFinished){
        if($wf.State -ne 'blocked'){ continue }
        if(!$wf.CompletedAt -or $wf.CompletedAt -lt $blockedCutoff){ continue }
        if($wf.Card -and $activeCardSet.ContainsKey($wf.Card)){ continue }
        if($wf.Card -and $latestByCard.ContainsKey($wf.Card) -and $latestByCard[$wf.Card].State -ne 'blocked'){ continue }
        $wKey="worker:$($wf.Card):$($wf.CompletedAt.ToString('o'))"
        if(!$seenBlocked.ContainsKey($wKey)){
            $seenBlocked[$wKey]=$true
            $cLabel=if($wf.Card){"$($wf.Card) · $($wf.Title)"}else{$wf.Title}
            $newBlocked.Add([pscustomobject]@{AlertKey=$wKey;Kind=$wf.Agent;CardLabel=$cLabel;Reason=$(if($wf.Detail){$wf.Detail}else{'입력 필요'})})
        }
    }
    if(!$Demo -and $data.Backlog -and $logRoot){
        $backlogItem=Get-Item -LiteralPath (Join-Path $logRoot 'backlog.md') -ErrorAction SilentlyContinue
        $backlogFresh=($backlogItem -and [DateTimeOffset]$backlogItem.LastWriteTimeUtc -ge $blockedCutoff)
        foreach($bRow in @(Get-BoardTaskRows $data.Backlog $data.Workers $data.Sessions $data.Usage -RoomKey $currentRoomKey | Where-Object { $_.State -eq 'blocked' })){
            $cardFresh=$false
            if($bRow.Card){
                $cf=Get-Item -LiteralPath (Join-Path $logRoot "card-$($bRow.Card).md") -ErrorAction SilentlyContinue
                if($cf -and [DateTimeOffset]$cf.LastWriteTimeUtc -ge $blockedCutoff){ $cardFresh=$true }
            }
            if(!$backlogFresh -and !$cardFresh){ continue }
            if($bRow.Card -and $activeCardSet.ContainsKey($bRow.Card)){ continue }
            if($bRow.Card -and $latestByCard.ContainsKey($bRow.Card) -and $latestByCard[$bRow.Card].State -eq 'done'){ continue }
            $bKey="backlog:$($bRow.Card):$($bRow.Title)"
            if(!$seenBlocked.ContainsKey($bKey)){
                $seenBlocked[$bKey]=$true
                $newBlocked.Add([pscustomobject]@{AlertKey=$bKey;Kind=$bRow.Kind;CardLabel=$(if($bRow.Card){"$($bRow.Card) · $($bRow.Title)"}else{$bRow.Title});Reason='판단 필요'})
            }
        }
    }
    if(!$Demo -and !$Once -and $newBlocked.Count -and $config.HerdrCommand){
        $null=Send-BoardBlockedAlerts $logRoot $newBlocked $config.HerdrCommand $herdrArgs $now
    }

    $workerDoneRows=@(foreach($worker in $workerFinished){
        $kind=if($worker.Agent -in 'claude','codex','agy'){$worker.Agent}else{'codex'}
        [pscustomobject]@{Kind=$kind;Owner=$agentNames[$kind];State=$worker.State;Title=$worker.Title;Card=$worker.Card;Root=$worker.Root;Device=$worker.Device;Remote=$worker.Remote;Minutes=$worker.Minutes;MinutesEstimated=$worker.MinutesEstimated;CompletedAt=$worker.CompletedAt;Model=$worker.Model;Effort=$worker.Effort;Reason=$worker.Reason;WorkerRun=$true;Order=0}
    })
    $backlogDoneRows=@(Get-BoardTaskRows $data.Done $data.Workers $data.Sessions -Completed -RoomKey $currentRoomKey)
    $allDone=@($workerDoneRows+$backlogDoneRows | Where-Object { $_ -and $_.CompletedAt } | Sort-Object CompletedAt,Order -Descending)
    $recentDone=@($allDone | Select-Object -First 5)

    $lines.Add('')
    $workerFailNote=if(!$Demo -and !$data.Workers.Available){ "$muted · 일꾼 조회 실패$reset" }else{''}
    $remoteNote=if($remoteSnapshot.Enabled){
        if($remoteSnapshot.Available -and !$remoteSnapshot.Stale){
            $rr=@($remoteSnapshot.Active|Where-Object{$_}).Count
            if($rr -gt 0){"$muted · 원격 $rr 실행$reset"}else{''}
        }elseif($remoteSnapshot.Pending -and !$remoteSnapshot.Error){"$muted · 원격 조회 중$reset"}
        else{"$muted · 원격 조회 지연/실패$reset"}
    }else{''}
    $blockedBadge=if($newBlocked.Count){" $esc[1;31m· blocked $($newBlocked.Count)$reset"}else{''}
    $taskHeader="$($bold)작업 $($liveTasks.Count)$reset$blockedBadge$workerFailNote$remoteNote"
    $lines.Add($taskHeader)
    $taskStart=$lines.Count
    foreach($task in $liveTasks){ $lines.Add((Format-BoardTask $task)) }
    foreach($blk in $newBlocked){ $lines.Add((Format-BoardBlockedLine $blk.CardLabel $blk.Reason $w)) }
    if(!$liveTasks.Count -and !$newBlocked.Count){ $lines.Add("  ${muted}실행 중인 일꾼 없음$reset") }

    $lines.Add('')
    $footer="$($bold)끝낸 일 $($recentDone.Count)$reset"
    $lines.Add($footer)
    foreach($task in $recentDone){
        $device=if($task.Remote){'원격'}elseif($task.Device.Name){$task.Device.Name}else{Resolve-BoardDevice $task.Device $config.MachineLabels $machines}
        $identity=if($task.Kind){Format-BoardTaskIdentity $task.Kind $device -WorkerRun:([bool]$task.WorkerRun -or $task.Kind -eq 'codex')}else{$task.Owner}
        $lines.Add((Format-BoardDoneLine $identity $task.Title $task.CompletedAt $task.State $w))
    }
    $startedWorking=$workingThisFrame
    if((!$Once -or $Height) -and $rows -gt 0){
        $limit=[Math]::Max(1,$rows-1)
        # Preserve mandatory 1-blank-line section gaps by trimming excess done rows first.
        $doneToRemove=[Math]::Min([Math]::Max(0,$lines.Count-$limit),$recentDone.Count)
        if($doneToRemove){ $lines.RemoveRange($lines.Count-$doneToRemove,$doneToRemove) }
        if($lines.Count -gt $limit -and $agentRows){
            $remove=[Math]::Min($agentRows,2*[int][Math]::Ceiling(($lines.Count-$limit)/2))
            $lines.RemoveRange($agentStart-1+$agentRows-$remove,$remove)
        }
        if($lines.Count -gt $limit){
            for($i=$lines.Count-1; $i -ge 0 -and $lines.Count -gt $limit; $i--){
                if(!$lines[$i]){ $lines.RemoveAt($i) }
            }
        }
        if(!$Demo -and $lines.Count -gt $limit){
            $headIndex=$lines.IndexOf($taskHeader); $footIndex=$lines.IndexOf($footer)
            $taskRows=[Math]::Max(0,$footIndex-$headIndex-1)
            $remove=[Math]::Min($taskRows,$lines.Count-$limit+1)
            if($remove -gt 0 -and $headIndex -ge 0 -and $footIndex -gt $headIndex){
                $insertAt=$footIndex-$remove
                $lines.RemoveRange($insertAt,$remove)
                $hidden=$liveTasks.Count-($taskRows-$remove)
                if($lines.Count -lt $limit -and $hidden -gt 0){ $lines.Insert($insertAt,"$muted… 외 ${hidden}개 작업 (창 확대)$reset") }
            }
            if($lines.Count -gt $limit){
                $lines.Clear()
                if($limit -gt 1){$lines.Add("$esc[1;97;48;2;233;84;32m$header$reset$versionLabel")}
                $lines.Add($taskHeader)
                if($lines.Count -lt $limit){$lines.Add("$muted… 외 $($liveTasks.Count)개 작업 (창 확대)$reset")}
            }
        }
    }

    $frame=@($lines | ForEach-Object { Fit-BoardLine $_ $w })
    if($Once){ [Console]::Write(($frame -join [Environment]::NewLine)); break }
    Write-BoardFrame $frame
    $refreshAt=[DateTime]::UtcNow.AddSeconds($Refresh)
    do{
        Start-Sleep -Milliseconds 100
        $current=$Host.UI.RawUI.WindowSize
    }while([DateTime]::UtcNow -lt $refreshAt -and $current.Width -eq $size.Width -and $current.Height -eq $size.Height)
}
