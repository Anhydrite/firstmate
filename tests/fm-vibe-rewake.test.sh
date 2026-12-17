#!/usr/bin/env bash
# fm-vibe-rewake.sh's delivery-pane resolution.
#
# Vibe runs its hooks from a scrubbed environment, so TMUX_PANE is absent even
# when the session really is drawn in a tmux pane, which used to leave the wake
# channel silent for hours. The arm path must then resolve the delivery pane from
# the home directory: an idle pane sitting on the home is the channel, a pane
# running a plain shell in that same directory is not a session at all (the crew
# host opens one of those), and any ambiguity refuses by name rather than typing
# into another task's pane.
#
# The cases drive the arm path with a real private tmux server, and a fake
# `vibe` process stands in for the session so the real ownership check sees a
# harness in the ancestry.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

command -v tmux >/dev/null 2>&1 || { echo "skip: tmux not found"; exit 0; }
command -v cc >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1 \
  || { echo "skip: no C compiler for the fake session process"; exit 0; }

REW="$ROOT/bin/fm-vibe-rewake.sh"
TMP_ROOT=$(fm_test_tmproot fm-vibe-rewake)
SOCKET="fm-vibe-rewake-$$"
WORK=
VIBE_BIN=

cleanup() {
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  [ -z "${WORK:-}" ] || fm_test_remove_tree "$WORK"
}
trap cleanup EXIT

# The session process: a binary whose comm is `vibe`, exactly what the ownership
# walk looks for, running one shell command.
build_fake_vibe() {  # <fakebin>
  local fakebin=$1 cc_bin
  cc_bin=$(command -v cc || command -v gcc)
  cat > "$TMP_ROOT/fake-vibe.c" <<'C'
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

int main(int argc, char **argv) {
  int status;
  pid_t child;
  if (argc != 3 || strcmp(argv[1], "-c") != 0) return 64;
  child = fork();
  if (child < 0) return 70;
  if (child == 0) {
    execl("/bin/bash", "bash", "-c", argv[2], (char *)0);
    _exit(127);
  }
  while (waitpid(child, &status, 0) < 0) {
    if (errno != EINTR) return 71;
  }
  if (WIFEXITED(status)) return WEXITSTATUS(status);
  if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
  return 72;
}
C
  "$cc_bin" -o "$fakebin/vibe" "$TMP_ROOT/fake-vibe.c" \
    || fail "could not build the fake vibe session process"
}

# A home whose tmux shim talks to this suite's private server.
make_home() {  # <name>
  local name=$1 fakebin
  WORK="$TMP_ROOT/$name"
  fm_test_remove_tree "$WORK" 2>/dev/null || true
  mkdir -p "$WORK/home/state" "$WORK/fakebin"
  : > "$WORK/home/state/.wake-queue"
  fakebin="$WORK/fakebin"
  cat > "$fakebin/tmux" <<SH
#!/usr/bin/env bash
exec "$(command -v tmux)" -L "$SOCKET" "\$@"
SH
  chmod +x "$fakebin/tmux"
  build_fake_vibe "$fakebin"
  FM_TEST_FAKEBIN=$fakebin
  HOME_DIR=$(cd "$WORK/home" && pwd -P)
}

# run_arm <session-id>
# Starts the fake vibe session on this home and runs one arm from inside it,
# exactly as the installed hook does: the session's own process writes the
# session lock, and the hook environment carries no TMUX_PANE.
run_arm() {  # <session-id> [kind] [lock-setup snippet] [post-arm snippet]
  local cmd lockcmd
  # shellcheck disable=SC2016 # The snippet is expanded in the session shell, not here.
  lockcmd=${3:-'printf "%s\n" "$PPID" > "$FM_HOME/state/.lock"'}
  cmd="$lockcmd"'; "'"$REW"'" arm "'"$1"'" "'"${2:-turn_completed}"'"'
  # shellcheck disable=SC2016 # As above: the post-arm snippet runs in the session.
  [ -z "${4:-}" ] || cmd="$cmd"';'"$4"
  env -u TMUX_PANE -u TMUX \
    FM_HOME="$WORK/home" FM_STATE_OVERRIDE="$WORK/home/state" \
    PATH="$FM_TEST_FAKEBIN:$PATH" \
    "$VIBE_BIN" -c "$cmd" >/dev/null 2>&1
}

