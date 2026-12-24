#!/usr/bin/env bash
# Behaviour tests for the spawn pane-readiness contract.
#
# A brand-new tmux window's shell is not ready for keystrokes the instant the
# window exists. On a host whose login shell takes seconds before drawing its
# first prompt, tmux writes the setup line into the pty while the shell is still
# starting and the startup path discards it. Before this contract the spawn typed
# `treehouse get` immediately: the line was lost, the pane sat at a bare prompt
# in the project directory, and the isolation wait spent its whole window before
# refusing with a message that blamed the worktree pool. The launch line then had
# the same problem, so a worker never started even when isolation succeeded.
#
# The four facts pinned here:
#   1. spawn_pane_shell_ready waits until the pane reports a SHELL in front and a
#      drawn prompt behind, not merely an existing pane.
#   2. It gives up at its deadline instead of waiting forever.
#   3. spawn_send_setup_line retries a discarded line after Ctrl-U and reports
#      success once the line becomes visible.
#   4. When tmux answers no pane id at all (a stubbed backend or a test harness),
#      the helpers keep the plain send-and-hope behaviour rather than failing a
#      spawn they cannot observe.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPAWN_SRC="$ROOT/bin/fm-spawn.sh"
TMP_ROOT=$(fm_test_tmproot fm-spawn-pane-readiness)

# The helpers under test live inside bin/fm-spawn.sh, which is a script rather
# than a library, so extract exactly those functions and give them the minimum
# surrounding state they read. Extraction is asserted below, so a rename in the
# script fails this test instead of silently testing nothing.
extract() { # <function-name>
  sed -n "/^$1() {/,/^}/p" "$SPAWN_SRC"
}

# shellcheck disable=SC2034 # Read by the functions extracted from bin/fm-spawn.sh below.
BACKEND=tmux
# shellcheck disable=SC2034 # Read by the functions extracted from bin/fm-spawn.sh below.
SPAWN_SHELL_PREFIX=
STATE_DIR="$TMP_ROOT/state"
mkdir -p "$STATE_DIR"
: > "$STATE_DIR/sends"

# A fake tmux driven entirely by files in STATE_DIR, so each case can say how a
# pane behaves without a real server:
#   mode=dead          -> the target answers no pane id at all
#   ready_polls=N      -> the first N readiness reads report a foreground NON-shell
#                         (a login shell still starting) and the pane is blank
#   lost=N             -> the first N typed lines are discarded (the real bug)
# A landed line is echoed by capture-pane, which is exactly the proof the
# production helper looks for.
FAKEBIN="$TMP_ROOT/fakebin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/tmux" <<'SH'
#!/usr/bin/env bash
state=${FAKE_TMUX_STATE:?}
mode=$(cat "$state/mode" 2>/dev/null || echo live)
case "$1" in
  display-message)
    [ "$mode" != dead ] || exit 1
    fmt=${!#}
    case "$fmt" in
      *pane_id*) printf '%%1\n' ;;
      *pane_current_command*)
        n=$(cat "$state/ready_polls" 2>/dev/null || echo 0)
        if [ "${n:-0}" -gt 0 ]; then
          echo $((n - 1)) > "$state/ready_polls"
          echo git
        else
          echo bash
        fi
        ;;
    esac
    exit 0
    ;;
  capture-pane)
    n=$(cat "$state/ready_polls" 2>/dev/null || echo 0)
    [ "${n:-0}" -le 0 ] || exit 0
    printf 'root@host:/worktree# '
    cat "$state/landed" 2>/dev/null || true
    exit 0
    ;;
  send-keys)
    shift
    # Accept the flags in any order: -t <target> takes an argument, -l/-H do not.
    payload=""
    literal=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -t) shift 2 ;;
        -l) literal=1; shift ;;
        -H) shift ;;
        *) payload="${payload:+$payload }$1"; shift ;;
      esac
    done
    # Only a literal line can be discarded or spliced; a bare key (C-u) is a
    # keystroke and is never subject to those two faults.
    [ "$literal" = 1 ] || { printf 'key:%s\n' "$payload" >> "$state/landed"; exit 0; }
    lost=$(cat "$state/lost" 2>/dev/null || echo 0)
    if [ "${lost:-0}" -gt 0 ]; then echo $((lost - 1)) > "$state/lost"; exit 0; fi
    corrupt=$(cat "$state/corrupt" 2>/dev/null || echo 0)
    if [ "${corrupt:-0}" -gt 0 ]; then
      echo $((corrupt - 1)) > "$state/corrupt"
      printf '4;80t%s\n' "$payload" >> "$state/landed"
      exit 0
    fi
    printf '%s\n' "$payload" >> "$state/landed"
    exit 0
    ;;
esac
exit 0
SH
chmod +x "$FAKEBIN/tmux"
PATH="$FAKEBIN:$PATH"
export PATH FAKE_TMUX_STATE="$STATE_DIR"

spawn_send_text_line() {
  printf 'text:%s\n' "$2" >> "$STATE_DIR/sends"
  tmux send-keys -t "$1" -l "$2"
}
spawn_send_literal() {
  printf 'literal:%s\n' "$2" >> "$STATE_DIR/sends"
  tmux send-keys -t "$1" -l "$2"
}
spawn_send_key() {
  printf 'key:%s\n' "$2" >> "$STATE_DIR/sends"
  tmux send-keys -t "$1" -l "$2"
}

