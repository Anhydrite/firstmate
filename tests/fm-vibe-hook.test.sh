#!/usr/bin/env bash
# Behavior tests for the Mistral Vibe (vibe) primary supervision rewake:
# bin/fm-vibe-hook.sh (the guarded $HOME/.vibe/hooks.toml region owner plus the
# installed receiver) and bin/fm-vibe-rewake.sh (the detached rewaker that
# delivers a queued Firstmate wake into an idle Vibe pane).
#
# Hermetic over temp HOME and temp homes; no real Vibe session is invoked. The
# live end-to-end evidence, including the real hook payloads, lives in
# docs/verification/vibe.md.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-vibe-hook)
LOCK_PID=
REWAKE_PID=

# --- installer ----------------------------------------------------------------

vibe_installer() {
  "$ROOT/bin/fm-vibe-hook.sh" "$@"
}

seed_home() {  # <dir> -> a $HOME with one captain-owned Vibe hook
  local home=$1
  mkdir -p "$home/.vibe"
  cat >"$home/.vibe/hooks.toml" <<'TOML'
# The captain's own hooks, which a Firstmate install must never disturb.
[[hooks]]
name = "captain-turn-failed"
type = "notification"
match = "turn_failed"
command = "notify-send 'vibe failed'"
timeout = 2.0
TOML
  cp "$home/.vibe/hooks.toml" "$home/captain-hooks.toml"
}

test_install_preserves_the_captains_hooks() {
  local home="$TMP_ROOT/install" before mode
  seed_home "$home"
  before=$(wc -c <"$home/.vibe/hooks.toml")
  HOME=$home vibe_installer install >/dev/null 2>&1 || fail "install must succeed on a valid hooks.toml"
  head -c "$before" "$home/.vibe/hooks.toml" | cmp -s - "$home/captain-hooks.toml" \
    || fail "install must preserve every byte the captain declared before the region"
  assert_contains "$(cat "$home/.vibe/hooks.toml")" 'name = "firstmate-vibe-turn-end"' "the turn-end notification hook must be registered"
  assert_contains "$(cat "$home/.vibe/hooks.toml")" 'match = "re:turn_completed|turn_failed"' "the turn-end hook must match only turn completion and failure"
  assert_contains "$(cat "$home/.vibe/hooks.toml")" 'name = "firstmate-vibe-session-end"' "the session_end hook must be registered"
  assert_contains "$(cat "$home/.vibe/hooks.toml")" 'name = "firstmate-vibe-session-start"' "the session_start hook must be registered so a reboot needs no turn to end"
  assert_contains "$(cat "$home/.vibe/hooks.toml")" '# BEGIN FIRSTMATE VIBE HOOKS' "the region must be marked"
  python3 -c 'import sys,tomllib; tomllib.load(open(sys.argv[1],"rb"))' "$home/.vibe/hooks.toml" \
    || fail "the installed hooks.toml must stay valid TOML"
  mode=$(stat -c '%a' "$home/.vibe/fm-firstmate-hook.sh" 2>/dev/null || stat -f '%Lp' "$home/.vibe/fm-firstmate-hook.sh")
  assert_equals "700" "$mode" "the installed receiver must be private (0700)"
  pass "fm-vibe-hook: install adds one marked region and leaves the captain's own hooks byte-identical"
}

test_install_is_idempotent_and_remove_restores_the_file() {
  local home="$TMP_ROOT/roundtrip"
  seed_home "$home"
  HOME=$home vibe_installer install >/dev/null 2>&1 || fail "first install must succeed"
  cp "$home/.vibe/hooks.toml" "$home/first-install.toml"
  HOME=$home vibe_installer install >/dev/null 2>&1 || fail "a second install must succeed"
  cmp -s "$home/.vibe/hooks.toml" "$home/first-install.toml" \
    || fail "a second install must be byte-identical, never a second region"
  HOME=$home vibe_installer remove >/dev/null 2>&1 || fail "remove must succeed"
  cmp -s "$home/.vibe/hooks.toml" "$home/captain-hooks.toml" \
    || fail "remove must restore the captain's file exactly"
  assert_absent "$home/.vibe/fm-firstmate-hook.sh" "remove must delete the installed receiver"
  pass "fm-vibe-hook: install is idempotent and remove excises only the Firstmate region"
}

test_install_refuses_unsafe_configs_without_writing() {
  local home="$TMP_ROOT/refuse" digest
  # Missing config: the installer never creates a hooks file of its own.
  mkdir -p "$home/missing/.vibe"
  if HOME=$home/missing vibe_installer install >/dev/null 2>&1; then
    fail "install must refuse a missing hooks.toml"
  fi
  assert_absent "$home/missing/.vibe/hooks.toml" "a refused install must not create hooks.toml"

  # Malformed TOML.
  seed_home "$home/malformed"
  printf '[[hooks]\nname = "broken"\n' >"$home/malformed/.vibe/hooks.toml"
  digest=$(cksum <"$home/malformed/.vibe/hooks.toml")
  if HOME=$home/malformed vibe_installer install >/dev/null 2>&1; then
    fail "install must refuse malformed TOML"
  fi
  assert_equals "$digest" "$(cksum <"$home/malformed/.vibe/hooks.toml")" "a refused install must not touch the file"

  # Symlinked config.
  seed_home "$home/symlink"
  mv "$home/symlink/.vibe/hooks.toml" "$home/symlink/real-hooks.toml"
  ln -s ../real-hooks.toml "$home/symlink/.vibe/hooks.toml"
  if HOME=$home/symlink vibe_installer install >/dev/null 2>&1; then
    fail "install must refuse a symlinked hooks.toml"
  fi
  assert_equals "$(cat "$home/symlink/captain-hooks.toml")" "$(cat "$home/symlink/real-hooks.toml")" \
    "a refused symlinked install must leave the real file untouched"

  # Partially marked region.
  seed_home "$home/partial"
  printf '# BEGIN FIRSTMATE VIBE HOOKS\n[[hooks]]\nname = "x"\ntype = "notification"\ncommand = "true"\n' \
    >>"$home/partial/.vibe/hooks.toml"
  digest=$(cksum <"$home/partial/.vibe/hooks.toml")
  if HOME=$home/partial vibe_installer install >/dev/null 2>&1; then
    fail "install must refuse a partially marked Firstmate region"
  fi
  assert_equals "$digest" "$(cksum <"$home/partial/.vibe/hooks.toml")" "a refused partial install must not touch the file"

  # A foreign reference to the receiver outside the Firstmate region.
  seed_home "$home/foreign"
  printf '[[hooks]]\nname = "captain-own-receiver"\ntype = "notification"\ncommand = "bash fm-firstmate-hook.sh"\n' \
    >>"$home/foreign/.vibe/hooks.toml"
  digest=$(cksum <"$home/foreign/.vibe/hooks.toml")
  if HOME=$home/foreign vibe_installer install >/dev/null 2>&1; then
    fail "install must refuse a receiver reference outside its own region"
  fi
  assert_equals "$digest" "$(cksum <"$home/foreign/.vibe/hooks.toml")" "a refused foreign install must not touch the file"
  pass "fm-vibe-hook: missing, malformed, symlinked, partially marked, and foreign configs are refused without a write"
}

