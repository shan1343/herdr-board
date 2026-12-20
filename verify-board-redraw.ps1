$ErrorActionPreference='Stop'
. "$PSScriptRoot/board-workers.ps1"
$original=[Console]::Out
$writer=[IO.StringWriter]::new()
try{
    [Console]::SetOut($writer)
    Write-BoardFrame @('long first line','second line')
    Write-BoardFrame @('short')
}finally{[Console]::SetOut($original)}
$e=[char]27
$expected="$e[Hlong first line$e[K"+[Environment]::NewLine+"second line$e[K$e[J$e[Hshort$e[K$e[J"
if($writer.ToString() -cne $expected){throw 'Frame redraw must home, overwrite line tails, and clear only trailing rows; never clear entire screen.'}
'Frame redraw passed'
