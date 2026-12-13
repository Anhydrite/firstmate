#!/usr/bin/env bash
# Behavior tests for bin/fm-nm-responder.sh: the public `once` cycle against a
# fake no-mistakes boundary, plus help without a home and the armed-instance
# guard. The fake `axi status` payloads are the contract: the responder must
# derive the gate step and finding actions from the real TOON shapes, then emit
# exactly the pinned respond invocation (or no invocation at all).
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-nm-responder)
RESPONDER="$ROOT/bin/fm-nm-responder.sh"
FAKEBIN="$TMP_ROOT/bin"
HOME_DIR="$TMP_ROOT/home"
TREE="$TMP_ROOT/tree"
ALT_STATE="$TMP_ROOT/alt-state"
ALT_CONFIG="$TMP_ROOT/alt-config"
CALLS="$TMP_ROOT/calls"
STATUS="$TMP_ROOT/status.toon"
mkdir -p "$FAKEBIN" "$HOME_DIR/state" "$TREE" "$ALT_STATE" "$ALT_CONFIG"

cat > "$FAKEBIN/no-mistakes" <<'SH'
#!/usr/bin/env bash
set -u
printf 'pwd=%s\targs=%s\n' "$PWD" "$*" >> "$FAKE_NM_CALLS"
case "${1:-} ${2:-}" in
  'axi status') cat "$FAKE_NM_STATUS" ;;
  'axi respond')
    if [ "${3:-}" = --help ]; then
      printf '      --run string\n      --step string\n'
    fi
    ;;
esac
exit 0
SH
chmod +x "$FAKEBIN/no-mistakes"
fm_write_meta "$HOME_DIR/state/task.meta" "worktree=$TREE"

reset_case() {
  : > "$CALLS"
  rm -f "$HOME_DIR/state/night-responder.log"
}

run_once() {
  env -u NM_HOME -u FM_STATE_OVERRIDE -u FM_CONFIG_OVERRIDE \
    FM_HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" \
    FAKE_NM_CALLS="$CALLS" FAKE_NM_STATUS="$STATUS" \
    "$RESPONDER" once
}

respond_args() {
  grep -F 'args=axi respond' "$CALLS" 2>/dev/null \
    | grep -v -- '--help' \
    | sed 's/^.*args=//'
}

test_help_works_without_fm_home() {
  local out status
  out=$(env -u FM_HOME "$RESPONDER" --help 2>&1)
  status=$?
  expect_code 0 "$status" "responder help without FM_HOME"
  assert_contains "$out" "Policy, deliberately conservative:" "help omitted the policy section"
  assert_contains "$out" "Interval: \`config/nm-responder-interval\`" "help omitted the interval paragraph"
  pass "responder help works without a home and prints the whole header"
}

test_scalar_gate_approves() {
  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: fix_review
  awaiting_agent: parked 2m
  findings[1]{id,severity,file,action,description}:
    r1,warning,a.go,auto-fix,live warning
gate: review
EOF
  run_once
  assert_contains "$(respond_args)" "--step review --action approve" \
    "scalar gate did not approve at its named step"
  pass "scalar gate: review is answered with approve"
}

test_block_gate_fixes_errors() {
  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: awaiting_approval
  awaiting_agent: parked 2m
  findings[2]{id,severity,file,action,description}:
    r1,error,a.go,auto-fix,real error
    r2,warning,b.go,auto-fix,real warning
gate:
  step: document
  status: awaiting_approval
EOF
  run_once
  assert_contains "$(respond_args)" "--step document --action fix --findings r1,r2" \
    "block gate did not fix every shown finding at the document step"
  pass "block gate: document is answered with fix and every shown id"
}

test_steps_row_gate_approves() {
  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: fix_review
  findings[1]{id,severity,file,action,description}:
    r1,warning,a.go,auto-fix,live warning
steps[2]{step,status,findings,duration_ms}:
  intent,completed,0,0
  review,fix_review,1,0
EOF
  run_once
  assert_contains "$(respond_args)" "--step review --action approve" \
    "steps-row gate did not resolve its step from the row"
  pass "steps-row gate: the parked row names the step"
}

test_stale_unbraced_table_is_ignored() {
  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: fix_review
  awaiting_agent: parked 2m
  findings[2]:
    prior-1,warning,a.go,ask-user,old
    prior-2,error,b.go,ask-user,old
  findings[1]{id,severity,file,action,description}:
    r1,error,a.go,auto-fix,live error
gate: review
EOF
  run_once
  assert_contains "$(respond_args)" "--action fix --findings r1" \
    "the live braced table did not drive the response"
  assert_not_contains "$(respond_args)" "prior-" \
    "a stale unbraced table leaked into the response"
  pass "stale unbraced findings are ignored in favor of the braced gate table"
}

test_ask_user_gate_is_left_alone() {
  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: awaiting_approval
  awaiting_agent: parked 2m
  findings[1]{id,severity,file,action,description}:
    r1,warning,a.go,ask-user,human question
gate: review
EOF
  run_once
  [ -z "$(respond_args)" ] || fail "an ask-user gate was answered"
  pass "ask-user gates are left parked for a human"
}

test_test_gate_is_left_alone() {
  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: awaiting_approval
  awaiting_agent: parked 2m
  findings[1]{id,severity,file,action,description}:
    r1,warning,a.go,auto-fix,live warning
gate:
  step: test
EOF
  run_once
  [ -z "$(respond_args)" ] || fail "a test gate was answered"
  pass "non-review/document gates are left to their owners"
}

