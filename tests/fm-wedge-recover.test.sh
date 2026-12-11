#!/usr/bin/env bash
# tests/fm-wedge-recover.test.sh - the bounded recovery for a frozen worker
# session (bin/fm-wedge-recover.sh and bin/fm-wedge-recover-lib.sh).
#
# The two freezes this covers, both measured live on Vibe 3.2.2 (captures in
# tests/captures/vibe-3.2.2):
#
#   1. A turn that never ends: its busy row keeps repainting, so the pane keeps
#      changing hash and only the steering-inbox ladder notices. The recovery
#      interrupts the turn through the control plane, releases the composer,
#      and rings the unread instruction again - once per episode.
#   2. A startup dialog that waits for a key. The recovery answers it with the
#      adapter's safe choice and never with "Update now".
#
# What these tests pin, in the order the cases run:
#   - a frozen turn with an unread instruction is recovered exactly once, and a
#     second attempt on the same episode is refused with nothing typed;
#   - a pane whose content keeps changing is never touched, and the bound that
#     decides it is the recovery's own, not the caller's;
#   - the progress identity ignores the two surfaces that repaint on a totally
#     stuck pane (spinner frame, elapsed cell) and keeps real progress;
#   - an adapter with no verified interrupt is refused, and the refusal is
#     written to the task's state;
#   - legitimate work evidence defers the recovery before anything is typed;
#   - the update dialog is answered with Continue: the selection move lands
#     first, Enter only afterwards, and never against a dialog that closed;
#   - a dialog that starts an upgrade is reported as such, not as recovered.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

RECOVER="$ROOT/bin/fm-wedge-recover.sh"
CAPS="$ROOT/tests/captures/vibe-3.2.2"
TMP_ROOT=$(fm_test_tmproot fm-wedge-recover)

# The harness whose adapter the fixtures belong to: Vibe has a verified
# interrupt (single Escape) and a verified safe dialog choice (Right).
HARNESS=vibe

# A fake world for the recovery: one tmux pane whose capture is a file, whose
# typed keys are logged, and whose screen advances the way the real one does -
# a Right moves the dialog to its Continue frame, an Enter closes it. The
# control plane is stubbed because an interrupt is not what these cases prove;
# bin/fm-control.test.sh and the live harness guards own that.
make_world() {  # <name> -> echoes the case dir
  local dir="$TMP_ROOT/$1" fb
  fb="$dir/fakebin"
  mkdir -p "$fb" "$dir/home/state" "$dir/home/data" "$dir/home/config"
  cp "$CAPS/frozen-turn.pane" "$dir/screen.pane"
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
set -u
LOG=${FM_FAKE_KEY_LOG:-/dev/null}
SCREEN=${FM_FAKE_SCREEN:-/dev/null}
case "${1:-}" in
  send-keys)
    shift
    while [ $# -gt 0 ]; do
      case "$1" in
        -t) shift 2 ;;
        -l) shift ;;
        *) break ;;
      esac
    done
    key=${1:-}
    printf '%s\n' "$key" >> "$LOG"
    # The real dialog answers these two keys: Right swaps the selection, Enter
    # accepts it and closes the dialog. A test can replace the screen swap to
    # model a dialog that closed under the recovery.
    if [ "${FM_FAKE_SCREEN_MODE:-dialog}" = dialog ]; then
      case "$key" in
        Right) [ -z "${FM_FAKE_NEXT_AFTER_RIGHT:-}" ] || cp "$FM_FAKE_NEXT_AFTER_RIGHT" "$SCREEN" ;;
        Enter) [ -z "${FM_FAKE_NEXT_AFTER_ENTER:-}" ] || cp "$FM_FAKE_NEXT_AFTER_ENTER" "$SCREEN" ;;
      esac
    fi
    exit 0 ;;
  display-message)
    for a in "$@"; do
      case "$a" in
        *cursor_y*) printf '1\n'; exit 0 ;;
        *pane_current_command*) printf '%s\n' "${FM_FAKE_TMUX_AGENT:-vibe-rs}"; exit 0 ;;
        *pane_tty*) printf '\n'; exit 0 ;;
      esac
    done
    printf 'fakepane\n'; exit 0 ;;
  capture-pane)
    [ -f "$SCREEN" ] && cat "$SCREEN"
    exit 0 ;;
  list-windows)
    case " $* " in
      *window_id*pane*) printf '%%1|@1|fm-w1\n' ;;
      *'#{window_name}'*) printf 'fm-w1\n' ;;
      *window_id*) printf '@1\n' ;;
      *) printf 'fm-w1\n' ;;
    esac
    exit 0 ;;
  list-panes)
    printf '%%1\n'
    exit 0 ;;