# A pid that is certainly gone: a process this suite started and reaped.
dead_pid() {
  local pid
  sleep 0.01 &
  pid=$!
  wait "$pid" 2>/dev/null || true
  printf '%s\n' "$pid"
}

stop_session() {  # <session-id>
  env FM_HOME="$WORK/home" FM_STATE_OVERRIDE="$WORK/home/state" \
    "$REW" stop "$1" >/dev/null 2>&1 || true
}

status_field() {  # <field> -> the recorded value, or empty
  env FM_HOME="$WORK/home" FM_STATE_OVERRIDE="$WORK/home/state" \
    "$REW" status 2>/dev/null | sed -n "s/^$1: //p"
}

# The arm returns before the detached rewaker has finished its own startup, so a
# case that asserts liveness polls the recorded state instead of racing it.
wait_for_status() {  # <field> <prefix> <seconds>
  local field=$1 prefix=$2 limit=$3 i=0 value=
  while [ "$i" -lt $((limit * 10)) ]; do
    value=$(status_field "$field")
    case "$value" in "$prefix"*) printf '%s\n' "$value"; return 0 ;; esac
    sleep 0.1
    i=$((i + 1))
  done
  printf '%s\n' "$value"
  return 1
}

channel_pane() {
  sed -n 's/^pane=//p' "$WORK/home/state/.vibe-rewake-channel" 2>/dev/null || true
}

queued_wakes() {
  cat "$WORK/home/state/.wake-queue" 2>/dev/null || true
}

# The home directory holds one idle pane whose current command is not a shell:
# that pane is the delivery channel.
test_idle_home_pane_is_the_channel() {
  make_home idle-pane
  VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
  tmux -L "$SOCKET" new-session -d -s idle -x 120 -y 40 -c "$HOME_DIR" 'sleep 3000'
  local pane
  pane=$(tmux -L "$SOCKET" display-message -p -t idle '#{pane_id}')
  [ -n "$pane" ] || fail "fixture broken: no pane id"

  run_arm vibesession1

  [ "$(channel_pane)" = "$pane" ] \
    || fail "an idle pane on the home directory was not taken as the channel: '$(channel_pane)'"
  [ -z "$(queued_wakes)" ] || fail "a resolved channel still raised a delivery wake: $(queued_wakes)"
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  pass "vibe rewake: an idle pane on the home directory becomes the delivery channel"
}

# The crew host opens a bare shell in the home directory. It is not a session,
# so it never becomes the channel and the loss is reported instead of silent.
test_plain_shell_on_the_home_is_not_a_session() {
  make_home shell-pane
  VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
  tmux -L "$SOCKET" new-session -d -s shellmode -x 120 -y 40 -c "$HOME_DIR" 'bash -i'
  sleep 0.3

  run_arm vibesession2

  [ -z "$(channel_pane)" ] || fail "a plain shell pane was taken as the delivery channel"
  case "$(queued_wakes)" in
    *vibe-rewake-channel*) ;;
    *) fail "an undeliverable channel was not reported: $(queued_wakes)" ;;
  esac
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  pass "vibe rewake: a plain shell on the home directory is never the session channel"
}

