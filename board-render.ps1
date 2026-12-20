function Clean-BoardText([string]$Value){
    ($Value -replace '[\x00-\x1f\x7f-\x9f]',' ').Trim()
}
function Get-BoardCellWidth([string]$Element){
    if($Element.Contains([char]0x200D)){
        $width=0
        foreach($component in ($Element -split '\u200d')){ $width+=Get-BoardCellWidth $component }
        return $width
    }
    if(!$Element){ return 0 }
    if($Element -match '[\uFE0F\u20E3]'){ return 2 }
    $code=[char]::ConvertToUtf32($Element,0)
    if($code -in 0x200C,0x200D,0xFE0E,0xFE0F){ return 0 }
    if(([Globalization.CharUnicodeInfo]::GetUnicodeCategory($Element,0)) -in 'NonSpacingMark','EnclosingMark'){ return 0 }
    if(($code -ge 0x1100 -and $code -le 0x115F) -or ($code -ge 0x2E80 -and $code -le 0xA4CF) -or
       ($code -ge 0xAC00 -and $code -le 0xD7A3) -or ($code -ge 0xF900 -and $code -le 0xFAFF) -or
       ($code -ge 0xFE10 -and $code -le 0xFE6F) -or ($code -ge 0xFF00 -and $code -le 0xFF60) -or
       ($code -ge 0xFFE0 -and $code -le 0xFFE6) -or ($code -ge 0x1F1E6 -and $code -le 0x1FAFF) -or
       ($code -ge 0x20000 -and $code -le 0x3FFFD) -or $code -in
       0x231A,0x231B,0x23E9,0x23EA,0x23EB,0x23EC,0x23F0,0x23F3,0x25FD,0x25FE,
       0x2614,0x2615,0x2648,0x2649,0x264A,0x264B,0x264C,0x264D,0x264E,0x264F,0x2650,0x2651,0x2652,0x2653,
       0x267F,0x2693,0x26A1,0x26AA,0x26AB,0x26BD,0x26BE,0x26C4,0x26C5,0x26CE,0x26D4,0x26EA,
       0x26F2,0x26F3,0x26F5,0x26FA,0x26FD,0x2705,0x270A,0x270B,0x2728,0x274C,0x274E,0x2753,0x2754,0x2755,
       0x2757,0x2795,0x2796,0x2797,0x27B0,0x27BF,0x2B1B,0x2B1C,0x2B50,0x2B55){ return 2 }
    1
}
function Get-BoardDisplayElements([string]$Line){
    # Match UTF-16 pairs and presentation marks together on both .NET Framework and .NET.
    $base='(?:[\uD800-\uDBFF][\uDC00-\uDFFF]|[^\p{M}\u200D\uD800-\uDFFF])(?:\uD83C[\uDFFB-\uDFFF])?\p{M}*'
    [regex]::Matches($Line,"\x1b\[[0-9;]*m|(?:\uD83C[\uDDE6-\uDDFF]){2}|$base(?:\u200D$base)*|\p{M}|[\s\S]")
}
function Fit-BoardLine([string]$Line,[int]$Limit){
    $esc=[char]27
    $reset="$esc[0m"
    $output=[Text.StringBuilder]::new()
    $used=0
    $lastCellStart=0
    foreach($element in (Get-BoardDisplayElements $Line)){
        $part=$element.Value
        if($part[0] -eq $esc){ [void]$output.Append($part); continue }
        $cells=Get-BoardCellWidth $part
        if($used+$cells -gt $Limit){
            if($used -eq $Limit){ $output.Length=$lastCellStart }
            [void]$output.Append("…$reset")
            break
        }
        if($cells){ $lastCellStart=$output.Length }
        [void]$output.Append($part)
        $used+=$cells
    }
    $output.ToString()
}
function Get-BoardTextWidth([string]$Value){
    $width=0
    foreach($element in (Get-BoardDisplayElements $Value)){
        if($element.Value[0] -ne [char]27){ $width+=Get-BoardCellWidth $element.Value }
    }
    $width
}
function Format-BoardWorkerLabel($Worker){
    $card=Clean-BoardText $Worker.Card
    $title=Clean-BoardText $Worker.Title
    if(!$title){ if($card){return $card}; return '백그라운드 작업' }
    if(!$card -or $title -eq $card -or $title.StartsWith("$card ")){ return $title }
    if($Worker.Remote -or $card -match '^(?i)O\d+-' -or $card -match '(?i)-(?:worker\d+|r\d+|retry[\w-]*)$'){
        $base=$card -replace '(?i)-(?:worker\d+|r\d+|retry[\w-]*)$',''
        if($base -ne $card -and $title.StartsWith("$base ")){$title=$title.Substring($base.Length+1)}
        return "$card · $title"
    }
    # Preserve the visible card code while leaving room for the actual purpose.
    $label=if($card -match '^([A-Za-z]+(?:-[A-Za-z]+)?\d+[A-Za-z]*)(?:-|$)'){$Matches[1]}else{$card}
    if($card -match '(?i)-retry(?:[\w-]*)$' -and $label -ne $card){$label+='-retry'}
    "$label · $title"
}
function Format-BoardWorkerModelLabel($Worker){
    $model=Clean-BoardText $Worker.Model
    $effort=(Clean-BoardText $Worker.Effort).ToLowerInvariant()
    if(!$effort -and $model -match '\((low|medium|high|xhigh|max|ultra)\)$'){$effort=$Matches[1]}
    $kind=if($Worker -and $Worker.PSObject.Properties['Agent']){[string]$Worker.Agent}elseif($Worker -and $Worker.PSObject.Properties['Kind']){[string]$Worker.Kind}else{''}
    $alias=if($model -match '(?i)(?:gpt-[\d.]+-)?sol\b'){'sol'}elseif($model -match '(?i)(?:gpt-[\d.]+-)?astra\b'){'astra'}elseif($model -match '(?i)(?:gpt-[\d.]+-)?luna\b'){'luna'}elseif($model -match '(?i)Opus'){'opus'}elseif($model -match '(?i)Neon|gemini|agy' -or (!$model -and $kind -eq 'agy')){'agy'}elseif($model){$model.Split(' ')[0]}else{'—'}
    $effortShort=switch($effort){'minimal'{'min'};'low'{'low'};'medium'{'med'};'high'{'high'};'xhigh'{'xhigh'};'max'{'max'};'ultra'{'ult'};default{$null}}
    if($effortShort){"$alias $effortShort"}else{$alias}
}
function Format-BoardModelColored([string]$Model,[string]$Effort,[string]$Kind,[switch]$FullEffort){
    $esc=[char]27; $reset="$esc[0m"; $muted="$esc[90m"
    $m=Clean-BoardText $Model
    $ef=(Clean-BoardText $Effort).ToLowerInvariant()
    if(!$ef -and $m -match '\((low|medium|high|xhigh|max|ultra)\)$'){$ef=$Matches[1]}
    $alias=if($m -match '(?i)(?:gpt-[\d.]+-)?sol\b'){'sol'}elseif($m -match '(?i)(?:gpt-[\d.]+-)?astra\b'){'astra'}elseif($m -match '(?i)(?:gpt-[\d.]+-)?luna\b'){'luna'}elseif($m -match '(?i)Opus'){'opus'}elseif($m -match '(?i)Neon|gemini|agy' -or (!$m -and $Kind -eq 'agy')){'agy'}elseif($m -and $m -ne '—'){$m.Split(' ')[0]}else{'—'}
    $mColor=switch($alias){
        'sol'   {"$esc[36m"}
        'astra' {"$esc[35m"}
        'agy'   {"$esc[32m"}
        'opus'  {"$esc[36m"}
        '—'     {$muted}
        default {"$esc[37m"}
    }
    $efShort=switch($ef){'persistent'{'persistent'};'minimal'{'min'};'low'{'low'};'medium'{'med'};'high'{'high'};'xhigh'{'xhigh'};'max'{'max'};'ultra'{'ult'};default{$null}}
    if($FullEffort -and $efShort){$efShort=$ef}
    $efColor=switch($ef){
        'high'  {"$esc[33m"}
        'xhigh' {"$esc[31m"}
        'max'   {"$esc[31m"}
        'ultra' {"$esc[31m"}
        default {$muted}
    }
    if($efShort){"$mColor$alias$reset $efColor$efShort$reset"}else{"$mColor$alias$reset"}
}

