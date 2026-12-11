#!/usr/bin/env bash
# fm-wedge-recover.sh - the bounded recovery for a worker session that froze
# without failing: one recovery per episode, through the harness adapters only.
#
# Usage: fm-wedge-recover.sh <task-id> --condition long-turn|update-dialog
#                             [--window <target>] [--harness <name>]
#                             [--pane-idle-secs <n>]
#                             [--instruction <record>|none] [--work-evidence]
#                             [--dry-run]
#
# Exit codes: 0 recovered, 3 refused (nothing was typed), 1 failed (the gesture
# started and did not land). The first word of stdout is `recovered`, `refused`,
# or `failed`, followed by `: <reason>: <detail>`.
#
# Two freezes motivate this, both observed on the Vibe harness:
#
#   1. A turn that never ends. The busy row keeps repainting
#      (`⣠ Generating… (20m 13s Esc/Ctrl+C to interrupt)`), so the pane keeps
#      changing hash and the watcher's pane-staleness backbone never sees the
#      two identical frames it needs. The steering-inbox ladder does notice -
#      an unread instruction stays unread through every busy-deferred doorbell
#      and past config/task-inbox-busy-bound - but it only escalates: it writes
#      a `stale:` wake and returns, and nothing ever types into the pane.
#   2. A dialog that waits for a key. Vibe's startup update offer draws once,
#      never repaints, reads as an idle pane, and the pane-staleness path
#      reports it as ordinary quiet. Nobody answers it, so the session never
#      starts.
#
# The gesture, in order, and only through existing adapters:
#
#   long-turn     bin/fm-control.sh <id> interrupt (the adapter's own verified
#                 interrupt sequence, its own postcondition), then the
#                 adapter's composer-clear key when it declares one, then the
#                 ordinary steering doorbell for the instruction that went
#                 unread.
#   update-dialog the adapter's safe dialog choice, which moves the selection to
#                 "Continue with current version", verified against the still-
#                 present dialog, and only then Enter. "Update now" is never
#                 chosen: an unrequested upgrade would swap the binary under the
#                 work in flight.
#
# What this file deliberately does NOT do: it never improvises a key. Every key
# it sends comes from bin/fm-control-lib.sh's per-harness tables, and every
# send goes through the backend adapter. A harness whose adapter has no verified
# interrupt or no verified safe dialog choice is refused, and the refusal is
# recorded in the task's state.
#
# Known limit of the dialog branch: no backend adapter exposes a styled screen
# read, so the selection bar itself cannot be observed. The safety argument is
# therefore structural rather than visual - the dialog is created with "Update
# now" selected, only Left/Right change that, and this recovery sends exactly
# one such key and runs at most once per episode (bin/fm-wedge-recover-lib.sh
# owns that bound). It also refuses to press Enter unless the dialog is still
# waiting for a choice after the move. The durable fix is the launch-line
# suppression in bin/fm-spawn.sh, which stops the offer being cached at all;
# this branch only ever answers an offer that was already cached.
#
# Every attempt - recovered, refused, or failed - appends one line to
# <state>/<task>.recovery: <epoch> result=... condition=... reason=... detail=...
set -u

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=bin/fm-wedge-recover-lib.sh
. "$SCRIPT_DIR/fm-wedge-recover-lib.sh"
# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-composer-lib.sh
. "$SCRIPT_DIR/fm-composer-lib.sh"
# shellcheck source=bin/fm-control-lib.sh
. "$SCRIPT_DIR/fm-control-lib.sh"
# shellcheck source=bin/fm-task-inbox-lib.sh
. "$SCRIPT_DIR/fm-task-inbox-lib.sh"

usage() {
  sed -n '2,${/^#/!q;p;}' "$0" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
esac

TASK=${1:-}
[ -n "$TASK" ] || { usage >&2; exit 2; }
shift
case "$TASK" in
  -*) usage >&2; exit 2 ;;
esac

CONDITION=
WINDOW=
HARNESS_OVERRIDE=
IDLE=
INSTRUCTION=
WORK_EVIDENCE=0
DRY_RUN=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --condition) CONDITION=${2-}; shift 2 ;;
    --window) WINDOW=${2-}; shift 2 ;;
    --harness) HARNESS_OVERRIDE=${2-}; shift 2 ;;
    --pane-idle-secs) IDLE=${2-}; shift 2 ;;
    --instruction) INSTRUCTION=${2-}; shift 2 ;;
    --work-evidence) WORK_EVIDENCE=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
  esac