test_many_findings_are_read_past_two() {
  reset_case
  {
    printf 'run:\n  id: "01RUN"\n  status: awaiting_approval\n  awaiting_agent: parked 2m\n'
    printf '  findings[12]{id,severity,file,action,description}:\n'
    printf '    r1,warning,a.go,auto-fix,one\n'
    printf '    r2,warning,b.go,auto-fix,two\n'
    printf '    r3,error,c.go,auto-fix,three\n'
    printf '    r4,warning,d.go,ask-user,human\n'
    for i in 5 6 7 8 9 10 11 12; do
      printf '    r%s,warning,e.go,auto-fix,row\n' "$i"
    done
    printf 'gate: review\n'
  } > "$STATUS"
  run_once
  [ -z "$(respond_args)" ] || fail "a 12-finding gate's ask-user row was missed"
  pass "findings count is numeric past the first two rows"
}

test_unquoted_description_after_action_is_accepted() {
  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: awaiting_approval
  awaiting_agent: parked 2m
  findings[1]{id,severity,file,action,description}:
    r1,error,a.go,auto-fix,the action field is one of no-op, auto-fix, ask-user, so pick one
gate: review
EOF
  run_once
  assert_contains "$(respond_args)" "--action fix --findings r1" \
    "an unquoted description after action broke the row parse"
  pass "unquoted free-text after the action column is accepted"
}

test_free_text_before_action_fails_closed() {
  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: fix_review
  awaiting_agent: parked 2m
  findings[1]{id,severity,file,line,description,action}:
    r1,warning,a.go,12,the action field is auto-fix, ask-user,auto-fix
gate: review
EOF
  run_once
  [ -z "$(respond_args)" ] || fail "an unsafe free-text-before-action table was answered"
  pass "free-text before the action column fails closed"
}

test_zero_findings_and_unknown_tables() {
  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: awaiting_approval
  awaiting_agent: parked 2m
  findings: none
gate: review
EOF
  run_once
  assert_contains "$(respond_args)" "--action approve" "an explicit zero-finding gate was not approved"

  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: fix_review
  awaiting_agent: parked 2m
  findings: 1 awaiting
  findings[1]:
    r1,warning,a.go,ask-user,unbraced
gate: review
EOF
  run_once
  [ -z "$(respond_args)" ] || fail "an unknown findings table was approved"
  pass "zero findings approve, while an unknown table fails closed"
}

test_overrides_and_last_worktree_are_used() {
  local live="$TMP_ROOT/live-tree" old="$TMP_ROOT/old-tree"
  reset_case
  mkdir -p "$live" "$old"
  rm -f "$HOME_DIR/state/task.meta"
  fm_write_meta "$ALT_STATE/task.meta" "worktree=$old" "worktree=$live"
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: awaiting_approval
  awaiting_agent: parked 2m
  findings[1]{id,severity,file,action,description}:
    r1,error,a.go,auto-fix,real error
gate:
  step: review
EOF
  env -u NM_HOME FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$ALT_STATE" \
    FM_CONFIG_OVERRIDE="$ALT_CONFIG" PATH="$FAKEBIN:$PATH" \
    FAKE_NM_CALLS="$CALLS" FAKE_NM_STATUS="$STATUS" "$RESPONDER" once
  assert_grep "pwd=$live" "$CALLS" "the responder did not scan the last worktree value"
  [ -f "$ALT_STATE/night-responder.log" ] || fail "the responder ignored FM_STATE_OVERRIDE"
  [ ! -e "$HOME_DIR/state/night-responder.log" ] || fail "the responder wrote to the default state dir"
  fm_write_meta "$HOME_DIR/state/task.meta" "worktree=$TREE"
  pass "state/config overrides and the last worktree value are honored"
}

test_once_refuses_an_armed_responder() {
  local out status pid
  reset_case
  cat > "$STATUS" <<'EOF'
run:
  id: "01RUN"
  status: awaiting_approval
  awaiting_agent: parked 2m
  findings: none
gate: review
EOF
  env -u NM_HOME FM_HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" \
    FAKE_NM_CALLS="$CALLS" FAKE_NM_STATUS="$STATUS" "$RESPONDER" start >/dev/null
  pid=$(cat "$HOME_DIR/state/.night-responder.pid")
  out=$(env -u NM_HOME FM_HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" \
    FAKE_NM_CALLS="$CALLS" FAKE_NM_STATUS="$STATUS" "$RESPONDER" once 2>&1)
  status=$?
  expect_code 1 "$status" "once while armed"
  assert_contains "$out" "already armed" "once did not refuse an armed responder"
  env -u NM_HOME FM_HOME="$HOME_DIR" PATH="$FAKEBIN:$PATH" "$RESPONDER" stop >/dev/null 2>&1 || true
  kill -KILL "$pid" 2>/dev/null || true
  pass "once refuses to start a second cycle while the responder is armed"
}

fm_test_run \
  test_help_works_without_fm_home \
  test_scalar_gate_approves \
  test_block_gate_fixes_errors \
  test_steps_row_gate_approves \
  test_stale_unbraced_table_is_ignored \
  test_ask_user_gate_is_left_alone \
  test_test_gate_is_left_alone \
  test_many_findings_are_read_past_two \
  test_unquoted_description_after_action_is_accepted \
  test_free_text_before_action_fails_closed \
  test_zero_findings_and_unknown_tables \
  test_overrides_and_last_worktree_are_used \
  test_once_refuses_an_armed_responder