# Identity is separate from the card/run ID; never truncate it in an owner column.
function Format-BoardTaskIdentity($Kind,[string]$Device,[switch]$Lead,[switch]$WorkerRun){
    if($Lead){return '[Codex Lead]'}
    switch($Kind){
        'codex' {
            if($Device -match '(?i)^(?:원격|remote)$'){return '[Codex · 원격]'}
            if($Device -match '(?i)^(?:로컬|local)$'){return '[Codex · 로컬]'}
            if($Device){return "[Codex · $(Clean-BoardText $Device)]"}
            if($WorkerRun){return '[Codex · 로컬]'}
            return '[Codex · 기기?]'
        }
        'agy' {return 'agy'}
        'claude' {return '[Claude]'}
        'you' {return '[You]'}
        default {return '[담당 미확인]'}
    }
}

function Format-BoardCompactIdentity([string]$Identity,[int]$Width,[switch]$Done){
    if($Done){
        if($Width -lt 85){
            if($Identity -match '^\[Codex\s*·\s*(?:로컬|local)\]$'){ return 'Codex' }
            if($Identity -match '^\[Codex\s*·\s*원격\]$'){ return 'Codex·원격' }
            if($Identity -match '^\[Codex\s*·\s*([^\]]+)\]$'){ return "Codex·$($Matches[1].Trim())" }
            if($Identity -match '^\[(agy|Claude|You)\]$'){ return $Matches[1] }
        }
        return $Identity
    }
    if($Width -lt 55){
        if($Identity -match '^\[Codex\s*·\s*(?:로컬|local)\]$'){ return 'Codex' }
        if($Identity -match '^\[Codex\s*·\s*원격\]$'){ return '원격' }
        if($Identity -match '^\[(?:타방|다른 작업실)\s*·\s*([^\]]+)\]$'){ return $Matches[1].Trim() }
        if($Identity -match '^\[(agy|Claude|You)\]$'){ return $Matches[1] }
    }elseif($Width -lt 80){
        if($Identity -match '^\[Codex\s*·\s*(?:로컬|local)\]$'){ return 'Codex·로컬' }
        if($Identity -match '^\[(?:타방|다른 작업실)\s*·\s*([^\]]+)\]$'){ return $Matches[1].Trim() }
    }
    $Identity
}

