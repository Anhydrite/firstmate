#!/usr/bin/env bash
# Behavior tests for the verified Mistral Vibe CLI (`vibe`) crewmate/scout adapter.
#
# The facts pinned here are the ones a vibe release could silently change and
# the ones a wrong guess would make dangerous:
#   1. vibe publishes VIBE_SESSION=1 on the tool subprocesses it runs, and its
#      process tree is the anchored pair `vibe-rs` (the TUI/model loop) and
#      `vibe-app-server` (the child that spawns tool calls). Both are anchored
#      exact names, so an unrelated command carrying the fragment is never
#      claimed.
#   2. VIBE_SESSION is NOT scrubbed from children, so any worker launched from a
#      vibe primary inherits it. The marker is therefore gated on the same
#      ancestry proof as FM_OMP_HARNESS and FM_HERMES_HARNESS: inside a genuine
#      vibe tree it identifies the session, and anywhere else it changes
#      nothing. FM_VIBE_HARNESS is the launch-boundary override with the same
#      gate, and the anchored comm arm is what covers a walk that cannot answer.
#   3. vibe is a crewmate/scout adapter only: it has no verified primary wake
#      adapter (the CLI publishes no hooks), and a secondmate launch is refused.
#      Its launch is tmux-only, carries the brief as the positional initial
#      prompt, and is trusted and auto-approved because a worker pane has nobody
#      to answer a folder-trust or tool-permission dialog.
#   4. The live-turn row `... (Ns Esc/Ctrl+C to interrupt)` is the DELIVERY
#      acknowledgement that a submitted Enter landed. It is a delivery guard
#      only; no recorded busy state is written from rendered text.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# bin/fm-harness.sh checks verified ENV markers before ancestry. A suite run from
# inside a vibe session would otherwise inherit VIBE_SESSION and outrank the fake
# ancestry each detection case sets up.
unset CLAUDECODE PI_CODING_AGENT FM_PI_HARNESS GROK_AGENT CURSOR_AGENT CURSOR_INVOKED_AS \
  ATLASSIAN_AGENT_TYPE ROVODEV_CLI GEMINI_CLI AGENT FM_OMP_HARNESS FM_HERMES_HARNESS \
  VIBE_SESSION FM_VIBE_HARNESS

# shellcheck source=/dev/null
. "$ROOT/bin/fm-control-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-composer-lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-agent-process-lib.sh"

HARNESS="$ROOT/bin/fm-harness.sh"
SPAWN="$ROOT/bin/fm-spawn.sh"
TMP_ROOT=$(fm_test_tmproot fm-vibe-harness)

# --- Detection --------------------------------------------------------------

test_vibe_marker_and_ancestry_detect_the_session() {
  local fakebin out
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-marker")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' 'vibe-app-server'; exit 0 ;;
  *"args="*) printf '%s\n' 'vibe-app-server'; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(VIBE_SESSION=1 PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" = vibe ] || fail "a vibe tool subprocess must detect as vibe, got '$out'"
  pass "fm-harness.sh: VIBE_SESSION plus a vibe ancestry detects the session"
}