esac
exit 0
SH
  chmod +x "$fb/tmux"
  cat > "$fb/fm-control-stub" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FM_FAKE_CONTROL_LOG:-/dev/null}"
exit "${FM_FAKE_CONTROL_RC:-0}"
SH
  chmod +x "$fb/fm-control-stub"
  # The recovery opens no task record of its own beyond these two.
  printf 'window=proj:fm-w1\nbackend=tmux\nharness=%s\nkind=ship\n' "$HARNESS" \
    > "$dir/home/state/t1.meta"
  printf 'working [at=1]: implementing\n' > "$dir/home/state/t1.status"
  mkdir -p "$dir/home/state/t1.inbox"
  printf '%s\n' "$dir"
}

# One instruction waiting unread for the task, as bin/fm-send.sh writes it.
pending_instruction() {  # <dir> -> record path
  local rec="$1/home/state/t1.inbox/001.msg"
  {
    printf 'body-terminator=1\n'
    printf -- '--\n'
    printf 'Continue with the fix.\n'
  } > "$rec"
  printf '%s' "$rec"
}

run_recover() {  # <dir> <args...>
  local dir=$1
  shift
  PATH="$dir/fakebin:$PATH" \
    FM_HOME="$dir/home" FM_STATE_OVERRIDE="$dir/home/state" \
    FM_FAKE_KEY_LOG="$dir/keys.log" FM_FAKE_SCREEN="$dir/screen.pane" \
    FM_FAKE_CONTROL_LOG="$dir/control.log" \
    FM_WEDGE_RECOVER_SETTLE=0 \
    FM_WEDGE_RECOVER_CONTROL_BIN="$dir/fakebin/fm-control-stub" \
    "$RECOVER" "$@" 2>&1
}

keys_sent() {  # <dir>
  [ -f "$1/keys.log" ] && cat "$1/keys.log"
}

control_calls() {  # <dir>
  [ -f "$1/control.log" ] && cat "$1/control.log"
}

# --- 1. frozen turn + unread instruction: recovered once, never twice -------
test_frozen_turn_recovers_once() {
  local dir rec out again calls
  dir=$(make_world frozen)
  rec=$(pending_instruction "$dir")
  out=$(run_recover "$dir" t1 --condition long-turn --window proj:fm-w1 \
    --pane-idle-secs 2000 --instruction "$rec")
  case "$out" in
    recovered:*) ;;
    *) fail "the frozen turn was not recovered: $out" ;;
  esac
  calls=$(control_calls "$dir")
  [ -n "$calls" ] || fail "the adapter interrupt never reached the control plane"
  case "$calls" in
    *interrupt*) ;;
    *) fail "the control plane was asked for something other than an interrupt: $calls" ;;
  esac
  # The doorbell the worker never read was rung again, after the interrupt.
  # The typed line is the constant doorbell naming the steering inbox, never
  # the instruction body.
  grep -q 'steering inbox' "$dir/keys.log" \
    || fail "the unread instruction was not rung again after the interrupt: $(keys_sent "$dir")"
  grep -q '^working \[at=' "$dir/home/state/t1.status" \
    || fail "a recovered worker did not publish the ordinary working status line"

  # Same frozen frame, same instruction: this episode is spent.
  again=$(run_recover "$dir" t1 --condition long-turn --window proj:fm-w1 \
    --pane-idle-secs 2000 --instruction "$rec")
  case "$again" in
    refused:\ episode-recovered:*) ;;
    *) fail "a second attempt on the same episode was not refused: $again" ;;
  esac
  [ "$(control_calls "$dir" | wc -l | tr -d ' ')" = 1 ] \
    || fail "the recovery interrupted the same episode more than once: $(control_calls "$dir")"
  [ "$(grep -c 'result=refused condition=long-turn' "$dir/home/state/t1.recovery")" = 1 ] \
    || fail "the refusal was not recorded in the task state"
  pass "a frozen turn with an unread instruction is recovered exactly once"
}