# Both screens use the same display-cell layout for headers and task rows.
function Get-BoardTaskColumns([int]$Width){
    $separator=if($Width -ge 44){' | '}else{'|'}
    $budget=[Math]::Max(5,$Width-4*$separator.Length)
    if($Width -ge 55){
        $owner=if($Width -ge 115){20}elseif($Width -ge 80){16}else{14}
        $model=if($Width -ge 115){11}else{10}
        $state=if($Width -ge 115){12}else{7}
        $elapsed=if($Width -ge 115){6}else{4}
        return [pscustomobject]@{Widths=@($owner,$model,[Math]::Max(5,$budget-$owner-$model-$state-$elapsed),$state,$elapsed);Separator=$separator}
    }
    if($Width -ge 44){
        $owner=6; $model=8; $state=7; $elapsed=4
        return [pscustomobject]@{Widths=@($owner,$model,[Math]::Max(4,$budget-$owner-$model-$state-$elapsed),$state,$elapsed);Separator=$separator}
    }
    $widths=@(4,1,1,1,1)
    if($budget -lt 8){$widths=@(1,1,1,1,1)}
    $remaining=$budget-($widths | Measure-Object -Sum).Sum
    # Preserve state and elapsed, then model/identity; give extra room to purpose.
    foreach($target in @(@(3,7),@(4,4),@(1,8),@(2,5),@(0,8),@(1,11),@(2,10),@(0,18),@(4,7),@(3,14))){
        $index=$target[0]; $add=[Math]::Min($remaining,[Math]::Max(0,$target[1]-$widths[$index]))
        $widths[$index]+=$add; $remaining-=$add
    }
    $widths[2]+=$remaining
    [pscustomobject]@{Widths=$widths;Separator=$separator}
}
function Format-BoardTaskCells([string[]]$Cells,[int]$Width){
    $layout=Get-BoardTaskColumns $Width
    $parts=for($i=0;$i -lt 5;$i++){
        $limit=$layout.Widths[$i]
        $cell=Fit-BoardLine $Cells[$i] $limit
        $cell+(' '*[Math]::Max(0,$limit-(Get-BoardTextWidth $cell)))
    }
    Fit-BoardLine ($parts -join $layout.Separator) $Width
}
function Format-BoardTaskHeader([int]$Width){
    Format-BoardTaskCells @('누가','모델·강도','할 일','상태','경과') $Width
}
function Format-BoardTaskLine([string]$State,[string]$Identity,$Task,[string]$Title,[string]$Elapsed,[int]$Width){
    $esc=[char]27; $reset="$esc[0m"
    $kind=if($Task -and $Task.PSObject.Properties['Agent']){[string]$Task.Agent}elseif($Task -and $Task.PSObject.Properties['Kind']){[string]$Task.Kind}else{''}
    $modelColored=Format-BoardModelColored ([string]$Task.Model) ([string]$Task.Effort) $kind
    $title=Clean-BoardText $Title
    $id=Clean-BoardText $Task.Card
    if($Task.WorkerRun -and $id -and $title -match ('^'+[regex]::Escape($id)+'(?:\s*·\s*|\s+)')){$title=$title.Substring($Matches[0].Length)}
    if($id -and $Task.WorkerRun -and !$title.Contains($id)){$title+=" · $id"}
    $shownIdentity=Format-BoardCompactIdentity (Clean-BoardText $Identity) $Width
    $statusText=$State -replace '\x1b\[[0-9;]*m',''
    if($statusText -match '^working\b'){ $State="$esc[1;32m$statusText$reset" }
    elseif($statusText -match '^(blocked\b|한도 도달)'){ $State="$esc[1;31m$statusText$reset" }
    elseif($statusText -eq 'idle'){ $State="$esc[90m$statusText$reset" }
    Format-BoardTaskCells @("$esc[38;2;218;196;139m$shownIdentity$reset",$modelColored,$title,$State,"$esc[36m$Elapsed$reset") $Width
}
function Format-BoardDoneLine([string]$Identity,[string]$Title,$CompletedAt,[string]$State,[int]$Width,[int]$OwnerWidth=0){
    $esc=[char]27; $reset="$esc[0m"; $muted="$esc[90m"
    $sep=if($Width -ge 40){' | '}else{'|'}
    $budget=[Math]::Max(5,$Width-2*$sep.Length)
    $ownerW=if($Width -ge 95){18}elseif($Width -ge 85){16}elseif($Width -ge 40){10}else{[Math]::Min(8,[Math]::Max(4,[int]($budget/4)))}
    if($OwnerWidth -gt 0 -and $OwnerWidth -lt $ownerW){$ownerW=$OwnerWidth}
    $timeW=5
    $titleW=[Math]::Max(4,$budget-$ownerW-$timeW)
    $timeStr=if($CompletedAt){try{([DateTimeOffset]$CompletedAt).ToLocalTime().ToString('HH:mm')}catch{'—'}}else{'—'}
    $cleanTitle=Clean-BoardText $Title
    if($State -eq 'failed'){$cleanTitle="$esc[31m[실패]$reset $cleanTitle"}
    if($State -eq 'ended'){$cleanTitle="[끝남(결과 모름)] $cleanTitle"}
    if($State -eq 'stopped'){$cleanTitle="[중단] $cleanTitle"}
    $shownIdentity=Format-BoardCompactIdentity (Clean-BoardText $Identity) $Width -Done
    $c0=Fit-BoardLine "$esc[38;2;218;196;139m$shownIdentity$reset" $ownerW
    $c0+=' '*[Math]::Max(0,$ownerW-(Get-BoardTextWidth $c0))
    $c1=Fit-BoardLine $cleanTitle $titleW
    $c1+=' '*[Math]::Max(0,$titleW-(Get-BoardTextWidth $c1))
    $c2=Fit-BoardLine "$muted$timeStr$reset" $timeW
    $c2+=' '*[Math]::Max(0,$timeW-(Get-BoardTextWidth $c2))
    Fit-BoardLine (@($c0,$c1,$c2) -join $sep) $Width
}
function Format-BoardBlockedLine([string]$CardLabel,[string]$Reason,[int]$Width){
    $esc=[char]27; $reset="$esc[0m"
    $card=Clean-BoardText $CardLabel
    $why=Clean-BoardText $Reason
    $line=if($why){"$esc[1;31m[blocked]$reset $esc[1;33m$card$reset $esc[90m·$reset $esc[97m$why$reset"}else{"$esc[1;31m[blocked]$reset $esc[1;33m$card$reset"}
    Fit-BoardLine $line $Width
}

