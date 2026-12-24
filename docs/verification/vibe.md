# Mistral Vibe CLI (vibe) verification record

Adapter: `vibe`, crewmate and scout only, tmux backend only.
Verified binary: vibe 3.2.0 (`/root/.local/bin/vibe`, a uv-tool shim that execs
the Rust binary), Linux, DeepSeek V4.1 Flash through the Mistral-hosted model.

Every fact below was measured live from a tmux pane on this host; nothing here is
copied from vendor documentation.

## Identity, measured from the process tree

```
$ ps -o pid=,ppid=,comm=,args=        # inside a vibe tool call
1931403 1543584 vibe-rs         vibe
1931709 1931403 vibe-app-server vibe-app-server
1949906 1931709 bash            /usr/bin/bash -c ...
```

- A tool subprocess's nearest harness ancestor is `vibe-app-server`; its parent
  `vibe-rs` is the long-lived session process. `bin/fm-session-lock-lib.sh`
  anchors the session lock on one of them (measured: `vibe-app-server`).
- Tool subprocesses carry `VIBE_SESSION=1`, `VIBE_APP_SERVER_BIN=<install path>`,
  and `MISTRAL_API_KEY`. `VIBE_SESSION` is the identity marker; `VIBE_APP_SERVER_BIN`
  is a path, not an identity, and is not read.
- `CLAUDECODE` is NOT scrubbed from inherited environments, so the marker is gated
  on a genuine vibe ancestry (see `tests/fm-vibe-harness.test.sh`).

## Primary session

`bin/fm-session-start.sh` inside a vibe session reports `harness: vibe` and
`bin/fm-lock.sh` acquires and verifies the session lock:

```
$ FM_HOME=<home> bin/fm-harness.sh     -> vibe
$ FM_HOME=<home> bin/fm-lock.sh        -> lock acquired: harness pid 1931709
$ FM_HOME=<home> bin/fm-lock.sh status -> lock: held by live harness pid 1931709
```

Before this adapter existed the same session reported
`error: cannot locate harness process in ancestry` and ran read-only.

The wake adapter is `bin/fm-vibe-rewake.sh`, armed by the `notification` hook that
`bin/fm-vibe-hook.sh install` registers in `$HOME/.vibe/hooks.toml`; the sections
below own its measured contract and its end-to-end proof. A primary home
without that hook install, or running outside a tmux pane, still falls back to
the generic bounded foreground wait over `bin/fm-watch.sh`
(`docs/supervision-protocols/unknown.md`).

## Worker launch, measured end to end

A tmux window running the exact adapter launch:

```
env -u CLAUDECODE -u VIBE_SESSION FM_VIBE_HARNESS=vibe \
  /root/.local/bin/vibe --trust --auto-approve "$(cat <home>/data/<id>/brief.md)"
```

- The TUI started with no trust dialog and ran the brief as its first turn.
- With a generated ship brief it created the requested file, committed on the
  task branch, and appended its own status line
  (`done: ready in branch fm/...`), i.e. the brief's status protocol works from a
  vibe worker unchanged.
- Without `--auto-approve` a bash call renders
  `Permission for the file_system.bash tool (sleep *)` with a four-option picker;
  a spawned pane has nobody to answer it, which is why the flag is mandatory.

## The startup update offer, measured (2026-12-17)

Measured on `vibe 3.2.2` with `3.2.4` published, in a 140x45 tmux pane, each
launch a fresh `VIBE_HOME` so one case could not teach another. The offer is the
pre-TUI dialog `A new Vibe release is available` / `3.2.2 → 3.2.4` /
`Update now · Continue with current version`, and a launched worker with nobody
at its pane never reaches its brief while it is up.

What decides it, per case (`-` means the launch started its brief with no dialog):

| case | `[update_cache]` in `cache.toml` | cached `enableUpdateChecks` | launch env | result |
| ---- | -------------------------------- | -------------------------- | ---------- | ------ |
| 1 | `latest_version = "3.2.4"`, undismissed | `true` | — | offer |
| 2 | same | `true` | `VIBE_ENABLE_UPDATE_CHECKS=false` | offer |
| 3 | same | `true` | `+ VIBE_ENABLE_AUTO_UPDATE=false` | offer |
| 4 | same | `true` | `VIBE_EXTERNAL_HARNESS=1` | offer |
| 5 | same | `false` | — | no offer |
| 6 | `dismissed_version = "3.2.4"` | `true` | — | no offer |
| 7 | absent | `true` | `VIBE_ENABLE_UPDATE_CHECKS=false` | no offer, and 90 s later still absent |

