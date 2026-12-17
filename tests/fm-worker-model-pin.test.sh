#!/usr/bin/env bash
# tests/fm-worker-model-pin.test.sh - the home worker model pin (config/worker-model)
# and the Vibe provider-credential preflight that keeps a worker off a sign-in
# screen.
#
# The assertions drive the real spawn against a fake pane, a fake Vibe home, and
# a real isolated git worktree, then read the launch command the pane actually
# received. They never read bin/fm-spawn.sh's source:
#   A. A home that pins a model launches its workers with exactly that model, and
#      the pin is recorded in the task's durable record.
#   B. A home that pins nothing launches with no model flag at all, so the
#      worker's own runtime default still applies.
#   C. An explicit --model already selected by the caller wins over the pin.
#   D. A model whose provider credential the launch cannot supply is refused
#      BEFORE any pane command exists, naming the model, provider, and variable,
#      instead of parking the worker on Vibe's sign-in screen.
#   E. The same credential is accepted when the Vibe home's own `.env` supplies
#      it, which is where a Vibe install keeps provider keys.
#   F. The Mistral backend's stored sign-in is accepted when present and refused
#      when absent, with the store named.
#   G. A malformed pin is a configuration error, not a silent fallback.
set -u

# shellcheck source=tests/fixtures.sh
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

# shellcheck source=/dev/null
. "$ROOT/bin/fm-worker-model-lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-worker-model-pin)

# The pin is resolved from the Vibe home a launch reads. `VIBE_HOME` in the
# developer's own shell would point at a live worker profile, so the suite pins
# it out of the way and every case supplies its own fake home through HOME.
unset VIBE_HOME

# make_case <name> <id>...
# Echoes "<case-dir>|<home>|<project>|<worktree>|<fakebin>|<launch-log>".
make_case() {
  local name=$1 case_dir home proj wt fakebin launchlog id
  shift
  case_dir="$TMP_ROOT/$name"
  home="$case_dir/home"
  proj="$case_dir/project"
  wt="$case_dir/wt"
  launchlog="$case_dir/launch.log"
  fakebin=$(fm_test_make_spawn_fakebin "$case_dir/fake" vibe)
  fm_test_spawn_home "$home" vibe
  fm_git_worktree "$proj" "$wt" "wt-$name"
  for id in "$@"; do
    fm_test_spawn_brief "$home" "$id"
  done
  printf '%s\n' "$case_dir|$home|$proj|$wt|$fakebin|$launchlog"
}

read_case() {
  IFS='|' read -r CASE_DIR HOME_DIR PROJ_DIR WT_DIR FAKEBIN_DIR LAUNCH_LOG <<EOF
$1
EOF
}

# fake_vibe_home <home> <config-body> [<env-line>...]
# Writes the fake Vibe home the launched worker would read: the same directory
# bin/fm-vibe-worker-home.sh mirrors.
fake_vibe_home() {
  local home=$1 config=$2 env_line vh="$1/user-home/.vibe"
  shift 2
  mkdir -p "$vh"
  printf '%s\n' "$config" >"$vh/config.toml"
  : >"$vh/.env"
  for env_line in "$@"; do
    printf '%s\n' "$env_line" >>"$vh/.env"
  done
  printf '%s\n' "$vh"
}

run_case_spawn() {  # <id> [fm-spawn args...]
  : >"$LAUNCH_LOG"
  FM_FAKE_LAUNCH_LOG="$LAUNCH_LOG" \
    fm_test_run_spawn "$HOME_DIR" "$WT_DIR" "$FAKEBIN_DIR" "$1" "$PROJ_DIR" "${@:2}"
}

# A Vibe model table that names a provider whose key is an environment variable.
OPENCODE_MODEL_CONFIG='[[models]]
name = "pinned-worker-model"
provider = "opencode-go"
alias = "pinned-worker-model"

[[models]]
name = "explicit-worker-model"
provider = "opencode-go"
alias = "explicit-worker-model"'

MISTRAL_MODEL_CONFIG='[[models]]
name = "pinned-mistral-model"
provider = "mistral"
alias = "pinned-mistral-model"'

