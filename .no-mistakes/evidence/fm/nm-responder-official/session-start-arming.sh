#!/usr/bin/env bash
# A normal non-read-only session start arms the home's parked-gate responder.
set -u
REPO={run-worktree}
LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX") || exit 1
PID=''
cleanup() {
  [ -d "$LAB" ] && env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS \
    -u FM_ROOT_OVERRIDE -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE \
    -u FM_CONFIG_OVERRIDE -u FM_PROJECTS_OVERRIDE FM_HOME="$LAB" \
    "$REPO/bin/fm-nm-responder.sh" stop >/dev/null 2>&1 || true
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  rm -rf "$LAB"
}
trap cleanup EXIT
"$REPO/bin/fm-lab-home.sh" create "$LAB" >/dev/null || exit 1
mkdir -p "$LAB/tmux"
echo "LAB=$LAB"
env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS -u FM_ROOT_OVERRIDE \
  -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE \
  -u FM_PROJECTS_OVERRIDE -u FM_NM_RESPONDER_DISABLE \
  FM_HOME="$LAB" FM_STARTUP_NETWORK_TIMEOUT=5 FM_SESSION_START_TIMEOUT=45 \
  timeout 90 "$REPO/bin/fm-session-start.sh" --reemit >/dev/null 2>&1
echo "SESSION_START_EXIT=$?"
echo "--- responder status after a normal session start ---"
env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS -u FM_ROOT_OVERRIDE \
  -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE \
  -u FM_PROJECTS_OVERRIDE FM_HOME="$LAB" "$REPO/bin/fm-nm-responder.sh" status
PID=$(cat "$LAB/state/.night-responder.pid" 2>/dev/null || true)
echo "--- armed process ---"
ps -o pid,args= -p "$PID" 2>/dev/null
