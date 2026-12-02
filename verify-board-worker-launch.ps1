# Isolated fixture: fake runner only, no real model or shared room writes.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'Run this verification in pwsh 7.' }
$fixture = Join-Path ([IO.Path]::GetTempPath()) "board-worker launch-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $fixture
$utf8 = [Text.UTF8Encoding]::new($false)
$savedPath = $env:PATH
$savedSession = $env:HERDR_SESSION
$checks = 0
function Assert-Launch($Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:checks++
}
function Start-Fixture([string]$Card='one', [string]$RunId=$Card, [string]$Session='space-fixture', [string]$CardOverride, [switch]$Remote, [string]$ScriptPath="$fixture/run-board-worker.ps1") {
    if (!$CardOverride) { $CardOverride = "$fixture/spaces/$($Session -replace '^space-','')/logs/card-$Card.md" }
    $info = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($value in @('-NoProfile','-File',$ScriptPath,'-Session',$Session,'-CardPath',$CardOverride,'-RunId',$RunId,'-Model','fake-model','-Effort','medium','-WorkingDirectory',$fixture)) { $info.ArgumentList.Add($value) }
    if ($Remote) { $info.ArgumentList.Add('-Remote') }
    [Diagnostics.Process]::Start($info)
}
function Wait-Fixture($Process) {
    $out = $Process.StandardOutput.ReadToEndAsync()
    $err = $Process.StandardError.ReadToEndAsync()
    if (!$Process.WaitForExit(90000)) { throw 'Fixture timed out; retained isolated fake process evidence.' }
    $null = $out.GetAwaiter().GetResult()
    $null = $err.GetAwaiter().GetResult()
    $Process.ExitCode
}
try {
    Copy-Item -LiteralPath "$PSScriptRoot/run-board-worker.ps1" -Destination $fixture
    Copy-Item -LiteralPath "$PSScriptRoot/board-usage.ps1","$PSScriptRoot/board-scope.ps1" -Destination $fixture
    [IO.File]::WriteAllText("$fixture/session-context.ps1", @'
function Get-WorkHerdrContext {
    param($Session)
    if ($Session -notin 'space-fixture','space-other') { throw 'Unsafe fixture session' }
    [pscustomobject]@{Session=$Session; DefinitionPath=$null; LogRoot="$PSScriptRoot/spaces/$($Session.Substring(6))/logs"; SocketPath="$PSScriptRoot/$Session/herdr.sock"}
}
'@, $utf8)
    $null = New-Item -ItemType Directory -Path "$fixture/logs"
    foreach ($room in 'fixture','other') {
        $null = New-Item -ItemType Directory -Path "$fixture/spaces/$room/logs"
        [IO.File]::WriteAllText("$fixture/spaces/$room/effective-space.json", (@{Name=$room;Label=$room}|ConvertTo-Json), $utf8)
        foreach ($card in 'one','fail','slow','other') { [IO.File]::WriteAllText("$fixture/spaces/$room/logs/card-$card.md", "prompt-$card", $utf8) }
    }
    [IO.File]::WriteAllText("$fixture/fake-codex.ps1", @'
$prompt = @($input) -join "`n"
$prompt = ($prompt -split '\[WorkHerdr decision-report protocol\]',2)[0].Trim()
# Both the hash-verified P6 remote copy and the concurrently edited local
# invocation must pass the same fake-only lifecycle/metadata check.
$i=2
if ($args[0] -ne 'exec' -or $args[1] -ne '--json') { throw 'Unexpected argv prefix' }
if ($args[$i] -eq '--skip-git-repo-check') { $i++ }
if ($args[$i] -ne '-m' -or $args[$i+1] -ne 'fake-model' -or $args[$i+2] -ne '-c' -or $args[$i+3] -ne 'model_reasoning_effort=medium') { throw 'Unexpected model/effort argv' }
$i+=4
if ($args[$i] -eq '-c' -and $args[$i+1] -in 'service_tier=fast','service_tier=default') { $i+=2 }
if ($args[$i] -ne '-C' -or !(Test-Path -LiteralPath $args[$i+1] -PathType Container) -or $args[$i+2] -ne '-' -or $args.Count -ne $i+3) { throw 'Unexpected working-dir/stdin argv' }
if ($prompt -in 'prompt-blocked','prompt-wrong-room') {
    $d=@{schema=1; session=$(if($prompt -eq 'prompt-wrong-room'){'space-other'}else{$env:HERDR_SESSION}); card=$env:HERDR_WORKER_CARD;runId=$env:HERDR_WORKER_RUN_ID;state='blocked';question='Fixture decision required'}
    [IO.File]::WriteAllText($env:HERDR_WORKER_DECISION_PATH,($d|ConvertTo-Json -Compress))
}
if ($prompt -eq 'prompt-slow') { Start-Sleep -Seconds 3 }
if ($prompt -match 'CASE_SK1B_INLINE') {
    $uNone = (-join ([char[]]@(0xC0AC,0xC6A9,0xD55C,0x20,0xC2A4,0xD0AC,0x3A,0x20,0xC5C6,0xC74C)))
    '{"type":"item.completed","item":{"type":"command_execution","command":"Get-Content frontend-design\\SKILL.md","aggregated_output":"frontend-design"}}'
    "{`"type`":`"item.completed`",`"item`":{`"type`":`"command_execution`",`"command`":`"read other-log`",`"aggregated_output`":`"$uNone`"}}"
    '{"type":"item.completed","item":{"type":"agent_message","text":"done frontend-design"}}'
}
'{"type":"turn.completed","text":"fixture"}'
[Console]::Error.WriteLine('fixture stderr')
if ($prompt -eq 'prompt-fail') { exit 17 }
exit 0
'@, $utf8)
    [IO.File]::WriteAllText("$fixture/codex.cmd", "@echo off`r`n`"$((Get-Process -Id $PID).Path)`" -NoProfile -File `"%~dp0fake-codex.ps1`" %*`r`nexit /b %errorlevel%`r`n", $utf8)
    $env:PATH = "$fixture$([IO.Path]::PathSeparator)$savedPath"
    $env:HERDR_SESSION = $null
    # The shipped source has no host/home override. Only this temporary copy
    # substitutes the OS identity expressions so no real remote paths are written.
    $remoteScript = "$fixture/standalone/run-board-worker.ps1"
    $remoteHome = "$fixture/remote-home"
    $remoteCards = "$remoteHome/DesktopWorker/cards"
    $null = New-Item -ItemType Directory -Path "$fixture/standalone","$remoteCards/batch-1"
    $source = Get-Content -LiteralPath "$PSScriptRoot/run-board-worker.ps1" -Raw
    $remoteSource = $source.Replace('[Environment]::MachineName', "'EXAMPLE-PC'").Replace("[Environment]::GetFolderPath('UserProfile')", "'$($remoteHome.Replace("'","''"))'")
    [IO.File]::WriteAllText($remoteScript, $remoteSource, $utf8)
    [IO.File]::WriteAllText("$remoteCards/batch-1/card-remote.md", 'prompt-one', $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -Card 'remote' -CardOverride "$remoteCards/batch-1/card-remote.md" -ScriptPath $remoteScript)) -eq 0) 'Standalone remote success without local modules'
    $remoteState = Get-Content "$remoteCards/batch-1/exec-remote.state.json" -Raw | ConvertFrom-Json
    Assert-Launch ($remoteState.schema -eq 1 -and $remoteState.machine -eq 'EXAMPLE-PC' -and $remoteState.state -eq 'done' -and $remoteState.session -eq 'space-fixture' -and $remoteState.card -eq 'remote' -and $remoteState.exitCode -eq 0 -and $remoteState.finishedAt -and $remoteState.model -eq 'fake-model' -and $remoteState.effort -eq 'medium') 'Remote terminal state schema'
    Assert-Launch ($remoteState.cardPath -eq (Get-Item "$remoteCards/batch-1/card-remote.md").FullName -and $remoteState.wrapperPid -gt 0 -and $remoteState.startedAt) 'Remote card and process identity'
    $remoteHash = (Get-FileHash "$remoteCards/batch-1/exec-remote.state.json").Hash
    Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -Card 'remote' -CardOverride "$remoteCards/batch-1/card-remote.md" -ScriptPath $remoteScript)) -ne 0) 'Remote duplicate run rejected'
    Assert-Launch ((Get-FileHash "$remoteCards/batch-1/exec-remote.state.json").Hash -eq $remoteHash) 'Remote existing state preserved'
    [IO.File]::WriteAllText("$remoteCards/card-direct.md", 'prompt-fail', $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -Card 'direct' -CardOverride "$remoteCards/card-direct.md" -ScriptPath $remoteScript)) -eq 17) 'Remote direct card nonzero exit propagated'
    $remoteFailed = Get-Content "$remoteCards/exec-direct.state.json" -Raw | ConvertFrom-Json
    Assert-Launch ($remoteFailed.state -eq 'failed' -and $remoteFailed.exitCode -eq 17 -and $remoteFailed.finishedAt) 'Remote failed terminal state'
    Assert-Launch ((Get-Content "$remoteCards/exec-direct.err" -Raw) -match 'fixture stderr') 'Remote separate stderr'
    $wrongHostScript = "$fixture/standalone/wrong-host.ps1"
    [IO.File]::WriteAllText($wrongHostScript, $source.Replace('[Environment]::MachineName', "'WRONG-HOST'"), $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -Card 'remote' -RunId 'wrong-host' -CardOverride "$remoteCards/batch-1/card-remote.md" -ScriptPath $wrongHostScript)) -ne 0) 'Remote rejects unverified machine'
    foreach ($badSession in @('','work-herdr','space-../escape','space-a/b')) {
        Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -Session $badSession -Card 'remote' -RunId 'bad-session' -CardOverride "$remoteCards/batch-1/card-remote.md" -ScriptPath $remoteScript)) -ne 0) 'Remote rejects missing or unsafe explicit session'
    }
    Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -CardOverride 'card-relative.md' -ScriptPath $remoteScript)) -ne 0) 'Remote rejects relative card'
    $null = New-Item -ItemType Directory -Path "$remoteCards/batch-1/nested","$remoteCards/bad batch"
    foreach ($badRoot in @("$fixture","$remoteCards/batch-1/nested","$remoteCards/bad batch")) {
        [IO.File]::WriteAllText("$badRoot/card-outside.md", 'prompt-one', $utf8)
        Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -Card 'outside' -CardOverride "$badRoot/card-outside.md" -ScriptPath $remoteScript)) -ne 0) 'Remote rejects outside, nested or unsafe batch root'
    }
    [IO.File]::WriteAllText("$remoteCards/card-bad.name.md", 'prompt-one', $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -CardOverride "$remoteCards/card-bad.name.md" -ScriptPath $remoteScript)) -ne 0) 'Remote rejects unsafe card ID'
    Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -RunId '../bad' -CardOverride "$remoteCards/card-direct.md" -ScriptPath $remoteScript)) -ne 0) 'Remote rejects unsafe run ID'
    [IO.File]::WriteAllText("$remoteCards/card-mismatch.md", '작업실: space-other', $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -Card 'mismatch' -CardOverride "$remoteCards/card-mismatch.md" -ScriptPath $remoteScript)) -ne 0) 'Remote rejects mismatched ownership metadata'
    $null = New-Item -ItemType Junction -Path "$remoteCards/linked" -Target "$remoteCards/batch-1"
    Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -Card 'remote' -RunId 'linked' -CardOverride "$remoteCards/linked/card-remote.md" -ScriptPath $remoteScript)) -ne 0) 'Remote rejects reparse-point batch'
    [IO.File]::WriteAllText("$remoteCards/card-slow.md", 'prompt-slow', $utf8)
    $remoteSlow = Start-Fixture -Remote -Card 'slow' -CardOverride "$remoteCards/card-slow.md" -ScriptPath $remoteScript
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 50
        $remoteWorking = if (Test-Path "$remoteCards/exec-slow.state.json") { Get-Content "$remoteCards/exec-slow.state.json" -Raw | ConvertFrom-Json } else { $null }
    } while (!$remoteWorking -and [DateTime]::UtcNow -lt $deadline)
    Assert-Launch ($remoteWorking.state -eq 'working' -and $null -eq $remoteWorking.exitCode -and $null -eq $remoteWorking.finishedAt -and $remoteWorking.wrapperPid -eq $remoteSlow.Id) 'Remote working state observed'
    Assert-Launch ((Wait-Fixture (Start-Fixture -Remote -Card 'slow' -RunId 'remote-duplicate' -CardOverride "$remoteCards/card-slow.md" -ScriptPath $remoteScript)) -ne 0) 'Remote concurrent card rejected'
    Assert-Launch (!(Test-Path "$remoteCards/exec-remote-duplicate.state.json")) 'Remote duplicate emitted no state'
    Assert-Launch ((Wait-Fixture $remoteSlow) -eq 0) 'Remote first concurrent run finishes'
    Assert-Launch (@(Get-ChildItem $remoteCards -Filter '*.lock' -Recurse).Count -eq 0) 'Remote locks released'
    $logs = "$fixture/spaces/fixture/logs"
    [IO.File]::WriteAllText("$logs/fixture-decisions.md",'# Fixture decisions',$utf8)
    [IO.File]::WriteAllText("$logs/card-blocked.md",'prompt-blocked',$utf8)
    [IO.File]::WriteAllText("$logs/card-wrong-room.md",'prompt-wrong-room',$utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'blocked')) -eq 0) 'Explicit blocked report preserves native exit'
    $blocked=Get-Content "$logs/exec-blocked.state.json" -Raw | ConvertFrom-Json
    Assert-Launch ($blocked.state -eq 'blocked' -and $blocked.decisionPending) 'Explicit blocked outcome'
    Assert-Launch ((Get-Content "$logs/fixture-decisions.md" -Raw) -match 'Q-worker-blocked' ) 'One room decision appended'
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'wrong-room')) -eq 0) 'Wrong-room report does not alter native result'
    Assert-Launch ((Get-Content "$logs/fixture-decisions.md" -Raw) -notmatch 'Q-worker-wrong-room') 'Wrong-room decision rejected'

    $first = Start-Fixture
    Assert-Launch ((Wait-Fixture $first) -eq 0) 'Success process exit'
    $state = Get-Content "$logs/exec-one.state.json" -Raw | ConvertFrom-Json
    Assert-Launch ($state.state -eq 'done' -and $state.exitCode -eq 0 -and $state.card -eq 'one' -and $state.session -eq 'space-fixture' -and $state.finishedAt -and $state.wrapperPid -eq $first.Id -and $state.machine -and $state.model -eq 'fake-model' -and $state.effort -eq 'medium') 'Success state schema'
    Assert-Launch ((Get-Content "$logs/exec-one.jsonl" -Raw | ConvertFrom-Json).type -eq 'turn.completed') 'JSON stdout'
    Assert-Launch ((Get-Content "$logs/exec-one.err" -Raw) -match 'fixture stderr') 'Separate stderr'
    $hash = (Get-FileHash "$logs/exec-one.state.json").Hash
    Assert-Launch ((Wait-Fixture (Start-Fixture)) -ne 0) 'Existing ID rejected'
    Assert-Launch ((Get-FileHash "$logs/exec-one.state.json").Hash -eq $hash) 'Existing state preserved'
    Assert-Launch ((Wait-Fixture (Start-Fixture -RunId 'one-retry')) -eq 0) 'Explicit unique retry'
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'fail')) -eq 17) 'Actual nonzero exit propagated'
    $failed = Get-Content "$logs/exec-fail.state.json" -Raw | ConvertFrom-Json
    Assert-Launch ($failed.state -eq 'failed' -and $failed.exitCode -eq 17) 'Failed terminal state'
    $slow = Start-Fixture -Card 'slow'
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 50
        $working = if (Test-Path "$logs/exec-slow.state.json") { Get-Content "$logs/exec-slow.state.json" -Raw | ConvertFrom-Json } else { $null }
    } while (!$working -and [DateTime]::UtcNow -lt $deadline)
    Assert-Launch ($working.state -eq 'working' -and $null -eq $working.exitCode -and $null -eq $working.finishedAt) 'Working state observed atomically'
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'slow' -RunId 'slow-duplicate')) -ne 0) 'Concurrent card rejected'
    Assert-Launch (!(Test-Path "$logs/exec-slow-duplicate.state.json")) 'Duplicate emitted no state'
    Assert-Launch ((Wait-Fixture $slow) -eq 0) 'First concurrent run finishes'
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'other' -Session 'space-other')) -eq 0) 'Other room runs'
    Assert-Launch (!(Test-Path "$logs/exec-other.state.json") -and (Test-Path "$fixture/spaces/other/logs/exec-other.state.json")) 'Room isolation'
    Assert-Launch (@(Get-ChildItem $fixture -Filter '*.lock' -Recurse).Count -eq 0) 'Locks released'
    Assert-Launch ((Wait-Fixture (Start-Fixture -RunId 'no-session' -Session '')) -ne 0) 'Missing explicit session rejected'
    Assert-Launch (!(Test-Path "$logs/exec-no-session.state.json")) 'Missing session emitted no state'
    $hiddenArgs = @('-NoProfile','-File',"`"$fixture/run-board-worker.ps1`"",'-Session','space-fixture','-CardPath',"`"$logs/card-one.md`"",'-RunId','hidden','-Model','fake-model','-Effort','medium')
    $hidden = Start-Process -FilePath (Get-Process -Id $PID).Path -WindowStyle Hidden -ArgumentList $hiddenArgs -PassThru
    if (!$hidden.WaitForExit(90000)) { throw 'Hidden launch timed out; retained isolated fake process evidence.' }
    Assert-Launch ($hidden.ExitCode -eq 0 -and (Get-Content "$logs/exec-hidden.state.json" -Raw | ConvertFrom-Json).state -eq 'done') 'Actual hidden Start-Process launch'
    [IO.File]::WriteAllText("$fixture/card-outside.md", 'outside', $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'outside' -CardOverride "$fixture/card-outside.md")) -ne 0) 'Outside-root card rejected'
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'one' -RunId 'cross-room' -CardOverride "$fixture/spaces/other/logs/card-one.md")) -ne 0) 'Other-room card path rejected'
    $roomTag = -join ([char[]]@(0xC791,0xC5C5,0xC2E4))
    [IO.File]::WriteAllText("$logs/card-mismatch.md", "${roomTag}: space-other", $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'mismatch')) -ne 0) 'Local mismatched room metadata rejected'
    [IO.File]::WriteAllText("$fixture/logs/card-shared.md", 'shared untagged', $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'shared' -CardOverride "$fixture/logs/card-shared.md")) -eq 0) 'Untagged shared card accepts explicit room'
    [IO.File]::WriteAllText("$fixture/logs/card-shared-mismatch.md", "${roomTag}: space-other", $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'shared-mismatch' -CardOverride "$fixture/logs/card-shared-mismatch.md")) -ne 0) 'Shared mismatched room metadata rejected'
    # SK1b regression: inline '스킬: X · 원본: Y', '스킬: 없음(git) · 원본: Y', and genuinely unused skill
    $skillTag = -join ([char[]]@(0xC2A4,0xD0AC))
    $srcTag = -join ([char[]]@(0xC6D0,0xBCF8))
    $noneTag = -join ([char[]]@(0xC5C6,0xC74C))
    $mdot = [string][char]0x00B7
    [IO.File]::WriteAllText("$logs/card-sk1b-inline.md", "- ${skillTag}: frontend-design $mdot ${srcTag}: C:\Example\sample`nCASE_SK1B_INLINE", $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'sk1b-inline')) -eq 0) 'SK1b inline skill + source format exits 0'
    Assert-Launch ((Get-Content "$logs/exec-sk1b-inline.state.json" -Raw | ConvertFrom-Json).state -eq 'done') 'SK1b inline skill + source state is done'
    [IO.File]::WriteAllText("$logs/card-sk1b-exempt.md", "- ${skillTag}: ${noneTag}(git) $mdot ${srcTag}: C:\Example\sample`nprompt-one", $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'sk1b-exempt')) -eq 0) 'SK1b exempt none(git) + source format exits 0'
    Assert-Launch ((Get-Content "$logs/exec-sk1b-exempt.state.json" -Raw | ConvertFrom-Json).state -eq 'done') 'SK1b exempt none(git) state is done'
    [IO.File]::WriteAllText("$logs/card-sk1b-unused.md", "- ${skillTag}: humanizer $mdot ${srcTag}: C:\Example\sample`nprompt-one", $utf8)
    Assert-Launch ((Wait-Fixture (Start-Fixture -Card 'sk1b-unused')) -eq 2) 'SK1b genuinely unused skill exits 2'
    Assert-Launch ((Get-Content "$logs/exec-sk1b-unused.state.json" -Raw | ConvertFrom-Json).state -eq 'failed') 'SK1b genuinely unused skill state is failed'
    "$checks launcher checks passed (isolated fake runner; no model calls)."
} finally {
    $env:PATH = $savedPath
    $env:HERDR_SESSION = $savedSession
    # Deliberately retain fixture evidence in a uniquely created temporary directory.
    "Fixture: $fixture"
}