# --- 2. a pane that progresses is never touched -----------------------------
test_progressing_pane_is_never_touched() {
  local dir rec first second
  dir=$(make_world progressing)
  rec=$(pending_instruction "$dir")
  # No --pane-idle-secs: the recovery keeps its own progress clock, and a first
  # sight of a new frame is never old enough.
  first=$(run_recover "$dir" t1 --condition long-turn --window proj:fm-w1 \
    --instruction "$rec")
  case "$first" in
    refused:\ pane-progressing:*) ;;
    *) fail "a freshly seen frame was not refused as progressing: $first" ;;
  esac
  # The worker streams output between the two polls: the progress identity moves.
  sed -e 's/6.4k\/400k/12.1k\/400k/' -e 's/(25s/(31s/' \
    "$CAPS/frozen-turn.pane" > "$dir/screen.pane"
  second=$(run_recover "$dir" t1 --condition long-turn --window proj:fm-w1 \
    --instruction "$rec")
  case "$second" in
    refused:\ pane-progressing:*) ;;
    *) fail "a progressing pane was not refused: $second" ;;
  esac
  [ -z "$(keys_sent "$dir")" ] || fail "a progressing pane was typed into: $(keys_sent "$dir")"
  [ -z "$(control_calls "$dir")" ] || fail "a progressing pane was interrupted"
  pass "a pane that progresses is never touched"
}

# --- 3. the progress identity itself ------------------------------------------
test_progress_identity_ignores_spinner_and_clock() {
  local dir a b c
  dir=$(make_world identity)
  cp "$CAPS/frozen-turn.pane" "$dir/same.pane"
  sed -e 's/⣠/⣾/' -e 's/⢰/⣾/' -e 's/(25s/(31s/' \
    "$CAPS/frozen-turn.pane" > "$dir/spun.pane"
  sed -e 's/6.4k\/400k/9.4k\/400k/' \
    "$CAPS/frozen-turn.pane" > "$dir/moved.pane"
  a=$(bash -c '. "$1/bin/fm-wedge-recover-lib.sh"; fm_wedge_recover_progress_hash' _ "$ROOT" \
    < "$dir/same.pane")
  b=$(bash -c '. "$1/bin/fm-wedge-recover-lib.sh"; fm_wedge_recover_progress_hash' _ "$ROOT" \
    < "$dir/spun.pane")
  c=$(bash -c '. "$1/bin/fm-wedge-recover-lib.sh"; fm_wedge_recover_progress_hash' _ "$ROOT" \
    < "$dir/moved.pane")
  # The divergence this pins is real, not an artefact of two identical files.
  ! cmp -s "$dir/same.pane" "$dir/spun.pane" \
    || fail "the spinner fixture does not differ from the frozen frame"
  [ "$a" = "$b" ] \
    || fail "the repainting spinner and elapsed cell moved the progress identity"
  [ "$a" != "$c" ] \
    || fail "real progress (the streamed token counter) did not move the progress identity"
  pass "the progress identity ignores a stuck pane's own repainting"
}

# --- 4. an adapter that cannot interrupt is refused, in the state ------------
test_adapter_without_interrupt_is_refused() {
  local dir rec out
  dir=$(make_world noadapter)
  rec=$(pending_instruction "$dir")
  # polytoken interrupts over its REST API, not the keyplane, so the key tables
  # deliberately refuse it: the recovery must not invent a key for it.
  out=$(run_recover "$dir" t1 --condition long-turn --window proj:fm-w1 \
    --harness polytoken --pane-idle-secs 2000 --instruction "$rec")
  case "$out" in
    refused:\ no-adapter:*) ;;
    *) fail "an adapter with no verified interrupt was not refused: $out" ;;
  esac
  [ -z "$(keys_sent "$dir")" ] || fail "a key was improvised for a refused adapter"
  [ -z "$(control_calls "$dir")" ] || fail "the control plane was called for a refused adapter"
  grep -q 'result=refused condition=long-turn reason=no-adapter' "$dir/home/state/t1.recovery" \
    || fail "the refusal was not written to the task state: $(cat "$dir/home/state/t1.recovery" 2>/dev/null)"
  pass "an adapter with no verified interrupt is refused and recorded"
}

