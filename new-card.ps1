[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$')][string]$Name,
    [string]$Body,
    [string]$Skill,
    [string]$Source,
    [switch]$UseTemplate,
    [string]$LogRoot = (Join-Path $PSScriptRoot 'logs')
)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrEmpty($Body)) {
    $skillVal = if ($Skill) { $Skill } else { '<스킬명 또는 없음>' }
    $sourceVal = if ($Source) { $Source } else { '<원본 경로/URL 또는 해당 없음 — 이유>' }
    $Body = @(
        "# 카드 ${Name}:"
        "- 스킬: $skillVal"
        "- 원본: $sourceVal"
        "- 끝 조건: <결과 파일 경로>"
    ) -join [Environment]::NewLine
} elseif ($UseTemplate -or $PSBoundParameters.ContainsKey('Skill') -or $PSBoundParameters.ContainsKey('Source') -or $Body -match '(?m)^#') {
    $prefix = [Collections.Generic.List[string]]::new()
    if ($Body -notmatch '(?m)^[ \t]*(?:-[ \t]*)?스킬[ \t]*:') {
        $prefix.Add("- 스킬: $(if($Skill){$Skill}else{'<스킬명 또는 없음>'})")
    }
    if ($Body -notmatch '(?m)^[ \t]*(?:-[ \t]*)?원본[ \t]*:') {
        $prefix.Add("- 원본: $(if($Source){$Source}else{'<원본 경로/URL 또는 해당 없음 — 이유>'})")
    }
    if ($prefix.Count) {
        $lines = @($Body -split '\r?\n')
        if ($lines.Count -gt 0 -and $lines[0] -match '^#') {
            $rest = if ($lines.Count -gt 1) { @($lines[1..($lines.Count-1)]) } else { @() }
            $Body = (@($lines[0]) + @($prefix) + $rest) -join [Environment]::NewLine
        } else {
            $Body = (@($prefix) + $lines) -join [Environment]::NewLine
        }
    }
}
$path = Join-Path $LogRoot "card-$Name.md"
$bytes = [Text.UTF8Encoding]::new($false).GetBytes($Body)
# CreateNew refuses an existing card even when two writers arrive together.
$stream = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
$path