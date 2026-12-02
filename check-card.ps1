[CmdletBinding()]
param(
    [string]$Card,
    [switch]$CheckScripts
)
$ErrorActionPreference = 'Stop'

function Test-CardFile([string]$Path) {
    $item = Get-Item -LiteralPath $Path
    $cardBody = [IO.File]::ReadAllText($item.FullName, [Text.UTF8Encoding]::new($false))
    if ($item.PSIsContainer -or $item.Name -notmatch '^card-.+\.md$' -or [string]::IsNullOrWhiteSpace($cardBody)) {
        throw "Expected a nonempty card-*.md file: $Path"
    }
    $skillMatch = [regex]::Match($cardBody, '(?m)^[ \t]*(?:-[ \t]*)?스킬[ \t]*:[ \t]*([^\r\n]+)')
    $sourceMatch = [regex]::Match($cardBody, '(?m)^[ \t]*(?:-[ \t]*)?원본[ \t]*:[ \t]*([^\r\n]+)')
    if (!$skillMatch.Success -or [string]::IsNullOrWhiteSpace($skillMatch.Groups[1].Value)) {
        throw "Card is missing required '스킬:' line: $Path"
    }
    $skillRaw = $skillMatch.Groups[1].Value.Trim()
    $inlineSourceMatch = [regex]::Match($skillRaw, '(?:^|\s*·\s*)원본[ \t]*:[ \t]*(.+)$')
    $hasSource = ($sourceMatch.Success -and ![string]::IsNullOrWhiteSpace($sourceMatch.Groups[1].Value)) -or ($inlineSourceMatch.Success -and ![string]::IsNullOrWhiteSpace($inlineSourceMatch.Groups[1].Value))
    if (!$hasSource) {
        throw "Card is missing required '원본:' line (path/URL or '원본: 해당 없음 — 이유'): $Path"
    }
    $skillCut = ([regex]::Split($skillRaw, '(?:\s+·\s+|\s*·?\s*원본\s*:)'))[0].Trim()
    $skillCut = ($skillCut -replace '\s*·\s*$', '').Trim()

    $installed = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $homeDir = [Environment]::GetFolderPath('UserProfile')
    $skillRoots = [Collections.Generic.List[string]]::new()
    foreach ($rel in @('.codex\skills', '.claude\skills', '.agents\skills')) {
        $skillRoots.Add((Join-Path $homeDir $rel))
    }
    if ($env:HERDR_SKILLS_DIR) { $skillRoots.Add($env:HERDR_SKILLS_DIR) }
    foreach ($dir in $skillRoots) {
        if (Test-Path -LiteralPath $dir -PathType Container) {
            foreach ($d in @(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue)) { [void]$installed.Add($d.Name) }
        }
    }
    $pluginCache = Join-Path $homeDir '.claude\plugins\cache'
    if (Test-Path -LiteralPath $pluginCache -PathType Container) {
        foreach ($sm in @(Get-ChildItem -LiteralPath $pluginCache -Filter 'SKILL.md' -Recurse -File -Depth 5 -ErrorAction SilentlyContinue)) {
            [void]$installed.Add($sm.Directory.Name)
        }
    }

    $missingSkills = [Collections.Generic.List[string]]::new()
    $parsedSkills = [Collections.Generic.List[string]]::new()
    $exempt = !$skillCut -or ($skillCut -match '^(?i)(?:없음|해당\s*없음|none)(?:$|[\s(\-—–:,/·])')
    if (!$exempt) {
        foreach ($seg in @($skillCut -split '[,()/+·]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
            if ($seg -match '^(?i)(?:없음|해당\s*없음|none)(?:$|[\s\-—–:])') { continue }
            foreach ($sm in [regex]::Matches($seg, '(?<![A-Za-z0-9_-])[a-z][a-z0-9_-]{1,63}(?![A-Za-z0-9_-])')) {
                $name = $sm.Value
                if ($name -notin $parsedSkills) {
                    $parsedSkills.Add($name)
                    if (!$installed.Contains($name)) { $missingSkills.Add($name) }
                }
            }
        }
    }
    if ($missingSkills.Count) {
        $warnMsg = "Installed skill not found: $($missingSkills -join ', ')"
        Write-Warning $warnMsg
        "PASS | Skill & source present (WARN: $warnMsg)"
    } elseif ($exempt) {
        "PASS | Skill exempt & source present ($skillCut)"
    } else {
        "PASS | Skill & source verified ($($parsedSkills -join ', '))"
    }
}

if ($CheckScripts) {
    $psFiles = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File)
    $bomMissing = [Collections.Generic.List[string]]::new()
    $parseErrors = [Collections.Generic.List[string]]::new()
    foreach ($f in $psFiles) {
        $bytes = [IO.File]::ReadAllBytes($f.FullName)
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        if ($text -match '[^\x00-\x7f]') {
            if ($bytes.Length -lt 3 -or $bytes[0] -ne 239 -or $bytes[1] -ne 187 -or $bytes[2] -ne 191) {
                $bomMissing.Add($f.Name)
            }
        }
        $tokens = $null; $errs = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errs)
        foreach ($e in $errs) { $parseErrors.Add("$($f.Name):$($e.Extent.StartLineNumber) $($e.Message)") }
    }
    if ($bomMissing.Count) { throw "Missing UTF-8 BOM: $($bomMissing -join ', ')" }
    if ($parseErrors.Count) { throw "Parse errors: $($parseErrors -join ' | ')" }
    Write-Output "PASS | $($psFiles.Count) scripts BOM & parse clean"
}

if ($Card) {
    Write-Output (Test-CardFile $Card)
} elseif (!$CheckScripts) {
    throw 'Specify -Card <card-path> and/or -CheckScripts.'
}