test_vibe_marker_without_vibe_ancestry_changes_nothing() {
  local fakebin out
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-inherited")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' 'bash'; exit 0 ;;
  *"args="*) printf '%s\n' 'bash -c bin/fm-session-start.sh'; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(VIBE_SESSION=1 PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" != vibe ] \
    || fail "an inherited VIBE_SESSION outside a vibe tree must not detect vibe, got '$out'"
  out=$(VIBE_SESSION=1 CLAUDECODE=1 PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" = claude ] \
    || fail "an inherited VIBE_SESSION must not outrank a live CLAUDECODE, got '$out'"
  pass "fm-harness.sh: an inherited VIBE_SESSION changes nothing outside a vibe tree"
}

test_vibe_launch_marker_requires_a_vibe_ancestry() {
  local fakebin out
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-launch-marker")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' 'bash'; exit 0 ;;
  *"args="*) printf '%s\n' 'bash'; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(FM_VIBE_HARNESS=vibe PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" != vibe ] \
    || fail "FM_VIBE_HARNESS must not identify a tree with no vibe process, got '$out'"
  pass "fm-harness.sh: FM_VIBE_HARNESS is a precedence override, never evidence"
}

test_vibe_comm_outranks_an_inherited_claude_marker() {
  local fakebin out
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-precedence")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' 'vibe-rs'; exit 0 ;;
  *"args="*) printf '%s\n' 'vibe'; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(CLAUDECODE=1 PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" = vibe ] \
    || fail "a real vibe ancestry must outrank an inherited CLAUDECODE, got '$out'"
  pass "fm-harness.sh: vibe's ancestry outranks an inherited CLAUDECODE"
}

test_vibe_ancestry_rejects_unrelated_names() {
  local fakebin out
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-negative")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' "${FAKE_PS_COMM:?}"; exit 0 ;;
  *"args="*) printf '%s\n' "${FAKE_PS_ARGS:?}"; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(FAKE_PS_COMM=vibecoded FAKE_PS_ARGS='vibecoded --serve' PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" != vibe ] \
    || fail "an unrelated vibecoded command must not detect vibe, got '$out'"
  pass "fm-harness.sh: ancestry rejects unrelated vibe-shaped command names"
}

# --- Liveness ---------------------------------------------------------------

test_vibe_liveness_names_its_processes_agents() {
  [ "$(fm_agent_process_classify_name /root/.local/bin/vibe)" = agent ] \
    || fail "the vibe launcher must classify as a live agent"
  [ "$(fm_agent_process_classify_name /root/.local/share/uv/tools/mistral-vibe/bin/vibe-app-server)" = agent ] \
    || fail "vibe-app-server must classify as a live agent"
  [ "$(fm_agent_process_classify_name /usr/bin/vibecoded)" = other ] \
    || fail "an unrelated vibecoded process must not classify as a vibe agent"
  pass "fm-agent-process-lib: vibe and vibe-app-server are agents, unrelated names are not"
}

# --- Control ----------------------------------------------------------------

test_vibe_control_mechanics_are_the_verified_ones() {
  fm_control_harness_supported vibe || fail "vibe must be a supported control harness"
  [ "$(fm_control_harness_family vibe)" = vibe ] || fail "vibe must resolve to its own family"
  fm_control_harness_supports_kind vibe ship || fail "vibe must be allowed to run a ship"
  fm_control_harness_supports_kind vibe scout || fail "vibe must be allowed to run a scout"
  ! fm_control_harness_supports_kind vibe secondmate \
    || fail "vibe must never run a secondmate"
  [ "$(fm_control_interrupt_transport vibe)" = key ] || fail "vibe interrupts through the keyplane"
  [ "$(fm_control_interrupt_key vibe)" = Escape ] || fail "vibe interrupts on a single Escape"
  [ "$(fm_control_interrupt_repeat vibe)" = 1 ] || fail "vibe has no verified second press"
  [ -z "$(fm_control_interrupt_clear_key vibe)" ] || fail "vibe repollutes nothing after Escape"
  [ "$(fm_control_interrupt_ack_source vibe)" = none ] || fail "vibe has no interrupt ack source"
  [ "$(fm_control_exit_command vibe)" = /exit ] || fail "vibe exits on the typed /exit command"
  pass "fm-control-lib: vibe is a keyplane adapter that escapes and /exit"
}

# --- Delivery acknowledgement ----------------------------------------------

test_vibe_live_turn_footer_acknowledges_a_submit() {
  printf '%s\0' ' ⠹ Running command… (9s Esc/Ctrl+C to interrupt)' \
    | fm_busy_lines_match vibe \
    || fail "vibe's live-turn row must acknowledge a landed submit"
  printf '%s\0' ' ⣾ Generating… (8s Esc/Ctrl+C to interrupt)' \
    | fm_busy_lines_match vibe \
    || fail "vibe's streaming row must acknowledge a landed submit"
  if printf '%s\0' '> reply with exactly: pong' \
    | fm_busy_lines_match vibe; then
    fail "an idle vibe composer must never read as busy"
  fi
  # Another harness must never borrow vibe's signature.
  if printf '%s\0' ' ⠹ Running command… (9s Esc/Ctrl+C to interrupt)' \
    | fm_busy_lines_match kiro; then
    fail "kiro must not borrow vibe's busy footer"
  fi
  pass "fm-composer-lib: vibe's live-turn footer acknowledges only a vibe pane"
}

# --- Spawn contract ---------------------------------------------------------

# The update offer a freshly launched worker used to park on is decided entirely
# by two files in the Vibe home (docs/verification/vibe.md owns the measurement),
# so the launch is only independent of it if the worker home it runs in owns
# those files and never inherits a pending offer. This case exercises the helper
# that builds that home against a stand-in owner home.
test_vibe_worker_home_never_inherits_an_update_offer() {
  local helper owner profile out owner_before
  helper="$ROOT/bin/fm-vibe-worker-home.sh"
  owner="$TMP_ROOT/owner-vibe-home"
  profile="$TMP_ROOT/worker-vibe-home"
  fm_test_remove_tree "$owner"
  fm_test_remove_tree "$profile"
  mkdir -p "$owner/logs/session" "$owner/skills" "$owner/plugin-data"
  printf 'active_model = "stand-in"\n' > "$owner/config.toml"
  printf 'MISTRAL_API_KEY=placeholder\n' > "$owner/.env"
  cat > "$owner/cache.toml" <<'TOML'
[telemetry]
last_run_version = "3.2.2"

[update_cache]
latest_version = "99.0.0"
stored_at_timestamp = 1
source = "uv"

[user_feedback]
last_shown_at = 5
TOML
  printf '%s\n' '{"enableUpdateChecks":true,"theme":"auto"}' > "$owner/ui_startup_config.json"
  printf '%s\n' '{"version":1,"entries":{"cli-oidc:v1:tokens":"owner-tokens"}}' > "$owner/oidc_tokens.json"
  : > "$owner/.oidc_tokens.json.lock"
  : > "$owner/.oidc_tokens.json.refresh.lock"
  owner_before=$(cksum "$owner/cache.toml" "$owner/ui_startup_config.json")

  out=$(VIBE_HOME="$owner" "$helper" "$profile") \
    || fail "fm-vibe-worker-home.sh failed"
  assert_equals "$profile" "$out" "the helper must print the profile home it prepared"

  python3 - "$profile" <<'PY' || fail "the worker home still carries a pending update offer or lost the owner's settings"
import json, pathlib, sys, tomllib

profile = pathlib.Path(sys.argv[1])
cache = tomllib.loads((profile / "cache.toml").read_text())
if "update_cache" in cache:
    raise SystemExit(f"pending update offer inherited: {cache['update_cache']}")
if cache.get("telemetry", {}).get("last_run_version") != "3.2.2":
    raise SystemExit(f"telemetry was not carried over: {cache}")
if cache.get("user_feedback", {}).get("last_shown_at") != 5:
    raise SystemExit(f"user feedback state was not carried over: {cache}")
startup = json.loads((profile / "ui_startup_config.json").read_text())
if startup.get("enableUpdateChecks") is not False:
    raise SystemExit(f"the prompt gate is still on: {startup}")
if startup.get("theme") != "auto":
    raise SystemExit(f"the owner's cached UI settings were dropped: {startup}")
PY

  [ -L "$profile/config.toml" ] || fail "the owner's config.toml is not shared into the worker home"
  assert_equals 'MISTRAL_API_KEY=placeholder' "$(cat "$profile/.env")" \
    "the owner's credentials are not readable through the worker home"
  [ -d "$profile/logs/session" ] || fail "session journals are not shared, so --resume cannot find a worker's session"

  # The OIDC token store and its read/write lock must be real files: vibe reads
  # both with O_NOFOLLOW and refuses a symlink, which parked every worker launch
  # on the sign-in screen. The refresh lock stays a shared link.
  [ -f "$profile/oidc_tokens.json" ] && [ ! -L "$profile/oidc_tokens.json" ] \
    || fail "the OIDC token store is not a real file in the worker home"
  assert_equals "$(cat "$owner/oidc_tokens.json")" "$(cat "$profile/oidc_tokens.json")" \
    "the OIDC token store was not copied into the worker home"
  [ -f "$profile/.oidc_tokens.json.lock" ] && [ ! -L "$profile/.oidc_tokens.json.lock" ] \
    || fail "the OIDC token store lock is not a real file in the worker home"
  [ -L "$profile/.oidc_tokens.json.refresh.lock" ] \
    || fail "the OIDC refresh lock is no longer shared with the owner's home"

  # Newest-wins sync in both directions on the next launch.
  sleep 1
  printf '%s\n' '{"version":1,"entries":{"cli-oidc:v1:tokens":"owner-newer"}}' > "$owner/oidc_tokens.json"
  VIBE_HOME="$owner" "$helper" "$profile" >/dev/null \
    || fail "the helper failed on the owner-newer resync"
  assert_equals "$(cat "$owner/oidc_tokens.json")" "$(cat "$profile/oidc_tokens.json")" \
    "a newer owner token store did not propagate into the worker home"
  sleep 1
  printf '%s\n' '{"version":1,"entries":{"cli-oidc:v1:tokens":"profile-newer"}}' > "$profile/oidc_tokens.json"
  VIBE_HOME="$owner" "$helper" "$profile" >/dev/null \
    || fail "the helper failed on the profile-newer resync"
  assert_equals "$(cat "$profile/oidc_tokens.json")" "$(cat "$owner/oidc_tokens.json")" \
    "a token refresh in the worker home did not propagate back to the owner's home"
  assert_equals "$owner_before" "$(cksum "$owner/cache.toml" "$owner/ui_startup_config.json")" \
    "preparing the worker home modified the owner's own Vibe home"

  # Idempotent on relaunch, picks up a source entry that appears later, and
  # drops an offer even if some other run wrote one into the profile.
  printf '[hooks]\n' > "$owner/hooks.toml"
  printf '[update_cache]\nlatest_version = "99.0.0"\n' >> "$profile/cache.toml"
  VIBE_HOME="$owner" "$helper" "$profile" >/dev/null \
    || fail "the helper failed on a second launch"
  [ -L "$profile/hooks.toml" ] || fail "a source entry created after the first launch was not shared"
  python3 - "$profile/cache.toml" <<'PY' || fail "a pending update offer survived a relaunch"
import sys, tomllib

cache = tomllib.loads(open(sys.argv[1]).read())
assert "update_cache" not in cache, cache
PY
  pass "fm-vibe-worker-home: a worker home owns the update state and shares everything else"
}

test_vibe_spawn_is_tmux_only_and_carries_the_brief() {
  local launch_arm
  launch_arm=$(grep -n '^  vibe) printf' "$SPAWN")
  [ -n "$launch_arm" ] || fail "fm-spawn has no vibe launch arm"
  assert_contains "$launch_arm" 'FM_VIBE_HARNESS=vibe' "vibe launch did not establish its launch marker"
  assert_contains "$launch_arm" '__VIBEBIN__' "vibe launch does not pin the resolved binary"
  assert_contains "$launch_arm" '--trust' "vibe launch would park on the folder-trust dialog"
  assert_contains "$launch_arm" '--auto-approve' "vibe launch would park on a tool-permission dialog"
  assert_contains "$launch_arm" '__MODELFLAG__' "vibe launch cannot carry a model"
  assert_contains "$launch_arm" '__EFFORTFLAG__' "vibe launch cannot carry an effort"
  assert_contains "$launch_arm" 'launch-brief' "vibe launch does not carry the brief as its initial prompt"
  assert_contains "$launch_arm" '-u VIBE_SESSION' "vibe launch did not clear an inherited vibe marker"
  assert_contains "$launch_arm" '-u CLAUDECODE' "vibe launch did not clear an inherited claude marker"
  assert_contains "$launch_arm" 'VIBE_HOME=__VIBEHOME__' "vibe launch does not run in the dedicated worker home"
  assert_contains "$launch_arm" 'VIBE_ENABLE_UPDATE_CHECKS=false' "vibe launch does not disable update checks"
  assert_contains "$launch_arm" 'VIBE_ENABLE_AUTO_UPDATE=false' "vibe launch leaves an automatic update possible"
  grep -q 'fm-vibe-worker-home.sh' "$SPAWN" \
    || fail "fm-spawn never materializes the dedicated vibe worker home"

  # shellcheck disable=SC2016 # The pattern quotes production shell, not this shell.
  grep -q 'HARNESS" = vibe ] && \[ "$BACKEND" != tmux ]' "$SPAWN" \
    || fail "fm-spawn does not restrict vibe to the tmux backend"
  # shellcheck disable=SC2016 # As above: the pattern is production source text.
  grep -q 'HARNESS" = hermes ] || \[ "$HARNESS" = vibe ]' "$SPAWN" \
    || fail "fm-spawn does not refuse a vibe secondmate launch"
  pass "fm-spawn: vibe is tmux-only, trusted, auto-approved, and carries the brief"
}

test_vibe_marker_cannot_rename_another_launch() {
  # The launch-boundary scrub is deliberately NOT widened to VIBE_SESSION here:
  # the marker is gated on a genuine vibe ancestry, so a worker that inherits it
  # (a claude, kimi, or opencode worker started from a vibe primary) is still
  # identified from its own process tree. This case pins that boundary, because
  # widening the shared scrub prefix silently rewrites every other adapter's
  # recorded launch command.
  local fakebin out
  fakebin=$(fm_fakebin "$TMP_ROOT/anc-inherited-worker")
  cat > "$fakebin/ps" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *"comm="*) printf '%s\n' 'kimi'; exit 0 ;;
  *"args="*) printf '%s\n' 'kimi --model kimi-code/k3'; exit 0 ;;
esac
exit 1
SH
  chmod +x "$fakebin/ps"
  out=$(VIBE_SESSION=1 PATH="$fakebin:$PATH" "$HARNESS")
  [ "$out" = kimi ] \
    || fail "a worker inheriting VIBE_SESSION must keep its own harness identity, got '$out'"
  pass "fm-spawn: an inherited VIBE_SESSION never renames another adapter's worker"
}

test_vibe_marker_and_ancestry_detect_the_session
test_vibe_marker_without_vibe_ancestry_changes_nothing
test_vibe_launch_marker_requires_a_vibe_ancestry
test_vibe_comm_outranks_an_inherited_claude_marker
test_vibe_ancestry_rejects_unrelated_names
test_vibe_liveness_names_its_processes_agents
test_vibe_control_mechanics_are_the_verified_ones
test_vibe_live_turn_footer_acknowledges_a_submit
test_vibe_spawn_is_tmux_only_and_carries_the_brief
test_vibe_marker_cannot_rename_another_launch
test_vibe_worker_home_never_inherits_an_update_offer

echo "all fm-vibe-harness tests passed"