function Test-BoardWindowExhausted($Left,$ResetAt,[DateTimeOffset]$Now){
    $null -ne $Left -and $Left -eq 0 -and (!$ResetAt -or $ResetAt -gt $Now)
}
function Format-BoardAccountWindow($Left,$ResetAt,$Observed,[DateTimeOffset]$Now,[switch]$ShowClock){
    if($ResetAt -and $ResetAt -le $Now){return '갱신 대기'}
    if($null -eq $Left -or $Left -lt 0 -or $Left -gt 100){return '—'}
    $esc=[char]27
    $color=if($Left -ge 50){'32'}elseif($Left -ge 20){'33'}else{'1;31'}
    $value="$esc[${color}m$Left%$esc[0m"
    if($ResetAt){
        $minutes=[int][Math]::Ceiling(($ResetAt-$Now).TotalMinutes)
        $hours=[int][Math]::Floor($minutes/60)
        $remaining=if($hours -ge 24){"$([Math]::Floor($hours/24))d$($hours%24)h"}
            elseif($hours){"${hours}h$($minutes%60)m"}else{"${minutes}m"}
        if($ShowClock){$remaining+="·$($ResetAt.ToLocalTime().ToString('HH:mm'))"}
        $value+=" ($remaining)"
    }
    $value
}
