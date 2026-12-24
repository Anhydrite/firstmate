# vibe (Mistral Vibe CLI)

Verified on vibe 3.2.0 through a tmux pane on Linux, and re-verified on 3.2.2 for the update offer, its safe answer, and the interrupt path (captures in `tests/captures/vibe-3.2.2`).
Crewmate and scout launches are verified, and a primary's own supervision is hook-owned (`bin/fm-vibe-rewake.sh`, `docs/supervision-protocols/vibe.md`); it never runs a secondmate.

## Identity

- The session process is `vibe-rs` (the Rust TUI/model loop); the child that
  spawns tool subprocesses is `vibe-app-server`. Both are anchored exact names in
  `bin/fm-harness.sh` and `bin/fm-session-lock-lib.sh`, and the session lock's
  anchor pid is one of them.
- vibe publishes `VIBE_SESSION=1` on every tool subprocess it runs. It does not
  scrub an inherited `CLAUDECODE`, so the marker is gated on a genuine vibe
  ancestry exactly like `FM_OMP_HARNESS` and `FM_HERMES_HARNESS`: inside a vibe
  tree it identifies the session, and anywhere else it changes nothing.
- `FM_VIBE_HARNESS=vibe` is the launch-boundary override `bin/fm-spawn.sh`
  establishes. It is a precedence override, never evidence on its own.
- `bin/fm-spawn.sh` clears `VIBE_SESSION` at every other harness's launch
  boundary, so a worker launched from a vibe primary is never read as vibe when
  its own ancestry cannot answer.

## Launch

```
env -u CLAUDECODE ... VIBE_HOME=<worker home> VIBE_ENABLE_UPDATE_CHECKS=false \
  VIBE_ENABLE_AUTO_UPDATE=false FM_VIBE_HARNESS=vibe <vibe> --trust \
  --auto-approve [--model <alias>] [--thinking <level>] "<launch brief>"
```

- The brief rides the positional initial-prompt argument, encoded by the same
  `__OPINPUT__` helper kiro and hermes use.
- `--trust` accepts the disposable worktree for that invocation only; without it
  the worker parks on vibe's folder-trust dialog, which no one answers in a
  spawned pane.
- `--auto-approve` is the yolo posture: without it every bash call renders a
  `Permission for the file_system.bash tool` picker and the turn stalls.
- `--model` takes a model alias from `vibe --help`/`vibe config`; `--thinking`
  takes the shared `low|medium|high|xhigh|max` vocabulary (vibe also accepts
  `off` and per-model levels).