# Two candidate panes are ambiguous: refusing is the only safe answer, and the
# refusal names the situation rather than typing into the wrong pane.
test_two_candidate_panes_refuse() {
  make_home ambiguous-panes
  VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
  tmux -L "$SOCKET" new-session -d -s one -x 120 -y 40 -c "$HOME_DIR" 'sleep 3000'
  tmux -L "$SOCKET" new-session -d -s two -x 120 -y 40 -c "$HOME_DIR" 'sleep 3001'
  sleep 0.3
  [ "$(tmux -L "$SOCKET" list-panes -a -F '#{pane_current_command}' | grep -c '^sleep$')" = 2 ] \
    || fail "fixture broken: two non-shell panes on the home were not created"

  run_arm vibesession3

  [ -z "$(channel_pane)" ] || fail "an ambiguous pane set was resolved instead of refused"
  case "$(queued_wakes)" in
    *vibe-rewake-channel*) ;;
    *) fail "an ambiguous pane set was not reported: $(queued_wakes)" ;;
  esac
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  pass "vibe rewake: an ambiguous home pane set refuses and is reported"
}

# A home path containing whitespace still identifies its own pane, so the
# channel is resolved rather than left silent.
test_home_with_whitespace_resolves_channel() {
  make_home "home with space"
  VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
  tmux -L "$SOCKET" new-session -d -s spaced -x 120 -y 40 -c "$HOME_DIR" 'sleep 3000'
  local pane
  pane=$(tmux -L "$SOCKET" display-message -p -t spaced '#{pane_id}')
  [ -n "$pane" ] || fail "fixture broken: no pane id"

  run_arm vibesession5

  [ "$(channel_pane)" = "$pane" ] \
    || fail "an idle pane on a home path with spaces was not taken as the channel: '$(channel_pane)'"
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  pass "vibe rewake: a home path containing whitespace still resolves the channel"
}

# Every shell the repository recognizes as a plain shell is excluded, not only
# the common few, so a host shell on the home never becomes the channel.
test_all_host_shells_are_not_sessions() {
  local sh pane i
  for sh in ash mksh tcsh csh; do
    make_home "shell-$sh"
    VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
    ln -s "$(command -v sleep)" "$FM_TEST_FAKEBIN/$sh"
    tmux -L "$SOCKET" new-session -d -s "shell-$sh" -x 120 -y 40 -c "$HOME_DIR" "$FM_TEST_FAKEBIN/$sh" 3000
    pane=$(tmux -L "$SOCKET" display-message -p -t "shell-$sh" '#{pane_id}')
    [ -n "$pane" ] || fail "fixture broken: no pane id for $sh"
    i=0
    while [ "$i" -lt 20 ] && [ "$(tmux -L "$SOCKET" display-message -p -t "shell-$sh" '#{pane_current_command}')" != "$sh" ]; do
      sleep 0.1
      i=$((i + 1))
    done
    [ "$(tmux -L "$SOCKET" display-message -p -t "shell-$sh" '#{pane_current_command}')" = "$sh" ] \
      || fail "fixture broken: pane command did not read '$sh'"

    run_arm "vibesession-$sh"

    [ -z "$(channel_pane)" ] || fail "a $sh shell pane was taken as the delivery channel"
    case "$(queued_wakes)" in
      *vibe-rewake-channel*) ;;
      *) fail "an undeliverable $sh channel was not reported: $(queued_wakes)" ;;
    esac
    tmux -L "$SOCKET" kill-server 2>/dev/null || true
  done
  pass "vibe rewake: every recognized plain shell on the home is never the session channel"
}

# A hook environment that does carry TMUX_PANE keeps using it unchanged.
test_explicit_tmux_pane_still_wins() {
  make_home explicit-pane
  VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
  tmux -L "$SOCKET" new-session -d -s explicit -x 120 -y 40 -c "$HOME_DIR" 'sleep 3000'
  local pane
  pane=$(tmux -L "$SOCKET" display-message -p -t explicit '#{pane_id}')
  [ -n "$pane" ] || fail "fixture broken: no pane id"

  local cmd
  # shellcheck disable=SC2016 # The snippet is expanded in the session shell, not here.
  cmd='printf "%s\n" "$PPID" > "$FM_HOME/state/.lock"; "'"$REW"'" arm "$FM_SESSION"'
  env TMUX_PANE="$pane" \
    FM_HOME="$WORK/home" FM_STATE_OVERRIDE="$WORK/home/state" \
    FM_SESSION=vibesession4 \
    PATH="$FM_TEST_FAKEBIN:$PATH" \
    "$VIBE_BIN" -c "$cmd" >/dev/null 2>&1

  [ "$(channel_pane)" = "$pane" ] \
    || fail "an explicit TMUX_PANE was not kept as the channel: '$(channel_pane)'"
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  pass "vibe rewake: an explicit TMUX_PANE still resolves the channel"
}