So the dialog is gated by exactly two files in the Vibe home and by nothing a
launcher can pass on its command line: the pending offer in
`$VIBE_HOME/cache.toml` `[update_cache]` (written by the daily background check,
`cli-rust/src/event_handler.rs spawn_background_update_check`), and
`enableUpdateChecks` in the cached snapshot `$VIBE_HOME/ui_startup_config.json`,
which the prompt reads before the launch environment's own config is built. `vibe
--help` exposes no update flag, and `--no-update`/`--skip-update` do not exist in
the binary. Case 2 is the decisive one: the environment variable that case 7
proves does stop the background check from caching an offer is too late for an
offer some earlier run already cached, so a launch cannot rely on it.

Resolution: `bin/fm-vibe-worker-home.sh` materializes a dedicated worker home
(`state/vibe-worker-home`, reached by `VIBE_HOME` on the launch line) that shares
every other entry of the owner's home through symlinks, seeds `cache.toml`
without the `[update_cache]` table, and seeds `ui_startup_config.json` with
`enableUpdateChecks = false`; `fm-spawn` adds
`VIBE_ENABLE_UPDATE_CHECKS=false`/`VIBE_ENABLE_AUTO_UPDATE=false` beside it. Run
against a stand-in owner home carrying an undismissed `3.2.4` offer with checks
on, the same launch showed the dialog on the owner's home and started the brief
immediately on the worker home. The owner's home is only read, so their own
offers and manual `vibe update` are unchanged, and
`bin/fm-wedge-recover.sh` still answers an offer shown by any other pane, always
with Continue.

## Worker model pin and provider credentials

`config/worker-model` and `bin/fm-vibe-model-check.sh` rest on these measurements.
They were taken on 2026-12-17 on vibe 3.2.2, which the `--model` refusal below was
re-measured against, and against the config and provider tables in this install.

```
$ vibe --resume abc123def456 --model mistral-vibe-cli-latest --trust hi
Error: --model only applies to a new session
```

- `vibe --help` describes `--model <ALIAS>` as "Model alias to use instead of
  'active_model' (new sessions only)". A relaunch that resumed a session and
  also passed a model therefore started no agent at all while the task's work
  stayed preserved - the failure state that reads like a silent worker.
- A resumed session's model is recorded per session
  (`$VIBE_HOME/logs/session/unified/<id>/meta.json` `model` and `model_name`), so
  a requested model cannot be applied to an existing conversation.
- `vibe/core/config/vibe_schema.py` ships the providers `mistral`
  (`api_key_env_var=MISTRAL_API_KEY`), `llamacpp` (no key) and `opencode-go`
  (`api_key_env_var=OPENCODE_API_KEY`), and `vibe/utils/api_keys.py` resolves a
  key from the run's credential, the environment, a held setup value,
  `$VIBE_HOME/.env`, then the keyring - in that order.
- This host's install keeps `OPENCODE_API_KEY` in `$VIBE_HOME/.env` only. That
  is why a model on the `opencode-go` provider works for a worker whose
  environment is otherwise sanitized, and why the pre-launch check reads the
  Vibe home's `.env` alongside the environment.
- A model whose credential is absent does not fail the launch loudly: the TUI
  opens its sign-in screen, and an unattended worker never starts its brief.

`tests/fm-worker-model-pin.test.sh` pins the launch-time behavior (pin applied,
absent pin left alone, explicit model winning, the refusal, the `.env` source,
the Mistral stored sign-in, a malformed pin), and
`tests/fm-control-relaunch.test.sh` pins the relaunch decisions: a relaunch that
must apply a model starts a new session, one with no model resumes, and the home
pin reaches a relaunch that records no model of its own.

## Idle, busy, delivery, interrupt

Captured frames (tmux `capture-pane`, text projection):

```
idle:
> 
─────────────────────────────── picovibe · auto approve ─
~/work/<dir>   DeepSeek V4.1 Flash (Mistral Hosted)[low] · usage ▍ 6% · ctx 9.24k/400k

