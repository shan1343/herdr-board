# Worker ownership is shared by the dashboard and background view.
function Get-BoardSocketSession([string]$Socket) {
    if (!$Socket) { return }
    if ($Socket -match '[/\\]sessions[/\\]([^/\\]+)[/\\][^/\\]+$') { $Matches[1] }
}

function ConvertTo-BoardPath([string]$Path) {
    if (!$Path -or ![IO.Path]::IsPathRooted($Path)) { return }
    try { [IO.Path]::GetFullPath($Path).Replace('/','\').TrimEnd([char[]]@('/','\')) } catch {}
}

function New-BoardWorkerScope([string]$LogRoot,[string]$Session,[string]$SharedLogRoot,[string]$ProjectPath,[string]$CodexSessionsPath) {
    $work='work-herdr'
    $sessionFromPane=if ($env:HERDR_SESSION) { $env:HERDR_SESSION } else { Get-BoardSocketSession $env:HERDR_SOCKET_PATH }
    if (!$SharedLogRoot) { $SharedLogRoot=Join-Path $PSScriptRoot 'logs' }
    $shared=ConvertTo-BoardPath $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SharedLogRoot)
    $rooms=@{}
    $roots=@{}
    $spacesRoot=Join-Path $PSScriptRoot 'spaces'
    foreach ($folder in (Get-ChildItem -LiteralPath $spacesRoot -Directory -ErrorAction SilentlyContinue)) {
        $state=Read-BoardUsageText (Join-Path $folder.FullName 'effective-space.json')
        if (!$state) { continue }
        try { $project=ConvertFrom-Json -InputObject $state -ErrorAction Stop } catch { continue }
        if ($project.Name -ne $folder.Name) { continue }
        $label=$project.Label
        if (!$label) {
            $defText=Read-BoardUsageText (Join-Path $spacesRoot "$($folder.Name).json")
            if ($defText) { try { $label=(ConvertFrom-Json -InputObject $defText -ErrorAction Stop).Label } catch {} }
        }
        $name='space-'+$folder.Name
        $rooms[$name]=[pscustomobject]@{ Name=$folder.Name; Label=$label; Project=$project.CatalogProject; Path=(ConvertTo-BoardPath $project.ProjectPath) }
        $roots[(Join-Path $folder.FullName 'logs')]=$name
    }
    if (!$Session) { $Session=$sessionFromPane }
    if (!$Session) {
        $inferred=Find-BoardProjectSession $rooms (Get-Location).ProviderPath
        $Session=if ($inferred -and $inferred -ne '?') { $inferred } else { $work }
    }
    $projectRoot=ConvertTo-BoardPath $ProjectPath
    if ($projectRoot -and $Session -ne $work) {
        if ($rooms.ContainsKey($Session)) { $rooms[$Session].Path=$projectRoot }
        else { $rooms[$Session]=[pscustomobject]@{ Name=$Session; Project=$null; Path=$projectRoot } }
    }
    if (!$LogRoot) {
        $LogRoot=$roots.Keys | Where-Object { $roots[$_] -eq $Session } | Select-Object -First 1
        if (!$LogRoot) { $LogRoot=$shared }
    }
    $local=ConvertTo-BoardPath $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogRoot)
    if ($local -ne $shared -and !$roots.ContainsKey($local)) { $roots[$local]=$Session }
    if (!$CodexSessionsPath) {
        $codexHome=if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path ([Environment]::GetFolderPath('UserProfile')) '.codex' }
        $CodexSessionsPath=Join-Path $codexHome 'sessions'
    }
    [pscustomobject]@{
        Session=$Session; Work=$work; LogRoot=$local; SharedLogRoot=$shared; Rooms=$rooms; Roots=$roots
        CodexSessionsPath=$CodexSessionsPath; Rollouts=@{}; RolloutsScanned=[DateTime]::MinValue; FileCache=@{}
    }
}