test_helpers_are_extractable() {
  local fn
  for fn in spawn_pane_live spawn_pane_shell_ready spawn_typed_line_landed spawn_pane_flush_input spawn_send_setup_line spawn_send_launch_line; do
    [ -n "$(extract "$fn")" ] || fail "bin/fm-spawn.sh no longer defines $fn"
  done
  pass "fm-spawn: the pane-readiness helpers are present for extraction"
}

test_call_sites_use_the_readiness_gated_senders() {
  # shellcheck disable=SC2016 # Literal source pattern; $ must not expand here.
  assert_grep 'spawn_send_setup_line "$WT_TARGET" "treehouse --root' "$SPAWN_SRC" \
    "worktree acquisition does not wait for the pane shell to be ready"
  assert_grep "spawn_send_setup_line \"\$WT_TARGET\" 'treehouse get'" "$SPAWN_SRC" \
    "worktree acquisition does not wait for the pane shell to be ready"
  # shellcheck disable=SC2016 # Literal source pattern; $ must not expand here.
  assert_grep 'spawn_send_launch_line "$T"' "$SPAWN_SRC" \
    "the launch line is not delivered through the landing-proved sender"
  # shellcheck disable=SC2016 # Literal source pattern; $ must not expand here.
  assert_grep 'spawn_send_setup_line "$T" "export GOTMPDIR' "$SPAWN_SRC" \
    "the pre-launch exports still race the pane shell's startup"
  # shellcheck disable=SC2016 # Literal source pattern; $ must not expand here.
  assert_grep 'spawn_send_setup_line "$T" "export FM_HOME' "$SPAWN_SRC" \
    "the pre-launch exports still race the pane shell's startup"
  pass "fm-spawn: acquisition, exports, and the launch line all wait for readiness"
}

test_readiness_waits_for_shell_and_prompt() {
  rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
  echo 3 > "$STATE_DIR/ready_polls" # a foreground non-shell for the first polls
  local start elapsed
  start=$SECONDS
  spawn_pane_shell_ready '@1' 10 || fail "a pane that becomes ready must report ready"
  elapsed=$((SECONDS - start))
  [ "$elapsed" -ge 1 ] || fail "readiness returned before the pane ever reported a shell (${elapsed}s)"
  echo 99 > "$STATE_DIR/ready_polls" # never becomes a shell inside the deadline
  start=$SECONDS
  spawn_pane_shell_ready '@1' 1 && fail "a pane that never reports a shell must not report ready"
  [ $((SECONDS - start)) -le 3 ] || fail "the readiness wait did not honour its deadline"
  pass "fm-spawn: readiness waits for a shell and a drawn prompt, and gives up at its deadline"
}

test_discarded_line_is_retried_until_it_lands() {
  rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
  echo 0 > "$STATE_DIR/ready_polls"
  echo 1 > "$STATE_DIR/lost" # the first send is discarded
  spawn_send_setup_line '@1' 'treehouse get' \
    || fail "a discarded setup line must be retried rather than reported as a failure"
  [ "$(grep -c '^text:' "$STATE_DIR/sends")" -ge 2 ] \
    || fail "the discarded line was not retried before being accepted"
  grep -q 'treehouse' "$STATE_DIR/landed" 2>/dev/null \
    || fail "the retried line never reached the pane"
  pass "fm-spawn: a discarded setup line is retried after Ctrl-U until it lands"
}

test_terminal_report_is_not_mistaken_for_a_landed_line() {
  rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
  echo 0 > "$STATE_DIR/ready_polls"
  echo 1 > "$STATE_DIR/corrupt" # the first send splices a terminal report into the line
  spawn_send_setup_line '@1' 'treehouse get' \
    || fail "a line whose echo carries a terminal report must be retyped, not accepted"
  [ "$(grep -c '^text:' "$STATE_DIR/sends")" -ge 2 ] \
    || fail "the spliced line was accepted as landed instead of being retyped"
  grep -qx 'treehouse get' "$STATE_DIR/landed" \
    || fail "the retyped line never reached the pane cleanly"
  pass "fm-spawn: a terminal report spliced into the input line is retyped, not accepted"
}

test_unobservable_pane_keeps_the_plain_send() {
  rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
  echo dead > "$STATE_DIR/mode"
  spawn_send_setup_line '@1' 'treehouse get' \
    || fail "an unobservable pane must not fail the setup send"
  [ "$(grep -c '^text:' "$STATE_DIR/sends")" -eq 1 ] \
    || fail "an unobservable pane must be sent exactly once, with no retries"
  : > "$STATE_DIR/sends"
  echo dead > "$STATE_DIR/mode"
  spawn_send_launch_line '@1' ". '/tmp/launch.123.sh'" 'launch.123.sh' \
    || fail "an unobservable pane must not fail the launch send"
  pass "fm-spawn: an unobservable pane keeps the plain send-and-hope path"
}

test_helpers_are_extractable
test_call_sites_use_the_readiness_gated_senders

# shellcheck disable=SC1090
eval "$(extract spawn_pane_live)"
# shellcheck disable=SC1090
eval "$(extract spawn_pane_shell_ready)"
# shellcheck disable=SC1090
eval "$(extract spawn_typed_line_landed)"
# shellcheck disable=SC1090
eval "$(extract spawn_pane_flush_input)"
# shellcheck disable=SC1090
eval "$(extract spawn_send_setup_line)"
# shellcheck disable=SC1090
eval "$(extract spawn_send_launch_line)"

test_readiness_waits_for_shell_and_prompt
test_discarded_line_is_retried_until_it_lands
test_terminal_report_is_not_mistaken_for_a_landed_line
test_unobservable_pane_keeps_the_plain_send

echo "all fm-spawn-pane-readiness tests passed"
