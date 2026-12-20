# Run from the repository root with VHS 2, PowerShell 7 and ffmpeg.
Require pwsh
Output docs/demo.gif
Set Shell pwsh
Set FontSize 24
Set FontFamily "GulimChe"
Set Columns 88
Set Rows 18
Set LineHeight 1.16
Set Framerate 4
Set Padding 28
Set CursorBlink false
Set Theme { "name": "Board", "background": "#101720", "foreground": "#e2eaf2", "black": "#101720", "red": "#ff867f", "green": "#72dfab", "yellow": "#ffcf75", "blue": "#83baff", "magenta": "#cca3ff", "cyan": "#83d9f4", "white": "#e2eaf2", "brightBlack": "#a0b0c2", "brightRed": "#ff867f", "brightGreen": "#72dfab", "brightYellow": "#ffcf75", "brightBlue": "#83baff", "brightMagenta": "#cca3ff", "brightCyan": "#83d9f4", "brightWhite": "#ffffff", "cursor": "#101720", "selection": "#354254" }
Hide
Sleep 2s
Type@1ms "function Show-Board($mode) { Clear-Host; .\board.ps1 -Demo -Once -DemoState $mode -Width 88 -Height 18; [void][Console]::ReadKey($true) }; Show-Board Ready"
Enter
Wait+Screen@40s /검색 예제 데이터/
Show
Sleep 5s
Hide
Space
Sleep 500ms
Type@1ms "Show-Board Working"
Enter
Wait+Screen@40s /working/
Sleep 500ms
Show
Screenshot docs/working.png
Sleep 10s
Hide
Space
Sleep 500ms
Type@1ms "Show-Board Done"
Enter
Wait+Screen@40s /끝낸 일 2/
Sleep 500ms
Show
Sleep 10s
Hide
Space
Sleep 500ms
Type@1ms "Show-Board Blocked"
Enter
Wait+Screen@40s /입력 필요/
Sleep 500ms
Screenshot docs/blocked.png
Space
Sleep 500ms
Type@1ms "Show-Board Offline"
Enter
Wait+Screen@40s /조회 지연/
Sleep 500ms
Screenshot docs/offline.png
