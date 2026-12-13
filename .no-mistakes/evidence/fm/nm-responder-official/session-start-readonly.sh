#!/usr/bin/env bash
# Read-only session start must not arm the parked-gate responder.
set -u
REPO={run-worktree}
LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX") || exit 1
FAKEH="$LAB/fakebin"
cleanup() {
  [ -d "$LAB" ] && env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS \
    -u FM_ROOT_OVERRIDE -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE \
    -u FM_CONFIG_OVERRIDE -u FM_PROJECTS_OVERRIDE FM_HOME="$LAB" \
    "$REPO/bin/fm-nm-responder.sh" stop >/dev/null 2>&1 || true
  [ -n "${FP:-}" ] && kill "$FP" 2>/dev/null || true
  rm -rf "$LAB"
}
trap cleanup EXIT
"$REPO/bin/fm-lab-home.sh" create "$LAB" >/dev/null || exit 1
mkdir -p "$FAKEH"
cp /bin/sleep "$FAKEH/pi"
"$FAKEH/pi" 300 &
FP=$!
sleep 0.3
echo "fake harness pid=$FP comm=$(ps -o comm= -p "$FP")"
printf '%s\n' "$FP" > "$LAB/state/.lock"
env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS -u FM_ROOT_OVERRIDE \
  -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE \
  -u FM_PROJECTS_OVERRIDE -u FM_NM_RESPONDER_DISABLE \
  FM_HOME="$LAB" FM_STARTUP_NETWORK_TIMEOUT=5 FM_SESSION_START_TIMEOUT=45 \
  timeout 90 "$REPO/bin/fm-session-start.sh" --reemit
echo "SESSION_START_EXIT=$?"
echo "--- responder status ---"
env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS -u FM_ROOT_OVERRIDE \
  -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE \
  -u FM_PROJECTS_OVERRIDE FM_HOME="$LAB" "$REPO/bin/fm-nm-responder.sh" status
echo "--- night responder artifacts in state (should be none) ---"
ls -la "$LAB/state" | grep -E 'night-responder' || echo 'none'