# --- installed receiver -------------------------------------------------------

receiver_home() {  # <dir> -> an installed receiver plus a recorded-call stub
  local home=$1
  seed_home "$home"
  HOME=$home vibe_installer install >/dev/null 2>&1 || fail "receiver fixture install must succeed"
  mkdir -p "$home/state" "$home/data" "$home/calls"
  cat >"$home/bin-fm-vibe-rewake.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s\n' "${FM_HOME:-}" "$*" >>"$CALL_LOG"
STUB
  chmod +x "$home/bin-fm-vibe-rewake.sh"
  mkdir -p "$home/bin"
  mv "$home/bin-fm-vibe-rewake.sh" "$home/bin/fm-vibe-rewake.sh"
}

run_receiver() {  # <home> <payload>
  local home=$1 payload=$2 out rc
  out=$(printf '%s' "$payload" | CALL_LOG="$home/calls/log" HOME=$home bash "$home/.vibe/fm-firstmate-hook.sh" 2>&1)
  rc=$?
  printf '%s' "$out" >"$home/calls/stdout"
  return "$rc"
}

test_receiver_arms_only_for_a_firstmate_home() {
  local home="$TMP_ROOT/receiver" payload
  receiver_home "$home"

  payload='{"hook_event_name":"notification","session_id":"s-1","cwd":"/tmp","notification_type":"turn_completed"}'
  run_receiver "$home" "$payload" || fail "the receiver must always exit 0"
  assert_equals "" "$(cat "$home/calls/stdout")" "the receiver must stay silent"
  assert_absent "$home/calls/log" "a cwd outside a Firstmate home must record nothing"

  payload='{"hook_event_name":"session_start","session_id":"s-1","cwd":"'"$home"'","source":"startup"}'
  run_receiver "$home" "$payload" || fail "the receiver must always exit 0"
  assert_equals "$home|arm s-1 session_start" "$(tail -n 1 "$home/calls/log")" \
    "a session start must arm supervision without waiting for a turn to end"

  : >"$home/calls/log"
  payload='{"hook_event_name":"notification","session_id":"s-1","cwd":"'"$home"'","notification_type":"turn_completed"}'
  run_receiver "$home" "$payload" || fail "the receiver must always exit 0"
  assert_equals "$home|arm s-1 turn_completed" "$(cat "$home/calls/log")" \
    "a turn end inside a Firstmate home must arm the rewaker for that session"

  payload='{"hook_event_name":"notification","session_id":"s-1","cwd":"'"$home"'/sub/dir","notification_type":"turn_failed"}'
  run_receiver "$home" "$payload" || fail "the receiver must always exit 0"
  assert_equals "$home|arm s-1 turn_failed" "$(tail -n 1 "$home/calls/log")" \
    "a launch from a subdirectory of the home must still resolve the home"

  payload='{"hook_event_name":"session_end","session_id":"s-1","cwd":"'"$home"'","reason":"exit"}'
  run_receiver "$home" "$payload" || fail "the receiver must always exit 0"
  assert_equals "$home|stop s-1" "$(tail -n 1 "$home/calls/log")" \
    "a session close must stand the rewaker down"
  pass "fm-vibe-hook: the installed receiver is silent, exits 0, and acts only for a Firstmate home"
}

test_receiver_ignores_a_worktree_without_a_home_state_root() {
  local home="$TMP_ROOT/worktree-home" worktree="$TMP_ROOT/worktree-slot/slot"
  receiver_home "$home"
  mkdir -p "$worktree/bin"
  cp "$home/bin/fm-vibe-rewake.sh" "$worktree/bin/fm-vibe-rewake.sh"
  printf '%s' '{"hook_event_name":"notification","session_id":"s-9","cwd":"'"$worktree"'","notification_type":"turn_completed"}' \
    | CALL_LOG="$home/calls/log" HOME=$home bash "$home/.vibe/fm-firstmate-hook.sh" || fail "the receiver must always exit 0"
  assert_absent "$home/calls/log" "a worktree carrying bin/ but no home state root must record nothing"
  pass "fm-vibe-hook: a repo worktree that is not a Firstmate home never arms delivery"
}

# --- rewaker ------------------------------------------------------------------