test_pin_applies_at_launch() {
  local rec out rc launch meta
  rec=$(make_case pin pin1)
  read_case "$rec"
  printf 'pinned-worker-model\n' >"$HOME_DIR/config/worker-model"
  fake_vibe_home "$HOME_DIR" "$OPENCODE_MODEL_CONFIG" 'OPENCODE_API_KEY=oc_test' >/dev/null
  out=$(run_case_spawn pin1 --mode no-mistakes --yolo off) || rc=$?
  expect_code 0 "${rc:-0}" "a pinned vibe launch should succeed"$'\n'"$out"
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "--model 'pinned-worker-model'" \
    "the launch did not apply the pinned worker model"
  meta="$HOME_DIR/state/pin1.meta"
  assert_grep 'model=pinned-worker-model' "$meta" \
    "the task record did not record the pinned model"
  pass "fm-spawn: config/worker-model pins the model a worker launches on"
}

test_absent_pin_leaves_the_launch_unpinned() {
  local rec out rc launch meta
  rec=$(make_case nopin nopin1)
  read_case "$rec"
  fake_vibe_home "$HOME_DIR" "$OPENCODE_MODEL_CONFIG" 'OPENCODE_API_KEY=oc_test' >/dev/null
  out=$(run_case_spawn nopin1 --mode no-mistakes --yolo off) || rc=$?
  expect_code 0 "${rc:-0}" "an unpinned vibe launch should succeed"$'\n'"$out"
  launch=$(cat "$LAUNCH_LOG")
  assert_not_contains "$launch" "--model" \
    "a home with no pin must not invent a model flag"
  meta="$HOME_DIR/state/nopin1.meta"
  assert_grep 'model=default' "$meta" \
    "an unpinned launch should record no model"
  pass "fm-spawn: an absent worker model pin leaves the launch unpinned"
}

test_explicit_model_wins_over_the_pin() {
  local rec out rc launch
  rec=$(make_case explicit explicit1)
  read_case "$rec"
  printf 'pinned-worker-model\n' >"$HOME_DIR/config/worker-model"
  fake_vibe_home "$HOME_DIR" "$OPENCODE_MODEL_CONFIG" 'OPENCODE_API_KEY=oc_test' >/dev/null
  out=$(run_case_spawn explicit1 --mode no-mistakes --yolo off --model explicit-worker-model) || rc=$?
  expect_code 0 "${rc:-0}" "an explicit model should override the pin"$'\n'"$out"
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "--model 'explicit-worker-model'" \
    "the explicit --model did not reach the launch"
  assert_not_contains "$launch" "--model 'pinned-worker-model'" \
    "the pin overrode the caller's explicit model"
  pass "fm-spawn: an explicit --model wins over config/worker-model"
}

test_missing_provider_key_refuses_before_any_pane_command() {
  local rec out rc
  rec=$(make_case missingkey missingkey1)
  read_case "$rec"
  printf 'pinned-worker-model\n' >"$HOME_DIR/config/worker-model"
  fake_vibe_home "$HOME_DIR" "$OPENCODE_MODEL_CONFIG" >/dev/null
  rc=0
  out=$(unset OPENCODE_API_KEY; run_case_spawn missingkey1 --mode no-mistakes --yolo off) || rc=$?
  [ "$rc" -ne 0 ] || fail "a pinned model whose provider key is absent should refuse the launch"
  assert_contains "$out" "pinned-worker-model" "the refusal did not name the model"
  assert_contains "$out" "OPENCODE_API_KEY" "the refusal did not name the missing credential"
  assert_contains "$out" ".env" "the refusal did not name the .env it inspected"
  [ -s "$LAUNCH_LOG" ] && fail "a refused launch still typed a command into a pane" || true
  pass "fm-spawn: a model whose provider key is absent is refused before any pane command"
}

