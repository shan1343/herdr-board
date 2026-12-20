# Sanitized local usage readers. Missing or invalid values remain null.
function ConvertTo-BoardUsageDate($Value) {
    if ($Value -is [DateTimeOffset]) { return $Value }
    if ($Value -is [DateTime]) { return [DateTimeOffset]::new($Value) }
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) { return $null }
    try { return [DateTimeOffset]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture) } catch { return $null }
}
function ConvertTo-BoardUsageFraction($Value) {
    if ($null -eq $Value -or $Value -is [string] -or $Value -is [bool]) { return $null }
    try {
        $Number = [double]$Value
        if ([double]::IsNaN($Number) -or [double]::IsInfinity($Number) -or $Number -lt 0 -or $Number -gt 1) { return $null }
        return [Math]::Round($Number * 100)
    } catch { return $null }
}
function ConvertTo-BoardUsageRemaining($Used, [double]$Scale = 100) {
    if ($null -eq $Used -or $Used -is [string] -or $Used -is [bool]) { return $null }
    try {
        $Number = [double]$Used
        if ([double]::IsNaN($Number) -or [double]::IsInfinity($Number) -or $Number -lt 0 -or $Number -gt $Scale) { return $null }
        return [Math]::Round(100 - ($Number / $Scale * 100))
    } catch { return $null }
}
function ConvertTo-BoardUsageReset($Seconds) {
    if ($null -eq $Seconds -or $Seconds -is [string] -or $Seconds -is [bool]) { return $null }
    try {
        if ([double]$Seconds -le 0) { return $null }
        return [DateTimeOffset]::FromUnixTimeSeconds([long]$Seconds)
    } catch { return $null }
}
function Read-BoardUsageText([string]$Path, [int]$MaxBytes = 2097152) {
    if (-not $Path) { return $null }
    try {
        $Stream = [IO.FileStream]::new($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        try {
            $Offset = [Math]::Max(0, $Stream.Length - $MaxBytes)
            [void]$Stream.Seek($Offset, [IO.SeekOrigin]::Begin)
            $Reader = [IO.StreamReader]::new($Stream, [Text.Encoding]::UTF8)
            try {
                if ($Offset -gt 0) { [void]$Reader.ReadLine() }
                return $Reader.ReadToEnd()
            } finally { $Reader.Dispose() }
        } finally { $Stream.Dispose() }
    } catch { return $null }
}
function New-BoardUsageRow([string]$Agent) {
    [pscustomobject]@{ Agent = $Agent; SessionId = $null; Model = '?'; Effort = $null; FiveLeft = $null; FiveReset = $null; WeekLeft = $null; WeekReset = $null; CapturedAt = $null }
}
function Get-BoardCodexUsage([string]$SessionsPath, [string]$ModelSessionId,[switch]$CheckPremium) {
    $Row = New-BoardUsageRow 'codex'
    if (-not $SessionsPath -or -not (Test-Path -LiteralPath $SessionsPath)) { return $Row }
    if (!$script:BoardUsageByPath) { $script:BoardUsageByPath=@{} }
    $cache=$script:BoardUsageByPath[$SessionsPath]
    if (!$cache -or ([DateTime]::UtcNow-$cache.Scanned).TotalSeconds -ge 30) {
        $recent=[DateTime]::UtcNow.AddDays(-8)
        $files=@(Get-ChildItem -LiteralPath $SessionsPath -Filter 'rollout*.jsonl' -File -Recurse -ErrorAction SilentlyContinue |
            Where-Object LastWriteTimeUtc -ge $recent | Sort-Object LastWriteTimeUtc -Descending)
        if (!$cache){$cache=@{Parsed=@{};Sessions=@{}}; $script:BoardUsageByPath[$SessionsPath]=$cache}
        $cache.Files=$files
        $cache.Scanned=[DateTime]::UtcNow
    }
    $modelPath=$null
    if ($ModelSessionId -match '^[a-fA-F0-9]{8}-(?:[a-fA-F0-9]{4}-){3}[a-fA-F0-9]{12}$') {
        if (!$cache.Sessions.ContainsKey($ModelSessionId)) {
            $cache.Sessions[$ModelSessionId]=Get-ChildItem -LiteralPath $SessionsPath -Filter "rollout*$ModelSessionId*.jsonl" -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        }
        $modelPath=$cache.Sessions[$ModelSessionId]
    }
    $newest=$null
    $premium=$null
    $NewestContext = $null
    foreach ($candidate in @($modelPath)+@($cache.Files)) {
        if (!$candidate){continue}
        # File mtime bounds the event time. Cap evidence may be in a separate Edu rollout.
        if ($newest -and $candidate.LastWriteTimeUtc -lt $newest.At.UtcDateTime -and
            (!$CheckPremium -or ($premium -and $candidate.LastWriteTimeUtc -lt $premium.At.UtcDateTime))){break}
        $Path=$candidate.FullName
        try { $File = Get-Item -LiteralPath $Path -ErrorAction Stop } catch { continue }
        $Stamp = "$($File.LastWriteTimeUtc.Ticks):$($File.Length)"
        $Cached = $cache.Parsed[$Path]
        if (-not $Cached -or $Cached.Stamp -ne $Stamp) {
            $Rates = $null
            $cap=$null
            $Context = $null
            foreach ($Line in ((Read-BoardUsageText $Path) -split '\r?\n')) {
                if ($Line -notmatch '"rate_limits"|"turn_context"') { continue }
                try {
                    $Event = $Line | ConvertFrom-Json -ErrorAction Stop
                    $At = ConvertTo-BoardUsageDate $Event.timestamp
                    if ($null -eq $At) { continue }
                    if ($Event.type -eq 'turn_context' -and $Event.payload.model) {
                        if ($null -eq $Context -or $At -ge $Context.At) {
                            $Context = @{ At = $At; Model = [string]$Event.payload.model; Effort = [string]$Event.payload.effort }
                        }
                    }
                    $Limits = $Event.payload.rate_limits
                    if (!$Limits -or ($Event.payload.type -and $Event.payload.type -ne 'token_count')){continue}
                    if ($Limits.limit_id -in 'premium','codex' -or !$Limits.limit_id) {
                        $entry=@{At=$At;Limits=$Limits}
                        if ($Limits.limit_id -eq 'premium') {
                            if (!$cap -or $At -ge $cap.At){$cap=$entry}
                        }elseif (!$Rates -or $At -ge $Rates.At){$Rates=$entry}
                    }
                } catch { continue }
            }
            $Cached = @{ Stamp = $Stamp; Rates = $Rates; Premium=$cap; Context = $Context }
            $cache.Parsed[$Path] = $Cached
        }
        if ($Cached.Rates -and (!$newest -or $Cached.Rates.At -gt $newest.At)){$newest=$Cached.Rates}
        if ($Cached.Premium -and (!$premium -or $Cached.Premium.At -gt $premium.At)){$premium=$Cached.Premium}
        $UseContext = $ModelSessionId -and [IO.Path]::GetFileName($Path).Contains($ModelSessionId)
        if ($UseContext -and $Cached.Context -and ($null -eq $NewestContext -or $Cached.Context.At -gt $NewestContext.At)) { $NewestContext = $Cached.Context }
    }
    if ($NewestContext) { $Row.Model = $NewestContext.Model; $Row.Effort = $NewestContext.Effort }
    if ($newest){
        $Row.CapturedAt=$newest.At
        foreach ($window in @($newest.Limits.primary,$newest.Limits.secondary)){
            if (!$window){continue}
            $prefix=switch ([int]$window.window_minutes){300{'Five'} 10080{'Week'}}
            if (!$prefix){continue}
            $Row.("${prefix}Left")=ConvertTo-BoardUsageRemaining $window.used_percent
            $Row.("${prefix}Reset")=ConvertTo-BoardUsageReset $window.resets_at
        }
    }
    foreach ($entry in @($premium,$newest)){
        if ($entry -and ($entry.Limits.spend_control_reached -eq $true -or $entry.Limits.rate_limit_reached_type -match 'workspace.*limit_reached|spend.*limit')){
            $Row | Add-Member -NotePropertyName CapAt -NotePropertyValue $entry.At
            break
        }
    }
    return $Row
}
function Get-BoardCodexAccounts($Config) {
    # Extra Codex accounts from config: Id, Name, Label, Shared, CodexHome.
    foreach ($a in @($Config.CodexAccounts)) {
        if (!$a -or !$a.Id -or !$a.CodexHome) { continue }
        $home_ = [Environment]::ExpandEnvironmentVariables([string]$a.CodexHome)
        [pscustomobject]@{ Id = [string]$a.Id; Name = [string]$a.Name; Label = $(if ($a.Label) { [string]$a.Label } else { "Codex $($a.Name)" })
            Shared = ($a.Shared -eq $true); SessionsPath = (Join-Path $home_ 'sessions') }
    }
}
function Get-BoardCodexAccountOf($Config, [string]$SessionId) {
    # A Codex window belongs to the extra account whose sessions folder holds its rollout file.
    if ($SessionId -notmatch '^[a-fA-F0-9]{8}-(?:[a-fA-F0-9]{4}-){3}[a-fA-F0-9]{12}$') { return $null }
    if (!$script:BoardAcctCache) { $script:BoardAcctCache = @{} }
    $hit = $script:BoardAcctCache[$SessionId]
    if ($hit -and ($hit.Account -or ([DateTime]::UtcNow - $hit.At).TotalSeconds -lt 20)) { return $hit.Account }
    $found = $null
    foreach ($a in @(Get-BoardCodexAccounts $Config)) {
        if (!(Test-Path -LiteralPath $a.SessionsPath)) { continue }
        if (Get-ChildItem -LiteralPath $a.SessionsPath -Filter "rollout*$SessionId*.jsonl" -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1) { $found = $a; break }
    }
    $script:BoardAcctCache[$SessionId] = @{ Account = $found; At = [DateTime]::UtcNow }
    return $found
}
function Get-BoardCodexEduCredits([string]$SessionsPath) {
    # Edu shows credits only: newest rollout's rate_limits.credits under the Edu CODEX_HOME.
    if (-not $SessionsPath -or -not (Test-Path -LiteralPath $SessionsPath)) { return $null }
    if (-not $script:BoardEduCache -or $script:BoardEduCache.Path -ne $SessionsPath -or
        ([DateTime]::UtcNow - $script:BoardEduCache.Scanned).TotalSeconds -ge 30) {
        $File = Get-ChildItem -LiteralPath $SessionsPath -Filter 'rollout*.jsonl' -File -Recurse -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
        $Result = $null
        if ($File) {
            $Text = Read-BoardUsageText $File.FullName
            $Model = $null; $Effort = $null
            foreach ($ContextLine in @(($Text -split '\r?\n') | Where-Object { $_ -match '"turn_context"' } | Select-Object -Last 1)) {
                try { $ContextEvent = $ContextLine | ConvertFrom-Json -ErrorAction Stop; $Model = [string]$ContextEvent.payload.model; $Effort = [string]$ContextEvent.payload.effort } catch {}
            }
            $Lines = @(($Text -split '\r?\n') | Where-Object { $_ -match '"credits"' })
            for ($i = $Lines.Count - 1; $i -ge 0 -and !$Result; $i--) {
                try {
                    $Event = $Lines[$i] | ConvertFrom-Json -ErrorAction Stop
                    $Credits = $Event.payload.rate_limits.credits
                    if ($Credits) {
                        $Balance = $null
                        if ($null -ne $Credits.balance -and [string]$Credits.balance -match '^\d+(\.\d+)?$') { $Balance = [double]$Credits.balance }
                        $Result = [pscustomobject]@{ HasCredits = [bool]$Credits.has_credits; Unlimited = [bool]$Credits.unlimited; Balance = $Balance; CapturedAt = ConvertTo-BoardUsageDate $Event.timestamp; LastWriteUtc = $File.LastWriteTimeUtc; Model = $Model; Effort = $Effort }
                    }
                } catch { continue }
            }
        }
        $script:BoardEduCache = @{ Path = $SessionsPath; Scanned = [DateTime]::UtcNow; Result = $Result }
    }
    return $script:BoardEduCache.Result
}
# Headless Claude calls have no status line. Accept only a CLI-generated API
# error, with a definite reset clock and timezone, inside its five-hour window.
function Get-BoardClaudeLimit($Config) {
    if (!$Config.ClaudeSessionsPath){return}
    $projects=Join-Path (Split-Path -Parent $Config.ClaudeSessionsPath) 'projects'
    if (!(Test-Path -LiteralPath $projects -PathType Container)){return}
    $now=[DateTimeOffset]::Now
    if ($script:BoardClaudeLimitCache -and $script:BoardClaudeLimitCache.Root -eq $projects -and
        ($now-$script:BoardClaudeLimitCache.Scanned).TotalSeconds -lt 30){return $script:BoardClaudeLimitCache.Value}
    $found=$null
    foreach($file in @(Get-ChildItem -Path (Join-Path $projects '*/*.jsonl') -File -ErrorAction SilentlyContinue |
        Where-Object LastWriteTimeUtc -ge $now.UtcDateTime.AddHours(-5) | Sort-Object LastWriteTimeUtc -Descending)){
        if ($found -and $file.LastWriteTimeUtc -lt $found.At.UtcDateTime){break}
        foreach($line in ((Read-BoardUsageText $file.FullName 131072) -split '\r?\n')){
            if ($line -notmatch '"isApiErrorMessage"\s*:\s*true'){continue}
            try {
                $e=$line | ConvertFrom-Json -ErrorAction Stop
                if ($e.type -ne 'assistant' -or $e.error -ne 'rate_limit' -or $e.isApiErrorMessage -ne $true){continue}
                $msg=$e.message.content[0].text
                if ($msg -notmatch "^You've hit your 5-hour limit\s*·\s*resets (\d{1,2})(?::(\d{2}))?(am|pm) \(([^)]+)\)$"){continue}
                $hour=([int]$Matches[1]%12); if ($Matches[3] -eq 'pm'){$hour+=12}
                $minute=[int]$Matches[2]; $zoneId=$Matches[4]
                if ($zoneId -eq 'Asia/Seoul'){$zoneId='Korea Standard Time'}
                $zone=[TimeZoneInfo]::FindSystemTimeZoneById($zoneId)
                $at=ConvertTo-BoardUsageDate $e.timestamp
                $local=[TimeZoneInfo]::ConvertTime($at,$zone).DateTime
                $next=$local.Date.AddHours($hour).AddMinutes($minute)
                if ($next -le $local){$next=$next.AddDays(1)}
                $reset=[DateTimeOffset]::new([TimeZoneInfo]::ConvertTimeToUtc($next,$zone))
                if ($at -gt $now -or $reset -le $now -or ($reset-$at).TotalHours -gt 5.02){continue}
                if (!$found -or $at -gt $found.At){$found=@{At=$at;Reset=$reset}}
            }catch{continue}
        }
    }
    $script:BoardClaudeLimitCache=@{Root=$projects;Scanned=$now;Value=$found}
    $found
}
function Get-BoardUsage($Config, $Sessions) {
    $Claude = New-BoardUsageRow 'claude'
    try {
        $Data = Read-BoardUsageText $Config.ClaudeUsageFile | ConvertFrom-Json -ErrorAction Stop
        $Claude.SessionId = $Data.session_id
        if ($Data.model.display_name) { $Claude.Model = [string]$Data.model.display_name; if($Data.effort -is [string]){ $Claude.Effort = $Data.effort } }
        $Claude.FiveLeft = ConvertTo-BoardUsageRemaining $Data.rate_limits.five_hour.used_percentage
        $Claude.FiveReset = ConvertTo-BoardUsageReset $Data.rate_limits.five_hour.resets_at
        $Claude.WeekLeft = ConvertTo-BoardUsageRemaining $Data.rate_limits.seven_day.used_percentage
        $Claude.WeekReset = ConvertTo-BoardUsageReset $Data.rate_limits.seven_day.resets_at
        $Claude.CapturedAt = ConvertTo-BoardUsageDate $Data.captured_at
    } catch {}
    $fiveAt=ConvertTo-BoardUsageDate $Data.rate_limits.five_hour.captured_at
    if (!$fiveAt){$fiveAt=$Claude.CapturedAt}
    $limit=Get-BoardClaudeLimit $Config
    if ($limit -and ($null -eq $Claude.FiveLeft -or $limit.At -gt $fiveAt)){
        $Claude.FiveLeft=0; $Claude.FiveReset=$limit.Reset; $fiveAt=$limit.At
    }
    $Claude | Add-Member -NotePropertyName FiveAt -NotePropertyValue $fiveAt
    $weekAt=ConvertTo-BoardUsageDate $Data.rate_limits.seven_day.captured_at
    if (!$weekAt){$weekAt=$Claude.CapturedAt}
    $Claude | Add-Member -NotePropertyName WeekAt -NotePropertyValue $weekAt
    $Agy = New-BoardUsageRow 'agy'
    try {
        $Data = Read-BoardUsageText $Config.AgyUsageFile | ConvertFrom-Json -ErrorAction Stop
        $Agy.SessionId = $Data.session_id
        if ($Data.model.display_name) { $Agy.Model = [string]$Data.model.display_name }
        $FiveKey = 'gemini-5h'
        $WeekKey = 'gemini-weekly'
        if ($Config.AgyFiveHourBucket) { $FiveKey = $Config.AgyFiveHourBucket }
        if ($Config.AgyWeeklyBucket) { $WeekKey = $Config.AgyWeeklyBucket }
        $Five = $Data.quota.$FiveKey
        $Week = $Data.quota.$WeekKey
        $Agy.FiveLeft = ConvertTo-BoardUsageFraction $Five.remaining_fraction
        $Agy.FiveReset = ConvertTo-BoardUsageDate $Five.reset_time
        $Agy.WeekLeft = ConvertTo-BoardUsageFraction $Week.remaining_fraction
        $Agy.WeekReset = ConvertTo-BoardUsageDate $Week.reset_time
        $Agy.CapturedAt = ConvertTo-BoardUsageDate $Data.captured_at
    } catch {}
    $counts=@{}
    foreach($session in $Sessions){ $counts[$session.Kind]++ }
    foreach($session in $Sessions){
        $usage=switch($session.Kind){
            'codex' {
                if ($session.ProfileId -eq 'edu' -or $session.Id -match '^edu(?:-|$)' -or $session.Role -match '^(교육|Edu)$'){
                    Get-BoardCodexUsage $Config.CodexEduSessionsPath $session.Conversation -CheckPremium
                }elseif($session.SessionsPath){Get-BoardCodexUsage $session.SessionsPath $session.Conversation
                }elseif($extra=Get-BoardCodexAccountOf $Config $session.Conversation){Get-BoardCodexUsage $extra.SessionsPath $session.Conversation
                }else{Get-BoardCodexUsage $Config.CodexSessionsPath $session.Conversation}
            }
            'claude' {
                $row=$Claude | Select-Object *
                if($counts.claude -gt 1 -and (!$row.SessionId -or $row.SessionId -ne $session.Conversation)){ $row.Model='?' }
                $row
            }
            'agy' {
                $row=$Agy | Select-Object *
                if($counts.agy -gt 1 -and (!$row.SessionId -or $row.SessionId -ne $session.Conversation)){ $row.Model='?' }
                $row
            }
        }
        if(!$usage){ continue }
        $usage | Add-Member -NotePropertyName Id -NotePropertyValue $session.Id
        $usage
    }
}