# A fake tmux that models the one transition the rewaker proves: an idle
# composer that turns busy once the doorbell is typed.
fake_tmux() {  # <dir> -> echoes the fakebin directory
  local dir=$1
  mkdir -p "$dir"
  cat >"$dir/tmux" <<'SH'
#!/usr/bin/env bash
state=${FAKE_TMUX_STATE:?}
printf '%s\n' "$*" >>"$state/calls"
case "${1:-}" in
  list-panes) printf '%s\n' "${FAKE_TMUX_PANE:-%7}" ;;
  send-keys)
    printf '%s\n' "${*: -1}" >>"$state/typed"
    [ "${*: -1}" = Enter ] && : >"$state/busy"
    ;;
  capture-pane)
    if [ -e "$state/busy" ]; then
      printf '%s\n' '⠦  Running command… (1s Esc/Ctrl+C to interrupt)'
    else
      printf '> \n'
      printf '%s\n' '────────────────────────────────────────'
      printf '%s\n' '~/probe  Model[low] · usage 6%'
    fi
    ;;
  display-message)
    case "$*" in
      *cursor_y*) printf '1\n' ;;
      *pane_tty*) printf '/dev/pts/9\n' ;;
      *) printf 'bash\n' ;;
    esac
    ;;
esac
exit 0
SH
  chmod +x "$dir/tmux"
  printf '%s\n' "$dir"
}

rewaker_home() {  # <dir> -> a home with state/, a live lock owner, and a queued wake
  local home=$1
  mkdir -p "$home/state"
  sleep 120 &
  LOCK_PID=$!
  printf '%s\n' "$LOCK_PID" >"$home/state/.lock"
  : >"$home/state/probe.meta"
  # The queue row is the durable wake the rewaker delivers for.
  printf '%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" 1 check probe-wake 'check: probe wake' >"$home/state/.wake-queue"
}

write_channel() {  # <home> <session> <pane> <lock-pid>
  cat >"$1/state/.vibe-rewake-channel" <<EOF
session=$2
pane=$3
lock_pid=$4
delivered=
EOF
  chmod 600 "$1/state/.vibe-rewake-channel"
}

test_rewaker_delivers_a_queued_wake_into_an_idle_pane() {
  local home="$TMP_ROOT/rewaker" fakebin state out delivered
  rewaker_home "$home"
  state="$home/fake-tmux"
  mkdir -p "$state"
  fakebin=$(fake_tmux "$home/fakebin")
  write_channel "$home" session-a "%7" "$LOCK_PID"
  FAKE_TMUX_STATE="$state" FAKE_TMUX_PANE="%7" PATH="$fakebin:$PATH" \
    FM_HOME="$home" FM_VIBE_REWAKE_POLL=1 FM_VIBE_REWAKE_SEND_TIMEOUT=5 \
    "$ROOT/bin/fm-vibe-rewake.sh" run session-a %7 "$LOCK_PID" >/dev/null 2>&1
  out=$?
  assert_equals "0" "$out" "the rewaker must exit 0 after proving one delivery"
  assert_present "$state/typed" "the rewaker must type the doorbell into the pane"
  assert_contains "$(cat "$state/typed")" "a supervision wake is queued" "the typed line must name the queued wake"
  delivered=$(awk -F= '$1 == "delivered" { print $2 }' "$home/state/.vibe-rewake-channel")
  assert_equals "1:1" "$delivered" "the delivered wake shape must be recorded so it is never redelivered"
  assert_absent "$home/state/.vibe-rewake.pid" "the rewaker must release its pidfile after delivering"
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: one queued wake is typed into an idle pane, proved by the turn it starts"
}

test_rewaker_never_redelivers_an_unacknowledged_shape() {
  local home="$TMP_ROOT/redeliver" fakebin state
  rewaker_home "$home"
  state="$home/fake-tmux"
  mkdir -p "$state"
  : >"$state/busy"
  fakebin=$(fake_tmux "$home/fakebin")
  write_channel "$home" session-b "%8" "$LOCK_PID"
  # The channel already records the current shape as delivered.
  printf 'session=session-b\npane=%%8\nlock_pid=%s\ndelivered=1:1\n' "$LOCK_PID" \
    >"$home/state/.vibe-rewake-channel"
  FAKE_TMUX_STATE="$state" FAKE_TMUX_PANE="%8" PATH="$fakebin:$PATH" \
    FM_HOME="$home" FM_VIBE_REWAKE_POLL=1 \
    "$ROOT/bin/fm-vibe-rewake.sh" run session-b %8 "$LOCK_PID" >/dev/null 2>&1 &
  local pid=$!
  sleep 3
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  assert_absent "$state/typed" "an already-delivered, still-queued shape must not be typed again"
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: an unacknowledged wake is never redelivered for the same queue shape"
}

test_rewaker_records_a_durable_wake_when_delivery_is_never_proved() {
  local home="$TMP_ROOT/failure" fakebin state queue
  rewaker_home "$home"
  state="$home/fake-tmux"
  mkdir -p "$state"
  # A fake tmux whose pane never turns busy: the typed line is accepted by the
  # process but the submission is never proved.
  fakebin=$(fake_tmux "$home/fakebin")
  cat >"$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
state=${FAKE_TMUX_STATE:?}
case "${1:-}" in
  list-panes) printf '%s\n' "${FAKE_TMUX_PANE:-%9}" ;;
  send-keys) : ;;
  capture-pane) printf '> \n' ;;
  display-message) case "$*" in *pane_tty*) printf '/dev/pts/9\n' ;; *) printf 'bash\n' ;; esac ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  write_channel "$home" session-c "%9" "$LOCK_PID"
  FAKE_TMUX_STATE="$state" FAKE_TMUX_PANE="%9" PATH="$fakebin:$PATH" \
    FM_HOME="$home" FM_VIBE_REWAKE_POLL=1 FM_VIBE_REWAKE_SEND_TIMEOUT=1 FM_VIBE_REWAKE_SEND_RETRIES=1 \
    "$ROOT/bin/fm-vibe-rewake.sh" run session-c %9 "$LOCK_PID" >/dev/null 2>&1 \
    || fail "the rewaker must exit 0 after recording an unproved delivery"
  queue=$(cat "$home/state/.wake-queue")
  assert_contains "$queue" "vibe-rewake-delivery" "an unproved delivery must append a durable check wake"
  assert_contains "$queue" "probe-wake" "the original durable wake must survive an unproved delivery"
  assert_absent "$home/state/.vibe-rewake.pid" "the rewaker must release its pidfile on failure too"
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: an unproved delivery keeps the wake durable and records its own check wake"
}