busy (tool call):     ⠹ Running command… (9s Esc/Ctrl+C to interrupt)
busy (streaming):     ⣾ Generating… (8s Esc/Ctrl+C to interrupt)
```

- A steer sent by `bin/fm-send.sh` with `harness=vibe` landed and the worker
  answered it (measured: the reply `delivered-ok` appeared in the pane).
- A harness-less composer read of an idle vibe pane is `unknown` (bare `>` row, same bare-glyph limitation agy has), while a read that names `vibe` through `FM_COMPOSER_HARNESS` recognizes the row as `empty`; `bin/fm-send.sh`, `bin/fm-control.sh`, and the away-mode daemon's escalation guard and submit pass that harness identity, and `tests/fm-daemon.test.sh` pins the daemon propagation.
- The busy footer above remains the harness-scoped delivery signal registered as `FM_DELIVERY_VIBE_BUSY_REGEX_DEFAULT`.
- One `Escape` cancelled a running `sleep 30` turn and left an idle composer with
  no repollution; the typed `/exit` command closed the TUI and exited the pane's
  shell.

## Limits recorded, not worked around

- vibe keeps a sticky prompt row above the composer, so historical prompt text
  stays on screen. That is why nothing here classifies worker state from rendered
  text: only the delivery acknowledgement reads the screen.
- No per-turn event record and no session-id file: a vibe task's
  recorded state comes from `fm-spawn`, `fm-interrupt`, and `fm-recovery`.
  Its live turn boundaries reach firstmate only through the `notification` hook
  this record measures below, which is not a per-task record.
- `--worktree` and `--add-dir` are vibe features that firstmate does not use; the
  worktree comes from firstmate's own pool so the isolation contract stays one
  implementation.

## Resolved while verifying: the pane-readiness blocker

The first end-to-end dispatches on this host failed at worktree acquisition with
`treehouse get did not enter an isolated worktree within 60s ... last seen
'<project>': it is the spawning project itself`, and identically for `opencode`.
The cause was not the pool and not the adapter: this host's login shell takes
several seconds to draw its first prompt, so the setup line typed into the
brand-new window was discarded during shell startup, and the isolation wait then
spent its whole window on a pane that had never received the command.

`bin/fm-spawn.sh` now waits for the pane to report a shell in front and a drawn
prompt behind (`spawn_pane_shell_ready`) and proves each typed line landed,
retrying after Ctrl-U (`spawn_send_setup_line`, `spawn_send_launch_line`). A pane
whose backend answers no pane id at all keeps the previous plain send, so a
stubbed or unwired backend is never failed by an unobservable pane. With that in
place the same command spawns a vibe worker end to end:
`spawned <id> harness=vibe kind=ship mode=local-only window=firstmate:fm-<id>
worktree=~/.treehouse/<project>-<hash>/N/<project>`, the worker creates and
commits its file on `fm/<id>`, and appends
`done [at=...]: ready in branch fm/<id>`.
`tests/fm-spawn-pane-readiness.test.sh` pins the readiness wait, its deadline,
the Ctrl-U retry, and the unobservable-pane fallback.

## A whole site rebuilt from typed requests (2026-12-07)

The strongest evidence that the adapter is drivable is not a single spawn but a full
acceptance run: a Vibe session, used only through typed sentences, rebuilt an empty
Node shop until the project's own executable spec reported every domain green.

Target: a clone of the shop skeleton at its reset commit, so `routes/` was missing and
every domain failed with `FAIL server did not start`.
The session ran with `FM_HOME` on a dedicated test home whose `config/crew-harness`
reads `vibe`, and every request was typed into the pane by a script that only presses
keys (`send-keys`), never through `bin/fm-spawn.sh` or `bin/fm-send.sh`.
That script waits for the bare `>` composer row before typing, proves the typed line
became a live turn (`Esc/Ctrl+C to interrupt`), and waits for the composer to settle
again, which is the same pair of signals `bin/fm-busy-lib.sh` classifies on.

Result, measured with `git` and the project's spec, not from the transcript:

```
$ git -C <clone> rev-list --count main                  -> 122
$ git -C <clone> rev-list --merges main | wc -l         -> 0
$ commits not reachable from any refs/heads/fm/*        -> 0
$ grep -c 'Fast-forward' .git/logs/refs/heads/main      -> 27   (29 updates, 0 non-ff)
$ git -C <clone> status --porcelain | wc -l             -> 0
$ node check.js all                                     -> ok all
```

The reflog is the load-bearing fact: `main` moved 29 times and 27 of those were
`merge fm/<id>: Fast-forward`, so every commit reached `main` by landing a worker
branch and nothing was written by the supervising session itself.
Author identities are not load-bearing here and are not used as proof, because workers
commit with whatever git identity their worktree has.

Timing, from the replay log: 47 typed turns, 151.8 minutes cumulative, 3 min 12 s mean,
15 min 46 s for the slowest single request (the orders domain).
Eight requests settled in three seconds with no worker, because the domain they named
was already satisfied; the session said so each time rather than spawning a redundant
worker, which is the correct behavior and is recorded rather than hidden.

The plan, its task list, and its acceptance table are in
`docs/plans/2026-12-07-vibe-only-e2e-acceptance-plan.md`.

## Event hooks, measured on 3.2.0 and the 3.2.1 fork

The fork clone `projects/mistral-vibe` (3.2.1) and the installed 3.2.0 carry the
same hook contract. `vibe/core/hooks/config.py` reads `<project>/.vibe/hooks.toml`
and then `$VIBE_HOME/hooks.toml`, and `vibe/app_server/_host_hooks.py` fires
`notification`, `session_start`, and `session_end` from the Host, outside any turn.

Probe hooks written to `/root/.vibe/hooks.toml` recorded their own payload from a
real session (`vibe --trust --auto-approve` in a tmux pane, vibe 3.2.0):

```
$ cat /root/firstmate/data/vibe-turnend-hook/notify.log
1796649511.594780123
cwd=/tmp/vibeprobe-cwd
HOME=/root
MISTRAL_API_KEY=...
TMUX=/tmp/tmux-0/default,220432,1175
TMUX_PANE=%1274
VIBE_APP_SERVER_BIN=/root/.local/share/uv/tools/mistral-vibe/bin/vibe-app-server
---payload
{"hook_event_name": "notification", "session_id": "2d5c4327-a3b0-3dc5-4a93-eed444b8d774", "transcript_path": "/root/.vibe/logs/session/unified/2d5c4327-a3b0-3dc5-4a93-eed444b8d774", "cwd": "/tmp/vibeprobe-cwd", "parent_session_id": null, "notification_type": "turn_completed", "message": "Vibe finished its turn", "agent_name": "picovibe"}
---end
```

- The payload is one JSON object on stdin, and `hook_event_name` selects the event.
- `notification` adds `notification_type`, `message`, and `agent_name`, plus
  `tool_name` only for an approval. `session_start` adds `source`, `agent_name`,
  and `model`; `session_end` adds `reason` (`exit`, measured on `/exit`).
- `cwd` is the session's working directory and equals the hook process's `$PWD`.
- The hook inherits the app-server environment unchanged, so `HOME`, the model
  credential, `TMUX`, and `TMUX_PANE` are all visible. `VIBE_SESSION` is NOT set
  for hooks; it marks tool subprocesses only.
- `match` filters on the event value: `match = "re:turn_completed|turn_failed"`
  fired on `turn_completed`, the same form the herdr plugin uses for
  `re:approval_requested|question_asked|turn_failed`.
- `notification` and `session_end` never block the session. A probe that slept 6 s
  and exited 7 left the composer idle the whole time and its stdout was dropped;
  only the failure surfaced as the conversation line
  `⚠ notification hook 'fm-probe-slow' failed: THIS STDERR MUST BE IGNORED`.
  A Firstmate hook therefore stays silent and exits 0 on every path.
- Hooks bind when a session starts, as `vibe/cli-rust/src/hooks/mod.rs` states.

## No message-injection channel, measured

- `vibe/cli-rust/src/server/child.rs` starts the app server with
  `Stdio::piped()` on stdin, stdout, and stderr, so the client owns the only
  transport into a session.
- `vibe/app_server/_turns_in_flight_peers.py` is the per-`VIBE_HOME` loopback peer
  channel announced in `$VIBE_HOME/active/app-servers/<id>.json`. Its methods are
  `read`, `interrupt`, `pending_callbacks`, `pending_callback_answer`,
  `states_changed`, and `held`; none of them submits a prompt.
- `vibe/cli-rust/src/agent_socket.rs` serves headless runs only: `--agent-socket`
  refuses anything but `-p`/`--prompt-file`, and refuses `--continue`.

So the only channel that starts a turn in an already-open session is that
session's terminal, which is the channel `bin/fm-send.sh` already uses for Vibe
workers (see "Idle, busy, delivery, interrupt").

## Supervision rewake, measured end to end (2026-12-07)

Machine-level install, on the real `$HOME/.vibe/hooks.toml`:

```
$ printf '# Vibe hooks for this machine.\n' > ~/.vibe/hooks.toml
$ bin/fm-vibe-hook.sh install ; echo rc=$?
rc=0
$ cat ~/.vibe/hooks.toml
# Vibe hooks for this machine.
# BEGIN FIRSTMATE VIBE HOOKS
[[hooks]]
name = "firstmate-vibe-turn-end"
type = "notification"
match = "re:turn_completed|turn_failed"
command = 'bash "$HOME/.vibe/fm-firstmate-hook.sh"'
timeout = 5.0
description = "Arm Firstmate wake delivery when a turn ends, and record a failed turn"

[[hooks]]
name = "firstmate-vibe-session-start"
type = "session_start"
command = 'bash "$HOME/.vibe/fm-firstmate-hook.sh"'
timeout = 5.0
description = "Start Firstmate supervision when a session opens, so a reboot needs no turn to end"

[[hooks]]
name = "firstmate-vibe-session-end"
type = "session_end"
command = 'bash "$HOME/.vibe/fm-firstmate-hook.sh"'
timeout = 5.0
description = "Stand Firstmate wake delivery down when this session closes"
# END FIRSTMATE VIBE HOOKS
```

A real Vibe 3.2.0 session then ran in its own tmux session, in a probe home with
one in-flight `state/probe.meta`, and acquired that home's lock from a tool call:
`state/.lock` = `1623847`, which is its `vibe-app-server` pid.

The first turn ended and the hook armed delivery, with no blocking wait anywhere:

```
$ cat <probe-home>/state/.vibe-rewake-channel
session=031f3f87-0252-6ba0-14a5-dcb2ac5e3add
pane=%1275
lock_pid=1623847
delivered=
$ cat <probe-home>/state/.vibe-rewake.pid
1650283 031f3f87-0252-6ba0-14a5-dcb2ac5e3add %1275 1623847
$ tail -1 <probe-home>/state/.vibe-rewake.log
2026-12-07T13:22:04 run: started pid=1650283 session=031f3f87-... pane=%1275 lock_pid=1623847
```

A durable wake was appended to that home's queue while the session sat idle:

```
$ FM_HOME=<probe-home> bash -c '. bin/fm-wake-lib.sh; fm_wake_append check probe-e2e "check: end-to-end probe wake"'
$ cat <probe-home>/state/.wake-queue
1796649770	1	check	probe-e2e	check: end-to-end probe wake
```

Two seconds after the next turn end re-armed it, the rewaker typed the doorbell
into the idle pane and proved delivery by the turn that line started:

```
$ tail -2 <probe-home>/state/.vibe-rewake.log
2026-12-07T13:23:28 run: started pid=1698296 session=031f3f87-... pane=%1275 lock_pid=1623847
2026-12-07T13:23:30 run: delivered wake shape 1:1 pid=1698296
$ cat <probe-home>/state/.vibe-rewake-channel
session=031f3f87-0252-6ba0-14a5-dcb2ac5e3add
pane=%1275
lock_pid=1623847
delivered=1:1
```

Pane capture of the same moment (the typed line is the wake; the session had been
idle on its composer):

```
> reply with the single word ready and stop
───────────────────────────────────────────────────────────────────────────────
  ready
> firstmate: a supervision wake is queued for this home. Run bin/fm-wake-drain.sh, handle every entry it prints, then run the exact WAKE_ACK_REQUIRED
  --ack-through command. The turn-end hook owns continuity, so do not run bin/fm-watch.sh or bin/fm-watch-arm.sh.
───────────────────────────────────────────────────────────────────────────────
⏵ Ran 12 commands, thought (40 lines) · 25s

  Wake drained and acknowledged.

  • Row 1 (check, probe-e2e — "check: end-to-end probe wake") handled: no registered custom check exists for probe-e2e (state/probe-e2e.check.sh
    absent, only probe.meta), so the row was informational delivery proof — nothing to repair or dispatch.
  • Watcher-down banner was a supervision warning only; per the wake instruction the turn-end hook owns continuity, so no fm-watch.sh/fm-watch-arm.sh
    run.
  • Ran the exact ack bin/fm-wake-drain.sh --ack-through 1 --recovery-generation 1673678.1796649770.ONTJP6 → exit 0; queue empty, marker now
    acked:handling:1673678.1796649770.ONTJP6.
```

`state/.wake-queue` was empty afterwards: the wake was delivered, handled, and
acknowledged without a single foreground wait, and the handling turn's own turn
end re-armed a fresh rewaker (`run: started pid=1718421 ...`) that kept the
recorded `delivered=1:1` shape and therefore did not redeliver.

`/exit` in that session exercised the `session_end` hook on the real receiver:

```
$ tail -1 <probe-home>/state/.vibe-rewake.log
2026-12-07T13:24:07 stop: terminated rewaker pid=1718421 session=031f3f87-...
$ cat <probe-home>/state/.vibe-rewake-channel      # gone
$ cat <probe-home>/state/.vibe-rewake.pid          # gone
```

A second live run on the committed build repeated the same loop in one scripted
sequence: `armed: session=16c7f798-... pane=%1277 lock_pid=2401635` at the first
turn end, one appended wake, `run: delivered wake shape 1:1 pid=2405408` two
seconds later, the doorbell line visible in the pane, and `state/.wake-queue` back
to 0 bytes after the session drained and acknowledged it.

## Session-start repair, measured (2026-12-07)

The mechanism is the default rather than a manual install: a Vibe session start runs
`bin/fm-vibe-hook.sh ensure` (from `bin/fm-bootstrap.sh`, local phase), which
installs a missing region, refreshes a stale region or receiver, and turns any
refusal into one actionable line.

Measured with a temporary HOME and a fake `ps` reporting a `vibe-app-server`
ancestry, so `bin/fm-harness.sh` resolves `vibe`:

```
$ HOME=<tmp> FM_HOME=<tmp-home> FM_BOOTSTRAP_DETECT_ONLY=1 FM_BOOTSTRAP_NETWORK=skip bin/fm-bootstrap.sh
MISSING: the Vibe turn-end supervision hook (install: bin/fm-vibe-hook.sh install) - refused: Vibe hooks config is not a regular non-symlink file at <tmp>/.vibe/hooks.toml.
$ ls -l <tmp>/.vibe/hooks.toml        # still the captain's symlink, untouched
lrwxrwxrwx ... -> ../real.toml

$ printf '1\n' > <tmp-home>/state/.lock   # the session that holds the home's lock
$ HOME=<tmp> FM_HOME=<tmp-home> FM_BOOTSTRAP_NETWORK=skip bin/fm-bootstrap.sh
BOOTSTRAP_INFO: the Vibe turn-end supervision hook in <tmp>/.vibe installed the Firstmate region; installed the hook receiver.
$ grep -c 'BEGIN FIRSTMATE VIBE HOOKS' <tmp>/.vibe/hooks.toml
1

$ rm <tmp-home>/state/.lock                 # no session lock: report, never write
$ HOME=<tmp2> FM_HOME=<tmp-home> FM_BOOTSTRAP_NETWORK=skip bin/fm-bootstrap.sh
MISSING: the Vibe turn-end supervision hook (install: bin/fm-vibe-hook.sh install) - the Firstmate Vibe hook region is missing from <tmp2>/.vibe/hooks.toml.
$ grep -c 'BEGIN FIRSTMATE VIBE HOOKS' <tmp2>/.vibe/hooks.toml
0
```

`ensure` is silent when the region and receiver are current, so a healthy session
start prints nothing about the hook. `ensure --check` exits 3 with the reason and
writes nothing, and that is the mode a lock-refused or standalone run uses, so a
machine-level config change only ever comes from the session holding that home's
lock. A stale region (after an update that changes the registered hooks) or a
stale receiver is refreshed instead, and the captain's own hooks outside the
marked region stay byte-identical.

The `firstmate-vibe-session-start` region was added on 2026-12-16 to close the reboot silence described below, so a capture taken before that date shows only the two earlier blocks.

`bin/fm-vibe-rewake.sh status` reports the same channel, delivery-rewaker and classification-cycle liveness, and queue shape that these captures show, and `tests/fm-vibe-hook.test.sh` pins the installer
region, `ensure`'s install/refresh/silent/refused outcomes, the session-start
diagnostic and repair, the receiver's silence and home scoping, one delivery per
queue shape, the durable `vibe-rewake-delivery` wake on an unproved delivery, and
the stand-down on a lock-owner change or another session's close.

## Supervision classification, measured end to end (2026-12-08)

Hook mode moved supervision out of the turn but left nothing filling the wake queue: `bin/fm-vibe-rewake.sh` watched `state/.wake-queue` and typed a wake when a row existed, while the classifier that creates rows (`bin/fm-watch.sh`, normally under `bin/fm-watch-arm.sh`) ran nowhere, because this mode forbids the session from starting it.
A worker that finished therefore stayed silent, and that is the gap measured here.
Both halves now belong to the detached rewaker: it keeps one `bin/fm-watch-arm.sh` cycle as its own tracked child, absorbs its output, and delivers what that cycle queues.

Measurement fixture, outside any real home.
It replaces only the terminal (a fake tmux whose composer turns busy on Enter, the same transition the production code proves) and the harness process name (`vibe-rs`, a copy of bash, which is how `bin/fm-session-lock-lib.sh` identifies a Vibe session).
Everything else is the production path: the real hook entry point (`fm-vibe-rewake.sh arm <session> turn_completed`), the real arm, the real watcher, the real queue, and production poll cadences (`FM_POLL` 15s, `FM_SIGNAL_GRACE` 30s, `FM_VIBE_REWAKE_POLL` 2s).
The fixture home holds one in-flight `state/probe.meta`, a live `state/.lock`, and a `state/probe.status` whose pre-existing `working:` line is already marked surfaced, so the only new event is the one the worker appends.

The measured gap, against the rewaker as shipped (`git show HEAD:bin/fm-vibe-rewake.sh`):

```
start=2026-12-08T09:58:27Z lock_pid=1786852
appending done: at 2026-12-08T09:58:30Z
queue_rows=0            # state/.wake-queue did not even exist
queue_bytes=0
typed=0                 # nothing reached the pane
--- rewaker log ---
2026-12-08T09:58:27 run: started pid=1786854 session=session-r pane=%7 lock_pid=1786852
```

Twelve seconds after a `done:` line was appended, the rewaker had logged nothing but its own start: it was polling an empty queue nothing would ever fill.

The same home with only `bin/fm-watch.sh` running classifies that status change and queues it, which is the half the hook mode had lost:

```
before_rows=0
$ FM_HOME=<fixture> FM_POLL=1 bin/fm-watch.sh
signal: <fixture>/state/probe.status
after_rows=2
```

The fixed rewaker, driven only by the hook entry point, with no session action at any point:

```
fixture=<fixture> prepared at 2026-12-08T09:56:57Z
session_lock_source: pid=1743610 comm=vibe-rs
== 1. a turn end arms the detached rewaker through the installed hook path (2026-12-08T09:56:57Z)
status: channel: session=session-proof pane=%7 lock_pid=1743610 delivered= rewaker: running pid=1744108 session=session-proof pane=%7 queue: pending=0 shape=none watch: running pid=1744157 session=session-proof
after 20s idle: typed=0 queue=0
== 2. the worker appends its done: line while the session is idle (2026-12-08T09:57:18Z)
== 3. delivered at 2026-12-08T09:58:02Z, 219 polls of 0.2s after the append, no session action
typed_lines=1:
09:58:02Z firstmate: a supervision wake is queued for this home. Run bin/fm-wake-drain.sh, handle every entry it prints, then run the exact WAKE_ACK_REQUIRED --ack-through command. The turn-end hook owns continuity, so do not run bin/fm-watch.sh or bin/fm-watch-arm.sh.
queue_rows=2:
1796723880	1	signal	probe.status	signal: <fixture>/state/probe.status
1796723880	2	signal	probe.status	signal: <fixture>/state/probe.status
rewaker log:
2026-12-08T09:56:57 run: started pid=1744108 session=session-proof pane=%7 lock_pid=1743610
2026-12-08T09:56:57 run: watcher cycle started arm=1744157 pid=1744108
status: channel: session=session-proof pane=%7 lock_pid=1743610 delivered= rewaker: stopped queue: pending=2 shape=1:2 watch: stopped
== 4. session close stands delivery and classification down (2026-12-08T09:58:02Z)
status_after_stop: channel: none rewaker: stopped queue: pending=2 shape=1:2 watch: stopped
channel_after_stop=0 watch_pidfile_after_stop=0
```

The `done:` line appended at 09:57:18 reached the idle terminal at 09:58:02 with 44 seconds of latency and no action from the session: one 15s watcher poll, then the watcher's own 30s signal grace before it closes the reason line, then the 2s delivery poll.
That latency is the watcher's, not this mechanism's, and it is the same one the pre-hook mode had.
Each idle second before the append produced no wake, so an in-progress status line still does not disturb an idle session.

`delivered=1:2` in the channel after the delivery is the single-delivery record: a second pass over the same queued rows never types a second doorbell, and the session end clears the channel, the rewaker pidfile, and the classification cycle's pidfile, leaving no process behind.

`tests/fm-vibe-hook.test.sh` pins the loop without a real Vibe session: `fm-vibe-rewake: a worker's done: line typed while the session is idle is classified and delivered` (a primed status file stays quiet, one appended `done:` line is classified into the queue and typed exactly once) and `fm-vibe-rewake: a session close leaves no supervision cycle behind` (the watcher the rewaker started is gone after the close).
It also pins the durable `vibe-rewake-watch` wake on bounded watcher failures, its delivery before the rewaker stands down, the restart start-failure path, and that a lock change during delivery leaves a successor watch alone; `tests/fm-vibe-rewake.test.sh` pins the home-directory pane resolution, plain-shell rejection, ambiguity refusal, explicit-`TMUX_PANE` precedence, and whitespace-safe home paths.

## Reboot silence, measured and closed (2026-12-16)

After the machine restarted at 2026-12-16T11:02Z, supervision stayed silent for about 28 hours: seven tasks finished and no wake reached the captain.
The measured cause was three design gaps, not one incident, and each is now closed by behavior rather than by a retry.
All three are pinned by `tests/fm-vibe-rewake.test.sh`, which drives the real arm through a fake `vibe` process over a real private tmux server.

1. `state/.lock` still named pid `1581528`, which the reboot had killed, and the arm only asked whether the lock was already this session's, so every arm returned silently.
   The arm now reclaims a dead or otherwise reclaimable owner through `bin/fm-lock.sh` - which still refuses a different live session - and records the takeover as one durable `vibe-rewake-lock-reclaimed` check wake.
2. Arming depended on a turn-end event, and after a reboot no turn ends until the captain speaks, so nothing arming never happened.
   `bin/fm-vibe-hook.sh` now also registers a `session_start` hook, so supervision starts when the session opens.
3. The arm only started the classification cycle when something was already pending, so an empty queue with no work in flight meant nobody classified the work that then finished.
   The rewaker keeps its classification cycle for as long as the session lives, whatever is pending.

Each case was run against the unmodified script (`git checkout` of the branch base) and against the fix, in isolation:

```
--- dead lock owner reclaimed
not ok - the arm left state/.lock naming the dead pid 947156, so supervision stays off
ok - vibe rewake: a dead lock owner is reclaimed and the takeover is recorded
--- live foreign lock owner (guard regression, passes both ways)
ok - vibe rewake: a live foreign lock owner is still refused, never reclaimed
--- empty queue at session start
not ok - no supervision process started for an empty home: stopped
ok - vibe rewake: an empty queue at session start still runs the classification cycle
--- simulated reboot, no turn ever ending
not ok - the rebooted session kept the dead owner's lock
ok - vibe rewake: a simulated reboot resumes supervision without any turn ending
--- unusable lock reported once
not ok - an unusable lock must be reported exactly once, not silently and not repeatedly (expected '1', got '0')
ok - vibe rewake: an unusable lock is reported once instead of refusing silently
```

The verifier must see, in the live path, `state/.lock` naming the current session and `bin/fm-vibe-rewake.sh status` reporting `rewaker: running` and `watch: running` for a home whose queue is empty.