# A machine reboot kills the session that owned the lock but leaves state/.lock
# naming its pid. That dead owner must never leave supervision off: the next arm
# from a live session reclaims the lock and records the takeover, instead of
# returning silently as it did through 28 hours of finished work.
test_a_dead_lock_owner_is_reclaimed_and_recorded() {
  make_home dead-lock
  VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
  tmux -L "$SOCKET" new-session -d -s deadlock -x 120 -y 40 -c "$HOME_DIR" 'sleep 3000'
  local dead lockpid
  dead=$(dead_pid)

  # shellcheck disable=SC2016 # Both snippets run in the session shell, not here.
  run_arm vibesession-dead turn_completed \
    "printf '%s\\n' $dead > \"\$FM_HOME/state/.lock\"" \
    'printf "%s\\n" "$PPID" > "$FM_HOME/state/.session-pid"'

  lockpid=$(cat "$WORK/home/state/.lock" 2>/dev/null || true)
  [ -n "$lockpid" ] || fail "the arm left no session lock at all"
  [ "$lockpid" != "$dead" ] \
    || fail "the arm left state/.lock naming the dead pid $dead, so supervision stays off"
  assert_equals "$(cat "$WORK/home/state/.session-pid" 2>/dev/null)" "$lockpid" \
    "the reclaimed lock must name the session that reclaimed it"
  case "$(queued_wakes)" in
    *vibe-rewake-lock-reclaimed*) ;;
    *) fail "a lock takeover was not recorded as a durable trace: $(queued_wakes)" ;;
  esac
  wait_for_status rewaker running 10 >/dev/null \
    || fail "no supervision process started after the lock was reclaimed: $(status_field rewaker)"
  stop_session vibesession-dead
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  pass "vibe rewake: a dead lock owner is reclaimed and the takeover is recorded"
}

# Reclaiming must not weaken ownership: a lock held by a different LIVE harness
# session is still refused, and its pid is left exactly as recorded.
test_a_live_foreign_lock_owner_is_not_reclaimed() {
  make_home foreign-lock
  VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
  tmux -L "$SOCKET" new-session -d -s foreign -x 120 -y 40 -c "$HOME_DIR" 'sleep 3000'
  local foreign i=0
  "$FM_TEST_FAKEBIN/vibe" -c 'sleep 60' &
  foreign=$!
  while [ "$i" -lt 50 ] && [ "$(ps -o comm= -p "$foreign" 2>/dev/null | tr -d ' ')" != vibe ]; do
    sleep 0.1
    i=$((i + 1))
  done
  assert_equals "vibe" "$(ps -o comm= -p "$foreign" 2>/dev/null | tr -d ' ')" \
    "fixture broken: the foreign session process did not come up"

  run_arm vibesession-foreign session_start "printf '%s\\n' $foreign > \"\$FM_HOME/state/.lock\""

  assert_equals "$foreign" "$(cat "$WORK/home/state/.lock" 2>/dev/null)" \
    "a live session's lock was taken over by another session"
  case "$(queued_wakes)" in
    *vibe-rewake-lock-*) fail "a live owner refusal was recorded as a lock loss: $(queued_wakes)" ;;
  esac
  assert_equals "stopped" "$(status_field rewaker)" \
    "another live owner's lock must not start a second supervision process"
  kill "$foreign" 2>/dev/null || true
  wait "$foreign" 2>/dev/null || true
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  pass "vibe rewake: a live foreign lock owner is still refused, never reclaimed"
}

