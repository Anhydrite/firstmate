Mode: vibe (Mistral Vibe CLI) bounded foreground wait.

vibe 3.2.0 publishes no hook, event stream, or background arm mechanism to the
process that launched it (`vibe config schema` has no hook key; verified in
`docs/verification/vibe.md`), so this primary has NO watcher wake adapter and no
turn-end guard. That absence is the protocol, not a missing setup step.

When this session owns supervision and away mode is not active:
1. Drain first with `bin/fm-wake-drain.sh`.
   After handling all emitted wakes and reconciling open decisions and unread status lines, run the exact `--ack-through` command printed as `WAKE_ACK_REQUIRED`; until then the work remains durable for idempotent re-handling after interruption.
2. Keep exactly one live cycle as a bounded foreground wait over `bin/fm-watch.sh` in an ordinary bash call, so the tool call itself is the wake mechanism and its return is the notification.
   Never use shell `&` for watcher supervision, and never run `bin/fm-watch-arm.sh` here: there is no tracked background mechanism on this harness that survives the tool call, so an arm would report continuity this runtime cannot provide.
3. A bounded wait that returns without a wake is an ordinary empty poll: re-enter the same bounded foreground wait while supervision is still required, without narrating it as progress.
4. `bin/fm-lock.sh` identifies this session from the vibe process tree (`vibe-rs` / `vibe-app-server`). If the session lock cannot be acquired and verified, report its exact diagnostic and remain read-only rather than repairing supervision from here.
5. Awaiting a healthy wait is silent. Report only captain-relevant decisions, review-ready work, failures, and credential needs.
6. A missing, failed, or unhealthy cycle is the only trigger to inspect the failure and restore the same bounded foreground wait.
