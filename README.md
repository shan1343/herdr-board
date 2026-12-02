# Herdr Board

When three AI coding agents work on different tasks at the same time, the hardest part is knowing what needs your attention. A finished task can look busy, a remote worker can disappear from view, and a blocked task can wait unnoticed.

Herdr Board is a Windows terminal dashboard for people who coordinate Claude Code, Codex and Antigravity in [Herdr](https://herdr.dev/). It puts agent activity, task cards, background workers and subscription quota in one place without asking a model to summarize itself. The dashboard itself makes no model calls.

![Herdr Board with synthetic example data](docs/demo.png)

*Actual terminal capture with synthetic data, from v2.9. Current version (v2.13) adds flicker-free overwrite redraw, live-process-only task filtering, color-coded short model/effort labels, fresh blocked highlights with rate-limited alerts, and a 5-item recent completed view.*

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
~~~

The redraw check verifies overwrite-in-place output without clearing the screen. The matrix exercises narrow and wide terminal frames; the scope suite checks room ownership and lifecycle display. Remote fixtures test host and receipt validation, timeouts and cache behaviour without contacting a machine.

## Why this design

The original problem was coordination, not a shortage of agents. A person should be able to spend time deciding what work matters and reviewing results instead of polling several terminals. The board reads evidence from the system and keeps uncertain outcomes visible. It deliberately does not allocate work, approve actions or claim that an agent's output is correct.

Claude, Codex and agy contributed implementation, research and review inside the multi-agent workspace that the board monitors. The person operating that workspace chose the problem, safety boundaries, layout and acceptance criteria using real screens.

MIT license.