function Find-BoardProjectSession($Rooms,[string]$Cwd) {
    $path=ConvertTo-BoardPath $Cwd
    if (!$path) { return }
    $umbrella=ConvertTo-BoardPath (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent)
    $matches=@(foreach ($room in $Rooms.GetEnumerator()) {
        $root=$room.Value.Path
        # The workspace umbrella is also used by Work and rooms with no project checkout.
        if (!$root -or $root -eq $umbrella) { continue }
        if ($path -eq $root -or $path.StartsWith("$root\",[StringComparison]::OrdinalIgnoreCase)) {
            [pscustomobject]@{ Session=$room.Key; Length=$root.Length }
        }
    })
    if (!$matches.Count) { return }
    $best=($matches | Measure-Object -Property Length -Maximum).Maximum
    $owners=@($matches | Where-Object Length -eq $best)
    if ($owners.Count -eq 1) { return $owners[0].Session }
    # A shared project directory cannot identify either room.
    return '?'
}

function Resolve-BoardRoom($Scope,[string]$Name) {
    if (!$Name) { return }
    $Name=$Name.Trim()
    if ($Name -in 'Work','Work 작업실',$Scope.Work) { return $Scope.Work }
    if ($Name -eq $Scope.Session -or $Scope.Rooms.ContainsKey($Name)) { return $Name }
    $owners=@(foreach ($room in $Scope.Rooms.GetEnumerator()) {
        if ($Name -in $room.Value.Name,$room.Value.Project,$room.Value.Label) { $room.Key }
    })
    if ($owners.Count -eq 1) { return $owners[0] }
    if ($owners.Count -gt 1) { return '?' }
    if ($Name -match '^space-') { return $Name }
    # Tags can also use the space name without its Herdr prefix.
    return "space-$Name"
}

function Get-BoardCardRoom($Scope,[string]$Root,[string]$Card) {
    if ($Card -notmatch '^[\w-]+$') { return }
    $cardText=Read-BoardUsageText (Join-Path $Root "card-$Card.md")
    $tags=@([regex]::Matches($cardText,'(?m)^[ \t]*작업실[ \t]*:[ \t]*([^ \t\r\n][^\r\n]*)') | ForEach-Object { Resolve-BoardRoom $Scope $_.Groups[1].Value } | Sort-Object -Unique)
    if ($tags.Count -eq 1) { return $tags[0] }
    if ($tags.Count -gt 1) { return '?' }
    # Only the structured completion field is an ownership declaration. Body
    # examples and references to other rooms must never move a worker.
    $owners=@(foreach ($line in ($cardText -split '\r?\n')) {
        if ($line -notmatch '^[ \t]*(?:-[ \t]*)?끝 조건[ \t]*:[ \t]*(.+)$') { continue }
        $condition=$Matches[1].Replace('/','\')
        foreach ($entry in $Scope.Roots.GetEnumerator()) {
            $rootPath=ConvertTo-BoardPath $entry.Key
            # Effective-space inventory establishes this state directory;
            # completion artifacts may live in out/ as well as logs/.
            if($Scope.Rooms.ContainsKey($entry.Value) -and (Split-Path $rootPath -Leaf) -eq 'logs'){
                $rootPath=Split-Path $rootPath -Parent
            }
            if ($rootPath -and $condition -match ('(?i)(?<![\w\\:])'+[regex]::Escape($rootPath)+'(?=\\|[\s`"'']|$)')) { $entry.Value }
        }
    })
    $owners=@($owners | Sort-Object -Unique)
    if ($owners.Count -eq 1) { return $owners[0] }
    if ($owners.Count -gt 1) { return '?' }
}

function Resolve-BoardJobCard([string]$Root,[string]$Id,$Cards,[hashtable]$CardsByBaseName) {
    # The optional case-insensitive BaseName index gives the same exact matches without rescanning every card.
    $exact=if($CardsByBaseName){@($CardsByBaseName["card-$Id"] | Where-Object { $_ })}else{@($Cards | Where-Object { $_.BaseName -eq "card-$Id" })}
    if ($exact.Count -eq 1) { return $exact[0] }
    $promptPath=Join-Path $Root "exec-$Id.prompt.txt"
    $prompt=if([IO.File]::Exists($promptPath)){Read-BoardUsageText $promptPath}
    if ($prompt) {
        $normalized=$prompt.Replace('/','\')
        # A plain substring check skips cards the path regex cannot match.
        $referenced=@(@($Cards).Where({
            $cardPath=$_.FullName.Replace('/','\')
            $normalized.IndexOf($cardPath,[StringComparison]::OrdinalIgnoreCase) -ge 0 -and
            $normalized -match ('(?i)(?<![\w\\:])'+[regex]::Escape($cardPath)+'(?=[\s`"'']|$)')
        }))
        if ($referenced.Count -eq 1) { return $referenced[0] }
        if ($referenced.Count -gt 1) { return '?' }
    }
    $prefix=$Id -replace '(?i)-retry(?:-?\d+)?$',''
    $prefixed=@(@($Cards).Where({ $_.BaseName.StartsWith("card-$prefix-",[StringComparison]::OrdinalIgnoreCase) }))
    if ($prefixed.Count -eq 1) { return $prefixed[0] }
    if ($prefixed.Count -gt 1) { return '?' }
}

function Read-BoardWorkerState($Scope,[string]$Root,[string]$Id,[string]$CardPath,[string]$Room,$Logs,[hashtable]$ProcessIndex,$SnapshotAt) {
    if (!$CardPath -or $Room -eq '?') { return }
    $text=Read-BoardUsageText (Join-Path $Root "exec-$Id.state.json")
    if (!$text) { return }
    try { $state=ConvertFrom-Json -InputObject $text -ErrorAction Stop } catch { return }
    $wrapperId=0
    if ($state.schema -ne 1 -or $state.machine -ne [Environment]::MachineName -or
        $state.session -ne $Room -or $state.state -notin 'working','done','failed','blocked' -or
        $state.card -ne ([IO.Path]::GetFileNameWithoutExtension($CardPath).Substring(5)) -or
        (ConvertTo-BoardPath $state.cardPath) -ne (ConvertTo-BoardPath $CardPath) -or
        ![int]::TryParse([string]$state.wrapperPid,[ref]$wrapperId) -or $wrapperId -le 0) { return }
    $started=ConvertTo-BoardUsageDate $state.startedAt
    $finished=ConvertTo-BoardUsageDate $state.finishedAt
    if ($state.state -eq 'blocked' -and $state.decisionPending -ne $true) { return }
    if (!$started -or $started -gt [DateTimeOffset]::Now.AddMinutes(1)) { return }
    if ($state.state -ne 'working') {
        if (!$finished -or $finished -lt $started -or $finished -gt [DateTimeOffset]::Now.AddMinutes(1) -or
            $null -eq $state.exitCode -or $state.exitCode -notmatch '^-?\d+$' -or
            ($state.state -eq 'done' -and [long]$state.exitCode -ne 0) -or
            ($state.state -eq 'failed' -and [long]$state.exitCode -eq 0)) { return }
    }
    # A worker launched after collection cannot be absent from that snapshot yet.
    if ($state.state -eq 'working' -and (!$SnapshotAt -or $started -le $SnapshotAt)) {
        $created=$null
        if ($null -ne $ProcessIndex) {
            $wrapper=$ProcessIndex[[long]$wrapperId]
            if (!$wrapper) { $state.state='stopped' } else { $created=$wrapper.CreationDate }
        } else {
            # Standalone readers have no shared CIM snapshot. Only a confirmed
            # missing PID establishes death; access errors leave liveness unknown.
            $process=$null
            try {
                $process=[Diagnostics.Process]::GetProcessById($wrapperId)
                $created=$process.StartTime
            } catch [ArgumentException] { $state.state='stopped' } catch {} finally {
                if ($process) { $process.Dispose() }
            }
        }
        if ($created) {
            $expected=ConvertTo-BoardUsageDate $state.wrapperStartedAt
            if ($expected) {
                if ([Math]::Abs(($created-$expected.LocalDateTime).TotalMilliseconds) -gt 2) { $state.state='stopped' }
            } elseif ([Math]::Abs(($created-$started.LocalDateTime).TotalSeconds) -gt 10) { $state.state='stopped' }
        }
    }
    if($state.PSObject.Properties['model'] -and [string]$state.model -notmatch '^[A-Za-z0-9][A-Za-z0-9./:_-]{0,127}$'){$state.model=$null}
    if($state.PSObject.Properties['effort'] -and $state.effort -notin 'minimal','low','medium','high','xhigh','max','ultra'){$state.effort=$null}
    $state
}

function Read-BoardWorkerLaunch([string]$Path) {
    # Scope metadata, when provided, belongs at the start of a worker stream.
    try { $stream=[IO.File]::Open($Path,'Open','Read',([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)) }
    catch { return }
    $reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$true)
    try {
        $thread=$null
        for ($i=0; $i -lt 16; $i++) {
            $line=$reader.ReadLine()
            if ($null -eq $line) { break }
            if ($line -notmatch '"(?:cwd|working_directory|herdr_session|space|thread_id)"\s*:') { continue }
            try { $record=ConvertFrom-Json -InputObject $line -ErrorAction Stop } catch { continue }
            if ($record.type -notin $null,'thread.started','session_meta','worker.started') { continue }
            if ($record.type -eq 'thread.started' -and $record.thread_id -match '^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$') {
                $thread=$record.thread_id
            }
            $meta=if ($record.payload) { $record.payload } else { $record }
            $session=if ($meta.herdr_session) { $meta.herdr_session } else { $meta.space }
            $cwd=if ($meta.cwd) { $meta.cwd } else { $meta.working_directory }
            if ($session -or $cwd) { return [pscustomobject]@{ Session=$session; Cwd=$cwd; Thread=$thread } }
        }
        if ($thread) { [pscustomobject]@{ Thread=$thread } }
    } finally { $reader.Dispose() }
}

function Get-BoardRolloutRoom($Scope,[string]$Thread,[IO.FileInfo]$EventLog) {
    if (!$Thread -or !$Scope.Rooms.Count) { return }
    if (!$Scope.Rollouts.ContainsKey($Thread)) {
        # Check normal session directories even when the general index is fresh.
        $days=@($EventLog.CreationTime.Date,$EventLog.LastWriteTime.Date)
        foreach ($day in ($days | Select-Object -Unique)) {
            foreach ($offset in 0,-1,1) {
                $folder=Join-Path $Scope.CodexSessionsPath ($day.AddDays($offset).ToString('yyyy/MM/dd',[Globalization.CultureInfo]::InvariantCulture))
                $found=Get-ChildItem -LiteralPath $folder -Filter "rollout-*-$Thread.jsonl" -File -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($found) {
                    $Scope.Rollouts[$Thread]=@{Path=$found.FullName;Room=$null}
                    break
                }
            }
            if ($found) { break }
        }
    }
    if (!$Scope.Rollouts.ContainsKey($Thread) -and
        ($EventLog.CreationTimeUtc -ge $Scope.RolloutsScanned -or ([DateTime]::UtcNow-$Scope.RolloutsScanned).TotalSeconds -ge 30)) {
        $Scope.RolloutsScanned=[DateTime]::UtcNow
        foreach ($file in (Get-ChildItem -LiteralPath $Scope.CodexSessionsPath -Filter 'rollout-*.jsonl' -File -Recurse -ErrorAction SilentlyContinue)) {
            if ($file.BaseName -match '([a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12})$') {
                $id=$Matches[1]
                if (!$Scope.Rollouts.ContainsKey($id)) { $Scope.Rollouts[$id]=@{Path=$file.FullName;Room=$null} }
            }
        }
    }
    $rollout=$Scope.Rollouts[$Thread]
    if (!$rollout) { return }
    if (!$rollout.Room) {
        $launch=Read-BoardWorkerLaunch $rollout.Path
        $rollout.Room=Resolve-BoardRoom $Scope $launch.Session
        if (!$rollout.Room) { $rollout.Room=Find-BoardProjectSession $Scope.Rooms $launch.Cwd }
        if ($launch.Cwd -and !$rollout.Room) { $rollout.Room=$Scope.Work }
    }
    $rollout.Room
}

function Get-BoardWorkerLogIndex($Scope,[hashtable]$ProcessIndex,$SnapshotAt) {
    $roots=@($Scope.LogRoot,$Scope.SharedLogRoot)+@($Scope.Roots.Keys)
    $knownCards=@{}
    foreach($allowedRoot in ($roots | Select-Object -Unique)){
        foreach($file in (Get-ChildItem -LiteralPath $allowedRoot -Filter 'card-*.md' -File -ErrorAction SilentlyContinue)){
            if($file.BaseName -match '^card-[\w-]+$'){ $knownCards[(ConvertTo-BoardPath $file.FullName)]=$file }
        }
    }
    foreach ($root in ($roots | Select-Object -Unique)) {
        if (!$root) { continue }
        $files=@(Get-ChildItem -LiteralPath $root -File -ErrorAction SilentlyContinue | Where-Object {
            ($_.Extension -in '.log','.jsonl' -and $_.BaseName -match '^exec-[\w-]+$') -or
            ($_.Name -match '^exec-[\w-]+\.state\.json$') -or
            ($_.Extension -eq '.md' -and $_.BaseName -match '^card-[\w-]+$')
        })
        # The card list is the same for every group in this root; build it and its name index once.
        $rootCards=@($files | Where-Object Extension -eq '.md')
        $rootCardsByName=@{}
        foreach ($rootCard in $rootCards) { if (!$rootCardsByName.ContainsKey($rootCard.BaseName)) { $rootCardsByName[$rootCard.BaseName]=@() }; $rootCardsByName[$rootCard.BaseName]+=@($rootCard) }
        foreach ($group in ($files | Group-Object { $_.Name -replace '^(?:exec-|card-)','' -replace '\.(?:state\.json|log|jsonl|md)$','' })) {
            $card=$group.Name
            $logs=@($group.Group | Where-Object Extension -in '.log','.jsonl')
            $cardFile=Resolve-BoardJobCard $root $card $rootCards $rootCardsByName
            $sidecarFile=$group.Group | Where-Object Name -eq "exec-$card.state.json" | Select-Object -First 1
            $sidecar=$null
            if($sidecarFile){try{$sidecar=ConvertFrom-Json -InputObject (Read-BoardUsageText $sidecarFile.FullName) -ErrorAction Stop}catch{}}
            $sidecarCard=$null
            if($sidecar){$sidecarPath=ConvertTo-BoardPath $sidecar.cardPath; if($sidecarPath){$sidecarCard=$knownCards[$sidecarPath]}}
            # A sidecar may reference only an inventoried card, never arbitrary
            # paths. Conflicting exact associations fail closed.
            if($sidecarCard){
                if($cardFile -and $cardFile -isnot [string] -and $cardFile.FullName -ne $sidecarCard.FullName){$cardFile='?'}
                else{$cardFile=$sidecarCard}
            }
            $associationAmbiguous=$cardFile -is [string] -and $cardFile -eq '?'
            if ($associationAmbiguous) { $cardFile=$null }
            $cardPath=if ($cardFile) { $cardFile.FullName }
            $eventLog=$logs | Where-Object Extension -eq '.jsonl' | Select-Object -First 1
            $tag=if($associationAmbiguous){'?'}else{$null}
            if ($cardFile) {
                $cardKey="card|$($cardFile.FullName)|$($cardFile.LastWriteTimeUtc.Ticks)|$($cardFile.Length)"
                if ($Scope.FileCache -and $Scope.FileCache.ContainsKey($cardKey)) { $tag=$Scope.FileCache[$cardKey] }
                else {
                    $tag=Get-BoardCardRoom $Scope $cardFile.DirectoryName $cardFile.BaseName.Substring(5)
                    if ($Scope.FileCache) { $Scope.FileCache[$cardKey]=$tag }
                }
            }
            $room=$tag
            if($sidecarCard -and $Scope.Roots[$root] -and $room -and $room -ne $Scope.Roots[$root]){ $room='?' }
            if (!$room -and $eventLog) {
                $logKey="log|$($eventLog.FullName)|$($eventLog.LastWriteTimeUtc.Ticks)|$($eventLog.Length)"
                if ($Scope.FileCache -and $Scope.FileCache.ContainsKey($logKey)) { $launch=$Scope.FileCache[$logKey] }
                else {
                    $launch=Read-BoardWorkerLaunch $eventLog.FullName
                    if ($Scope.FileCache) { $Scope.FileCache[$logKey]=$launch }
                }
                $room=Resolve-BoardRoom $Scope $launch.Session
                if (!$room) { $room=Find-BoardProjectSession $Scope.Rooms $launch.Cwd }
                # Prefer the local room context for its own logs. Shared Codex logs
                # can carry only a thread ID, with the cwd in its session rollout.
                if (!$room -and !$Scope.Roots[$root]) { $room=Get-BoardRolloutRoom $Scope $launch.Thread $eventLog }
            }
            if (!$room) { $room=$Scope.Roots[$root] }
            if (!$room) { $room=$Scope.Work }
            if($sidecarCard -and $Scope.Roots[$sidecarCard.DirectoryName] -and $Scope.Roots[$sidecarCard.DirectoryName] -ne $room){$room='?'}
            # Without a listed exec-<id>.state.json there is no lifecycle state to read.
            $state=if($sidecarFile){Read-BoardWorkerState $Scope $root $card $cardPath $room $logs $ProcessIndex $SnapshotAt}
            # Without validated metadata a cross-root path is not authority.
            if($sidecarCard -and $sidecarCard.DirectoryName -ne $root -and !$state){$room='?'}
            [pscustomobject]@{
                Card=$card; CardId=$(if($cardFile){$cardFile.BaseName.Substring(5)}else{$card}); Root=$root; CardRoot=$(if($cardFile){$cardFile.DirectoryName}else{$root}); Session=$room; Tag=$tag; CardPath=$cardPath; EventLog=$eventLog; Files=$logs; Lifecycle=$state; StatePath=$sidecarFile.FullName
            }
        }
    }
}

function Get-BoardLaunchCwd([string[]]$Flags) {
    for ($i=0; $i -lt $Flags.Count; $i++) {
        $option=$Flags[$i]
        if ($option -cmatch '^(?:-C|--cd|--cwd)=(.+)$') { return $Matches[1] }
        if ($option -cin '-C','--cd','--cwd' -and ($i+1) -lt $Flags.Count) { return $Flags[$i+1] }
        if ($option -notmatch '^-' -and $option -ne 'exec') { break }
        if ($option -in '-m','--model','-c','--config','--effort','-p','--profile','-s','--sandbox','-a','--ask-for-approval','--add-dir','--output-schema','-o','--output-last-message','--enable','--disable') { $i++ }
    }
}


function Read-BoardClaudeWorkerSession([string]$Root,[int]$ProcessId,[DateTime]$ProcessStarted=[DateTime]::MinValue) {
    $text=Read-BoardUsageText (Join-Path $Root "$ProcessId.json")
    if (!$text) { return }
    try { $session=ConvertFrom-Json -InputObject $text -ErrorAction Stop } catch { return }
    if($ProcessStarted -ne [DateTime]::MinValue){
        foreach($field in 'procStart','startedAt'){
            $value=$session.$field
            $recorded=$null
            if([string]$value -match '^\d+$'){
                try{
                    $number=[long]$value
                    if($field -eq 'procStart'){$recorded=[DateTimeOffset]([DateTime]::FromFileTimeUtc($number))}
                    else{$recorded=[DateTimeOffset]::FromUnixTimeMilliseconds($number)}
                    if($recorded.Year -lt 2000){$recorded=$null}
                }catch{$recorded=$null}
            }else{$recorded=ConvertTo-BoardUsageDate $value}
            if($recorded){
                if([Math]::Abs(($ProcessStarted-$recorded.LocalDateTime).TotalSeconds) -gt 10){return}
                # procStart is the actual process identity; startedAt can be a
                # later session registration timestamp.
                break
            }
        }
    }
    $session
}