# An empty queue with nothing in flight used to make the arm return without
# starting anything, so nothing ever classified the work that then finished. The
# classification cycle must run at session start whatever is pending.
test_an_empty_queue_at_session_start_still_classifies() {
  make_home empty-start
  VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
  tmux -L "$SOCKET" new-session -d -s emptystart -x 120 -y 40 -c "$HOME_DIR" 'sleep 3000'

  run_arm vibesession-empty session_start

  assert_equals "" "$(queued_wakes)" \
    "fixture broken: this case needs an empty wake queue with nothing in flight"
  wait_for_status rewaker running 10 >/dev/null \
    || fail "no supervision process started for an empty home: $(status_field rewaker)"
  wait_for_status watch running 15 >/dev/null \
    || fail "the classification cycle is not running with an empty queue: $(status_field watch)"
  stop_session vibesession-empty
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  pass "vibe rewake: an empty queue at session start still runs the classification cycle"
}

# The reboot rehearsal end to end: a dead owner's lock, an empty queue, no task
# in flight, and no turn ever ending. Supervision must come back from the
# session-start arm alone.
test_a_simulated_reboot_resumes_supervision_without_a_turn() {
  make_home reboot
  VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
  tmux -L "$SOCKET" new-session -d -s reboot -x 120 -y 40 -c "$HOME_DIR" 'sleep 3000'
  local dead lockpid
  dead=$(dead_pid)

  run_arm vibesession-reboot session_start "printf '%s\\n' $dead > \"\$FM_HOME/state/.lock\""

  lockpid=$(cat "$WORK/home/state/.lock" 2>/dev/null || true)
  [ "$lockpid" != "$dead" ] || fail "the rebooted session kept the dead owner's lock"
  wait_for_status rewaker running 10 >/dev/null \
    || fail "supervision did not restart after the simulated reboot: $(status_field rewaker)"
  wait_for_status watch running 15 >/dev/null \
    || fail "the classification cycle did not restart after the simulated reboot: $(status_field watch)"
  case "$(queued_wakes)" in
    *vibe-rewake-lock-reclaimed*) ;;
    *) fail "the restart was not recorded durably: $(queued_wakes)" ;;
  esac
  stop_session vibesession-reboot
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  pass "vibe rewake: a simulated reboot resumes supervision without any turn ending"
}

# Every refusal that leaves supervision off is reported once, so the loss can
# never again be invisible.
test_an_unusable_lock_is_reported_once_instead_of_silently() {
  make_home bad-lock
  VIBE_BIN="$FM_TEST_FAKEBIN/vibe"
  tmux -L "$SOCKET" new-session -d -s badlock -x 120 -y 40 -c "$HOME_DIR" 'sleep 3000'

  run_arm vibesession-bad turn_completed "printf 'not-a-pid\\n' > \"\$FM_HOME/state/.lock\""
  run_arm vibesession-bad turn_completed "printf 'not-a-pid\\n' > \"\$FM_HOME/state/.lock\""

  assert_equals "1" "$(grep -c 'vibe-rewake-lock-unreadable' <<<"$(queued_wakes)")" \
    "an unusable lock must be reported exactly once, not silently and not repeatedly"
  assert_equals "not-a-pid" "$(cat "$WORK/home/state/.lock" 2>/dev/null)" \
    "an unusable lock must be reported, never rewritten"
  tmux -L "$SOCKET" kill-server 2>/dev/null || true
  pass "vibe rewake: an unusable lock is reported once instead of refusing silently"
}

test_idle_home_pane_is_the_channel
test_plain_shell_on_the_home_is_not_a_session
test_two_candidate_panes_refuse
test_home_with_whitespace_resolves_channel
test_all_host_shells_are_not_sessions
test_explicit_tmux_pane_still_wins
test_a_dead_lock_owner_is_reclaimed_and_recorded
test_a_live_foreign_lock_owner_is_not_reclaimed
test_an_empty_queue_at_session_start_still_classifies
test_a_simulated_reboot_resumes_supervision_without_a_turn
test_an_unusable_lock_is_reported_once_instead_of_silently
