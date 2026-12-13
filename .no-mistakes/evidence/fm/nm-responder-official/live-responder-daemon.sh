#!/usr/bin/env bash
# Live daemon scenarios for bin/fm-nm-responder.sh.
#
# Drives the real responder in its production mode (`start` -> detached `run`
# loop) against the real `axi` command contract, with only the no-mistakes CLI
# itself replaced by a fake boundary that records every invocation. The fake
# status payloads use the real parked-gate TOON shapes captured in
# tests/captures/no-mistakes-v1.70.1/parked.toon (gate block, gate scalar,
# findings table with an unquoted comma-bearing description).
set -u

REPO=${REPO:-/root/.no-mistakes/worktrees/7f0ec18181b6/01M9NZKFQ5QG2STCH4APWYXGPG}
RESPONDER="$REPO/bin/fm-nm-responder.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/fm-live-responder.XXXXXX") || exit 1
HOME_DIR="$TMP/home"
FAKEBIN="$TMP/bin"
TREE="$TMP/tree"
CALLS="$TMP/calls"
STATUS="$TMP/status.toon"
LOG="$HOME_DIR/state/night-responder.log"
failures=0
daemon_pid=''

cleanup() {
  if [ -n "$daemon_pid" ]; then
    kill -KILL "$daemon_pid" 2>/dev/null || true
  fi
  if [ -d "$HOME_DIR" ]; then
    env -u FM_STATE_OVERRIDE -u FM_CONFIG_OVERRIDE FM_HOME="$HOME_DIR" \
      "$RESPONDER" stop >/dev/null 2>&1 || true
  fi
  # Reap any responder child this harness started.
  pkill -KILL -f "$TMP/home" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

mkdir -p "$FAKEBIN" "$HOME_DIR/state" "$HOME_DIR/config" "$TREE"
printf '15\n' > "$HOME_DIR/config/nm-responder-interval"
printf 'worktree=%s/does-not-exist\nworktree=%s\n' "$TMP" "$TREE" \
  > "$HOME_DIR/state/task.meta"

cat > "$FAKEBIN/no-mistakes" <<'SH'
#!/usr/bin/env bash
set -u
printf 'pwd=%s\targs=%s\n' "$PWD" "$*" >> "$FAKE_NM_CALLS"
case "${1:-} ${2:-}" in
  'axi status') cat "$FAKE_NM_STATUS" ;;
  'axi respond')
    if [ "${3:-}" = --help ]; then
      printf '      --run string\n      --step string\n'
    else
      printf 'respond-called pwd=%s args=%s\n' "$PWD" "$*" >> "$FAKE_NM_CALLS"
    fi
    ;;
esac
exit 0
SH
chmod +x "$FAKEBIN/no-mistakes"

say() { printf '%s\n' "$*"; }
ok() { say "ok - $*"; }
bad() { say "not ok - $*"; failures=$((failures + 1)); }

reset_case() {
  : > "$CALLS"
  : > "$LOG"
}

wait_for_log() {  # <pattern> <seconds>
  local pattern=$1 secs=$2 i
  for ((i = 0; i < secs * 4; i++)); do
    if grep -qE -- "$pattern" "$LOG" 2>/dev/null; then return 0; fi
    sleep 0.25
  done
  return 1
}

respond_args() {
  grep -F 'args=axi respond' "$CALLS" 2>/dev/null \
    | grep -v -- '--help' \
    | sed 's/^.*args=//'
}

start_daemon() {
  env -u NM_HOME -u FM_STATE_OVERRIDE -u FM_CONFIG_OVERRIDE \
    FM_HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" \
    FAKE_NM_CALLS="$CALLS" FAKE_NM_STATUS="$STATUS" \
    "$RESPONDER" start
}

scenario() {  # <name>
  say "# scenario: $1"
}

# --- 0. daemon arms and is idempotent ------------------------------------
scenario "daemon start is idempotent and status reports the armed pid"
reset_case
cat > "$STATUS" <<'EOF'
run:
  id: "SCEN0"
  status: running
  awaiting_agent: parked 2m
  findings: none
gate: test
EOF
out=$(start_daemon 2>&1); rc=$?
pid1=$(cat "$HOME_DIR/state/.night-responder.pid" 2>/dev/null || true)
out2=$(start_daemon 2>&1); rc2=$?
pid2=$(cat "$HOME_DIR/state/.night-responder.pid" 2>/dev/null || true)
status_out=$(env -u NM_HOME -u FM_STATE_OVERRIDE -u FM_CONFIG_OVERRIDE \
  FM_HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" "$RESPONDER" status 2>&1)
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ] && [ -n "$pid1" ] && [ "$pid1" = "$pid2" ] \
  && printf '%s' "$out2" | grep -q 'already armed' \
  && printf '%s' "$status_out" | grep -q "armed (pid $pid1" \
  && kill -0 "$pid1" 2>/dev/null; then
  ok "start armed pid $pid1 once; a second start kept the same pid"
  daemon_pid=$pid1
else
  bad "start/idempotency/status: rc=$rc/$rc2 pid1=$pid1 pid2=$pid2 out2=[$out2] status=[$status_out]"
  daemon_pid=${pid1:-}
fi

# --- 1. review gate, non-blocking finding -> approve --------------------
scenario "armed daemon approves a parked review gate with a non-blocking finding"
reset_case
cat > "$STATUS" <<'EOF'
run:
  id: "SCEN1"
  status: running
  awaiting_agent: parked 2m
  findings: 1 awaiting
  steps[3]{step,status,findings,duration_ms}:
    intent,completed,0,0
    review,fix_review,1,0
    test,pending,0,0
  findings[1]{id,severity,file,action,description}:
    r1,warning,a.go,auto-fix,live warning
