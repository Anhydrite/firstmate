Mode: Vibe turn-end-hook-owned background rewake.

Vibe delivers no message into an open session by itself: `notification` and `session_end` hooks run in the background with their output ignored, and the installed receiver therefore only arms delivery.
The delivery channel is the session's own tmux pane, so this mode needs the machine-level hook region in `$HOME/.vibe/hooks.toml` and a session running in a tmux pane ([measured facts](../verification/vibe.md)).
This session's start installs or refreshes that region and its receiver automatically through `bin/fm-bootstrap.sh`, so no manual step is required; `bin/fm-vibe-hook.sh install` performs the same repair by hand, and `bin/fm-vibe-hook.sh ensure --check` reports without writing.

When this session owns supervision and away mode is not active:
1. Drain first with `bin/fm-wake-drain.sh`.
   After handling all emitted wakes and reconciling open decisions and unread status lines, run the exact `--ack-through` command printed as `WAKE_ACK_REQUIRED`; until then the work remains durable for idempotent re-handling.
2. Do not hold the turn open on a foreground wait, and never run `bin/fm-watch.sh` or `bin/fm-watch-arm.sh` here.
   End the turn instead: the session's `notification` hook (`re:turn_completed|turn_failed`) runs `bin/fm-vibe-rewake.sh arm`, which arms one detached rewaker only for the session holding this home's lock and only while supervision still has something to deliver.
3. The rewaker polls the durable wake queue every `FM_VIBE_REWAKE_POLL` seconds (default 2) and types one line into this pane when a wake is queued and the composer is idle, so the wake arrives here as a message that starts with `firstmate: a supervision wake is queued`.
   On that message, run `bin/fm-wake-drain.sh` first and handle it.
   Do not re-arm afterwards; the next turn end arms the next cycle automatically.
4. An idle session is the healthy steady state: while the rewaker waits, this composer accepts captain messages.
   Waiting is silent; report only captain-relevant decisions, review-ready work, failures, and credential needs.
5. If a wake is delivered and this turn ends without acknowledging it, the same queued shape is not redelivered, so an unhandled row cannot spin the session.
   A delivery that cannot be proved is retried with bounded backoff, and its loss is recorded as a durable `vibe-rewake-delivery` check wake that the next drain surfaces.
6. Run `bin/fm-vibe-rewake.sh status` when supervision looks stopped: it reports the recorded session, pane, lock owner, delivered shape, rewaker liveness, and pending wake count.
   A `vibe-rewake-channel` check wake means this session's hook environment carries no tmux pane, so delivery is impossible; fall back to the bounded foreground wait over `bin/fm-watch.sh` and report that the hook cannot reach this pane.
   Outside such a recorded delivery problem, a missing rewaker is repaired by ending the turn, never by arming another mechanism by hand.
7. `bin/fm-lock.sh` identifies this session from the vibe process tree (`vibe-rs` / `vibe-app-server`). If the session lock cannot be acquired and verified, report its exact diagnostic and remain read-only rather than repairing supervision from here.
