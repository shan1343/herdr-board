$ErrorActionPreference='Stop'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('board-scope-'+[guid]::NewGuid().ToString('N'))
$utf8=[Text.UTF8Encoding]::new($false)
$consoleOut=[Console]::Out
$consoleEncoding=[Console]::OutputEncoding
$envSession=$env:HERDR_SESSION
$envSocket=$env:HERDR_SOCKET_PATH
$envCodex=$env:CODEX_HOME
$checks=0

function Write-Fixture([string]$Name,[string]$Value) {
    $path=Join-Path $fixture $Name
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path,$Value,$utf8)
}
function Add-Job([string]$Root,[string]$Card,[string]$Title,[string]$Room,[string]$Cwd,[string]$Summary) {
    $lines=@()
    if ($Cwd) { $lines+=(@{type='worker.started';cwd=$Cwd} | ConvertTo-Json -Compress) }
    if ($Summary) {
        $lines+=(@{type='item.completed';item=@{type='agent_message';text=$Summary}} | ConvertTo-Json -Compress)
        $lines+='{"type":"turn.completed"}'
    } else { $lines+='{"type":"turn.started"}' }
    $text=if ($Room) { "# $Title"+[Environment]::NewLine+"작업실: $Room" } else { "# $Title" }
    Write-Fixture "$Root/card-$Card.md" $text
    Write-Fixture "$Root/exec-$Card.jsonl" ($lines -join [Environment]::NewLine)
}
function New-FixtureWorker([int]$Id,[string]$Command) {
    [pscustomobject]@{Name='codex.exe';ProcessId=$Id;ParentProcessId=0;CreationDate=(Get-Date).AddMinutes(-2);CommandLine=$Command}
}
function Get-CimInstance { if($global:BoardScopeFixtureUnavailable){throw 'Fixture process snapshot unavailable'}; $global:BoardScopeFixtureWorkers }
function Invoke-FixtureHerdr { '{"result":{"agents":[],"panes":[]}}'; $global:LASTEXITCODE=0 }
function Read-FixtureFrame([string]$Name,[hashtable]$Arguments) {
    $output=[IO.StringWriter]::new()
    [Console]::SetOut($output)
    try {
        & (Join-Path $fixture $Name) @Arguments -Once -Width 120 -Height 40
        $output.ToString() -replace '\x1b\[[0-9;]*m',''
    } finally { [Console]::SetOut($consoleOut); $output.Dispose() }
}
function Assert-Frame([string]$Frame,[string[]]$Required,[string[]]$Forbidden,[string]$Label) {
    foreach ($marker in $Required) {
        if (!$Frame.Contains($marker)) { throw "$Label is missing $marker" }
        $script:checks++
    }
    foreach ($marker in $Forbidden) {
        if ($Frame.Contains($marker)) { throw "$Label leaked $marker" }
        $script:checks++
    }
}

