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

No wake adapter exists: vibe 3.2.0's `vibe config schema` contains no hook key,
and no event stream is published to a parent process. A vibe primary therefore
uses the generic bounded foreground wait over `bin/fm-watch.sh`
(`docs/supervision-protocols/unknown.md`), which is what the unknown-harness
fallback prescribes; that is also why vibe is not offered as a secondmate.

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
- The composer read of an idle vibe pane is `unknown` (bare `>` row, same
  bare-glyph limitation agy has); the busy footer above is therefore the
  delivery acknowledgement, and it is registered as
  `FM_DELIVERY_VIBE_BUSY_REGEX_DEFAULT`.
- One `Escape` cancelled a running `sleep 30` turn and left an idle composer with
  no repollution; the typed `/exit` command closed the TUI and exited the pane's
  shell.

## Limits recorded, not worked around

- vibe keeps a sticky prompt row above the composer, so historical prompt text
  stays on screen. That is why nothing here classifies worker state from rendered
  text: only the delivery acknowledgement reads the screen.
- No hook system, no per-turn event record, no session-id file: a vibe task's
  recorded state comes from `fm-spawn`, `fm-interrupt`, and `fm-recovery`.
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