test_stop_terminates_the_rewaker_and_clears_the_channel() {
  local home="$TMP_ROOT/stop" fakebin state pid i
  rewaker_home "$home"
  state="$home/fake-tmux"
  mkdir -p "$state"
  : >"$state/busy"
  fakebin=$(fake_tmux "$home/fakebin")
  write_channel "$home" session-d "%6" "$LOCK_PID"
  FAKE_TMUX_STATE="$state" FAKE_TMUX_PANE="%6" PATH="$fakebin:$PATH" \
    FM_HOME="$home" FM_VIBE_REWAKE_POLL=1 \
    "$ROOT/bin/fm-vibe-rewake.sh" run session-d %6 "$LOCK_PID" >/dev/null 2>&1 &
  pid=$!
  i=0
  while [ ! -f "$home/state/.vibe-rewake.pid" ] && [ "$i" -lt 40 ]; do
    sleep 0.25
    i=$((i + 1))
  done
  assert_present "$home/state/.vibe-rewake.pid" "the rewaker fixture must publish its pidfile"
  FM_HOME="$home" "$ROOT/bin/fm-vibe-rewake.sh" stop session-d || fail "stop must succeed"
  wait "$pid" 2>/dev/null || true
  assert_absent "$home/state/.vibe-rewake.pid" "stop must remove the pidfile"
  assert_absent "$home/state/.vibe-rewake-channel" "stop must clear the channel"
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: session close stands the detached rewaker down and clears its channel"
}

test_rewaker_stands_down_when_the_lock_owner_changes() {
  local home="$TMP_ROOT/owner" fakebin state pid i
  rewaker_home "$home"
  state="$home/fake-tmux"
  mkdir -p "$state"
  : >"$state/busy"
  fakebin=$(fake_tmux "$home/fakebin")
  write_channel "$home" session-e "%5" "$LOCK_PID"
  FAKE_TMUX_STATE="$state" FAKE_TMUX_PANE="%5" PATH="$fakebin:$PATH" \
    FM_HOME="$home" FM_VIBE_REWAKE_POLL=1 \
    "$ROOT/bin/fm-vibe-rewake.sh" run session-e %5 "$LOCK_PID" >/dev/null 2>&1 &
  pid=$!
  i=0
  while [ ! -f "$home/state/.vibe-rewake.pid" ] && [ "$i" -lt 40 ]; do
    sleep 0.25
    i=$((i + 1))
  done
  printf '%s\n' "$$" >"$home/state/.lock"
  i=0
  while [ -e "$home/state/.vibe-rewake.pid" ] && [ "$i" -lt 40 ]; do
    sleep 0.25
    i=$((i + 1))
  done
  assert_absent "$home/state/.vibe-rewake.pid" "a changed lock owner must end the rewaker"
  wait "$pid" 2>/dev/null || true
  assert_absent "$state/typed" "a rewaker that lost the session must never type"
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: the rewaker stands down as soon as the session lock names another owner"
}

test_stop_never_ends_another_sessions_delivery() {
  local home="$TMP_ROOT/foreign-stop" fakebin state pid i
  rewaker_home "$home"
  state="$home/fake-tmux"
  mkdir -p "$state"
  : >"$state/busy"
  fakebin=$(fake_tmux "$home/fakebin")
  write_channel "$home" session-owner "%4" "$LOCK_PID"
  FAKE_TMUX_STATE="$state" FAKE_TMUX_PANE="%4" PATH="$fakebin:$PATH" \
    FM_HOME="$home" FM_VIBE_REWAKE_POLL=1 \
    "$ROOT/bin/fm-vibe-rewake.sh" run session-owner %4 "$LOCK_PID" >/dev/null 2>&1 &
  pid=$!
  i=0
  while [ ! -f "$home/state/.vibe-rewake.pid" ] && [ "$i" -lt 40 ]; do
    sleep 0.25
    i=$((i + 1))
  done
  assert_present "$home/state/.vibe-rewake.pid" "the rewaker fixture must publish its pidfile"
  # A different session closing in the same home must leave this delivery alone.
  FM_HOME="$home" "$ROOT/bin/fm-vibe-rewake.sh" stop session-other || fail "stop must succeed for a foreign session"
  assert_present "$home/state/.vibe-rewake.pid" "another session's close must not remove this session's pidfile"
  assert_present "$home/state/.vibe-rewake-channel" "another session's close must not clear this session's channel"
  FM_HOME="$home" "$ROOT/bin/fm-vibe-rewake.sh" stop session-owner || fail "stop must succeed for the owning session"
  wait "$pid" 2>/dev/null || true
  assert_absent "$home/state/.vibe-rewake.pid" "the owning session's close must remove the pidfile"
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: a close only stands down the delivery its own session owns"
}