[void][IO.Directory]::CreateDirectory($fixture)
try {
    Copy-Item -LiteralPath @('board.ps1','bg-view.ps1','board-usage.ps1','board-workers.ps1','board-scope.ps1','board-render.ps1','board-demo.ps1','board-remote.ps1' |
        ForEach-Object { Join-Path $PSScriptRoot $_ }) -Destination $fixture
    $env:HERDR_SOCKET_PATH=$null
    $env:CODEX_HOME=$fixture
    $alphaPath=Join-Path $fixture 'project alpha'
    $betaPath=Join-Path $fixture 'project beta'
    foreach ($room in @(@{Name='alpha';ProjectPath=$alphaPath;CatalogProject='Project Alpha'},@{Name='beta';ProjectPath=$betaPath;CatalogProject='Project Beta'})) {
        Write-Fixture "spaces/$($room.Name)/effective-space.json" ($room | ConvertTo-Json)
    }
    Add-Job 'logs' 'tag' 'AlphaTaggedRunning' 'Project Alpha' $betaPath
    Add-Job 'logs' 'cwd' 'BetaCwdRunning' '' $betaPath
    Add-Job 'logs' 'legacy' 'WorkLegacyRunning'
    Add-Job 'logs' 'alpha-done' 'AlphaDoneTitle' 'alpha' '' 'AlphaDoneSummary'
    Add-Job 'logs' 'beta-done' 'BetaDoneTitle' '' $betaPath 'BetaDoneSummary'
    Add-Job 'logs' 'work-done' 'WorkDoneTitle' '' '' 'WorkDoneSummary'
    $thread='2fc1b691-2bc0-41d7-a016-6082f05462f3'
    $nativeLog=@(
        @{type='thread.started';thread_id=$thread} | ConvertTo-Json -Compress
        '{"type":"item.completed","item":{"type":"agent_message","text":"BetaNativeSummary"}}'
        '{"type":"turn.completed"}'
    ) -join [Environment]::NewLine
    Write-Fixture 'logs/exec-native.jsonl' $nativeLog
    Write-Fixture "sessions/2026/01/01/rollout-2026-01-01T02-03-04-$thread.jsonl" (@{type='session_meta';payload=@{cwd=$betaPath;base_instructions=('x'*40000)}} | ConvertTo-Json -Depth 3 -Compress)
    [IO.File]::SetLastWriteTimeUtc((Join-Path $fixture 'logs/exec-native.jsonl'),[DateTime]::UtcNow.AddMinutes(1))
    Add-Job 'spaces/alpha/logs' 'collision' 'AlphaCollisionRunning'
    Add-Job 'spaces/beta/logs' 'collision' 'BetaCollisionRunning'
    Add-Job 'logs' 'overlap' 'WorkSimilarPrefix' '' ($betaPath+'-extra')
    Write-Fixture 'logs/backlog.md' '| 1 | ForeignBacklogMarker (card-tag.md) | Codex | working |'
    Write-Fixture 'spaces/alpha/logs/card-local-no-log.md' '# AlphaLocalCardOnly'
    Write-Fixture 'spaces/beta/logs/card-local-no-log.md' '# BetaLocalCardOnly'

    $global:BoardScopeFixtureWorkers=@(
        (New-FixtureWorker 1 "codex.exe exec -C ""$betaPath"" card-tag.md"),
        (New-FixtureWorker 2 "codex.exe exec -c model_reasoning_effort=low --cd ""$betaPath"" card-cwd.md"),
        (New-FixtureWorker 3 "codex.exe exec ""A quoted prompt says --cd '$betaPath'"" card-legacy.md"),
        (New-FixtureWorker 4 "codex.exe exec -C ""$alphaPath"" card-collision.md"),
        (New-FixtureWorker 5 "codex.exe exec -C ""$betaPath"" card-collision.md"),
        (New-FixtureWorker 6 ('codex.exe exec "'+(Join-Path $fixture 'spaces/alpha/logs/card-local-no-log.md').Replace('\','/')+'"')),
        (New-FixtureWorker 7 ('codex.exe exec "'+(Join-Path $fixture 'spaces/beta/logs/card-local-no-log.md').Replace('/','\')+'"')),
        (New-FixtureWorker 8 "codex.exe exec --cd ""$($betaPath)-extra"" card-overlap.md"),
        (New-FixtureWorker 9 'codex.exe exec card-collision.md')
    )

    $frames=@{}
    foreach ($session in 'space-alpha','space-beta','work-herdr') {
        $env:HERDR_SESSION=$session
        Write-Fixture 'settings.json' (@{BoardTitle='Fixture';Agents=@();HerdrCommand='Invoke-FixtureHerdr'} | ConvertTo-Json)
        $board=Read-FixtureFrame 'board.ps1' @{ConfigPath=(Join-Path $fixture 'settings.json')}
        $bg=Read-FixtureFrame 'bg-view.ps1' @{}
        $frames[$session]=@{Board=$board;Background=$bg}
    }
    $active=@{
        'space-alpha'=@('AlphaTaggedRunning','AlphaCollisionRunning','AlphaLocalCardOnly')
        'space-beta'=@('BetaCwdRunning','BetaCollisionRunning','BetaLocalCardOnly')
        'work-herdr'=@('WorkLegacyRunning','WorkSimilarPrefix')
    }
    $summary=@{'space-alpha'='AlphaDoneTitle';'space-beta'='native';'work-herdr'='WorkDoneTitle'}
    foreach ($session in $active.Keys) {
        $others=@(foreach ($other in $active.Keys) { if ($other -ne $session) { $active[$other] } })
        $foreignSummaries=@($summary.Values | Where-Object { $_ -ne $summary[$session] })+@('AlphaDoneSummary','BetaDoneSummary','BetaNativeSummary','WorkDoneSummary')
        Assert-Frame $frames[$session].Board ($active[$session]+@('v2.13')) ($others+@('ForeignBacklogMarker')) "$session board"
        Assert-Frame $frames[$session].Background ($active[$session]+@($summary[$session],'v2.13')) ($others+$foreignSummaries+@('BetaDoneSummary' | Where-Object { $session -ne 'space-beta' })) "$session background"
        $working=[regex]::Matches($frames[$session].Background,'(?m)^.*\|\s*working[^|]*\|').Count
        if ($working -ne $active[$session].Count) { throw "$session displayed $working workers for $($active[$session].Count) owned jobs. $($frames[$session].Background)" }
        $checks++
    }

    $env:HERDR_SESSION=$null
    $env:HERDR_SOCKET_PATH=Join-Path $fixture 'herdr/sessions/space-beta/herdr.sock'
    $socketFrame=Read-FixtureFrame 'bg-view.ps1' @{}
    Assert-Frame $socketFrame @('BetaCwdRunning','native') @('AlphaTaggedRunning','WorkDoneTitle','BetaNativeSummary') 'Socket scope'
    [void][IO.Directory]::CreateDirectory($alphaPath)
    $env:HERDR_SOCKET_PATH=$null
    Push-Location -LiteralPath $alphaPath
    try { $cwdFrame=Read-FixtureFrame 'bg-view.ps1' @{} } finally { Pop-Location }
    Assert-Frame $cwdFrame @('AlphaTaggedRunning','AlphaDoneTitle') @('BetaCwdRunning','WorkDoneTitle','AlphaDoneSummary') 'Project cwd scope'

    # A freshly created rollout is visible in an already running dashboard.
    . (Join-Path $fixture 'board-scope.ps1')
    . (Join-Path $fixture 'board-usage.ps1')
    $scope=New-BoardWorkerScope -Session 'work-herdr'
    [void]@(Get-BoardWorkerLogIndex $scope)
    $newThread='3d5d7adf-6c03-4807-95a2-f851ae3f6001'
    $today=(Get-Date).ToString('yyyy/MM/dd',[Globalization.CultureInfo]::InvariantCulture)
    Write-Fixture 'logs/exec-late.jsonl' (@{type='thread.started';thread_id=$newThread} | ConvertTo-Json -Compress)
    if ((Get-BoardWorkerLogIndex $scope | Where-Object Card -eq 'late').Session -ne 'work-herdr') {
        throw 'A shared log without available launch metadata must default to Work.'
    }
    Write-Fixture "sessions/$today/rollout-fixture-$newThread.jsonl" (@{type='session_meta';payload=@{cwd=$alphaPath}} | ConvertTo-Json -Depth 3 -Compress)
    if ((Get-BoardWorkerLogIndex $scope | Where-Object Card -eq 'late').Session -ne 'space-alpha') {
        throw 'A cached rollout index hid a newly available working directory.'
    }
    $checks+=2

    # Legacy Start-Process wrappers write text logs under the common logs root.
    . (Join-Path $fixture 'board-workers.ps1')
    $resultPath=Join-Path $fixture 'spaces/alpha/logs/A2-result.md'
    Write-Fixture 'logs/card-A2-mentor-application.md' "# LegacyMentor`n- 끝 조건: $resultPath 작성"
    Write-Fixture 'logs/exec-A2.log' 'legacy output'
    $scope=New-BoardWorkerScope -Session 'space-alpha'
    $legacyJob=@(Get-BoardWorkerLogIndex $scope | Where-Object { $_.Card -eq 'A2' })
    if ($legacyJob.Count -ne 1 -or $legacyJob[0].Session -ne 'space-alpha' -or $legacyJob[0].CardPath -notlike '*card-A2-mentor-application.md') {
        throw 'Legacy short exec ID did not bind uniquely through the structured end-condition card.'
    }
    $checks++

    $alphaLogs=Join-Path $fixture 'spaces/alpha/logs'
    $betaLogs=Join-Path $fixture 'spaces/beta/logs'
    Write-Fixture 'logs/card-D1-one.md' "# RetryTitle`n- 끝 조건: $alphaLogs\D1-result.md"
    Write-Fixture 'logs/card-D1-two.md' "# OtherRetryTitle`n- 끝 조건: $betaLogs\D1-result.md"
    Write-Fixture 'logs/exec-D1-retry.log' 'not machine status, SECRET text ignored'
    Write-Fixture 'logs/exec-D1.log' 'ambiguous short ID'
    Write-Fixture 'logs/exec-D1-retry.prompt.txt' (Join-Path $fixture 'logs/card-D1-one.md')
    Write-Fixture 'logs/card-ambiguous.md' "# Ambiguous`n- 끝 조건: $alphaLogs\a.md 및 $betaLogs\b.md"
    Write-Fixture 'logs/exec-ambiguous.log' 'output'
    Write-Fixture 'logs/card-body-only.md' "# BodyOnly`n본문 참조 $alphaLogs\result.md"
    Write-Fixture 'logs/exec-body-only.log' 'output'
    Write-Fixture 'logs/card-tag-override.md' "# Override`n작업실: beta`n- 끝 조건: $alphaLogs\result.md"
    Write-Fixture 'logs/exec-tag-override.log' 'output'
    $index=@(Get-BoardWorkerLogIndex $scope)
    if (($index | Where-Object Card -eq 'D1-retry').CardId -ne 'D1-one') { throw 'Unique prompt card path lost retry association.' }
    if (($index | Where-Object Card -eq 'D1').Session -ne '?') { throw 'Ambiguous short ID did not fail closed.' }
    if (($index | Where-Object Card -eq 'ambiguous').Session -ne '?') { throw 'Ambiguous completion paths did not fail closed.' }
    if (($index | Where-Object Card -eq 'body-only').Session -ne 'work-herdr') { throw 'Arbitrary card body changed ownership.' }
    if (($index | Where-Object Card -eq 'tag-override').Session -ne 'space-beta') { throw 'Explicit room tag lost precedence.' }
    $checks+=5

    $wrapper=New-FixtureWorker 700 ('pwsh.exe -Command '+(Join-Path $fixture 'logs/exec-A2.log'))
    $wrapper.Name='pwsh.exe'
    $child=New-FixtureWorker 701 'codex.exe exec -'
    $child.ParentProcessId=700
    $global:BoardScopeFixtureWorkers=@($wrapper,$child)
    $live=Get-BoardWorkers -Scope $scope
    $row=@($live.Active | Where-Object Card -eq 'A2')
    if($row.Count -ne 1 -or $row[0].Title -ne 'LegacyMentor' -or $row[0].LogKind -ne 'log' -or !$row[0].LogPath -or $row[0].Pid -ne 701){throw 'Wrapper child text worker missing active API fields.'}
    if(@($live.Finished | Where-Object Card -eq 'A2').Count){throw 'Active text job duplicated in finished.'}
    $checks+=2
    $global:BoardScopeFixtureWorkers=@()
    $state=@{schema=1;session='space-alpha';card='A2-mentor-application';cardPath=(Join-Path $fixture 'logs/card-A2-mentor-application.md');wrapperPid=700;startedAt=[DateTimeOffset]::Now.AddMinutes(-5).ToString('o');finishedAt=[DateTimeOffset]::Now.AddMinutes(-1).ToString('o');state='done';exitCode=0;machine=[Environment]::MachineName}
    Write-Fixture 'logs/exec-A2.state.json' ($state | ConvertTo-Json -Compress)
    $done=Get-BoardWorkers -Scope $scope
    $row=@($done.Finished | Where-Object Card -eq 'A2')
    if($row.Count -ne 1 -or $row[0].State -ne 'done' -or $row[0].MinutesEstimated -or $row[0].Minutes -ne 4){throw 'Verified lifecycle completion missing.'}
    $retry=@($done.Finished | Where-Object Card -eq 'D1-retry')
    if($retry.Count -ne 1 -or $retry[0].State -ne 'ended' -or !$retry[0].MinutesEstimated -or $retry[0].Detail -match 'SECRET'){throw 'Legacy exit fabricated completion or leaked text.'}
    if(@($done.Finished | Where-Object Card -eq 'D1-one').Count){throw 'Card-only file fabricated completion.'}
    $checks+=3

    # Working metadata needs a matching live local wrapper, never just a PID.
    $state.cardPath=Join-Path $fixture 'logs/card-A2-mentor-application.md'
    $state.state='working'; $state.exitCode=$null; $state.finishedAt=$null
    $state.startedAt=([DateTimeOffset]$wrapper.CreationDate).ToString('o')
    Write-Fixture 'logs/exec-A2.state.json' ($state | ConvertTo-Json -Compress)
    $global:BoardScopeFixtureWorkers=@($wrapper)
    $metadataLive=Get-BoardWorkers -Scope $scope
    if(@($metadataLive.Active | Where-Object Card -eq 'A2').Count -ne 1){throw 'Live local wrapper metadata missing active job.'}
    # An orphaned child still mentions the card after its wrapper vanishes.
    $orphan=New-FixtureWorker 701 ('codex.exe exec "'+$state.cardPath+'"')
    $orphan.ParentProcessId=700
    $global:BoardScopeFixtureWorkers=@($orphan)
    $lost=Get-BoardWorkers -Scope $scope
    if(@($lost.Active | Where-Object Card -eq 'A2').Count -or ($lost.Finished | Where-Object Card -eq 'A2').State -ne 'stopped'){throw 'Dead local wrapper is still working or lost its stopped status.'}
    if((Get-Content -Raw (Join-Path $fixture 'logs/exec-A2.state.json') | ConvertFrom-Json).state -ne 'working'){throw 'Rendering rewrote lifecycle evidence.'}
    $env:HERDR_SESSION='space-alpha'
    try {
        $frame=Read-FixtureFrame 'bg-view.ps1' @{}
        Assert-Frame $frame @('[중단] LegacyMentor') @() 'Orphaned local worker'
    } finally { $env:HERDR_SESSION=$null }
    $global:BoardScopeFixtureWorkers=@($wrapper)
    $checks+=2
    $state.startedAt=[DateTimeOffset]::Now.AddHours(-1).ToString('o')
    Write-Fixture 'logs/exec-A2.state.json' ($state | ConvertTo-Json -Compress)
    if(@((Get-BoardWorkers -Scope $scope).Active | Where-Object Card -eq 'A2').Count){throw 'Reused PID trusted as liveness.'}
    $global:BoardScopeFixtureUnavailable=$true
    $unavailable=Get-BoardWorkers -Scope $scope
    if($unavailable.Available -or @($unavailable.Finished).Count){throw 'Unavailable snapshot fabricated legacy finished jobs.'}
    $global:BoardScopeFixtureUnavailable=$false
    $checks+=3
    $global:BoardScopeFixtureWorkers=@()
    $state.finishedAt=[DateTimeOffset]::Now.AddMinutes(-1).ToString('o')
    $state.state='failed';$state.exitCode=7
    Write-Fixture 'logs/exec-A2.state.json' ($state | ConvertTo-Json -Compress)
    if(((Get-BoardWorkers -Scope $scope).Finished | Where-Object Card -eq 'A2').State -ne 'failed'){throw 'Reliable failed lifecycle was not retained.'}
    $state.machine='other-machine'
    Write-Fixture 'logs/exec-A2.state.json' ($state | ConvertTo-Json -Compress)
    if(((Get-BoardWorkers -Scope $scope).Finished | Where-Object Card -eq 'A2').State -ne 'ended'){throw 'Foreign machine metadata was trusted.'}
    $state.machine=[Environment]::MachineName;$state.cardPath=Join-Path $fixture 'logs/card-D1-one.md'
    Write-Fixture 'logs/exec-A2.state.json' ($state | ConvertTo-Json -Compress)
    if(((Get-BoardWorkers -Scope $scope).Finished | Where-Object Card -eq 'A2').State -in 'done','failed'){throw 'Mismatched lifecycle card path was trusted.'}
    $checks+=3

    # Helper integration: shared card, room-local custom RunId and sidecar.
    $global:BoardScopeFixtureWorkers=@()
    Write-Fixture 'logs/card-helper-shared.md' "# SharedHelperTitle`n작업실: alpha"
    Write-Fixture 'spaces/alpha/logs/exec-custom-run.jsonl' '{"type":"turn.completed"}'
    $helperState=@{schema=1;session='space-alpha';card='helper-shared';cardPath=(Join-Path $fixture 'logs/card-helper-shared.md');wrapperPid=800;startedAt=[DateTimeOffset]::Now.AddMinutes(-3).ToString('o');finishedAt=[DateTimeOffset]::Now.AddMinutes(-1).ToString('o');state='done';exitCode=0;machine=[Environment]::MachineName}
    Write-Fixture 'spaces/alpha/logs/exec-custom-run.state.json' ($helperState | ConvertTo-Json -Compress)
    $helper=Get-BoardWorkers -Scope $scope
    $row=@($helper.Finished | Where-Object Card -eq 'custom-run')
    if($row.Count -ne 1 -or $row[0].Title -ne 'SharedHelperTitle' -or $row[0].MinutesEstimated){throw 'Shared-card custom RunId lost validated lifecycle/title.'}
    if($row[0].CardRoot -ne (Join-Path $fixture 'logs') -or $row[0].Root -ne $alphaLogs){throw 'Card root and run root were conflated.'}
    $helperWrapper=New-FixtureWorker 800 ('pwsh.exe -File fixture-wrapper.ps1 -CardPath "'+$helperState.cardPath+'" -RunId custom-run')
    $helperWrapper.Name='pwsh.exe'
    $helperChild=New-FixtureWorker 801 'codex.exe exec --json -'
    $helperWrapper.ProcessId=[uint32]800
    $helperChild.ProcessId=[uint32]801
    $helperChild.ParentProcessId=[uint32]800
    $helperState.state='working';$helperState.finishedAt=$null;$helperState.exitCode=$null
    $helperState.startedAt=([DateTimeOffset]$helperWrapper.CreationDate).ToString('o')
    Write-Fixture 'spaces/alpha/logs/exec-custom-run.state.json' ($helperState | ConvertTo-Json -Compress)
    $global:BoardScopeFixtureWorkers=@($helperWrapper,$helperChild)
    $helperLive=Get-BoardWorkers -Scope $scope
    $rows=@($helperLive.Active | Where-Object { $_.Card -in 'custom-run','helper-shared' })
    if($rows.Count -ne 1 -or $rows[0].Card -ne 'custom-run' -or $rows[0].Title -ne 'SharedHelperTitle'){throw 'Helper wrapper and child duplicated or lost custom RunId.'}
    if(@($helperLive.Finished | Where-Object Card -eq 'custom-run').Count){throw 'Live custom RunId also shown as ended.'}
    $otherScope=New-BoardWorkerScope -Session 'space-beta'
    if(@((Get-BoardWorkers -Scope $otherScope).Active | Where-Object Card -eq 'custom-run').Count){throw 'Helper state leaked into other room active list.'}
    $global:BoardScopeFixtureWorkers=@()
    $helperState.state='failed';$helperState.exitCode=9;$helperState.finishedAt=[DateTimeOffset]::Now.AddMinutes(-1).ToString('o')
    $helperState.wrapperPid=802
    Write-Fixture 'spaces/alpha/logs/exec-no-output.state.json' ($helperState | ConvertTo-Json -Compress)
    $helperState.wrapperPid=800
    $stateOnly=@((Get-BoardWorkers -Scope $scope).Finished | Where-Object Card -eq 'no-output')
    if($stateOnly.Count -ne 1 -or $stateOnly[0].State -ne 'failed' -or $stateOnly[0].MinutesEstimated -or $stateOnly[0].LogPath){throw 'Validated state-only launch failure missing or fabricated log path.'}
    if(@((Get-BoardWorkers -Scope $otherScope).Finished | Where-Object Card -in 'custom-run','no-output').Count){throw 'Helper completion leaked into other room.'}
    $helperState.session='space-beta'
    Write-Fixture 'spaces/alpha/logs/exec-conflicting.state.json' ($helperState | ConvertTo-Json -Compress)
    if((Get-BoardWorkerLogIndex $scope | Where-Object Card -eq 'conflicting').Session -ne '?'){throw 'Conflicting sidecar session/local root/tag did not fail closed.'}
    $checks+=7

    Write-Fixture 'claude-sessions/900.json' (@{cwd=$betaPath;status='idle';procStart=[DateTimeOffset]::Now.AddHours(-2).ToString('o')} | ConvertTo-Json -Compress)
    if(Read-BoardClaudeWorkerSession (Join-Path $fixture 'claude-sessions') 900 (Get-Date)){throw 'Stale Claude PID metadata retained.'}
    Write-Fixture 'claude-sessions/900.json' (@{cwd=$betaPath;status='idle'} | ConvertTo-Json -Compress)
    if(!(Read-BoardClaudeWorkerSession (Join-Path $fixture 'claude-sessions') 900 (Get-Date))){throw 'Untimestamped legacy Claude metadata changed contract.'}
    $checks+=2

    $claudeNow=Get-Date
    Write-Fixture 'claude-sessions/901.json' (@{cwd=$betaPath;procStart=$claudeNow.AddHours(-2).ToUniversalTime().ToFileTimeUtc();startedAt=[DateTimeOffset]::Now.ToUnixTimeMilliseconds()} | ConvertTo-Json -Compress)
    if(Read-BoardClaudeWorkerSession (Join-Path $fixture 'claude-sessions') 901 $claudeNow){throw 'Numeric stale Claude FILETIME was trusted.'}
    Write-Fixture 'claude-sessions/901.json' (@{cwd=$betaPath;procStart=$claudeNow.ToUniversalTime().ToFileTimeUtc();startedAt=[DateTimeOffset]::Now.AddMinutes(2).ToUnixTimeMilliseconds()} | ConvertTo-Json -Compress)
    if(!(Read-BoardClaudeWorkerSession (Join-Path $fixture 'claude-sessions') 901 $claudeNow)){throw 'Valid process FILETIME lost precedence over registration time.'}
    Write-Fixture 'claude-sessions/901.json' (@{cwd=$betaPath;startedAt=[DateTimeOffset]::Now.AddHours(-2).ToUnixTimeMilliseconds()} | ConvertTo-Json -Compress)
    if(Read-BoardClaudeWorkerSession (Join-Path $fixture 'claude-sessions') 901 $claudeNow){throw 'Numeric stale Claude Unix timestamp was trusted.'}
    $checks+=3

    Write-Fixture 'logs/card-room-out.md' ("# RoomOut`n- 끝 조건: "+(Join-Path $fixture 'spaces/alpha/out/result.md'))
    Write-Fixture 'logs/exec-room-out.log' 'output'
    if((Get-BoardWorkerLogIndex $scope | Where-Object Card -eq 'room-out').Session -ne 'space-alpha'){throw 'Known room state directory out artifact did not bind room.'}
    $checks++

    # A fresh declared card result ends a lingering worker without claiming success.
    Write-Fixture 'logs/card-R9-lingering.md' ("# LingeringPurpose`n작업실: alpha`n- 끝 조건: "+(Join-Path $alphaLogs 'R9-result.md'))
    Write-Fixture 'logs/exec-R9.log' 'still-running output'
    Write-Fixture 'spaces/alpha/logs/R9-result.md' 'result'
    $lingering=New-FixtureWorker 950 ('codex.exe exec -m test-model -c model_reasoning_effort=low "'+(Join-Path $fixture 'logs/exec-R9.log')+'"')
    $global:BoardScopeFixtureWorkers=@($lingering)
    $lingeringWorkers=Get-BoardWorkers -Scope $scope
    if(@($lingeringWorkers.Active | Where-Object Card -eq 'R9').Count){throw 'Fresh declared result left lingering worker active.'}
    $r9=@($lingeringWorkers.Finished | Where-Object Card -eq 'R9')
    if($r9.Count -ne 1 -or $r9[0].State -ne 'ended' -or $r9[0].Reason -ne '결과' -or $r9[0].ResidualPid -ne 950){throw 'Declared result missing safe ended/residual PID evidence.'}
    if($r9[0].Model -ne 'test-model' -or $r9[0].Effort -ne 'low'){throw 'Result-ended row lost actual model argv.'}
    $checks+=2

    # Old retries, body input references and other-card files cannot end a job.
    [IO.File]::SetLastWriteTimeUtc((Join-Path $alphaLogs 'R9-result.md'),[DateTime]::UtcNow.AddHours(-2))
    if(@((Get-BoardWorkers -Scope $scope).Active | Where-Object Card -eq 'R9').Count -ne 1){throw 'Old result ended a newer retry.'}
    Write-Fixture 'logs/card-R9-lingering.md' ("# LingeringPurpose`n작업실: alpha`n본문 참조 "+(Join-Path $alphaLogs 'R9-result.md'))
    [IO.File]::SetLastWriteTimeUtc((Join-Path $alphaLogs 'R9-result.md'),[DateTime]::UtcNow)
    if(@((Get-BoardWorkers -Scope $scope).Active | Where-Object Card -eq 'R9').Count -ne 1){throw 'Body artifact ended worker.'}
    Write-Fixture 'logs/card-R9-lingering.md' ("# LingeringPurpose`n작업실: alpha`n- 끝 조건: "+(Join-Path $alphaLogs 'R9-input.md'))
    Write-Fixture 'spaces/alpha/logs/R9-input.md' 'input'
    if(@((Get-BoardWorkers -Scope $scope).Active | Where-Object Card -eq 'R9').Count -ne 1){throw 'Input artifact ended worker.'}
    $global:BoardScopeFixtureWorkers=@()
    Write-Fixture 'logs/exec-custom-run.log' 'duplicate old legacy output'
    Write-Fixture 'logs/card-custom-run.md' "# DuplicateLegacyRun`n작업실: alpha"
    Write-Fixture 'logs/card-custom-run-retry.md' "# SeparateRetryRun`n작업실: alpha"
    Write-Fixture 'logs/exec-custom-run-retry.log' 'distinct retry'
    $helperState.session='space-alpha';$helperState.state='failed';$helperState.exitCode=1
    Write-Fixture 'spaces/alpha/logs/exec-custom-run.state.json' ($helperState | ConvertTo-Json -Compress)
    Write-Fixture 'spaces/alpha/logs/exec-custom-run.err' 'Not inside a trusted directory SECRET-RAW-TEXT'
    $dedup=Get-BoardWorkers -Scope $scope
    $sameRun=@($dedup.Finished | Where-Object Card -eq 'custom-run')
    if($sameRun.Count -ne 1 -or $sameRun[0].State -ne 'failed' -or $sameRun[0].Reason -ne '신뢰폴더' -or $sameRun[0].Detail -match 'SECRET'){throw 'Duplicate RunId lost authoritative failure or leaked stderr.'}
    if(@($dedup.Finished | Where-Object Card -eq 'custom-run-retry').Count -ne 1){throw 'RunId dedup swallowed distinct retry.'}
    Write-Fixture 'spaces/alpha/logs/exec-custom-run.err' 'TLS handshake timeout SECRET-RAW-TEXT'
    if(((Get-BoardWorkers -Scope $scope).Finished | Where-Object Card -eq 'custom-run').Reason -ne '네트워크'){throw 'Known network failure reason missing.'}
    Write-Fixture 'spaces/alpha/logs/exec-custom-run.err' 'Permission denied SECRET-RAW-TEXT'
    if(((Get-BoardWorkers -Scope $scope).Finished | Where-Object Card -eq 'custom-run').Reason -ne '권한'){throw 'Known permission failure reason missing.'}
    $frameWriter=[IO.StringWriter]::new()
    [Console]::SetOut($frameWriter)
    try{Write-BoardFrame @('test-frame')}finally{[Console]::SetOut($consoleOut)}
    $esc=[char]27
    if($frameWriter.ToString() -cne "$esc[Htest-frame$esc[K$esc[J"){throw 'Board frame must overwrite without a whole-screen clear.'}
    $frameWriter.Dispose()
    $checks+=9

    $helperState.model='state-model';$helperState.effort='high'
    Write-Fixture 'spaces/alpha/logs/exec-custom-run.state.json' ($helperState | ConvertTo-Json -Compress)
    $modelRow=(Get-BoardWorkers -Scope $scope).Finished | Where-Object Card -eq 'custom-run'
    if($modelRow.Model -ne 'state-model' -or $modelRow.Effort -ne 'high'){throw 'Validated explicit lifecycle model/effort missing from terminal row.'}
    $helperState.state='working';$helperState.exitCode=$null;$helperState.finishedAt=$null
    Write-Fixture 'spaces/alpha/logs/exec-custom-run.state.json' ($helperState | ConvertTo-Json -Compress)
    $global:BoardScopeFixtureWorkers=@($helperWrapper)
    $modelRow=(Get-BoardWorkers -Scope $scope).Active | Where-Object Card -eq 'custom-run'
    if($modelRow.Model -ne 'state-model' -or $modelRow.Effort -ne 'high'){throw 'Initial wrapper lost explicit lifecycle model/effort.'}
    $helperChild.CommandLine='codex.exe exec -m observed-model -c model_reasoning_effort=low -'
    $global:BoardScopeFixtureWorkers=@($helperWrapper,$helperChild)
    $modelRow=(Get-BoardWorkers -Scope $scope).Active | Where-Object Card -eq 'custom-run'
    if($modelRow.Model -ne 'observed-model' -or $modelRow.Effort -ne 'low'){throw ('Lifecycle model overrode observed actual argv: '+(($modelRow | Select-Object Card,Model,Effort,Pid | ConvertTo-Json -Compress)))}
    $helperState.state='failed';$helperState.exitCode=1;$helperState.finishedAt=[DateTimeOffset]::Now.AddMinutes(-1).ToString('o')
    $helperState.model="unsafe`nmodel";$helperState.effort='unsafe-effort'
    Write-Fixture 'spaces/alpha/logs/exec-custom-run.state.json' ($helperState | ConvertTo-Json -Compress)
    $global:BoardScopeFixtureWorkers=@()
    $modelRow=(Get-BoardWorkers -Scope $scope).Finished | Where-Object Card -eq 'custom-run'
    if($modelRow.Model -ne '—' -or $modelRow.Effort -ne '—'){throw 'Unsafe optional lifecycle model/effort reached row.'}
    $checks+=4

    # Exercise the real board and bg render with a controlled remote transport result.
    # Only this temporary module is replaced; the production SSH module has its own tests.
    Write-Fixture 'board-remote.ps1' @"
function Get-BoardRemoteWorkers(`$Scope){
    if(`$Scope.Session -eq 'space-alpha'){
        `$a=[pscustomobject]@{Card='job-S1b';Title='RemoteLivePurpose';Agent='codex';State='working';Minutes=4;Remote=`$true;Stale=`$false;Device=@{Name='FIXTURE-REMOTE'};LogKind='remote'}
        `$f=[pscustomobject]@{Card='job-S2b';Title='RemoteFailurePurpose';Agent='codex';State='failed';Minutes=2;MinutesEstimated=`$false;CompletedAt=[DateTimeOffset]::Now;Remote=`$true;Device=@{Name='FIXTURE-REMOTE'};LogKind='remote'}
        [pscustomobject]@{Enabled=`$true;Available=`$true;Pending=`$false;Stale=`$false;Active=@(`$a);Finished=@(`$f)}
    }elseif(`$Scope.Session -eq 'space-beta'){
        [pscustomobject]@{Enabled=`$true;Available=`$false;Pending=`$false;Stale=`$true;Active=@();Finished=@()}
    }else{[pscustomobject]@{Enabled=`$false;Available=`$false;Active=@();Finished=@()}}
}
"@
    $global:BoardScopeFixtureWorkers=@()
    $env:HERDR_SOCKET_PATH=$null
    $env:HERDR_SESSION='space-alpha'
    Write-Fixture 'spaces/alpha/logs/backlog.md' '| 991 | job-S1b DuplicateBacklogMarker | job-S1b | working |'
    $remoteBoard=Read-FixtureFrame 'board.ps1' @{ConfigPath=(Join-Path $fixture 'settings.json')}
    $remoteBg=Read-FixtureFrame 'bg-view.ps1' @{}
    foreach($view in $remoteBoard,$remoteBg){
        Assert-Frame $view @('원격 1 실행','[Codex · 원격]','RemoteLivePurpose','RemoteFailurePurpose','job-S1b','[실패]','4m') @('DuplicateBacklogMarker') 'Remote dashboard UI'
    }
    $env:HERDR_SESSION='space-beta'
    $unavailableBoard=Read-FixtureFrame 'board.ps1' @{ConfigPath=(Join-Path $fixture 'settings.json')}
    $unavailableBg=Read-FixtureFrame 'bg-view.ps1' @{}
    foreach($view in $unavailableBoard,$unavailableBg){Assert-Frame $view @('원격 조회 지연/실패') @('RemoteLivePurpose','RemoteFailurePurpose') 'Remote unavailable UI'}
    $env:HERDR_SESSION='work-herdr'
    $disabledBg=Read-FixtureFrame 'bg-view.ps1' @{}
    Assert-Frame $disabledBg @('백그라운드') @('원격 조회 지연/실패','RemoteLivePurpose','RemoteFailurePurpose') 'Remote disabled scope'
    "Worker scope checks passed: $checks ($($PSVersionTable.PSVersion))"
} finally {
    Remove-Variable BoardScopeFixtureWorkers -Scope Global -ErrorAction SilentlyContinue
    Remove-Variable BoardScopeFixtureUnavailable -Scope Global -ErrorAction SilentlyContinue
    $env:HERDR_SESSION=$envSession
    $env:HERDR_SOCKET_PATH=$envSocket
    $env:CODEX_HOME=$envCodex
    [Console]::SetOut($consoleOut)
    [Console]::OutputEncoding=$consoleEncoding
    [IO.Directory]::Delete($fixture,$true)
}
