# Read-only remote worker snapshot. Dot-sourcing never opens a connection.
if (!(Get-Variable BoardRemoteCache -Scope Script -ErrorAction SilentlyContinue)) { $script:BoardRemoteCache=@{} }

function Get-BoardRemoteReceipts($Scope) {
    if (!$Scope.Session -or !$Scope.LogRoot -or $env:HERDR_BOARD_REMOTE_ALIAS -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$' -or $env:HERDR_BOARD_REMOTE_HOST -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,62}$') { return }
    foreach($file in @(Get-ChildItem -LiteralPath $Scope.LogRoot -Filter '*-dispatch.json' -File -ErrorAction SilentlyContinue)) {
        if($file.BaseName -notmatch '^([A-Za-z0-9][A-Za-z0-9_-]*)-dispatch$'){continue}
        $id=$Matches[1]
        try{$r=[IO.File]::ReadAllText($file.FullName)|ConvertFrom-Json -ErrorAction Stop}catch{continue}
        $batch=$null
        if($r.host -cne $env:HERDR_BOARD_REMOTE_ALIAS){
            if($r.host -or $r.remote -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]{0,100}$' -or !$r.date){continue}
            $batch=[string]$r.remote
        }
        if($r.cardSha -notmatch '^[A-Fa-f0-9]{64}$' -or $r.card -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$'){continue}
        if($id -ne $r.card -and !$id.EndsWith('-'+$r.card,[StringComparison]::OrdinalIgnoreCase)){continue}
        try{$at=[DateTimeOffset]::Parse($(if($batch){$r.date}else{$r.time}))}catch{continue}
        if($r.session -and $r.session -ne $Scope.Session){continue}
        [pscustomobject]@{Id=$id;Card=[string]$r.card;Sha=[string]$r.cardSha;Time=$at.ToString('o');Batch=$batch;Model=[string]$r.model;Effort=[string]$r.effort}
    }
}

# This function is serialized into the fixed remote PowerShell command. Fixture
# arguments exist only for deterministic local verification; live calls omit them.
function Invoke-BoardRemoteProbe($Request,[string]$FixtureRoot,$FixtureProcesses,[string]$FixtureMachine) {
    $ErrorActionPreference='Stop'
    $machine=if($FixtureMachine){$FixtureMachine}else{[Environment]::MachineName}
    if($machine -ine $Request.Machine){throw 'Remote hostname mismatch'}
    $root=if($FixtureRoot){[IO.Path]::GetFullPath($FixtureRoot)}else{Join-Path $env:USERPROFILE 'DesktopWorker\cards'}
    $root=[IO.Path]::GetFullPath($root).TrimEnd('\','/')
    $dirs=@($root)+@(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Where-Object { !($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | ForEach-Object FullName)
    $processes=if($null -ne $FixtureProcesses){@($FixtureProcesses)}else{@(Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,Name,CommandLine,CreationDate -OperationTimeoutSec 5)}
    $rows=@();$now=[DateTimeOffset]::Now
    foreach($receipt in $Request.Receipts){
        $receiptDirs=if($receipt.Batch){@($dirs|Where-Object {$_ -ieq (Join-Path $root $receipt.Batch)})}else{$dirs}
        $candidates=@(foreach($dir in $receiptDirs){$p=Join-Path $dir ('card-'+$receipt.Id+'.md');if(Test-Path -LiteralPath $p -PathType Leaf){Get-Item -LiteralPath $p}})
        $candidates=@($candidates | Where-Object { !($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -and (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash -eq $receipt.Sha })
        if($candidates.Count -ne 1){continue}
        $cardFile=$candidates[0];$reader=[IO.File]::OpenText($cardFile.FullName)
        try{$title=[string]$reader.ReadLine()}finally{$reader.Dispose()}
        $title=($title -replace '^#+\s*','' -replace '[\x00-\x1f\x7f-\x9f]',' ').Trim()
        if($title.Length -gt 160){$title=$title.Substring(0,160)}
        $states=@(foreach($dir in $dirs){foreach($sf in @(Get-ChildItem -LiteralPath $dir -Filter 'exec-*.state.json' -File -ErrorAction SilentlyContinue)){
            if($sf.Attributes -band [IO.FileAttributes]::ReparsePoint){continue}
            try{$s=[IO.File]::ReadAllText($sf.FullName)|ConvertFrom-Json -ErrorAction Stop}catch{continue}
            if($s.schema -ne 1 -or $s.session -ne $Request.Session -or $s.machine -ine $machine -or $s.card -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$'){continue}
            if($s.card -notin @($receipt.Id,$receipt.Card) -or !$s.cardPath){continue}
            try{$cp=[IO.Path]::GetFullPath($s.cardPath)}catch{continue}
            if($cp -ine $cardFile.FullName){continue}
            if(($sf.BaseName -replace '\.state$','') -notmatch '^exec-[A-Za-z0-9][A-Za-z0-9_-]*$'){continue}
            $s
        }})
        # One receipt can have retries; newest valid lifecycle is the displayed run.
        $state=$states | Sort-Object startedAt -Descending | Select-Object -First 1
        $started=[DateTimeOffset]::Parse($receipt.Time);$finished=$null;$status='ended';$workerPid=$null;$code=$null;$child=$null
        $model=if($receipt.Model -match '^[A-Za-z0-9][A-Za-z0-9./:_-]{0,100}$'){[string]$receipt.Model}else{$null}
        $effort=if($receipt.Effort -match '^(minimal|low|medium|high|xhigh|max|ultra)$'){[string]$receipt.Effort}else{$null}
        if($state){
            try{$started=[DateTimeOffset]::Parse($state.startedAt)}catch{continue}
            if($state.model -match '^[A-Za-z0-9][A-Za-z0-9./:_-]{0,100}$'){$model=[string]$state.model}
            if($state.effort -match '^(minimal|low|medium|high|xhigh|max|ultra)$'){$effort=[string]$state.effort}
            if($state.state -in 'done','failed','ended','cancelled'){
                try{$finished=[DateTimeOffset]::Parse($state.finishedAt)}catch{continue}
                if($finished -lt $started -or $finished -gt $now.AddMinutes(5)){continue}
                $status=[string]$state.state;$code=$state.exitCode
                if($status -eq 'done' -and ($null -eq $code -or [string]$code -ne '0')){continue}
                if($status -eq 'failed' -and ($null -eq $code -or [string]$code -notmatch '^-?\d+$' -or [string]$code -eq '0')){continue}
            }elseif($state.state -eq 'working'){
                $wrapper=$processes|Where-Object { $_.ProcessId -eq $state.wrapperPid -and $_.Name -match '^(pwsh|powershell)\.exe$' -and $_.CreationDate -and [Math]::Abs((([DateTimeOffset]$_.CreationDate)-$started).TotalSeconds) -le 10 }|Select-Object -First 1
                if($wrapper){$child=$processes|Where-Object {$_.ParentProcessId -eq $wrapper.ProcessId -and $_.Name -eq 'codex.exe' -and $_.CreationDate -ge $wrapper.CreationDate -and $_.CommandLine -match '^\s*(?:"[^"]*codex\.exe"|[^\s"]*codex\.exe)\s+exec(?:\s|$)'}|Select-Object -First 1
                    if($child){$status='working';$workerPid=$child.ProcessId}}
            }else{continue}
        }else{
            # Legacy attribution requires the exact card hash and exact sibling
            # run script plus -Card token, followed by a live codex exec child.
            $batch=($receipt.Id -replace ('-'+[regex]::Escape($receipt.Card)+'$'),'')
            $run=Join-Path $cardFile.DirectoryName ('run-'+$(if($receipt.Batch){$receipt.Card}else{$batch})+'.ps1')
            foreach($wrapper in $processes){
                if($wrapper.Name -notmatch '^(pwsh|powershell)\.exe$'){continue}
                $argv=@([regex]::Matches([string]$wrapper.CommandLine,'"[^"]*"|\S+')|ForEach-Object {$_.Value.Trim('"')})
                $fi=[Array]::IndexOf($argv,'-File');$ci=[Array]::IndexOf($argv,'-Card')
                if($fi -lt 0 -or $fi+1 -ge $argv.Count -or $argv[$fi+1] -ine $run){continue}
                if(!$receipt.Batch -and $ci -lt 0){continue}
                if($ci -ge 0 -and ($ci+1 -ge $argv.Count -or $argv[$ci+1] -cne $receipt.Card)){continue}
                $child=$processes|Where-Object {$_.ParentProcessId -eq $wrapper.ProcessId -and $_.Name -eq 'codex.exe' -and $_.CreationDate -ge $wrapper.CreationDate -and $_.CommandLine -match '^\s*(?:"[^"]*codex\.exe"|[^\s"]*codex\.exe)\s+exec(?:\s|$)'}|Select-Object -First 1
                if($child){$status='working';$workerPid=$child.ProcessId;$started=[DateTimeOffset]$wrapper.CreationDate;break}
            }
        }
        if($status -eq 'working' -and $child){
            $tokens=@([regex]::Matches([string]$child.CommandLine,'(?:[^\s"]|"[^"]*")+')|ForEach-Object {$_.Value.Trim('"')})
            for($i=1;$i -lt $tokens.Count;$i++){
                $token=$tokens[$i]
                if($token -eq '--'){break}
                if($token -eq 'exec'){continue}
                if($token -notmatch '^-'){break}
                $value=if($i+1 -lt $tokens.Count){$tokens[$i+1]}else{$null}
                if($token -match '^(?:-m|--model)=(.+)$'){$value=$Matches[1];$token='--model'}
                elseif($token -match '^--config=(.+)$'){$value=$Matches[1];$token='--config'}
                elseif($token -cin '-m','--model','-c','--config'){$i++}
                if($token -cin '-m','--model' -and $value -match '^[A-Za-z0-9][A-Za-z0-9./:_-]{0,100}$'){$model=$value}
                if($token -cin '-c','--config' -and $value -match '^model_reasoning_effort=["'']?(minimal|low|medium|high|xhigh|max|ultra)["'']?$'){$effort=$Matches[1]}
                if($token -cin '-C','--cd','-s','--sandbox','-a','--ask-for-approval','-o','--output-last-message','--output-schema','-p','--profile','--add-dir','--enable','--disable'){$i++}
            }
        }
        $elapsed=if($finished){$finished-$started}else{$now-$started}
        $rows+=[pscustomobject]@{Card=$receipt.Id;Title=$title;State=$status;Minutes=[Math]::Max(0,[int][Math]::Floor($elapsed.TotalMinutes));MinutesEstimated=(!$state);CompletedAt=$(if($finished){$finished.ToString('o')}else{$null});Pid=$workerPid;ExitCode=$code;Model=$model;Effort=$effort}
    }
    [pscustomobject]@{Machine=$machine;Session=$Request.Session;Rows=@($rows)}
}

function Start-BoardRemoteQuery($Request) {
    $payload=($Request|ConvertTo-Json -Depth 5 -Compress).Replace("'","''")
    $source=${function:Invoke-BoardRemoteProbe}.ToString() -replace '(?m)^\s*#.*$',''
    # Windows OpenSSH invokes cmd.exe remotely (8191 character command limit).
    # The fixed stub expands a Base64 Deflate payload without remote file writes.
    $body='function f {'+$source+'}; $q='''+$payload+'''|ConvertFrom-Json; f $q | ConvertTo-Json -Depth 6 -Compress'
    $stream=New-Object IO.MemoryStream
    $zip=New-Object IO.Compression.DeflateStream($stream,[IO.Compression.CompressionMode]::Compress,$true)
    $bytes=[Text.Encoding]::UTF8.GetBytes($body);$zip.Write($bytes,0,$bytes.Length);$zip.Dispose()
    $compressed=[Convert]::ToBase64String($stream.ToArray());$stream.Dispose()
    $bootstrap='[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); & ([scriptblock]::Create(([IO.StreamReader]::new([IO.Compression.DeflateStream]::new([IO.MemoryStream]::new([Convert]::FromBase64String('''+$compressed+''')),[IO.Compression.CompressionMode]::Decompress))).ReadToEnd()))'
    $si=New-Object Diagnostics.ProcessStartInfo
    $si.FileName='ssh.exe';$si.Arguments='-n -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=5 -o ServerAliveCountMax=1 '+$env:HERDR_BOARD_REMOTE_ALIAS+' powershell.exe -NoProfile -NonInteractive -Command \"'+$bootstrap+'\"'
    if($si.Arguments.Length -gt 7500){throw 'Remote dispatch scope exceeds safe command length'}
    $si.UseShellExecute=$false;$si.CreateNoWindow=$true;$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
    $p=New-Object Diagnostics.Process;$p.StartInfo=$si
    if(!$p.Start()){throw 'SSH start failed'}
    [pscustomobject]@{Process=$p;Out=$p.StandardOutput.ReadToEndAsync();Err=$p.StandardError.ReadToEndAsync();Started=[DateTimeOffset]::Now}
}

function Get-BoardRemoteWorkers($Scope) {
    $receipts=@(Get-BoardRemoteReceipts $Scope)
    $answer=[pscustomobject]@{Enabled=($receipts.Count -gt 0);Available=$false;Pending=$false;Stale=$false;Active=@();Finished=@();Error=$null}
    if(!$answer.Enabled){return $answer}
    $key=$Scope.Session+'|'+[IO.Path]::GetFullPath($Scope.LogRoot)
    if(!$script:BoardRemoteCache.ContainsKey($key)){$script:BoardRemoteCache[$key]=@{Last=[DateTimeOffset]::MinValue;Rows=@();Available=$false;Error=$null;Job=$null;Bindings=@{};Coverage=@{}}}
    $cache=$script:BoardRemoteCache[$key];$now=[DateTimeOffset]::Now
    $bindings=@{};foreach($receipt in $receipts){$bindings[$receipt.Id]=$receipt|ConvertTo-Json -Compress}
    if(!$cache.Bindings){$cache.Bindings=@{}}
    if(!$cache.Coverage){$cache.Coverage=@{}}
    # Receipt additions do not invalidate other workers. Changed/removed exact
    # dispatch identities are dropped before either displaying or accepting rows.
    $cache.Rows=@($cache.Rows|Where-Object {$bindings.ContainsKey($_.Card) -and $cache.Bindings[$_.Card] -ceq $bindings[$_.Card]})
    foreach($id in @($cache.Coverage.Keys)){if(!$bindings.ContainsKey($id) -or $cache.Coverage[$id] -cne $bindings[$id]){$cache.Coverage.Remove($id)}}
    $cache.Bindings=$bindings
    if($cache.Job){
        $job=$cache.Job
        $expired=($now-$job.Started).TotalSeconds -gt 20
        if($expired){$cache.Available=$false;$cache.Error='Remote query timeout';$cache.Rows=@()}
        if($job.Process.HasExited -and $job.Out.IsCompleted -and $job.Err.IsCompleted){
            try{
                if($expired){throw 'Remote response arrived after deadline'}
                if($job.Process.ExitCode -ne 0){throw 'SSH query failed'}
                $data=$job.Out.Result|ConvertFrom-Json -ErrorAction Stop
                if($data.Machine -ine $env:HERDR_BOARD_REMOTE_HOST -or $data.Session -ne $Scope.Session){throw 'Remote identity mismatch'}
                $accepted=@{};foreach($id in @($cache.QueryBindings.Keys)){if($bindings.ContainsKey($id) -and $cache.QueryBindings[$id] -ceq $bindings[$id]){$accepted[$id]=$bindings[$id];$cache.Coverage[$id]=$bindings[$id]}}
                $retained=@($cache.Rows|Where-Object {!$accepted.ContainsKey($_.Card)})
                $cache.Rows=$retained+@($data.Rows|Where-Object {$accepted.ContainsKey($_.Card) -and $_.State -in 'working','ended','done','failed','cancelled'})
                $cache.Available=$true;$cache.Error=$null
            }catch{$cache.Available=$false;$cache.Rows=@();$cache.Error=$(if($expired){'Remote query timeout'}else{'Remote snapshot unavailable'})}
            $cache.Last=$now;$job.Process.Dispose();$cache.Job=$null
        }
    }
    if(!$cache.Job -and ($now-$cache.Last).TotalSeconds -ge 30){
        try{$cache.QueryBindings=$bindings.Clone();$cache.Job=Start-BoardRemoteQuery ([pscustomobject]@{Session=$Scope.Session;Machine=$env:HERDR_BOARD_REMOTE_HOST;Receipts=$receipts})}catch{$cache.Last=$now;$cache.Available=$false;$cache.Error='Remote query could not start'}
    }
    $unqueried=@($bindings.Keys|Where-Object {$cache.Coverage[$_] -cne $bindings[$_]})
    $answer.Available=$cache.Available;$answer.Pending=($null -ne $cache.Job -or (!$cache.Error -and $unqueried.Count -gt 0));$answer.Error=$cache.Error
    $answer.Stale=[bool]($cache.Error -or (!$cache.Available -and !$answer.Pending) -or ($cache.Available -and ($now-$cache.Last).TotalSeconds -gt 90))
    $rows=@(foreach($r in $cache.Rows){
        if($r.Card -notin @($receipts.Id)){continue}
        $r|Add-Member -NotePropertyMembers @{Agent='codex';Remote=$true;Device=[pscustomobject]@{Name=$env:HERDR_BOARD_REMOTE_HOST};Stale=$answer.Stale;Root=$null;LogKind='remote';LogPath=$null} -Force
        $r
    })
    if(!$answer.Stale){$answer.Active=@($rows|Where-Object State -eq 'working')}
    $answer.Finished=@($rows|Where-Object State -ne 'working')
    $answer
}
