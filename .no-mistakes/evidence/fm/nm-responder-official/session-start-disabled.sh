#!/usr/bin/env bash
# A test/fixture home that sets FM_NM_RESPONDER_DISABLE=1 must stay unarmed.
set -u
REPO={run-worktree}
LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX") || exit 1
cleanup() {
  [ -d "$LAB" ] && env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS \
    -u FM_ROOT_OVERRIDE -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE \
    -u FM_CONFIG_OVERRIDE -u FM_PROJECTS_OVERRIDE FM_HOME="$LAB" \
    "$REPO/bin/fm-nm-responder.sh" stop >/dev/null 2>&1 || true
  rm -rf "$LAB"
}
trap cleanup EXIT
"$REPO/bin/fm-lab-home.sh" create "$LAB" >/dev/null || exit 1
env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS -u FM_ROOT_OVERRIDE \
  -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE \
  -u FM_PROJECTS_OVERRIDE FM_NM_RESPONDER_DISABLE=1 \
  FM_HOME="$LAB" FM_STARTUP_NETWORK_TIMEOUT=5 FM_SESSION_START_TIMEOUT=45 \
  timeout 90 "$REPO/bin/fm-session-start.sh" --reemit >/dev/null 2>&1
echo "SESSION_START_EXIT=$?"
env -u NO_MISTAKES_GATE -u FM_GATE_REFUSE_BYPASS -u FM_ROOT_OVERRIDE \
  -u FM_STATE_OVERRIDE -u FM_DATA_OVERRIDE -u FM_CONFIG_OVERRIDE \
  -u FM_PROJECTS_OVERRIDE FM_HOME="$LAB" "$REPO/bin/fm-nm-responder.sh" status
ls -la "$LAB/state" | grep -E 'night-responder' || echo 'no night-responder artifacts'