gate: review
EOF
if wait_for_log 'run=SCEN1 step=review' 40; then
  sleep 1
  args=$(respond_args | grep -- '--run SCEN1' || true)
  if printf '%s' "$args" | grep -q -- '--step review --action approve'; then
    ok "review gate answered with: $args"
  else
    bad "review gate respond argv was [$args]"
  fi
else
  bad "daemon never logged a cycle for SCEN1"
fi

# --- 2. document gate with an error -> fix every shown id --------------
scenario "armed daemon fixes a parked document gate holding an error finding"
reset_case
cat > "$STATUS" <<'EOF'
run:
  id: "SCEN2"
  status: running
  awaiting_agent: parked 2m
  findings[2]{id,severity,file,action,description}:
    r1,error,a.go,auto-fix,real error
    r2,warning,b.go,auto-fix,real warning
gate:
  step: document
  status: awaiting_approval
EOF
if wait_for_log 'run=SCEN2 step=document' 40; then
  sleep 1
  args=$(respond_args | grep -- '--run SCEN2' || true)
  if printf '%s' "$args" | grep -q -- '--step document --action fix --findings r1,r2'; then
    ok "document gate answered with every shown id: $args"
  else
    bad "document gate respond argv was [$args]"
  fi
else
  bad "daemon never logged a cycle for SCEN2"
fi

# --- 3. ask-user gate is left for a human (adversarial) -----------------
scenario "armed daemon leaves an ask-user review gate unanswered"
reset_case
cat > "$STATUS" <<'EOF'
run:
  id: "SCEN3"
  status: awaiting_approval
  awaiting_agent: parked 2m
  findings[1]{id,severity,file,action,description}:
    r1,warning,a.go,ask-user,needs a human decision
gate: review
EOF
if wait_for_log 'run=SCEN3 step=review ask-user=r1' 40; then
  sleep 1
  args=$(respond_args | grep -- '--run SCEN3' || true)
  if [ -z "$args" ]; then
    ok "ask-user gate produced no respond call"
  else
    bad "ask-user gate was answered: [$args]"
  fi
else
  bad "daemon never logged the ask-user decision for SCEN3"
fi

# --- 4. test gate is left to its owner (adversarial) --------------------
scenario "armed daemon leaves a parked test gate unanswered"
reset_case
cat > "$STATUS" <<'EOF'
run:
  id: "SCEN4"
  status: awaiting_approval
  awaiting_agent: parked 2m
  findings[1]{id,severity,file,action,description}:
    r1,warning,a.go,auto-fix,live warning
gate:
  step: test
  status: awaiting_approval
EOF
if wait_for_log 'at step=test, not review/document' 40; then
  sleep 1
  args=$(respond_args | grep -- '--run SCEN4' || true)
  if [ -z "$args" ]; then
    ok "test gate produced no respond call"
  else
    bad "test gate was answered: [$args]"
  fi
else
  bad "daemon never logged the test-gate skip for SCEN4"
fi

# --- 5. producer free text with commas does not stall the gate ----------
scenario "armed daemon answers a gate whose unquoted description contains commas"
reset_case
cat > "$STATUS" <<'EOF'
run:
  id: "SCEN5"
  status: awaiting_approval
  awaiting_agent: parked 2m
  findings[1]{id,severity,file,action,description}:
    r1,error,a.go,auto-fix,the action field is one of no-op, auto-fix, ask-user, so pick one
gate: review
EOF
if wait_for_log 'run=SCEN5 step=review' 40; then
  sleep 1
  args=$(respond_args | grep -- '--run SCEN5' || true)
  if printf '%s' "$args" | grep -q -- '--action fix --findings r1'; then
    ok "comma-bearing description still produced a fix: $args"
  else
    bad "comma-bearing description stalled or mis-answered: [$args]"
  fi
else
  bad "daemon never answered SCEN5 (unreadable-table stall)"
fi

# --- 6. once refuses while armed ---------------------------------------
scenario "diagnostic once refuses to run a second cycle while armed"
out=$(env -u NM_HOME -u FM_STATE_OVERRIDE -u FM_CONFIG_OVERRIDE \
  FM_HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" \
  FAKE_NM_CALLS="$CALLS" FAKE_NM_STATUS="$STATUS" "$RESPONDER" once 2>&1)
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'already armed' \
  && kill -0 "$daemon_pid" 2>/dev/null; then
  ok "once exited 1 with 'already armed' and left the daemon running"
else
  bad "once-while-armed: rc=$rc out=[$out] daemon_alive=$(kill -0 "$daemon_pid" 2>/dev/null && echo yes || echo no)"
fi

# --- 7. home removal stops the daemon ----------------------------------
scenario "daemon exits when its home is removed"
if [ -n "$daemon_pid" ] && kill -0 "$daemon_pid" 2>/dev/null; then
  rm -rf "$HOME_DIR"
  for i in $(seq 1 160); do
    kill -0 "$daemon_pid" 2>/dev/null || break
    sleep 0.25
  done
  if kill -0 "$daemon_pid" 2>/dev/null; then
    bad "daemon $daemon_pid still alive 40s after its home was removed"
    kill -KILL "$daemon_pid" 2>/dev/null || true
  else
    ok "daemon $daemon_pid exited after its home was removed"
  fi
  daemon_pid=''
else
  bad "daemon was not running before the home-removal scenario"
fi

say ""
if [ "$failures" -eq 0 ]; then
  say "RESULT: all live daemon scenarios passed"
  exit 0
fi
say "RESULT: $failures live daemon scenario(s) failed"
exit 1