test_provider_key_in_the_vibe_home_env_is_accepted() {
  local rec out rc launch
  rec=$(make_case envkey envkey1)
  read_case "$rec"
  printf 'pinned-worker-model\n' >"$HOME_DIR/config/worker-model"
  fake_vibe_home "$HOME_DIR" "$OPENCODE_MODEL_CONFIG" 'OPENCODE_API_KEY=oc_test' >/dev/null
  out=$(unset OPENCODE_API_KEY; run_case_spawn envkey1 --mode no-mistakes --yolo off) || rc=$?
  expect_code 0 "${rc:-0}" "a key supplied by the Vibe home's .env should launch"$'\n'"$out"
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "--model 'pinned-worker-model'" \
    "the launch lost its pinned model"
  pass "fm-vibe-model-check: a provider key in \$VIBE_HOME/.env is accepted"
}

test_mistral_stored_sign_in_is_required_and_accepted() {
  local rec out rc launch vh
  rec=$(make_case mistral mistral1)
  read_case "$rec"
  printf 'pinned-mistral-model\n' >"$HOME_DIR/config/worker-model"
  vh=$(fake_vibe_home "$HOME_DIR" "$MISTRAL_MODEL_CONFIG")
  rc=0
  out=$(unset MISTRAL_API_KEY; run_case_spawn mistral1 --mode no-mistakes --yolo off) || rc=$?
  [ "$rc" -ne 0 ] || fail "a mistral model with no stored sign-in should refuse the launch"
  assert_contains "$out" "oidc_tokens.json" "the refusal did not name the stored sign-in it inspected"
  [ -s "$LAUNCH_LOG" ] && fail "a refused mistral launch still typed a pane command" || true

  printf '{"tokens":{}}\n' >"$vh/oidc_tokens.json"
  rc=0
  out=$(unset MISTRAL_API_KEY; run_case_spawn mistral1 --mode no-mistakes --yolo off) || rc=$?
  expect_code 0 "${rc:-0}" "a stored sign-in should let the mistral model launch"$'\n'"$out"
  launch=$(cat "$LAUNCH_LOG")
  assert_contains "$launch" "--model 'pinned-mistral-model'" \
    "the mistral launch lost its pinned model"
  pass "fm-vibe-model-check: the mistral provider needs its stored sign-in, and accepts it"
}

test_malformed_pin_is_a_configuration_error() {
  local rec out rc
  rec=$(make_case malformed malformed1)
  read_case "$rec"
  printf 'model-one\nmodel-two\n' >"$HOME_DIR/config/worker-model"
  fake_vibe_home "$HOME_DIR" "$OPENCODE_MODEL_CONFIG" 'OPENCODE_API_KEY=oc_test' >/dev/null
  rc=0
  out=$(run_case_spawn malformed1 --mode no-mistakes --yolo off) || rc=$?
  [ "$rc" -ne 0 ] || fail "a pin naming two models should refuse the launch"
  assert_contains "$out" "config/worker-model" "the refusal did not name the file to fix"
  [ -s "$LAUNCH_LOG" ] && fail "a malformed pin still launched a worker" || true
  pass "fm-spawn: a malformed config/worker-model refuses instead of falling back"
}

# The loader below owns the file's read rules, which every launch path shares.
test_pin_reader_ignores_comments_and_refuses_ambiguity() {
  local dir model
  dir="$TMP_ROOT/reader"
  mkdir -p "$dir"
  [ -z "$(fm_worker_model_pin "$dir")" ] \
    || fail "an absent pin file must read as no pin"
  printf '# the fleet model\n\n  \npinned-worker-model\n' >"$dir/worker-model"
  model=$(fm_worker_model_pin "$dir") || fail "a commented pin should read"
  [ "$model" = pinned-worker-model ] \
    || fail "the pin reader returned '$model' instead of the pinned alias"
  printf 'a b\n' >"$dir/worker-model"
  fm_worker_model_pin "$dir" >/dev/null 2>&1 \
    && fail "a pin with whitespace should be a configuration error"
  pass "fm-worker-model-lib: the pin file reads one alias and rejects anything else"
}

fm_test_run \
  test_pin_applies_at_launch \
  test_absent_pin_leaves_the_launch_unpinned \
  test_explicit_model_wins_over_the_pin \
  test_missing_provider_key_refuses_before_any_pane_command \
  test_provider_key_in_the_vibe_home_env_is_accepted \
  test_mistral_stored_sign_in_is_required_and_accepted \
  test_malformed_pin_is_a_configuration_error \
  test_pin_reader_ignores_comments_and_refuses_ambiguity