# --- 5. legitimate work in progress is never interrupted --------------------
test_work_evidence_defers() {
  local dir rec out
  dir=$(make_world working)
  rec=$(pending_instruction "$dir")
  out=$(run_recover "$dir" t1 --condition long-turn --window proj:fm-w1 \
    --pane-idle-secs 20000 --instruction "$rec" --work-evidence)
  case "$out" in
    refused:\ work-in-progress:*) ;;
    *) fail "a working worker was not deferred: $out" ;;
  esac
  [ -z "$(keys_sent "$dir")" ] || fail "a working worker's pane was typed into"
  [ -z "$(control_calls "$dir")" ] || fail "a working worker was interrupted"
  pass "legitimate work evidence defers the recovery"
}

# --- 6. the update dialog is answered with Continue, never Update -----------
test_update_dialog_chooses_continue() {
  local dir out keys
  dir=$(make_world dialog)
  cp "$CAPS/update-prompt.pane" "$dir/screen.pane"
  # The dialog is answered on the same poll it is already old enough for, and
  # the fake screen follows the real one: Right moves the selection, Enter
  # closes the dialog and leaves the ordinary composer.
  out=$(FM_FAKE_NEXT_AFTER_RIGHT="$CAPS/update-prompt-continue.pane" \
    FM_FAKE_NEXT_AFTER_ENTER="$CAPS/after-continue.pane" \
    run_recover "$dir" t1 --condition update-dialog --window proj:fm-w1 \
      --pane-idle-secs 2000)
  case "$out" in
    recovered:\ dialog-continue:*) ;;
    *) fail "the update dialog was not answered with Continue: $out" ;;
  esac
  keys=$(keys_sent "$dir" | tr '\n' ' ')
  [ "$keys" = "Right Enter " ] \
    || fail "the dialog answer was not selection-then-confirm: '$keys'"
  [ -z "$(control_calls "$dir")" ] \
    || fail "answering a dialog must not interrupt the turn"
  grep -q 'Continue with current version' "$CAPS/update-prompt-continue.ansi" \
    || fail "the fixture no longer carries the Continue chip"
  pass "the update dialog is answered with Continue, after the selection moved"
}

# --- 7. a dialog that closed under the recovery is never Entered ------------
test_update_dialog_closed_under_recovery_is_not_entered() {
  local dir out keys
  dir=$(make_world dialogclosed)
  cp "$CAPS/update-prompt.pane" "$dir/screen.pane"
  # Someone (or something) answered the dialog between the selection move and
  # the confirm: Enter must never be pressed into whatever took its place.
  out=$(FM_FAKE_NEXT_AFTER_RIGHT="$CAPS/after-continue.pane" \
    run_recover "$dir" t1 --condition update-dialog --window proj:fm-w1 \
      --pane-idle-secs 2000)
  case "$out" in
    failed:\ dialog-changed:*) ;;
    *) fail "a dialog that closed was not reported: $out" ;;
  esac
  keys=$(keys_sent "$dir" | tr '\n' ' ')
  [ "$keys" = "Right " ] \
    || fail "Enter was pressed after the dialog closed: '$keys'"
  pass "a dialog that closed under the recovery is never confirmed"
}

# --- 8. an upgrade that started anyway is reported, not hidden --------------
test_upgrade_started_is_reported() {
  local dir out
  dir=$(make_world dialogupgrade)
  cp "$CAPS/update-prompt.pane" "$dir/screen.pane"
  # The confirm landed on "Update now" instead of the safe choice: the dialog
  # now renders its upgrade spinner. That must be reported loudly, never as a
  # recovery, because the binary is being replaced under the work in flight.
  out=$(FM_FAKE_NEXT_AFTER_RIGHT="$CAPS/update-prompt-continue.pane" \
    FM_FAKE_NEXT_AFTER_ENTER="$CAPS/update-in-progress.pane" \
    run_recover "$dir" t1 --condition update-dialog --window proj:fm-w1 \
      --pane-idle-secs 2000)
  case "$out" in
    failed:\ update-started:*) ;;
    *) fail "an upgrade that started was not reported as such: $out" ;;
  esac
  grep -q 'result=failed condition=update-dialog reason=update-started' \
    "$dir/home/state/t1.recovery" \
    || fail "the started upgrade was not written to the task state"
  pass "an upgrade that started is reported, never hidden"
}

fm_test_run \
  test_frozen_turn_recovers_once \
  test_progressing_pane_is_never_touched \
  test_progress_identity_ignores_spinner_and_clock \
  test_adapter_without_interrupt_is_refused \
  test_work_evidence_defers \
  test_update_dialog_chooses_continue \
  test_update_dialog_closed_under_recovery_is_not_entered \
  test_upgrade_started_is_reported
