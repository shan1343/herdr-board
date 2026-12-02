$ErrorActionPreference='Stop'
$root=$PSScriptRoot
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('board-matrix-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)
$encoding=[Text.UTF8Encoding]::new($false)
$originalOut=[Console]::Out
$originalEncoding=[Console]::OutputEncoding
$originalSocket=$env:HERDR_SOCKET_PATH
$originalCodexHome=$env:CODEX_HOME
$ansi='\x1b\[[0-9;]*m'
$strictEncoding=[Text.UTF8Encoding]::new($false,$true)
$configPath=Join-Path $fixture 'board.json'
$logs=Join-Path $fixture 'logs'
$checks=0
. (Join-Path $root 'board-render.ps1')

function Invoke-MatrixHerdr {
    if('agent' -in $args){
        @{result=@{agents=$global:H3MatrixAgents}} | ConvertTo-Json -Depth 6 -Compress
    } else { '{"result":{"panes":[]}}' }
    $global:LASTEXITCODE=0
}
function Get-CimInstance { $global:H3MatrixProcesses | Where-Object { $_ } }
function Write-Fixture([string]$Path,[string]$Text){ [IO.File]::WriteAllText($Path,$Text,$encoding) }
function Clear-FixtureLogs {
    if(![IO.Directory]::Exists($logs)){ return }
    foreach($file in [IO.Directory]::EnumerateFiles($logs)){ [IO.File]::Delete($file) }
    [IO.Directory]::Delete($logs)
}
function Read-Frame([string]$Script,[hashtable]$Arguments){
    $writer=[IO.StringWriter]::new()
    [Console]::SetOut($writer)
    try {
        & (Join-Path $root $Script) @Arguments
        ($writer.ToString() -replace $ansi,'') -split '\r?\n'
    } finally { [Console]::SetOut($originalOut); $writer.Dispose() }
}
function Assert-Frame($Lines,[int]$Width,[string]$Context){
    foreach($line in $Lines){
        [void]$strictEncoding.GetBytes($line)
        $cells=0
        for($index=0;$index -lt $line.Length;$index++){
            $point=[char]::ConvertToUtf32($line,$index)
            if($point -gt 0xffff){ $index++ }
            if($point -ge 0xac00 -and $point -le 0xd7a3 -or $point -ge 0x1f300){ $cells+=2 } else { $cells++ }
        }
        if($cells -gt ($Width-1) -or $line -match '[\x00-\x1f\x7f-\x9f\ufffd]'){ throw "$Context invalid row at $Width cells: $line" }
    }
}

try {
    foreach($width in 29,54,79,119){
        $header=Format-BoardTaskHeader $width
        $row=Format-BoardTaskLine 'working' '[Codex · 원격]' @{Model='gpt-6.2-sol';Effort='medium';WorkerRun=$true;Card='R1'} 'R1 한글 검토' '4m' $width
        $plain=$row -replace $ansi,''
        $positions={param($line) $line=$line -replace $ansi,''; @([regex]::Matches($line,'\|') | ForEach-Object {Get-BoardTextWidth $line.Substring(0,$_.Index)}) -join ','}
        if((& $positions $header) -ne (& $positions $row) -or (Get-BoardTextWidth $row) -gt $width -or ([regex]::Matches($plain,'R1')).Count -gt 1){throw "Task columns do not align at $width"}
        if($width -eq 119 -and ($plain -notmatch 'sol med.*한글 검토.*working.*4m' -or ([regex]::Matches($plain,'R1')).Count -ne 1)){throw 'Task columns lost semantics'}
    }
    $esc=[char]27
    $coloredSol=Format-BoardModelColored 'gpt-6.2-sol' 'high' 'codex'
    $coloredAstra=Format-BoardModelColored 'gpt-6.2-astra' 'xhigh' 'codex'
    $coloredAgy=Format-BoardModelColored 'Neon' 'high' 'agy'
    if($coloredSol -cne "$esc[36msol$esc[0m $esc[33mhigh$esc[0m" -or
       $coloredAstra -cne "$esc[35mastra$esc[0m $esc[31mxhigh$esc[0m" -or
       $coloredAgy -cne "$esc[32magy$esc[0m $esc[33mhigh$esc[0m"){
        throw 'H9e model/effort colors or short labels are incorrect.'
    }
    $emoji='한국 test '+('❤️'*10)
    if((Get-BoardTextWidth $emoji) -ne 30 -or (Fit-BoardLine $emoji 29) -notmatch '…'){
        throw 'Emoji presentation characters can wrap at a 30-column pane.'
    }
    if((Fit-BoardLine 'sample 👩‍💻 title' 10) -match '[👩💻]' -or (Get-BoardTextWidth '1️⃣') -ne 2){
        throw 'A clipped title separated an emoji sequence or underestimated a keycap.'
    }
    $env:HERDR_SOCKET_PATH=$null
    $env:CODEX_HOME=$fixture
    # H9e: direction.md displays ONLY '순서:' line between Agents and Tasks, with 1 blank line between sections.
    [void][IO.Directory]::CreateDirectory($logs)
    $global:H3MatrixProcesses=@()
    $global:H3MatrixAgents=@(@{pane_id='test:direction';agent='codex';agent_status='idle'})
    $directionConfig=@{BoardTitle='Test board';Session='space-fixture-direction';HerdrCommand='Invoke-MatrixHerdr';LogRoot='logs';SharedLogRoot='shared';Agents=@(@{Pane='test:direction';Key='codex';Name='Codex';Role='구현'})}
    Write-Fixture $configPath ($directionConfig | ConvertTo-Json -Depth 5)
    $directionPath=Join-Path $fixture 'direction.md'
    Write-Fixture $directionPath "목표: 숨길 목표`n순서: ① 지원서 → ② 쇼케이스 → ③ SO-101`n지금: 숨길 지금"
    $goalFrame=Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=80;Height=35}
    $goalText=$goalFrame -join "`n"
    if($goalText -notmatch '(?s)에이전트.*?\n\n순서\n\s*① 지원서 → ② 쇼케이스 → ③ SO-101\n\n작업 0' -or
       $goalText -match '숨길 목표|숨길 지금|목표:' -or $goalText -match '누가\s*\|\s*모델·강도'){
        throw "Room order section or H9e cleanup regressed: $goalText"
    }
    Write-Fixture $directionPath "목표: 목표만 있음`n지금: 지금만 있음"
    $noOrderOnly=Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=80;Height=35}
    if('순서' -in $noOrderOnly -or '목표' -in $noOrderOnly){ throw 'Non-order lines in direction.md must be hidden.' }
    Write-Fixture $directionPath "`r`n  `r`n"
    $emptyGoal=Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=80;Height=35}
    if('순서' -in $emptyGoal -or '목표' -in $emptyGoal){ throw 'Blank direction.md must not reserve an empty section.' }
    [IO.File]::Delete($directionPath)
    $noGoal=Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=80;Height=35}
    if('순서' -in $noGoal -or '목표' -in $noGoal){ throw 'Absent direction.md must not change other rooms.' }
    # Unconfigured Edu account history must not create a phantom room agent.
    $directionConfig.CodexEduSessionsPath=$fixture
    $originalAgents=@($directionConfig.Agents)
    $directionConfig.Agents+=@(@{Pane='test:absent-edu';Key='edu';Name='Edu';Role='교육'})
    $eduFixture=Join-Path $fixture 'rollout-edu-fixture.jsonl'
    Write-Fixture $eduFixture '{"timestamp":"2026-12-02T02:00:00Z","payload":{"rate_limits":{"credits":{"has_credits":true,"unlimited":false,"balance":10}}}}'
    Write-Fixture $configPath ($directionConfig | ConvertTo-Json -Depth 5)
    $noEdu=Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=100;Height=35}
    if(($noEdu -join "`n") -match 'Edu 계정|크레딧|│ 교육'){ throw 'Edu account history or absent configured pane must not create an agent in an unrelated room.' }
    $global:H3MatrixAgents+=@(@{pane_id='test:absent-edu';agent='codex';agent_status='idle'})
    $liveEdu=Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=100;Height=35}
    if(@($liveEdu -match '^ Edu +│ 교육 +│').Count -ne 1 -or ($liveEdu -join "`n") -match 'Edu 계정'){throw 'A live Edu pane should be kept once, without stale duplicate account row.'}
    $global:H3MatrixAgents=@($global:H3MatrixAgents | Where-Object {$_.pane_id -ne 'test:absent-edu'})
    $directionConfig.Agents=$originalAgents
    Write-Fixture $configPath ($directionConfig | ConvertTo-Json -Depth 5)
    [IO.File]::Delete($eduFixture)
    # Actual process/config/log reconciliation: one live worker, three terminal runs.
    Write-Fixture (Join-Path $logs 'card-A1-run.md') "# 카드 A1: 실제 준비 작업`n작업실: space-fixture-direction"
    Write-Fixture (Join-Path $logs 'exec-A1-run.log') 'legacy log SECRET_NOT_RENDERED'
    $global:H3MatrixProcesses=@(
        [pscustomobject]@{Name='pwsh.exe';ProcessId=150;ParentProcessId=0;CommandLine=('pwsh.exe -Command "'+(Join-Path $logs 'exec-A1-run.log')+'"');CreationDate=(Get-Date).AddMinutes(-5)},
        [pscustomobject]@{Name='codex.exe';ProcessId=151;ParentProcessId=150;CommandLine='codex.exe exec -m gpt-6.2-sol -c model_reasoning_effort=high -';CreationDate=(Get-Date).AddMinutes(-4)}
    )
    foreach($case in @(@('A2-run','완료 작업','done',0),@('A3-run','실패 작업','failed',7))){
        $id,$title,$state,$exitCode=$case
        $cardPath=Join-Path $logs "card-$id.md"
        Write-Fixture $cardPath "# 카드 $($id.Split('-')[0]): $title`n작업실: space-fixture-direction"
        Write-Fixture (Join-Path $logs "exec-$id.jsonl") '{"type":"thread.started"}'
        $stateRecord=@{schema=1;session='space-fixture-direction';card=$id;cardPath=$cardPath;wrapperPid=1000;startedAt=[DateTimeOffset]::Now.AddMinutes(-5).ToString('o');finishedAt=[DateTimeOffset]::Now.AddMinutes(-1).ToString('o');state=$state;exitCode=$exitCode;machine=[Environment]::MachineName}
        Write-Fixture (Join-Path $logs "exec-$id.state.json") ($stateRecord | ConvertTo-Json -Compress)
    }
    Write-Fixture (Join-Path $logs 'exec-A3-run.err') 'Not inside a trusted directory and --skip-git-repo-check was not specified.'
    Write-Fixture (Join-Path $logs 'card-A4-run.md') "# 카드 A4: 종료코드 미확인 작업`n작업실: space-fixture-direction"
    Write-Fixture (Join-Path $logs 'exec-A4-run.log') 'legacy completed log'
    $workerBoard=(Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=110;Height=35}) -join "`n"
    $workerBg=(Read-Frame 'bg-view.ps1' @{LogRoot=$logs;SharedLogRoot=(Join-Path $fixture 'shared');Session='space-fixture-direction';Once=$true;Width=100;Height=35}) -join "`n"
    foreach($view in $workerBoard,$workerBg){
        if($view -notmatch '작업 1' -or $view -notmatch '실제 준비 작업[^\r\n]*A1-run[^\r\n]*\|\s*working' -or
           $view -notmatch 'sol high' -or $view -notmatch '끝낸 일 3' -or
           $view -notmatch '완료 작업[^\r\n]*\|\s*\d{2}:\d{2}' -or $view -notmatch '\[실패\] 실패 작업[^\r\n]*\|\s*\d{2}:\d{2}' -or
           $view -notmatch '종료코드 미확인 작업[^\r\n]*\|\s*\d{2}:\d{2}' -or $view -match 'SECRET_NOT_RENDERED' -or
           $view -match '누가\s*\|\s*모델·강도'){
            throw "Worker UI did not reconcile live/terminal state or leaked text: $view"
        }
    }
    if(@(($workerBoard -split '\r?\n') -match '^ Codex +│ 구현 +│').Count -ne 1 -or $workerBoard -match 'Edu 계정'){
        throw 'Rendered current room agents disagree with the mock live session list.'
    }
    # H9e: Stale backlog working/blocked entries must be hidden; only fresh blocked shows 1 highlight line.
    $staleBacklogPath=Join-Path $logs 'backlog.md'
    Write-Fixture $staleBacklogPath "| 81 | 유령 작업 | O1 | working |`n| 91 | 과거 막힘 | O1-OLD | blocked |"
    [IO.File]::SetLastWriteTimeUtc($staleBacklogPath,[DateTime]::UtcNow.AddHours(-2))
    $staleBoard=(Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=110;Height=35}) -join "`n"
    if($staleBoard -match '유령 작업|과거 막힘' -or $staleBoard -notmatch '(?m)^작업 1\r?$'){
        throw "Stale backlog rows leaked into live board: $staleBoard"
    }
    Write-Fixture $staleBacklogPath "| 92 | 새 판단 필요 | O1-NEW | blocked |"
    $freshBlockedBoard=(Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=110;Height=35}) -join "`n"
    if($freshBlockedBoard -notmatch '\[blocked\][^\r\n]*새 판단 필요' -or $freshBlockedBoard -notmatch '작업 1 · blocked 1'){
        throw "Fresh blocked row missing from board: $freshBlockedBoard"
    }
    $cancelRecord=@{schema=1;session='space-fixture-direction';card='O1-NEW';state='cancelled';at=[DateTimeOffset]::Now.ToString('o')}
    Write-Fixture (Join-Path $logs 'task-O1-NEW.state.json') ($cancelRecord|ConvertTo-Json -Compress)
    $cancelledBoard=(Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=110;Height=35}) -join "`n"
    if($cancelledBoard -match '새 판단 필요'){
        throw "Cancelled blocked row still displayed: $cancelledBoard"
    }
    $platforms=@('claude','codex','codex','agy','claude','agy')
    foreach($count in 1..6){
        Clear-FixtureLogs
        $working=@(0,1,15)[($count-1)%3]
        if($count -gt 1){ [void][IO.Directory]::CreateDirectory($logs) }
        $configAgents=@(for($index=0;$index -lt $count;$index++){
            @{Pane="test:p$index";Key=$platforms[$index];Name=$platforms[$index];Role="역할 $index"}
        })
        $global:H3MatrixAgents=@(foreach($entry in $configAgents){ @{pane_id=$entry.Pane;agent=$entry.Key;agent_status='working'} })
        $config=@{BoardTitle='Test board';Session="fixture-$count";HerdrCommand='Invoke-MatrixHerdr';LogRoot='logs';SharedLogRoot='shared';Agents=$configAgents}
        Write-Fixture $configPath ($config | ConvertTo-Json -Depth 5)
        $global:H3MatrixProcesses=@(for($job=1;$job -le $working;$job++){
            $name="sample-$job"
            Write-Fixture (Join-Path $logs "card-$name.md") "# $name 한글 long🚀🚀🚀name`n기기: Remote Lab"
            if($count -eq 3){ Write-Fixture (Join-Path $logs "exec-$name.jsonl") "bad json`n{" }
            [pscustomobject]@{Name='codex.exe';ProcessId=$job;ParentProcessId=0;CommandLine="codex.exe exec card-$name.md";CreationDate=(Get-Date).AddMinutes(-3)}
        })
        if($count -in 2,5){
            Write-Fixture (Join-Path $logs 'backlog.md') ''
            Write-Fixture (Join-Path $logs 'exec-empty.jsonl') ''
        } elseif($count -in 3,6){
            Write-Fixture (Join-Path $logs 'backlog.md') "| 88 | broken |`n| 99 | Finish sample backlog 점검 🚀 | Claude | queued |`nrandom text"
        }
        foreach($width in 30,55,80,120){
            foreach($height in 10,20,40){
                $board=Read-Frame 'board.ps1' @{ConfigPath=$configPath;Once=$true;Width=$width;Height=$height}
                $background=Read-Frame 'bg-view.ps1' @{LogRoot=$logs;SharedLogRoot=(Join-Path $fixture 'shared');Session=$config.Session;Once=$true;Width=$width;Height=$height}
                Assert-Frame $board $width 'Board'
                Assert-Frame $background $width 'Background'
                $boardWorkers=@($board -match '^.*\|\s*working[^|]*\|').Count
                $bgWorkers=@($background -match '^.*\|\s*working[^|]*\|').Count
                if($boardWorkers -gt $working -or $bgWorkers -gt $working){throw 'Duplicate working rows.'}
                if($boardWorkers -lt $working -and ($board -join "`n") -notmatch '외 \d+개 작업'){throw "Board silently hid workers at $width x $height."}
                if($bgWorkers -lt $working -and ($background -join "`n") -notmatch '외 \d+개 실행'){throw "Background silently hid workers at $width x $height."}
                if($working -and ($board.Count -gt ($height-1) -or $background.Count -gt ($height-1))){throw "Worker count/header can scroll out of short pane at $width x $height."}
                if($width -eq 120 -and $height -eq 40){
                    if(@($board -match '│ 역할').Count -ne $count){ throw 'Profile agents lost or merged.' }
                    if($working -and ($board -join "`n") -notmatch '\[Codex · Remote Lab\].*한글 long🚀'){ throw 'Device or mixed-language sample missing.' }
                }
                $checks+=2
            }
        }
    }
    "Board matrix: $checks frames passed ($($PSVersionTable.PSVersion))"
} finally {
    Remove-Variable H3MatrixAgents,H3MatrixProcesses -Scope Global -ErrorAction SilentlyContinue
    $env:CODEX_HOME=$originalCodexHome
    $env:HERDR_SOCKET_PATH=$originalSocket
    [Console]::OutputEncoding=$originalEncoding
    [Console]::SetOut($originalOut)
    Clear-FixtureLogs
    [IO.File]::Delete($configPath)
    [IO.File]::Delete((Join-Path $fixture 'direction.md'))
    [IO.File]::Delete((Join-Path $fixture 'rollout-edu-fixture.jsonl'))
    [IO.Directory]::Delete($fixture)
}