- Leading the launch with `--resume <session-id>` continues the session that id
  names, and vibe refuses both `--thinking` and `--model` in that same command
  (measured on 3.2.0 and 3.2.2; `--model` answers "Error: --model only applies
  to a new session"). A relaunch that resumes this session's exit hint therefore
  drops the effort level (`bin/fm-control-lib.sh`'s
  `fm_control_relaunch_effort_flag`), and one that must apply a model, from
  `--model` or `config/worker-model`, drops the resume and starts a new session
  instead (`fm_control_relaunch_model_needs_new_session`). A resumed session
  keeps the model it recorded, so nothing else can apply one after the fact.
- A model's provider credential must exist before the launch: an unattended
  worker whose provider key is absent parks on vibe's sign-in screen instead of
  running its brief, so `bin/fm-spawn.sh` runs
  `bin/fm-vibe-model-check.sh` and refuses with the model, provider, and
  missing credential named (`bin/fm-worker-model-lib.sh` owns the resolution;
  `docs/verification/vibe.md` owns the evidence).
- `VIBE_HOME` points at the dedicated worker home
  `bin/fm-vibe-worker-home.sh` materializes under `state/vibe-worker-home`; it
  is what keeps the startup update offer out of a launch (see below), and it
  shares the owner's credentials, `config.toml`, hooks, skills, plugin data,
  session journals, and app-server registry through symlinks, so `--resume`
  still finds this worker's own session.
- `VIBE_ENABLE_UPDATE_CHECKS=false` rides the launch environment. It is read
  through the `VIBE_*` config env layer and disables the background update
  check (`cli-rust/src/event_handler.rs spawn_background_update_check`), so no
  pending version is ever cached in the worker home for a later launch to
  prompt about; `VIBE_ENABLE_AUTO_UPDATE=false` keeps an automatic upgrade from
  running under a live worker.
- The tmux backend only.

## Idle, busy, and delivery

- Idle composer: a bare `>` row with the mode footer row below it
  (`picovibe · accept edits` / `picovibe · auto approve`) and a status row
  carrying the project path, model, `usage`, and `ctx`.
  The same bare `>` row reads `empty` when the caller names the recorded harness through `FM_COMPOSER_HARNESS=vibe`, as `bin/fm-send.sh`, `bin/fm-control.sh`, and the away-mode daemon's escalation guard and submit do, while a harness-less read stays `unknown` under the dead-shell rule like agy's bare `>`.
- Busy: one live-turn row carries the interrupt chord, `⣾ Generating… (8s
  Esc/Ctrl+C to interrupt)` while the model streams and `⠹ Running command… (0s
  Esc/Ctrl+C to interrupt)` while a tool call runs. `Esc/Ctrl+C to interrupt` is
  the delivery acknowledgement that a submitted Enter landed
  (`FM_DELIVERY_VIBE_BUSY_REGEX_DEFAULT`). It is a delivery guard only: no
  recorded busy state is written from rendered text.
- vibe's event hooks carry no worker task state, so there is no busy-state adapter and a
  task's state comes from the `fm-spawn`/`fm-interrupt`/`fm-recovery` records
  plus that rendered acknowledgement.

## Startup update offer

- When the update cache holds a version above the installed one, vibe draws a
  pre-TUI dialog before the config is read: `A new Vibe release is available`,
  the `3.2.2 → 3.3.0` pair, and the two chips ` Update now ` / ` Continue with
  current version `. It draws once and never repaints, so an unanswered offer
  reads as an ordinary idle pane and the session never starts.
- The dialog is decided by exactly two files in the Vibe home, both read before
  the launch environment's config is built: the pending offer in
  `$VIBE_HOME/cache.toml` `[update_cache]` (`latest_version` above the installed
  version, unless it equals `dismissed_version`) and `enableUpdateChecks` in the
  cached snapshot `$VIBE_HOME/ui_startup_config.json`. Measured on 3.2.2: an
  offer with that snapshot `true` was still drawn with
  `VIBE_ENABLE_UPDATE_CHECKS=false`, `VIBE_ENABLE_AUTO_UPDATE=false`, and
  `VIBE_EXTERNAL_HARNESS=1` on the launch line, while the same offer was skipped
  when the snapshot said `false` or the offer was recorded as dismissed; `vibe
  --help` exposes no update flag and the binary has none
  (`docs/verification/vibe.md` owns the full case table). A worker launch
  therefore never inherits the offer (`bin/fm-vibe-worker-home.sh` seeds its
  home without the `[update_cache]` table and with `enableUpdateChecks = false`)
  and never adds one (checks disabled), and the owner's own home is only read, so
  their own offers and manual `vibe update` are unchanged.
- An offer that some other pane still shows is recognized as `Vibe update
  prompt` by `bin/fm-composer-lib.sh` (`_fm_composer_plain_blocking_dialog`).
- `Left`/`Right` swap the selection, which starts on "Update now", and `Enter`
  confirms. One `Right` then `Enter` selects "Continue with current version";
  verified live on 3.2.2, where the TUI then started and the installed version
  stayed `3.2.2`. `Escape` does nothing here and `Ctrl+C`/`Ctrl+Q` quit vibe.
- The selection bar is carried only by styling (a background SGR on the
  selected chip), and no backend adapter exposes a styled read, so the recovery
  in `bin/fm-wedge-recover.sh` bounds this by construction instead: one
  selection move per episode, never `Enter` unless the dialog is still waiting
  for a choice, and `Update now` is never chosen.

## Control

- Interrupt: a single `Escape` cancels a running turn, prints a cancellation row,
  and leaves an idle composer with no repollution, so no clear key is needed and
  no second press is sent.
- Exit: the typed `/exit` command (the TUI closes and the pane's shell exits).
- No interrupt acknowledgement source: `fm_control_interrupt_ack_source` is
  `none`, so a manual interrupt preserves the adapter-owned busy record.

## Steering and follow-ups

- `bin/fm-send.sh` delivers a steer with the recorded `harness=vibe`; the
  delivery acknowledgement comes from the busy footer above.
- vibe retries nothing on its own: a refused tool call stays refused, so a worker
  that loses `--auto-approve` parks visibly rather than silently editing.
