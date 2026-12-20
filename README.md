# herdr-board

Windows에서 Herdr로 여러 에이전트를 돌릴 때, 남은 한도와 원격 작업, 방금 끝난 일을 한 화면에서 확인합니다.

![검색 결과에 날짜 필터를 추가하는 예제 작업이 시작되고 끝낸 일로 옮겨가는 모습](docs/demo.gif)

[Herdr](https://herdr.dev/) · [직접 돌려 보기](#직접-돌려-보기) · [내 방 연결](#내-방-연결)

## 써 본 곳

2026년 12월 21일, 이 배포본을 점검하려고 Herdr에 `board-snapshot-verify` 방을 열었습니다. 위 칸에서 PowerShell 검사를 실행하고 아래 칸에 현황판을 띄웠습니다. 검사 스크립트가 종료 코드 0을 반환할 때마다 이름과 시각을 기록해 아래 화면에서 확인했습니다.

![검사용 방에서 현황판이 읽은 PowerShell 실행 기록](docs/verification.png)

## Herdr 사이드바에 없는 정보

- **남은 한도**에서 5시간·주간 잔여율과 초기화까지 남은 시간을 봅니다. 기록이 없는 값은 `—`로 표시합니다.
- **작업**에서 다른 기기의 백그라운드 작업과 경과 시간을 봅니다. 연결이 끊기면 원격 조회 상태를 따로 표시합니다.
- **끝낸 일**에는 최근 24시간 동안 끝난 작업이 최대 다섯 개 남습니다. 종료 결과를 확인할 수 없으면 `끝남(결과 모름)`으로 표시합니다.

## 직접 돌려 보기

저장소 폴더에서 Windows PowerShell 5.1 또는 PowerShell 7을 열고 한 줄을 실행하세요. 예제 데이터로 동작하므로 Herdr나 에이전트 계정이 없어도 됩니다.

~~~powershell
.\board.ps1 -Demo
~~~

25초 주기로 작업이 시작되고 끝납니다. `Ctrl+C`로 멈추거나 `.\board.ps1 -Demo -Once`로 한 화면만 출력하세요.

## 내 방 연결

연결할 방의 PowerShell에서 칸 번호를 확인한 뒤 [설정 예시](board.config.json)를 복사하세요.

~~~powershell
herdr pane list
Copy-Item .\board.config.json .\board.local.config.json
~~~

`board.local.config.json`에서 `Session`은 방 이름으로, `LogRoot`는 그 방의 로그 폴더로 바꿉니다. 아래는 Codex 칸 하나만 지정한 예입니다. `Agents` 항목을 통째로 생략하면 이 방에서 실행 중인 Claude, Codex, agy 칸을 자동으로 찾습니다.

~~~json
{
  "BoardTitle": "herdr-board",
  "HerdrCommand": "herdr",
  "Session": "example-session",
  "LogRoot": "logs/room",
  "Agents": [
    { "Pane": "w9:p2", "Key": "codex", "Name": "Codex", "Role": "Search" }
  ]
}
~~~

~~~powershell
.\board.ps1 -ConfigPath .\board.local.config.json
~~~

상대 경로는 설정 파일 위치를 기준으로 읽습니다. 한도 표시에는 `CodexSessionsPath`에 지정한 세션 기록이나 `ClaudeUsageFile`, `AgyUsageFile`에 지정한 상태 JSON이 필요합니다. 작업 순서를 보려면 `OrderFile`에 텍스트 파일 경로를 넣고 파일에 `순서: 준비 → 실행 → 확인`처럼 한 줄을 적으세요. 개인 설정과 실제 로그는 공개 저장소에 올리지 마세요.

### 백그라운드 작업 기록

실행 도구가 `LogRoot`에 `card-<id>.md`, `exec-<id>.log` 또는 `exec-<id>.jsonl`과 함께 `exec-<id>.state.json`을 남기면 현황판이 읽습니다. 상태 파일에는 `schema` 값 1과 `session`, `card`, `cardPath`, `machine`, `wrapperPid`, `startedAt`, `state`를 기록합니다. 실행 중에는 `working`, 종료 시에는 `done`, `failed`, `blocked` 중 해당하는 상태와 `finishedAt`, `exitCode`를 기록합니다. 시간은 ISO 8601 형식입니다. [검사 예시](verify-board-scope.ps1)에서 경로와 프로세스 대조 방식을 볼 수 있습니다.

### 원격 조회

기본값은 꺼짐입니다. 원격 Windows 컴퓨터에 이미 연결되는 SSH 별칭과 실제 컴퓨터 이름을 아래 예시 대신 넣고 현황판을 실행하세요. `-NoRemoteProbe`를 붙이면 이번 실행에서는 원격 조회를 건너뜁니다.

~~~powershell
$env:HERDR_BOARD_REMOTE_ALIAS = 'example-remote'
$env:HERDR_BOARD_REMOTE_HOST = 'EXAMPLE-PC'
~~~

원격 컴퓨터의 `DesktopWorker\cards` 폴더는 사용자 홈 아래에 둡니다. 로컬 `LogRoot`의 `<id>-dispatch.json`에 `host`(SSH 별칭), `card`, `time`, `cardSha`(SHA-256)를 기록합니다. 현황판은 원격 호스트와 카드 해시를 대조해 작업 상태만 읽습니다. [원격 조회 예시](verify-board-remote.ps1)

## 상태별 화면

아래 세 화면과 첫 GIF는 예제 데이터로 찍었습니다.

### 1. 작업 실행 중

![원격 Codex가 날짜 필터를 추가하는 동안의 한도와 경과 시간](docs/working.png)

### 2. 사람의 입력을 기다리는 중

![Claude가 입력을 기다리는 칸과 요청 내용](docs/blocked.png)

### 3. 원격 조회 실패

![원격 조회가 지연되거나 실패한 상태](docs/offline.png)

## 확인 스크립트

~~~powershell
.\verify-board-redraw.ps1
.\verify-board-matrix.ps1
.\verify-board-scope.ps1
.\verify-board-remote.ps1
~~~

화면 덮어쓰기, 창 크기별 배치, 방별 작업 분리, 원격 조회를 검사합니다. 원격 검사는 예제 파일을 사용하므로 실제 SSH 연결이 필요 없습니다.

GIF와 상태별 화면을 다시 찍으려면 Windows에 [VHS](https://github.com/charmbracelet/vhs) 2, FFmpeg, PowerShell 7과 굴림체가 있는지 확인하고 저장소 루트에서 `vhs docs/demo.tape`를 실행하세요.

## 라이선스

[MIT](LICENSE)
