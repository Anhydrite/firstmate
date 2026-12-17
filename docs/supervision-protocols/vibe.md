Mode: Vibe hook-owned background supervision.

Vibe delivers no message into an open session by itself: `notification`, `session_start`, and `session_end` hooks run outside the turn with their output ignored, and the installed receiver therefore only arms a background owner.
The delivery channel is the session's own tmux pane, so this mode needs the machine-level hook region in `$HOME/.vibe/hooks.toml` and a session running in a tmux pane ([measured facts](../verification/vibe.md)).
When the scrubbed hook environment carries no `TMUX_PANE`, arming resolves the one non-shell tmux pane whose current directory is this home and refuses an ambiguous or plain-shell pane instead of guessing; only when no candidate pane exists does it record a `vibe-rewake-channel` wake.
This session's start installs or refreshes that region and its receiver automatically through `bin/fm-bootstrap.sh`, so no manual step is required; `bin/fm-vibe-hook.sh install` performs the same repair by hand, and `bin/fm-vibe-hook.sh ensure --check` reports without writing.

Hook mode leaves supervision to one detached rewaker, armed when a session opens and at every turn end, so a machine reboot needs no turn to end before supervision returns.
An arm whose home still records a dead lock owner reclaims that lock through `bin/fm-lock.sh` and records the takeover as a durable `vibe-rewake-lock-reclaimed` wake, while a lock held by a different live session is still refused.
It owns both halves of a supervision cycle and this session owns neither:
1. Classification: it keeps one `bin/fm-watch-arm.sh` cycle running as its own tracked child, absorbs that child's output, and lets it queue supervision events - a worker's `done:` line, a stopped lane, a check, a heartbeat - into the durable wake queue.
   Without that child nothing fills the queue, and a finished worker stays silent.
   The cycle runs for as long as the session does, whether or not the queue is empty and whether or not any work is in flight.
2. Delivery: it polls that queue and types one doorbell line into this pane once the composer is idle, proving delivery by the turn the line starts.
   That is how a finished worker reaches an idle session with no action from it; [the verification record](../verification/vibe.md) owns the measured end-to-end latency.

What remains this session's job:
1. Drain first with `bin/fm-wake-drain.sh`.
   After handling all emitted wakes and reconciling open decisions and unread status lines, run the exact `--ack-through` command printed as `WAKE_ACK_REQUIRED`; until then the work remains durable for idempotent re-handling.
2. Do not hold the turn open on a foreground wait, and never run `bin/fm-watch.sh` or `bin/fm-watch-arm.sh` here: the rewaker's cycle is the only one this home may run, and a second one competes for the same lock.
3. Act on the message that starts with `firstmate: a supervision wake is queued`: drain it and handle it.
   Do not re-arm afterwards; the next turn end arms the next cycle.
4. End the turn when the handling is done.
   Delivery resumes at the next turn end, so a session that keeps its turn open pauses delivery; classification keeps running for the whole session either way.
5. An idle session is the healthy steady state: while the rewaker waits, this composer accepts captain messages.
   Waiting is silent; report only captain-relevant decisions, review-ready work, failures, and credential needs.
6. A wake shape already delivered is not delivered again while it stays queued, so an unhandled row cannot spin the session.
   A delivery that cannot be proved is retried with bounded backoff, and its loss is recorded as a durable `vibe-rewake-delivery` check wake that the next drain surfaces.
7. Run `bin/fm-vibe-rewake.sh status` when supervision looks stopped: it reports the recorded session, pane, lock owner, delivered shape, rewaker liveness, classification-cycle liveness, and pending wake count.
   The rewaker stands down on its own when the lock owner changes or dies, away mode starts, the channel moves to another session or pane, or the pane disappears.
   A `check: vibe-rewake-watch` wake means its classification cycle kept dying after its bounded retries; the rewaker attempts to deliver that queued wake before standing down, and the next turn end retries the cycle.
   A `vibe-rewake-channel` check wake means neither the hook environment nor the home directory resolves one tmux pane for this session, so delivery is impossible; fall back to the bounded foreground wait over `bin/fm-watch.sh` and report that the hook cannot reach this pane.
   Every refusal that leaves supervision off also records one durable check wake naming its reason - `vibe-rewake-lock-unreadable`, `vibe-rewake-lock-unclaimed`, `vibe-rewake-start`, or `vibe-rewake-channel-write` - so a stopped rewaker can never again be silent.
   Outside such a recorded failure, a missing rewaker is repaired by ending the turn, never by arming another mechanism by hand.
8. `bin/fm-lock.sh` identifies this session from the vibe process tree (`vibe-rs` / `vibe-app-server`). If the session lock cannot be acquired and verified, report its exact diagnostic and remain read-only rather than repairing supervision from here.
