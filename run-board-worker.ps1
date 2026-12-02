# Run in a hidden PS7 process; the caller should run check-card.ps1 first.
# Retry with a new -RunId; old output is never replaced.
# -Remote is standalone on the configured remote host ($env:HERDR_BOARD_REMOTE_HOST), for the user's DesktopWorker/cards.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$CardPath,
    [string]$Session,
    [string]$LogRoot,
    [string]$PromptPath,
    [string]$WorkingDirectory,
    [switch]$Remote,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_.:/-]{0,95}$')][string]$Model,
    [Parameter(Mandatory)][ValidateSet('minimal','low','medium','high','xhigh')][string]$Effort,
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]{0,95}$')][string]$RunId,
    [ValidateSet('default','fast')][string]$Tier = 'default'
)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'run-board-worker.ps1 requires PowerShell 7 (pwsh).' }
if ($Remote) {
    $expectedHost = if ($env:HERDR_BOARD_REMOTE_HOST) { $env:HERDR_BOARD_REMOTE_HOST } else { 'EXAMPLE-PC' }
    if ([Environment]::MachineName -ine $expectedHost) { throw "Remote mode is restricted to $expectedHost." }
    if (!$PSBoundParameters.ContainsKey('Session') -or $Session -cnotmatch '^space-[A-Za-z0-9][A-Za-z0-9_-]{0,63}$') { throw 'Remote mode requires an explicit safe -Session space-<name>.' }
} else {
    . "$PSScriptRoot\board-usage.ps1"
    . "$PSScriptRoot\board-scope.ps1"
    if (!$Session) { $Session = $env:HERDR_SESSION }
    if (!$Session) { throw 'Specify -Session or HERDR_SESSION; no shared room fallback is allowed.' }
    $ctxScript = Join-Path $PSScriptRoot 'session-context.ps1'
    if (Test-Path -LiteralPath $ctxScript -PathType Leaf) {
        . $ctxScript
        $context = Get-WorkHerdrContext -Session $Session
    } else {
        $resolvedLogRoot = if ($LogRoot) { $LogRoot } else { Join-Path $PSScriptRoot 'logs' }
        $context = [pscustomobject]@{ Session=$Session; DefinitionPath=$null; LogRoot=$resolvedLogRoot; SocketPath=$null }
    }
    if ($context.DefinitionPath -and !(Test-Path -LiteralPath $context.DefinitionPath -PathType Leaf)) { throw 'Room definition does not exist.' }
    if (!(Test-Path -LiteralPath $context.LogRoot -PathType Container)) { throw 'Room log directory does not exist.' }
}
if (![IO.Path]::IsPathFullyQualified($CardPath)) { throw 'CardPath must be absolute.' }
$cardFile = Get-Item -LiteralPath $CardPath
if ($cardFile.PSIsContainer -or $cardFile.Name -cnotmatch '^card-([A-Za-z0-9][A-Za-z0-9_-]{0,95})\.md$') { throw 'Expected an existing card-<safeid>.md file.' }
$card = $Matches[1]
$CardPath = $cardFile.FullName
if ($Remote) {
    $remoteHome = [Environment]::GetFolderPath('UserProfile')
    $remoteRoot = [IO.Path]::GetFullPath((Join-Path $remoteHome 'DesktopWorker/cards'))
    $cardDirectory = $cardFile.Directory
    $directCard = $cardDirectory.FullName -ieq $remoteRoot
    $batchCard = $cardDirectory.Parent -and $cardDirectory.Parent.FullName -ieq $remoteRoot -and $cardDirectory.Name -cmatch '^[A-Za-z0-9][A-Za-z0-9_-]{0,95}$'
    if (!$directCard -and !$batchCard) { throw 'Remote card must be directly in the current user DesktopWorker/cards or one safe immediate batch directory.' }
    # Reject links at every component, so a junction cannot redirect writes.
    $component = $cardFile
    while ($component) {
        if ($component.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Remote card path must not contain reparse points.' }
        $component = if ($component -is [IO.FileInfo]) { $component.Directory } else { $component.Parent }
    }
    $context = [pscustomobject]@{ Session=$Session; LogRoot=$cardDirectory.FullName; SocketPath=$null }
    $cardText = Get-Content -LiteralPath $CardPath -Raw -Encoding utf8
    foreach ($tag in [regex]::Matches($cardText, '(?m)^[ \t]*작업실[ \t]*:[ \t]*([^\r\n]+)')) {
        $declaredRoom = $tag.Groups[1].Value.Trim()
        if ($declaredRoom -notin $Session,$Session.Substring(6)) { throw 'Card ownership metadata does not match the selected room.' }
    }
} else {
    $localRoot = ConvertTo-BoardPath $context.LogRoot
    $sharedRoot = ConvertTo-BoardPath (Join-Path $PSScriptRoot 'logs')
    $cardRoot = ConvertTo-BoardPath $cardFile.DirectoryName
    if ($cardRoot -notin $localRoot,$sharedRoot) { throw 'CardPath must be directly in this room logs or WorkHerdr shared logs.' }
    $scope = New-BoardWorkerScope -LogRoot $localRoot -Session $context.Session -SharedLogRoot $sharedRoot
    $declaredRoom = Get-BoardCardRoom $scope $cardRoot $card
    if ($declaredRoom -and $declaredRoom -ne $context.Session) { throw 'Card ownership metadata does not match the selected room.' }
}
if (!$RunId) { $RunId = $card }
if (!$WorkingDirectory) { $WorkingDirectory = $cardFile.DirectoryName }
$workdir = Get-Item -LiteralPath $WorkingDirectory
if (!$workdir.PSIsContainer) { throw 'WorkingDirectory must be an existing directory.' }
$cardRaw = Get-Content -LiteralPath $CardPath -Raw -Encoding utf8
$prompt = if ($PromptPath) { Get-Content -LiteralPath $PromptPath -Raw -Encoding utf8 } else { $cardRaw }
if ([string]::IsNullOrWhiteSpace($prompt)) { throw 'Prompt must not be empty.' }
$skillMatch = [regex]::Match($cardRaw, '(?m)^[ \t]*(?:-[ \t]*)?스킬[ \t]*:[ \t]*([^\r\n]+)')
$sourceMatch = [regex]::Match($cardRaw, '(?m)^[ \t]*(?:-[ \t]*)?원본[ \t]*:[ \t]*([^\r\n]+)')
$declaredSkillRaw = if ($skillMatch.Success) { $skillMatch.Groups[1].Value.Trim() } else { $null }
$declaredSource = if ($sourceMatch.Success) { $sourceMatch.Groups[1].Value.Trim() } else { $null }
$declaredSkill = $null
$requiredSkills = [Collections.Generic.List[string]]::new()
$requiresSkill = $false
if ($declaredSkillRaw) {
    $inlineSourceMatch = [regex]::Match($declaredSkillRaw, '(?:^|\s*·\s*)원본[ \t]*:[ \t]*(.+)$')
    if ($inlineSourceMatch.Success -and (!$declaredSource -or $declaredSource -match '^<[^>]+>$')) {
        $declaredSource = $inlineSourceMatch.Groups[1].Value.Trim()
    }
    $skillCut = ([regex]::Split($declaredSkillRaw, '(?:\s+·\s+|\s*·?\s*원본\s*:)'))[0].Trim()
    $skillCut = ($skillCut -replace '\s*·\s*$', '').Trim()
    $declaredSkill = $skillCut
    if ($skillCut -and $skillCut -notmatch '^(?i)(?:없음|해당\s*없음|none)(?:$|[\s(\-—–:,/·])') {
        foreach ($seg in @($skillCut -split '[,()/+·]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
            if ($seg -match '^(?i)(?:없음|해당\s*없음|none)(?:$|[\s\-—–:])') { continue }
            foreach ($sm in [regex]::Matches($seg, '(?<![A-Za-z0-9_-])[a-z][a-z0-9_-]{1,63}(?![A-Za-z0-9_-])')) {
                if ($sm.Value -notin $requiredSkills) { $requiredSkills.Add($sm.Value) }
            }
        }
        if ($requiredSkills.Count -gt 0) { $requiresSkill = $true }
    }
}
if ($declaredSkill -or $declaredSource) {
    $enforceLines = [Collections.Generic.List[string]]::new()
    $enforceLines.Add('[WorkHerdr 스킬·원본 강제]')
    if ($declaredSkill) { $enforceLines.Add("- 지정 스킬: $declaredSkill") }
    if ($declaredSource) { $enforceLines.Add("- 지정 원본: $declaredSource") }
    $enforceLines.Add('반드시 먼저 해당 스킬 파일을 읽고 그 절차를 따를 것, 원본을 먼저 열어 볼 것. 결과 끝에 ''사용한 스킬: <스킬명>''을 반드시 적을 것.')
    $prompt = ($enforceLines -join [Environment]::NewLine) + [Environment]::NewLine + [Environment]::NewLine + $prompt
}
$declaredResultPaths = [Collections.Generic.List[string]]::new()
foreach ($rLine in ($cardRaw -split '\r?\n')) {
    if ($rLine -notmatch '^[ \t]*(?:-[ \t]*)?(?:끝\s*조건|결과)[ \t]*:[ \t]*(.+)$') { continue }
    foreach ($rm in [regex]::Matches($Matches[1], '(?i)([A-Z]:[\\/][^`"<>|\r\n]*?\.(?:md|txt|json|csv|html))(?=[\s`"'',;)\]]|$)')) {
        $rp = $rm.Groups[1].Value
        if ($rp -notmatch '(?i)(?:^|[-_\\])(?:input|prompt|source|card-)(?:[-_.]|$)' -and $rp -notin $declaredResultPaths) {
            $declaredResultPaths.Add($rp)
        }
    }
}
$runner = Get-Command codex -CommandType Application,ExternalScript -ErrorAction Stop | Select-Object -First 1
$stdoutPath = Join-Path $context.LogRoot "exec-$RunId.jsonl"
$stderrPath = Join-Path $context.LogRoot "exec-$RunId.err"
$statePath = Join-Path $context.LogRoot "exec-$RunId.state.json"
$decisionPath = Join-Path $context.LogRoot "exec-$RunId.decision.json"
$lockPath = Join-Path $context.LogRoot "exec-card-$card.lock"
$lock = $null
$reservation = $null
$reservationPath = Join-Path $context.LogRoot "exec-$RunId.run.lock"
$claimed = $false
$record = $null
$exitCode = 1
$utf8 = [Text.UTF8Encoding]::new($false)
function Write-WorkerState {
    $temporary = "$statePath.$PID.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temporary, ($record | ConvertTo-Json -Compress), $utf8)
        [IO.File]::Move($temporary, $statePath, $true)
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

# A noninteractive exec has no universal input-needed event. Only accept a
# worker's explicit scoped report; do not infer a decision from stderr or prose.
function Add-WorkerDecision {
    if (!(Test-Path -LiteralPath $decisionPath -PathType Leaf)) { return }
    $item=Get-Item -LiteralPath $decisionPath
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint -or $item.Length -gt 8192) { return }
    try { $d=[IO.File]::ReadAllText($decisionPath)|ConvertFrom-Json -ErrorAction Stop } catch { return }
    if ($d.schema -ne 1 -or $d.session -cne $context.Session -or $d.card -cne $card -or $d.runId -cne $RunId -or $d.state -notin 'blocked','input_needed') { return }
    $question=([string]$d.question -replace '[\x00-\x1f\x7f-\x9f]',' ').Trim()
    if (!$question -or $question.Length -gt 500) { return }
    $targets=@(Get-ChildItem -LiteralPath $context.LogRoot -File -Filter '*-decisions.md' | Where-Object { !($_.Attributes -band [IO.FileAttributes]::ReparsePoint) })
    if ($targets.Count -ne 1) { return }
    $target=$targets[0].FullName
    $marker="## Q-worker-$RunId (상태: pending)"
    for($attempt=0;$attempt -lt 8;$attempt++){
        $stream=$null
        try{
            $stream=[IO.File]::Open($target,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
            $reader=[IO.StreamReader]::new($stream,$utf8,$true,1024,$true)
            try{$existing=$reader.ReadToEnd()}finally{$reader.Dispose()}
            if($existing.Contains($marker)){return $true}
            $stream.Seek(0,[IO.SeekOrigin]::End)|Out-Null
            $question=$question.Replace('<','&lt;').Replace('>','&gt;')
            $entry=[Environment]::NewLine+[Environment]::NewLine+$marker+[Environment]::NewLine+"- 카드: $card / 실행: $RunId"+[Environment]::NewLine+"- 입력 필요: $question"+[Environment]::NewLine
            $bytes=$utf8.GetBytes($entry);$stream.Write($bytes,0,$bytes.Length);$stream.Flush()
            return $true
        }catch [IO.IOException]{Start-Sleep -Milliseconds 100}finally{if($stream){$stream.Dispose()}}
    }
}

try {
    # OS exclusive handle plus CreateNew also rejects stale locks conservatively.
    $lock = [IO.File]::Open($lockPath, 'CreateNew', 'Write', 'None')
    foreach ($path in @($stdoutPath,$stderrPath,$statePath,$decisionPath,(Join-Path $context.LogRoot "exec-$RunId.log"),(Join-Path $context.LogRoot "exec-$RunId.reviewed"))) {
        if (Test-Path -LiteralPath $path) { throw "Run output already exists: $path. Use a new -RunId." }
    }
    # Reserve the ID before starting. CreateNew prevents races between cards sharing a RunId.
    $reservation = [IO.File]::Open($reservationPath, 'CreateNew', 'Write', 'None')
    $claimed = $true
    $record = [ordered]@{
        schema=1; session=$context.Session; card=$card; cardPath=$CardPath
        wrapperPid=$PID; startedAt=[DateTime]::UtcNow.ToString('o'); finishedAt=$null
        state='working'; exitCode=$null; machine=[Environment]::MachineName; model=$Model; effort=$Effort
    }
    Write-WorkerState
    $env:HERDR_WORKER_DECISION_PATH = $decisionPath
    $env:HERDR_WORKER_RUN_ID = $RunId
    $env:HERDR_WORKER_CARD = $card
    $env:HERDR_SESSION = $context.Session
    $env:HERDR_SOCKET_PATH = $context.SocketPath
    # A worker may make a typed decision report, not grant itself approval.
    if (!$Remote -and @(Get-ChildItem -LiteralPath $context.LogRoot -File -Filter '*-decisions.md' | Where-Object { !($_.Attributes -band [IO.FileAttributes]::ReparsePoint) }).Count -eq 1) {
        $prompt += [Environment]::NewLine+[Environment]::NewLine+'[WorkHerdr decision-report protocol] If this task cannot continue without a human decision, do not assume approval. Write one UTF-8 JSON object to the path in HERDR_WORKER_DECISION_PATH using schema=1, session=HERDR_SESSION, card=HERDR_WORKER_CARD, runId=HERDR_WORKER_RUN_ID (use environment variable values), state="blocked" or "input_needed", and question (at most 500 characters). Then finish this turn; the wrapper appends the question to the room decision file. This protocol never authorizes additional actions.'
    }
    $OutputEncoding = $utf8
    [Console]::OutputEncoding = $utf8
    # Native stderr must remain a separate stream even when the runner exits nonzero.
    $PSNativeCommandUseErrorActionPreference = $false
    $LASTEXITCODE = 0
    $runStartedUtc = [DateTime]::UtcNow
    $prompt | & $runner.Source exec --json --skip-git-repo-check -m $Model -c "model_reasoning_effort=$Effort" -c "service_tier=$Tier" -C $workdir.FullName - 1> $stdoutPath 2> $stderrPath
    $exitCode = $LASTEXITCODE
    $record.state = if ($exitCode -eq 0) { 'done' } else { 'failed' }
    if (!$Remote -and (Add-WorkerDecision)) { $record.decisionPending=$true; $record.state='blocked' }

    # SK1 post-exit enforcement: detect missing result file, zero-work bailout, or declared skill marked '없음'.
    if ($record.state -eq 'done') {
        $enforceFail = $null
        $resultTexts = [Collections.Generic.List[string]]::new()
        if ($declaredResultPaths.Count -gt 0) {
            $freshFound = $false
            foreach ($rp in $declaredResultPaths) {
                if (Test-Path -LiteralPath $rp -PathType Leaf) {
                    $fi = Get-Item -LiteralPath $rp -ErrorAction SilentlyContinue
                    if ($fi -and $fi.Length -gt 0 -and $fi.LastWriteTimeUtc -ge $runStartedUtc.AddSeconds(-2)) {
                        $freshFound = $true
                        try { $resultTexts.Add([IO.File]::ReadAllText($rp, $utf8)) } catch {}
                    }
                }
            }
            if (!$freshFound) { $enforceFail = "결과 파일 미생성 ($($declaredResultPaths -join ', '))" }
        }
        $stdoutFile = Get-Item -LiteralPath $stdoutPath -ErrorAction SilentlyContinue
        $stdoutText = if ($stdoutFile -and $stdoutFile.Length -gt 0) { try { [IO.File]::ReadAllText($stdoutPath, $utf8) } catch { '' } } else { '' }
        if (!$enforceFail -and $stdoutFile -and $stdoutFile.Length -lt 2048 -and
            $stdoutText -match '수행하지\s*못했습니다|실행하지\s*못했습니다|완료로\s*보고하지|진행하지\s*않겠습니다|실행하지\s*않겠습니다') {
            $enforceFail = '무작업 종료 감지'
        }
        if (!$enforceFail -and $requiresSkill) {
            $resultCombined = $resultTexts -join "`n"
            $ownOutput = $resultCombined
            if ([string]::IsNullOrWhiteSpace($ownOutput) -and $stdoutText) {
                $agentMsgs = [Collections.Generic.List[string]]::new()
                foreach ($jLine in ($stdoutText -split '\r?\n')) {
                    if ($jLine -notmatch '"agent_message"') { continue }
                    try {
                        $ev = $jLine | ConvertFrom-Json -ErrorAction Stop
                        if ($ev.item -and $ev.item.type -eq 'agent_message' -and $ev.item.text) { $agentMsgs.Add([string]$ev.item.text) }
                    } catch {}
                }
                $ownOutput = $agentMsgs -join "`n"
            }
            $explicitNone = $ownOutput -match '사용한\s*스킬\s*:\s*(?:없음|none)(?=[\s.,\\"`''(\r\n]|$)'
            $skillEvidence = $false
            foreach ($reqSk in $requiredSkills) {
                $escSk = [regex]::Escape($reqSk)
                $readSkillMd = $stdoutText -match "(?i)(?:[\\/]|$escSk[\\/])SKILL\.md" -and $stdoutText -match "(?i)(?<![A-Za-z0-9_-])$escSk(?![A-Za-z0-9_-])"
                $mentionedInLogOrResult = ($stdoutText -match "(?i)(?<![A-Za-z0-9_-])$escSk(?![A-Za-z0-9_-])") -or ($resultCombined -match "(?i)(?<![A-Za-z0-9_-])$escSk(?![A-Za-z0-9_-])")
                if ($readSkillMd -or $mentionedInLogOrResult) {
                    $skillEvidence = $true
                    break
                }
            }
            if ($explicitNone -or !$skillEvidence) {
                $enforceFail = "지정 스킬 미사용 ($($requiredSkills -join ', '))"
            }
        }
        if ($enforceFail) {
            $record.state = 'failed'
            $record.reason = '스킬 미사용/무작업'
            $record.enforceDetail = $enforceFail
            $exitCode = 2
            [IO.File]::AppendAllText($stderrPath, "[SK1] 스킬 미사용/무작업: $enforceFail$([Environment]::NewLine)", $utf8)
            if (!$Remote -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'board-workers.ps1') -PathType Leaf)) {
                try {
                    . (Join-Path $PSScriptRoot 'board-workers.ps1')
                    $herdrCmd = if ($env:HERDR_COMMAND) { $env:HERDR_COMMAND } else { 'herdr' }
                    $alertItem = [pscustomobject]@{AlertKey="sk1:$RunId";Kind='codex';CardLabel=$card;Reason="스킬 미사용/무작업 ($enforceFail)"}
                    $null = Send-BoardBlockedAlerts $context.LogRoot @($alertItem) $herdrCmd @('--session',$context.Session) ([DateTimeOffset]::Now)
                } catch {}
            }
        }
    }
} catch {
    if (!$claimed) { throw }
    $record.state = 'failed'
    [IO.File]::AppendAllText($stderrPath, "$($_.Exception.Message)$([Environment]::NewLine)", $utf8)
} finally {
    try {
        if ($claimed) {
            $record.finishedAt = [DateTime]::UtcNow.ToString('o')
            $record.exitCode = $exitCode
            Write-WorkerState
        }
    } finally {
        if ($reservation) { $reservation.Dispose(); [IO.File]::Delete($reservationPath) }
        if ($lock) { $lock.Dispose(); [IO.File]::Delete($lockPath) }
    }
}
exit $exitCode
