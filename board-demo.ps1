# Synthetic states for an offline run. No account files or Herdr process needed.
function Get-BoardDemo([DateTimeOffset]$Now,[string]$Phase='Working') {
    $sessions=@(
        [pscustomobject]@{Id='claude';Kind='claude';Role='Docs';Pane='demo-docs'}
        [pscustomobject]@{Id='codex';Kind='codex';Role='Search';Pane='demo-search'}
        [pscustomobject]@{Id='agy';Kind='agy';Role='Tests';Pane='demo-tests'}
    )
    $busy=$Phase -in 'Working','Blocked'
    $states=@{claude='idle';codex='idle';agy='idle'}
    if($busy){$states.codex='working'}
    if($Phase -eq 'Done'){$states.codex='done'}
    if($Phase -eq 'Blocked'){$states.claude='blocked'}
    $job=[pscustomobject]@{Agent='codex';Title='검색 결과에 날짜 필터 추가';Minutes=4;Model='gpt-6.3-astra';Effort='high';Device=@{Name='원격'};Remote=$true;State='done';CompletedAt=$Now}
    [pscustomobject]@{
        Sessions=$sessions
        Agents=@(foreach($session in $sessions){
            [pscustomobject]@{pane_id=$session.Pane;agent_status=$states[$session.Id]}
        })
        Workers=[pscustomobject]@{
            Available=$true
            Active=@(if($busy){$job})
            Finished=@(if($Phase -eq 'Done'){$job})
        }
        Backlog=''
        Done="| 1 | 검색 예제 데이터 만들기 | Claude | 완료 | $($Now.AddMinutes(-5).ToString('o')) |"
        Usage=@(
            [pscustomobject]@{Id='claude';Model='Claude Opus 5.5';Effort='High';FiveLeft=39;FiveReset=$Now.AddMinutes(88);WeekLeft=85;WeekReset=$Now.AddHours(91)}
            [pscustomobject]@{Id='codex';Model='gpt-6.3-astra';Effort='high';FiveLeft=50;FiveReset=$Now.AddMinutes(37);WeekLeft=72;WeekReset=$Now.AddHours(102)}
            [pscustomobject]@{Id='agy';Model='Gemini 4 Neon (High)';FiveLeft=20;FiveReset=$Now.AddHours(2);WeekLeft=19;WeekReset=$Now.AddHours(49)}
        )
    }
}