done
[ -n "$CONDITION" ] || { echo "error: --condition is required" >&2; exit 2; }

STATE="${FM_STATE_OVERRIDE:-${FM_HOME:-}/state}"
[ -n "$STATE" ] && [ -d "$STATE" ] || {
  echo "error: no state directory; set FM_STATE_OVERRIDE or FM_HOME" >&2
  exit 2
}

META="$STATE/$TASK.meta"
meta_value() {  # <key>
  [ -f "$META" ] || return 1
  sed -n "s/^$1=//p" "$META" | tail -1
}

[ -n "$WINDOW" ] || WINDOW=$(meta_value window 2>/dev/null || true)
[ -n "$WINDOW" ] || WINDOW=$TASK
BACKEND=$(meta_value backend 2>/dev/null || true)
[ -n "$BACKEND" ] || BACKEND=tmux
HARNESS=$HARNESS_OVERRIDE
[ -n "$HARNESS" ] || HARNESS=$(meta_value harness 2>/dev/null || true)
LABEL="fm-$TASK"
KEY=$(fm_wedge_recover_key "$WINDOW")
SETTLE=${FM_WEDGE_RECOVER_SETTLE:-1.5}
# The interrupt rides the control plane, never an improvised key. The seam is
# the same one bin/fm-park.sh exposes for the same reason: a test drives the
# recovery without a live agent behind the adapter.
CONTROL_BIN=${FM_WEDGE_RECOVER_CONTROL_BIN:-$SCRIPT_DIR/fm-control.sh}

record() {  # <result> <reason> <detail>
  fm_wedge_recover_record "$STATE" "$TASK" "$1" "$CONDITION" "$2" "$3" "$KEY" "$EPISODE" || true
}

finish() {  # <result> <reason> <detail> <exit>
  record "$1" "$2" "$3"
  case "$1" in
    recovered)
      # The worker is working again: publish that as the ordinary status event a
      # supervisor already reads, so the recovery is never a silent pane change.
      printf 'working [at=%s]: wedge recovery cleared a %s freeze (%s)\n' \
        "$(date +%s)" "$CONDITION" "$2" >> "$STATE/$TASK.status" 2>/dev/null || true
      ;;
  esac
  printf '%s: %s: %s\n' "$1" "$2" "$3"
  exit "$4"
}

capture() {  # plain tail of the endpoint, empty on an unreadable read
  fm_backend_capture "$BACKEND" "$WINDOW" 40 "$LABEL" 2>/dev/null || true
}

TAIL=$(capture)
DIALOG=$(fm_composer_blocking_dialog "$TAIL" 2>/dev/null || true)
PROGRESS=$(printf '%s\n' "$TAIL" | fm_wedge_recover_progress_hash)
EPISODE=$(fm_wedge_recover_episode_id "$CONDITION" "$INSTRUCTION" "$PROGRESS")

case "$(fm_backend_agent_state "$BACKEND" "$WINDOW" 2>/dev/null || true)" in
  dead|missing)
    finish refused endpoint-gone "the worker's endpoint is gone, so there is no pane to release" 3
    ;;
esac

if [ -z "$IDLE" ]; then
  IDLE=$(fm_wedge_recover_track "$STATE" "$KEY" "$PROGRESS")
fi

DONE=0
fm_wedge_recover_episode_done "$STATE" "$KEY" "$EPISODE" && DONE=1

VERDICT=$(fm_wedge_recover_decide "$HARNESS" "$CONDITION" "$IDLE" "$WORK_EVIDENCE" "$EPISODE" "$DONE") || true
case "$VERDICT" in
  go) ;;
  *)
    reason=${VERDICT#refuse }
    slug=${reason%%:*}
    detail=${reason#*: }
    [ "$DRY_RUN" -eq 1 ] && { printf 'refused: %s\n' "$reason"; exit 3; }
    finish refused "$slug" "$detail" 3
    ;;
esac

# Only a condition this recovery owns reaches the gesture, and each one is
# refused here when its own precondition no longer holds on the fresh capture.
case "$CONDITION" in
  long-turn)
    if [ "$INSTRUCTION" = none ] || [ -z "$INSTRUCTION" ]; then
      finish refused no-instruction "no instruction is waiting unread, so a long turn is not a lost doorbell" 3
    fi
    ;;
  update-dialog)
    if ! fm_wedge_recover_dialog_condition "$DIALOG"; then
      finish refused dialog-absent "the ${FM_WEDGE_RECOVER_DIALOG} is not on screen, so there is nothing to answer" 3
    fi
    ;;