# A lock-owner change during delivery is a stand-down, not a reason to stop the
# successor session's classification cycle through the home-scoped watch stop.
test_lock_change_during_delivery_leaves_successor_watch_alone() {
  local home="$TMP_ROOT/lock-during-delivery" fakebin state pid rc
  local new_lock_pid
  rewaker_home "$home"
  mkdir -p "$home/bin" "$home/fakebin"
  for entry in "$ROOT/bin"/*; do
    ln -s "$entry" "$home/bin/"
  done
  rm -f "$home/bin/fm-watch-arm.sh"
  cat >"$home/bin/fm-watch-arm.sh" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = --stop ]; then
  printf 'stop\n' >> "$home/watch-stop.log"
fi
exit 0
SH
  chmod +x "$home/bin/fm-watch-arm.sh"
  sleep 120 &
  new_lock_pid=$!
  state="$home/fake-tmux"
  mkdir -p "$state"
  fakebin="$home/fakebin"
  cat >"$fakebin/tmux" <<'SH'
#!/usr/bin/env bash
state=${FAKE_TMUX_STATE:?}
case "${1:-}" in
  list-panes) printf '%s\n' "${FAKE_TMUX_PANE:-%7}" ;;
  send-keys)
    printf '%s\n' "${FM_NEW_LOCK_PID:?}" > "${FM_LOCK_FILE:?}"
    : > "$state/busy"
    ;;
  capture-pane)
    if [ -e "$state/busy" ]; then
      printf '%s\n' '⠦  Running command… (1s Esc/Ctrl+C to interrupt)'
    else
      printf '> \n'
    fi
    ;;
  display-message)
    case "$*" in
      *pane_tty*) printf '/dev/pts/9\n' ;;
      *) printf 'bash\n' ;;
    esac
    ;;
esac
exit 0
SH
  chmod +x "$fakebin/tmux"
  write_channel "$home" session-l "%7" "$LOCK_PID"
  FAKE_TMUX_STATE="$state" FAKE_TMUX_PANE="%7" PATH="$fakebin:$PATH" \
    FM_NEW_LOCK_PID="$new_lock_pid" FM_LOCK_FILE="$home/state/.lock" \
    FM_HOME="$home" FM_VIBE_REWAKE_POLL=1 FM_VIBE_REWAKE_SEND_TIMEOUT=5 \
    "$home/bin/fm-vibe-rewake.sh" run session-l %7 "$LOCK_PID" >/dev/null 2>&1
  rc=$?
  assert_equals "0" "$rc" "the rewaker must exit cleanly after losing the session lock"
  assert_absent "$home/watch-stop.log" \
    "a lock-owner change during delivery must not stop the successor's watcher"
  kill "$new_lock_pid" 2>/dev/null || true
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: a lock change during delivery leaves the successor watch alone"
}

# --- classification ----------------------------------------------------------

# A home with in-flight work, a live session lock, an idle composer, and NO
# queued wake: the shape a Vibe session is in while it waits after a turn end.
# The status content that already existed is primed as surfaced through the
# production signature owner, exactly as a drain leaves it, so the only new
# event left to classify is the one a test appends.
classify_home() {  # <dir>
  local home=$1
  mkdir -p "$home/state"
  sleep 120 &
  LOCK_PID=$!
  printf '%s\n' "$LOCK_PID" >"$home/state/.lock"
  : >"$home/state/probe.meta"
  printf 'working [at=%s]: probe started\n' "$(date +%s)" >"$home/state/probe.status"
  FM_STATE_OVERRIDE="$home/state" bash -c '
    # shellcheck disable=SC1090,SC1091
    . "$1"
    fm_wake_status_mark_current "$2" "$3"
  ' _ "$ROOT/bin/fm-wake-lib.sh" "$home/state" "$home/state/probe.status" \
    || fail "the fixture must prime the pre-existing status content as surfaced"
  write_channel "$home" session-f "%7" "$LOCK_PID"
}

# The hook mode's whole supervision contract: a worker's terminal status line
# appended while the session sits idle must reach that session's terminal with
# no action from it. Before this, the rewaker watched a queue nothing filled.
classify_run() {  # <home> <fakebin> <state> <session>
  FAKE_TMUX_STATE="$3" FAKE_TMUX_PANE="${5:-%7}" PATH="$2:$PATH" \
    FM_HOME="$1" FM_VIBE_REWAKE_POLL=1 FM_VIBE_REWAKE_SEND_TIMEOUT=5 \
    FM_POLL=1 FM_SIGNAL_GRACE=1 FM_CHECK_INTERVAL=999999 FM_HEARTBEAT=999999 \
    FM_GUARD_GRACE=300 "$ROOT/bin/fm-vibe-rewake.sh" run "$4" "${5:-%7}" "$LOCK_PID" \
    >/dev/null 2>&1 &
  REWAKE_PID=$!
}

# Wait <polls> x 0.2s for <path> to exist and be non-empty.
wait_nonempty() {  # <path> <polls>
  local path=$1 polls=$2 i=0
  while [ "$i" -lt "$polls" ] && [ ! -s "$path" ]; do
    sleep 0.2
    i=$((i + 1))
  done
  [ -s "$path" ]
}

test_rewaker_classifies_a_status_change_into_a_delivered_wake() {
  local home="$TMP_ROOT/classify" fakebin state typed i
  classify_home "$home"
  state="$home/fake-tmux"
  mkdir -p "$state"
  fakebin=$(fake_tmux "$home/fakebin")
  classify_run "$home" "$fakebin" "$state" session-f
  typed="$state/typed"
  i=0
  while [ ! -f "$home/state/.vibe-rewake-watch.pid" ] && [ "$i" -lt 100 ]; do
    sleep 0.2
    i=$((i + 1))
  done
  assert_present "$home/state/.vibe-rewake-watch.pid" \
    "the rewaker must keep one classification cycle running while it waits"
  # An in-progress status line is not a wake: nothing may be typed for it.
  sleep 6
  assert_absent "$typed" "an in-progress status line must not wake the idle session"
  printf 'done [at=%s]: ready in branch fm/probe\n' "$(date +%s)" >>"$home/state/probe.status"
  wait_nonempty "$typed" 300 \
    || fail "a done: line appended while the session is idle must reach its terminal"
  assert_contains "$(cat "$typed")" "a supervision wake is queued" "the delivered line must be the doorbell"
  assert_contains "$(cat "$home/state/.wake-queue" 2>/dev/null)" "probe.status" \
    "the status change must be classified into the durable queue"
  assert_equals "1" "$(grep -c 'a supervision wake is queued' "$typed")" \
    "one queued wake shape must be delivered exactly once"
  wait "$REWAKE_PID" 2>/dev/null || true
  assert_absent "$home/state/.vibe-rewake-watch.pid" "a delivered rewaker must stop its classification cycle"
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: a worker's done: line typed while the session is idle is classified and delivered"
}

test_session_close_stops_the_classification_cycle() {
  local home="$TMP_ROOT/classify-stop" fakebin state i watch_pid
  classify_home "$home"
  state="$home/fake-tmux"
  mkdir -p "$state"
  fakebin=$(fake_tmux "$home/fakebin")
  classify_run "$home" "$fakebin" "$state" session-f
  i=0
  while [ ! -f "$home/state/.watch.lock/pid" ] && [ "$i" -lt 100 ]; do
    sleep 0.2
    i=$((i + 1))
  done
  watch_pid=$(cat "$home/state/.watch.lock/pid" 2>/dev/null || true)
  [ -n "$watch_pid" ] || fail "the rewaker must publish the watcher it started"
  FM_HOME="$home" "$ROOT/bin/fm-vibe-rewake.sh" stop session-f \
    || fail "session close must succeed"
  wait "$REWAKE_PID" 2>/dev/null || true
  assert_absent "$home/state/.vibe-rewake.pid" "session close must stand the rewaker down"
  assert_absent "$home/state/.vibe-rewake-watch.pid" "session close must release the classification cycle"
  i=0
  while [ "$i" -lt 100 ] && kill -0 "$watch_pid" 2>/dev/null; do
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 "$watch_pid" 2>/dev/null; then
    fail "no supervision cycle may outlive the session that started it (watcher $watch_pid still alive)"
  fi
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: a session close leaves no supervision cycle behind"
}

# A watcher cycle that prints its startup line and then fails must count as a
# failure: the rewaker reaches its bounded retry, records the durable check wake,
# and stands down instead of restarting a failing watcher forever.
test_post_start_watcher_failure_hits_bounded_retry() {
  local home="$TMP_ROOT/watcher-fail" pid i rc
  mkdir -p "$home/state" "$home/bin"
  sleep 120 &
  LOCK_PID=$!
  printf '%s\n' "$LOCK_PID" >"$home/state/.lock"
  : >"$home/state/probe.meta"
  write_channel "$home" session-w "%3" "$LOCK_PID"
  for entry in "$ROOT/bin"/*; do
    ln -s "$entry" "$home/bin/"
  done
  rm -f "$home/bin/fm-watch-arm.sh"
  cat >"$home/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in --stop) exit 0 ;; esac
echo "watcher: started pid=$$ (beacon fresh)"
echo "watcher: FAILED - synthetic post-start watcher crash"
exit 1
SH
  chmod +x "$home/bin/fm-watch-arm.sh"

  FM_HOME="$home" PATH="$home/bin:$PATH" \
    FM_VIBE_REWAKE_POLL=1 FM_VIBE_REWAKE_WATCH_MAX_FAILS=2 FM_VIBE_REWAKE_WATCH_BACKOFF=0 \
    "$home/bin/fm-vibe-rewake.sh" run session-w %3 "$LOCK_PID" >/dev/null 2>&1 &
  pid=$!
  i=0
  while [ "$i" -lt 100 ] \
    && ! grep -q 'vibe-rewake-watch' "$home/state/.wake-queue" 2>/dev/null \
    && kill -0 "$pid" 2>/dev/null; do
    sleep 0.2
    i=$((i + 1))
  done
  if ! grep -q 'vibe-rewake-watch' "$home/state/.wake-queue" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    kill "$LOCK_PID" 2>/dev/null || true
    fail "a post-start watcher failure must reach bounded retry and append the durable check wake"
  fi
  wait "$pid"
  rc=$?
  assert_equals "0" "$rc" "the rewaker exits after recording the durable watcher failure wake"
  assert_contains "$(cat "$home/state/.wake-queue")" "vibe-rewake-watch" \
    "the durable watcher failure wake is queued"
  assert_contains "$(cat "$home/state/.vibe-rewake.log")" "watcher cycle failed 2 times" \
    "the post-start failure is counted and reaches the configured bound"
  assert_absent "$home/state/.vibe-rewake.pid" "the failed rewaker releases its pidfile"
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: a watcher that starts then fails still reaches bounded retry and durable wake"
}

# A failed watcher cycle queues a durable watch-failure wake and the rewaker
# delivers it to the idle session before standing down, instead of exiting with
# the wake sitting unread in the queue.
test_watcher_failure_wake_is_delivered() {
  local home="$TMP_ROOT/watcher-fail-deliver" state pid i rc
  mkdir -p "$home/state" "$home/bin" "$home/fakebin"
  sleep 120 &
  LOCK_PID=$!
  printf '%s\n' "$LOCK_PID" >"$home/state/.lock"
  : >"$home/state/probe.meta"
  write_channel "$home" session-wf "%3" "$LOCK_PID"
  for entry in "$ROOT/bin"/*; do
    ln -s "$entry" "$home/bin/"
  done
  rm -f "$home/bin/fm-watch-arm.sh"
  cat >"$home/bin/fm-watch-arm.sh" <<'SH'
#!/usr/bin/env bash
case "${1:-}" in --stop) exit 0 ;; esac
echo "watcher: started pid=$$ (beacon fresh)"
echo "watcher: FAILED - synthetic post-start watcher crash"
exit 1
SH
  chmod +x "$home/bin/fm-watch-arm.sh"
  state="$home/fake-tmux"
  mkdir -p "$state"
  cat >"$home/fakebin/tmux" <<'SH'
#!/usr/bin/env bash
state=${FAKE_TMUX_STATE:?}
case "${1:-}" in
  list-panes) printf '%s\n' %3 ;;
  send-keys)
    printf '%s\n' "${*: -1}" >> "$state/typed"
    [ "${*: -1}" = Enter ] && : > "$state/busy"
    ;;
  capture-pane)
    if [ -e "$state/busy" ]; then
      printf '%s\n' '⠦  Running command… (1s Esc/Ctrl+C to interrupt)'
    else
      printf '> \n'
    fi
    ;;
  display-message)
    case "$*" in *pane_tty*) printf '/dev/pts/9\n' ;; *) printf 'bash\n' ;; esac
    ;;
esac
exit 0
SH
  chmod +x "$home/fakebin/tmux"
  FAKE_TMUX_STATE="$state" PATH="$home/fakebin:$home/bin:$PATH" \
    FM_HOME="$home" FM_VIBE_REWAKE_POLL=1 FM_VIBE_REWAKE_WATCH_MAX_FAILS=1 \
    FM_VIBE_REWAKE_WATCH_BACKOFF=0 FM_VIBE_REWAKE_SEND_TIMEOUT=5 \
    "$home/bin/fm-vibe-rewake.sh" run session-wf %3 "$LOCK_PID" >/dev/null 2>&1 &
  pid=$!
  i=0
  while [ "$i" -lt 100 ] && kill -0 "$pid" 2>/dev/null; do
    sleep 0.2
    i=$((i + 1))
  done
  rc=0
  wait "$pid" || rc=$?
  assert_equals "0" "$rc" "the failed rewaker must exit cleanly after delivering its failure wake"
  assert_present "$state/typed" "the watch-failure wake must be typed into the idle session"
  assert_contains "$(cat "$state/typed")" "a supervision wake is queued" \
    "the delivered line must be the doorbell for the queued failure wake"
  assert_contains "$(cat "$home/state/.wake-queue")" "vibe-rewake-watch" \
    "the durable watcher failure wake must be queued"
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: a watcher failure wake is delivered before the rewaker stands down"
}

# A restart whose staging-file creation fails counts the failure and records the
# durable watch-failure wake instead of exiting silently after a clean close.
test_watcher_restart_start_failure_records_durable_wake() {
  local home="$TMP_ROOT/watcher-restart-fail" real_mktemp rc
  classify_home "$home"
  mkdir -p "$home/bin" "$home/fakebin"
  for entry in "$ROOT/bin"/*; do
    ln -s "$entry" "$home/bin/"
  done
  rm -f "$home/bin/fm-watch-arm.sh"
  cat >"$home/bin/fm-watch-arm.sh" <<SH
#!/usr/bin/env bash
case "\${1:-}" in --stop) exit 0 ;; esac
: > "$home/arm-started"
echo "watcher: started pid=\$\$ (beacon fresh)"
exit 0
SH
  chmod +x "$home/bin/fm-watch-arm.sh"
  real_mktemp=$(command -v mktemp)
  cat >"$home/fakebin/mktemp" <<SH
#!/usr/bin/env bash
case " \$* " in
  *".vibe-rewake-watch."*)
    [ -e "$home/arm-started" ] && exit 1
    ;;
esac
exec "$real_mktemp" "\$@"
SH
  chmod +x "$home/fakebin/mktemp"
  PATH="$home/fakebin:$home/bin:$PATH" \
    FM_HOME="$home" FM_VIBE_REWAKE_POLL=1 FM_VIBE_REWAKE_WATCH_MAX_FAILS=1 \
    FM_VIBE_REWAKE_WATCH_BACKOFF=0 \
    "$home/bin/fm-vibe-rewake.sh" run session-f %7 "$LOCK_PID" >/dev/null 2>&1
  rc=$?
  assert_equals "0" "$rc" "the rewaker must exit cleanly after recording the restart start failure"
  assert_contains "$(cat "$home/state/.wake-queue")" "vibe-rewake-watch" \
    "a restart start failure must record the durable watcher failure wake"
  assert_contains "$(cat "$home/state/.vibe-rewake.log")" "watcher cycle could not start" \
    "a restart start failure must be counted in the watcher log"
  kill "$LOCK_PID" 2>/dev/null || true
  pass "fm-vibe-rewake: a restart start failure records the durable watcher failure wake"
}

# --- automatic session-start repair -------------------------------------------

test_ensure_repairs_a_missing_or_stale_hook() {
  local home="$TMP_ROOT/ensure" out rc
  seed_home "$home"
  out=$(HOME=$home vibe_installer ensure --check 2>&1)
  rc=$?
  assert_equals "3" "$rc" "check must report a missing region as actionable"
  assert_contains "$out" "is missing" "check must name the missing region"

  out=$(HOME=$home vibe_installer ensure 2>&1) || fail "ensure must install a missing region"
  assert_contains "$out" "installed the Firstmate region" "ensure must report what it installed"
  head -c "$(wc -c <"$home/captain-hooks.toml")" "$home/.vibe/hooks.toml" | cmp -s - "$home/captain-hooks.toml" \
    || fail "ensure must preserve the captain's own hooks"
  out=$(HOME=$home vibe_installer ensure 2>&1) || fail "a second ensure must succeed"
  assert_equals "" "$out" "ensure must stay silent when the hook is current"
  HOME=$home vibe_installer ensure --check >/dev/null 2>&1 || fail "check must pass on a current hook"

  # A firstmate update that changes the registered region or the receiver must be
  # repaired rather than left broken.
  python3 - "$home/.vibe/hooks.toml" <<'PY2'
import sys
path = sys.argv[1]
data = open(path).read()
assert "timeout = 5.0" in data
open(path, "w").write(data.replace("timeout = 5.0", "timeout = 9.0", 1))
PY2
  HOME=$home vibe_installer ensure --check >/dev/null 2>&1 && fail "check must report a stale region"
  out=$(HOME=$home vibe_installer ensure 2>&1) || fail "ensure must refresh a stale region"
  assert_contains "$out" "refreshed the Firstmate region" "ensure must report the refresh"
  assert_no_grep 'timeout = 9.0' "$home/.vibe/hooks.toml"
  printf '#!/usr/bin/env bash\n# Firstmate Vibe hook receiver. an older build\n' >"$home/.vibe/fm-firstmate-hook.sh"
  chmod 700 "$home/.vibe/fm-firstmate-hook.sh"
  out=$(HOME=$home vibe_installer ensure 2>&1) || fail "ensure must refresh a stale receiver"
  assert_contains "$out" "refreshed the hook receiver" "ensure must report the receiver refresh"
  assert_no_grep 'an older build' "$home/.vibe/fm-firstmate-hook.sh"
  pass "fm-vibe-hook: ensure installs a missing region, refreshes a stale one, and stays silent when current"
}

test_ensure_creates_only_inside_an_existing_vibe_home() {
  local home="$TMP_ROOT/ensure-create" bare="$TMP_ROOT/ensure-no-vibe" out rc
  mkdir -p "$home/.vibe"
  HOME=$home vibe_installer ensure >/dev/null 2>&1 || fail "ensure must create hooks.toml when ~/.vibe exists"
  python3 -c 'import sys,tomllib; tomllib.load(open(sys.argv[1],"rb"))' "$home/.vibe/hooks.toml" \
    || fail "a created hooks.toml must be valid TOML"
  assert_contains "$(cat "$home/.vibe/hooks.toml")" 'name = "firstmate-vibe-turn-end"' \
    "a created file must carry the turn-end hook"

  mkdir -p "$bare"
  out=$(HOME=$bare vibe_installer ensure 2>&1)
  rc=$?
  [ "$rc" -ne 0 ] || fail "ensure must refuse when ~/.vibe does not exist"
  assert_contains "$out" "Vibe config directory is missing" "the refusal must name the missing directory"
  assert_absent "$bare/.vibe/hooks.toml" "ensure must never create ~/.vibe"

  # An unsafe file is refused loudly and never rewritten.
  seed_home "$home/symlink"
  mv "$home/symlink/.vibe/hooks.toml" "$home/symlink/real.toml"
  ln -s ../real.toml "$home/symlink/.vibe/hooks.toml"
  out=$(HOME=$home/symlink vibe_installer ensure 2>&1)
  rc=$?
  [ "$rc" -ne 0 ] || fail "ensure must refuse a symlinked hooks.toml"
  assert_contains "$out" "not a regular non-symlink file" "the refusal must name the symlink"
  assert_equals "$(cat "$home/symlink/captain-hooks.toml")" "$(cat "$home/symlink/real.toml")" \
    "a refused ensure must leave the real file untouched"
  pass "fm-vibe-hook: ensure creates hooks.toml only inside an existing Vibe home and never forces an unsafe one"
}

test_bootstrap_reports_and_repairs_the_vibe_hook() {
  local fakebin home out ps_bin
  ps_bin=$(command -v ps)
  fakebin=$(fm_fakebin "$TMP_ROOT/bootstrap-ancestry")
  cat >"$fakebin/ps" <<SH
#!/usr/bin/env bash
case "\$*" in
  *"comm="*) printf '%s\\n' 'vibe-app-server'; exit 0 ;;
  *"args="*) printf '%s\\n' 'vibe-app-server'; exit 0 ;;
esac
exec "$ps_bin" "\$@"
SH
  chmod +x "$fakebin/ps"
  home="$TMP_ROOT/bootstrap-home"
  mkdir -p "$home/state" "$home/data" "$home/config" "$home/.vibe"
  printf '[[hooks]]\nname = "mine"\ntype = "notification"\ncommand = "true"\n' >"$home/captain-hooks.toml"
  cp "$home/captain-hooks.toml" "$home/.vibe/real.toml"
  ln -s ../real.toml "$home/.vibe/hooks.toml"

  out=$(env -u VIBE_SESSION -u CLAUDECODE HOME="$home" FM_HOME="$home" FM_BOOTSTRAP_DETECT_ONLY=1 \
    FM_BOOTSTRAP_NETWORK=skip PATH="$fakebin:$PATH" "$ROOT/bin/fm-bootstrap.sh" 2>&1)
  assert_contains "$out" 'MISSING: the Vibe turn-end supervision hook (install: bin/fm-vibe-hook.sh install)' \
    "a read-only session start must report the unrepaired hook as actionable"
  assert_contains "$out" "not a regular non-symlink file" "the diagnostic must name the refusal"
  assert_equals "$(cat "$home/captain-hooks.toml")" "$(cat "$home/.vibe/real.toml")" \
    "a read-only session start must never write the hook config"

  rm -f "$home/.vibe/hooks.toml"
  cp "$home/captain-hooks.toml" "$home/.vibe/hooks.toml"
  # A repair belongs to the session holding this home's lock.
  printf '%s\n' "$$" >"$home/state/.lock"
  out=$(env -u VIBE_SESSION -u CLAUDECODE HOME="$home" FM_HOME="$home" FM_BOOTSTRAP_NETWORK=skip \
    PATH="$fakebin:$PATH" "$ROOT/bin/fm-bootstrap.sh" 2>&1)
  assert_contains "$out" "BOOTSTRAP_INFO: the Vibe turn-end supervision hook" \
    "a session start must report the repair it performed"
  assert_contains "$(cat "$home/.vibe/hooks.toml")" '# BEGIN FIRSTMATE VIBE HOOKS' \
    "a session start must install the Firstmate region"
  assert_present "$home/.vibe/fm-firstmate-hook.sh" "a session start must install the receiver"
  pass "fm-bootstrap: a Vibe session start repairs its supervision hook and reports what it cannot"
}

fm_test_run \
  test_install_preserves_the_captains_hooks \
  test_install_is_idempotent_and_remove_restores_the_file \
  test_install_refuses_unsafe_configs_without_writing \
  test_receiver_arms_only_for_a_firstmate_home \
  test_receiver_ignores_a_worktree_without_a_home_state_root \
  test_rewaker_delivers_a_queued_wake_into_an_idle_pane \
  test_rewaker_never_redelivers_an_unacknowledged_shape \
  test_rewaker_records_a_durable_wake_when_delivery_is_never_proved \
  test_stop_terminates_the_rewaker_and_clears_the_channel \
  test_stop_never_ends_another_sessions_delivery \
  test_lock_change_during_delivery_leaves_successor_watch_alone \
  test_rewaker_stands_down_when_the_lock_owner_changes \
  test_rewaker_classifies_a_status_change_into_a_delivered_wake \
  test_session_close_stops_the_classification_cycle \
  test_post_start_watcher_failure_hits_bounded_retry \
  test_watcher_failure_wake_is_delivered \
  test_watcher_restart_start_failure_records_durable_wake \
  test_ensure_repairs_a_missing_or_stale_hook \
  test_ensure_creates_only_inside_an_existing_vibe_home \
  test_bootstrap_reports_and_repairs_the_vibe_hook
