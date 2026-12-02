<h1 align="center">Herdr Board</h1>

<p align="center">
클라우드와 여러 기기에서 AI 에이전트 여러 개를 동시에 돌리면 누가 무엇을 하고 있는지 잘 보이지 않습니다.<br>
Herdr Board는 에이전트 상태, 작업 카드, 백그라운드 작업, 남은 사용량을 터미널 한 화면에 모아 보여 주는 현황판입니다.
</p>

<p align="center"><img src="docs/demo.png" alt="Herdr Board terminal screen with synthetic example data" width="880"></p>

<p align="center">
<a href="#get-started-in-three-steps">Get started</a> ·
<a href="#what-the-board-helps-you-decide">Reading the board</a> ·
<a href="#task-cards-name-a-skill-and-a-source">Task cards</a> ·
<a href="#configure-a-live-room">Live room</a> ·
<a href="#verify">Verify</a>
</p>

Herdr Board is a Windows terminal dashboard for people who coordinate Claude Code, Codex and Antigravity in [Herdr](https://herdr.dev/). It puts agent activity, task cards, background workers and subscription quota in one place without asking a model to summarize itself. The dashboard itself makes no model calls.

*The screenshot is an actual terminal capture with synthetic data, from v2.9. v2.13 added flicker-free overwrite redraw, live-process-only task filtering, color-coded short model/effort labels, fresh blocked highlights with rate-limited alerts, and a 5-item recent completed view. v2.14 adds task-card checks.*

## Get started in three steps

1. Clone this repository and open Windows PowerShell 5.1 or PowerShell 7.
2. Try the dashboard and its background view with synthetic data:

   ~~~powershell
   .\board.ps1 -Demo
   .\bg-view.ps1 -Demo
   ~~~

3. Connect your own Herdr room: copy the sample configuration to a private file, run `herdr pane list`, and set the pane IDs, session and log root. Then run:

   ~~~powershell
   .\board.ps1 -ConfigPath .\board.local.config.json
   .\bg-view.ps1 -Session example-session -LogRoot .\logs\room
   ~~~

Use Ctrl+C to stop a view, or add `-Once` to print one frame. Both views must point at the same room and log root.

## What the board helps you decide

| Question | Where to look |
|---|---|
| Who is working or needs input? | Agents: role, activity, model and effort. |
| What is still running? | Tasks and background workers: card, elapsed time and device. |
| What has changed since I last looked? | Finished work: done, failed, cancelled or ended with unknown outcome. |
| Can I start another task before my quota resets? | Subscription usage and reset times, when local captures are available. |

Room isolation matters: tasks belonging to one project should not silently become the work of another. Agent state refreshes every five seconds; expensive local queries and remote snapshots are cached. A process that exits without a reliable result is labelled ended, rather than invented success.

## Task cards name a skill and a source

Background work starts from a task card (`card-<name>.md`). From v2.14 every card states which skill the worker should use and which original file or URL it works from:

~~~markdown
# 카드 example:
- 스킬: humanizer
- 원본: docs/plan.md
- 끝 조건: logs/example-result.md
~~~

`new-card.ps1 -Name example` writes this template. `check-card.ps1 -Card <path>` rejects a card without a `스킬:` or `원본:` line and warns when a named skill is not installed in the local skill folders. `스킬: 없음` and `원본: 해당 없음 — <reason>` are accepted when nothing applies.

`run-board-worker.ps1` starts a checked card as a Codex worker in a hidden PowerShell 7 process and writes the `exec-<run-id>.state.json` file the board reads. When the run ends without any trace of the named skill, or ends without doing the work, it is recorded as failed and the board raises a blocked alert.

## Configure a live room

The sample configuration uses example pane IDs. Each agent entry needs a Pane, Key (claude, codex or agy), Name and Role. Multiple agents can share a platform. Session and log roots can differ between rooms; use the same values in the two views.

For compatible local worker logs, provide a matching card file and a lifecycle JSON file named `exec-<run-id>.state.json`. The state records schema 1, session, card, cardPath, machine, wrapperPid, startedAt, finishedAt, state, exitCode, model and effort. Terminal states require reliable lifecycle evidence. Legacy logs remain supported, but unknown outcomes stay unknown.

Optional remote monitoring is read-only and disabled unless both environment variables are configured. Use an SSH alias you already trust and the expected remote Windows computer name:

~~~powershell
$env:HERDR_BOARD_REMOTE_ALIAS = 'example-remote'
$env:HERDR_BOARD_REMOTE_HOST = 'EXAMPLE-PC'
~~~

Remote cards live under the remote user's DesktopWorker/cards folder or an immediate batch folder. The local room's log directory must contain a matching <card-id>-dispatch.json receipt with host (SSH alias), card, time (ISO 8601) and cardSha (SHA-256), plus optional model and effort. The remote query verifies host, card hash and worker state/process ownership. It uses non-interactive SSH with a cached snapshot; inaccessible or expired responses do not count as running workers. This is monitoring, not remote task dispatch.

Quota displays only when compatible local status captures are available. Keep local config, session logs and real terminal captures private. The demo does not use your live data.

## Verify

~~~powershell
.\verify-board-redraw.ps1
.\verify-board-matrix.ps1
.\verify-board-scope.ps1
.\verify-board-remote.ps1
.\verify-board-worker-launch.ps1
.\check-card.ps1 -CheckScripts
~~~

The redraw check verifies overwrite-in-place output without clearing the screen. The matrix exercises narrow and wide terminal frames; the scope suite checks room ownership and lifecycle display. Remote fixtures test host and receipt validation, timeouts and cache behaviour without contacting a machine. `-CheckScripts` confirms every script parses and keeps its UTF-8 BOM.

## Scope and credits

The board reads evidence from the system and keeps uncertain outcomes visible. It does not allocate work, approve actions or judge whether an agent's output is correct.

Claude, Codex and agy contributed implementation, research and review inside the multi-agent workspace that the board monitors. The person operating that workspace chose the problem, safety boundaries, layout and acceptance criteria using real screens.

MIT license.