esac

if [ "$DRY_RUN" -eq 1 ]; then
  printf 'go: %s (%s)\n' "$CONDITION" "$EPISODE"
  exit 0
fi

fm_wedge_recover_claim "$STATE" "$KEY" "$EPISODE" || {
  finish refused marker-unwritable "the episode marker could not be written, so a single recovery cannot be guaranteed" 3
}

gesture_long_turn() {
  local clear ring_rc
  if ! "$CONTROL_BIN" "$TASK" interrupt >/dev/null 2>&1; then
    finish failed interrupt-refused "the control plane could not deliver the harness interrupt; the pane was left as it was" 1
  fi
  # Release the composer queue through the adapter's own clear key, when it
  # declares one. A harness that repollutes the cancelled prompt (muse) needs
  # this before the doorbell, or the next submitted line concatenates onto it.
  clear=$(fm_control_interrupt_clear_key "$HARNESS") || clear=
  if [ -n "$clear" ]; then
    fm_backend_send_key "$BACKEND" "$WINDOW" "$clear" "$LABEL" >/dev/null 2>&1 || true
  fi
  ring_rc=0
  FM_COMPOSER_HARNESS="$HARNESS" \
    fm_task_inbox_ring "$BACKEND" "$WINDOW" "$INSTRUCTION" "$LABEL" >/dev/null 2>&1 || ring_rc=$?
  case "$ring_rc" in
    0) finish recovered turn-interrupted "the stuck turn was interrupted and the unread instruction was rung again" 0 ;;
    3) finish failed endpoint-gone "the endpoint disappeared while the instruction was being rung" 1 ;;
    *) finish failed ring-failed "the turn was interrupted but the doorbell did not land (exit $ring_rc)" 1 ;;
  esac
}

gesture_update_dialog() {
  local key after
  key=$(fm_control_dialog_safe_choice_key "$HARNESS") || {
    finish failed no-adapter "the harness has no verified safe dialog choice" 1
  }
  fm_control_backend_supports_key "$BACKEND" "$key" || {
    finish failed key-unsupported "the $BACKEND backend cannot deliver the $key this dialog choice needs" 1
  }
  fm_backend_send_key "$BACKEND" "$WINDOW" "$key" "$LABEL" >/dev/null 2>&1 || {
    finish failed key-refused "the $key that moves the selection to the safe choice was not delivered" 1
  }
  sleep "$SETTLE"
  after=$(capture)
  # Enter is pressed only while the dialog is still waiting for a choice: a
  # dialog that vanished after the move was already answered by someone else,
  # and Enter would then land in whatever took its place.
  if ! fm_wedge_recover_dialog_condition "$(fm_composer_blocking_dialog "$after" 2>/dev/null || true)"; then
    finish failed dialog-changed "the dialog was no longer waiting for a choice after the move, so Enter was not pressed" 1
  fi
  printf '%s\n' "$after" | grep -q 'Continue with current version' || {
    finish failed choice-unconfirmed "the dialog no longer offers the safe choice, so Enter was not pressed" 1
  }
  fm_backend_send_key "$BACKEND" "$WINDOW" Enter "$LABEL" >/dev/null 2>&1 || {
    finish failed enter-refused "the safe choice was selected but Enter was not delivered" 1
  }
  sleep "$SETTLE"
  after=$(capture)
  if printf '%s\n' "$after" | grep -qi 'Updating mistral-vibe'; then
    finish failed update-started "the dialog started an upgrade; the binary is being replaced under the work in flight - inspect the worker before it continues" 1
  fi
  if [ "$(fm_composer_blocking_dialog "$after" 2>/dev/null || true)" = "$FM_WEDGE_RECOVER_DIALOG" ]; then
    finish failed dialog-still-visible "the dialog is still on screen after the safe choice, so nothing is proven" 1
  fi
  finish recovered dialog-continue "chose Continue with current version, so the session started on the version already on disk" 0
}

case "$CONDITION" in
  long-turn) gesture_long_turn ;;
  update-dialog) gesture_update_dialog ;;
esac
