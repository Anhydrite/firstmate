#!/usr/bin/env bash
# fm-wedge-recover-lib.sh - the ONE owner of the bounded wedge-recovery policy.
#
# A worker session can freeze without raising an error: a turn that renders its
# busy row forever (`Generating… (20m Esc/Ctrl+C to interrupt)`), so the pane
# keeps changing hash and the pane-staleness backbone never sees a still frame,
# and a startup dialog that waits for a key, so the pane reads idle and nothing
# in the watcher has any work to do. Both leave an unread steering instruction
# and no progress; today they only escalate.
#
# This file decides WHEN a bounded recovery may act, and records what happened.
# It types nothing: bin/fm-wedge-recover.sh owns the gesture, through the
# per-harness adapter tables in bin/fm-control-lib.sh, and never through a key
# improvised here or in the watcher.
#
# The policy, in one place:
#
#   - one recovery per episode. An episode is the identity of the freeze itself
#     (the condition, the unread instruction, and the pane's progress hash), so
#     a recovered pane that freezes again later is a NEW episode and may be
#     recovered again, while a recovery that changed nothing is never repeated.
#   - never on a pane that progresses. "Progress" is the pane's progress hash,
#     which drops the two surfaces that move on a completely stuck pane - the
#     braille spinner frame and the elapsed-time cell of the busy row - and
#     keeps everything else, including streamed output and the token counters.
#     It must also have stood still for FM_WEDGE_RECOVER_SECS.
#   - never during legitimate work. The caller owns that verdict because it
#     holds the pane and crew-state readers (fm-watch.sh passes
#     --work-evidence), and a declared external wait is refused here as well.
#   - never on an adapter that cannot do it. A harness with no verified
#     interrupt (or no verified safe dialog choice) is refused, never guessed.
#   - every refusal is written to the task's state, so a supervisor reads what
#     happened instead of inferring it from a quiet pane.
#
# Binaries: this library is sourced by bin/fm-wedge-recover.sh and by
# bin/fm-watch.sh; it owns no side effects beyond its own bookkeeping files.

# How long a pane must stand still before a freeze counts as one. Twenty
# minutes of `Generating…` is the reported incident, so the default sits below
# it and above any ordinary tool call; a home tunes it through the environment.
FM_WEDGE_RECOVER_SECS=${FM_WEDGE_RECOVER_SECS:-900}

# The two conditions this recovery knows.
FM_WEDGE_RECOVER_CONDITIONS='long-turn update-dialog'

# The dialogs this recovery may answer on the operator's behalf. Only a dialog
# this list names is ever acted on: every other blocking dialog stays a
# supervisor read, exactly as before.
FM_WEDGE_RECOVER_DIALOG='Vibe update prompt'

fm_wedge_recover_secs() {
  local secs=$FM_WEDGE_RECOVER_SECS
  case "$secs" in
    ''|*[!0-9]*) secs=900 ;;
  esac
  printf '%s' "$secs"
}

# fm_wedge_recover_condition: 0 when <condition> is one this recovery owns.
fm_wedge_recover_condition() {  # <condition>
  case " ${FM_WEDGE_RECOVER_CONDITIONS} " in
    *" ${1-} "*) return 0 ;;
  esac
  return 1
}

# fm_wedge_recover_dialog_condition: 0 when <dialog-name> is a dialog this
# recovery may answer itself.
fm_wedge_recover_dialog_condition() {  # <dialog-name>
  [ -n "${1-}" ] && [ "${1-}" = "$FM_WEDGE_RECOVER_DIALOG" ]
}

# fm_wedge_recover_key: one window identity, sanitized the same way the
# watcher's own per-window markers are, so both sides agree on one file name.
fm_wedge_recover_key() {  # <window>
  local key=${1-}
  key=${key//:/_}
  key=${key//\//_}
  key=${key//./_}
  key=${key// /_}
  printf '%s' "$key"
}

fm_wedge_recover_hash() {
  if command -v md5 >/dev/null 2>&1; then md5 -q; else md5sum | cut -d' ' -f1; fi
}

# fm_wedge_recover_progress_hash: the pane's progress identity, read from stdin.
#
# A stuck Vibe turn still repaints two things on every frame: the braille
# spinner and the elapsed cell of its own busy row
# (`⣠ Generating… (20m 13s Esc/Ctrl+C to interrupt)`). Both are dropped, and
# nothing else is: streamed output, tool rows, and the token/context counters
# all stay in, because they stop moving exactly when the turn does. So a live
# turn that keeps streaming keeps changing this value, while a frozen one
# settles - which is what lets the recovery tell "long turn" from "dead turn".
fm_wedge_recover_progress_hash() {
  LC_ALL=C awk '
    {
      line = $0; out = ""; n = length(line); i = 1
      while (i <= n) {
        c = substr(line, i, 1)
        if (c == "\342" && i + 2 <= n) {
          c2 = substr(line, i + 1, 1); c3 = substr(line, i + 2, 1)
          if (c2 >= "\240" && c2 <= "\243" && c3 >= "\200" && c3 <= "\277") {
            i += 3; continue
          }
        }
        out = out c; i++
      }
      print out
    }
  ' | sed -E 's/[0-9]+(\.[0-9]+)?(ns|us|ms|s|m|h)([0-9]+(ns|us|ms|s|m|h))*//g' \
    | fm_wedge_recover_hash
}

# fm_wedge_recover_track: record this poll's progress hash for <key> and print
# how many seconds the pane's progress identity has stood still (0 on the first
# sight of a new identity, which is what keeps a freshly drawn pane from ever
# qualifying).
fm_wedge_recover_track() {  # <state> <key> <progress-hash>
  local state=$1 key=$2 hash=$3 file since_file prev since now
  file="$state/.recover-progress-$key"
  since_file="$state/.recover-progress-since-$key"
  prev=$(cat "$file" 2>/dev/null || true)
  now=$(date +%s)
  since=$(cat "$since_file" 2>/dev/null || true)
  case "$since" in ''|*[!0-9]*) since='' ;; esac
  if [ "$prev" = "$hash" ] && [ -n "$since" ]; then
    printf '%s' "$(( now - since ))"
    return 0
  fi
  { printf '%s' "$hash" > "$file"; } 2>/dev/null || true
  { printf '%s' "$now" > "$since_file"; } 2>/dev/null || true
  printf '0'
}

fm_wedge_recover_progress_since() {  # <state> <key>
  printf '%s' "$1/.recover-progress-since-$2"
}

# fm_wedge_recover_episode_id: the identity of one freeze. A new hash, a new
# instruction, or a different condition is a new episode.
fm_wedge_recover_episode_id() {  # <condition> <identity> <progress-hash>
  printf '%s:%s:%s' "${1-}" "${2--}" "${3--}"
}

# fm_wedge_recover_episode_done: 0 when <episode-id> was already recovered.
fm_wedge_recover_episode_done() {  # <state> <key> <episode-id>
  local marker="$1/.recover-episode-$2" recorded
  [ -f "$marker" ] || return 1
  IFS=$'\t' read -r recorded _ _ < "$marker" || true
  [ -n "$recorded" ] && [ "$recorded" = "$3" ]
}

# fm_wedge_recover_claim: write the episode marker BEFORE the gesture, so a
# crash inside the gesture can never license a second attempt on the same
# episode. <result> is rewritten by fm_wedge_recover_record afterwards.
fm_wedge_recover_claim() {  # <state> <key> <episode-id>
  local marker="$1/.recover-episode-$2"
  printf '%s\t%s\t%s\n' "$3" "$(date +%s)" pending > "$marker" 2>/dev/null
}

# fm_wedge_recover_record: append one durable trace line to the task's state,
# and refresh the episode marker with the outcome. The record is line-oriented
# and self-describing so the supervisor reads event, reason, time and result
# without parsing prose: <epoch> result=<r> condition=<c> reason=<slug> detail=...
fm_wedge_recover_record() {  # <state> <task> <result> <condition> <reason> <detail> [key] [episode-id]
  local state=$1 task=$2 result=$3 condition=$4 reason=$5 detail=$6 key=${7-} episode=${8-} now file
  now=$(date +%s)
  [ -n "$task" ] || return 1
  file="$state/$task.recovery"
  printf '%s result=%s condition=%s reason=%s detail=%s\n' \
    "$now" "$result" "$condition" "$reason" "${detail//[$'\t\n']/ }" >> "$file" 2>/dev/null || return 1
  if [ -n "$key" ] && [ -n "$episode" ]; then
    printf '%s\t%s\t%s\n' "$episode" "$now" "$result" > "$state/.recover-episode-$key" 2>/dev/null || true
  fi
}

# fm_wedge_recover_decide: the ONE eligibility verdict.
#
# Prints `go` and returns 0, or prints `refuse <slug>: <detail>` and returns 1.
# Ordered cheapest and most absolute first, so the reason a supervisor reads is
# the strongest one that applied.
fm_wedge_recover_decide() {  # <harness> <condition> <pane-idle-secs> <work-evidence> <episode-id> <episode-done>
  local harness=$1 condition=$2 idle=$3 work=$4 episode=$5 done=$6 secs key
  fm_wedge_recover_condition "$condition" \
    || { printf 'refuse unknown-condition: %s is not a recovery condition' "$condition"; return 1; }
  case "$condition" in
    long-turn)
      key=$(fm_control_interrupt_key "$harness") \
        || { printf 'refuse no-adapter: %s has no verified interrupt key, so a frozen turn cannot be released' "${harness:-unknown}"; return 1; }
      [ -n "$key" ] \
        || { printf 'refuse no-adapter: %s has no verified interrupt key, so a frozen turn cannot be released' "${harness:-unknown}"; return 1; }
      ;;
    update-dialog)
      key=$(fm_control_dialog_safe_choice_key "$harness") \
        || { printf 'refuse no-adapter: %s has no verified safe dialog choice, so this dialog is left to the supervisor' "${harness:-unknown}"; return 1; }
      [ -n "$key" ] \
        || { printf 'refuse no-adapter: %s has no verified safe dialog choice, so this dialog is left to the supervisor' "${harness:-unknown}"; return 1; }
      ;;
  esac
  if [ "$work" -eq 1 ]; then
    printf 'refuse work-in-progress: the worker shows legitimate work evidence, so a quiet pane is not a freeze'
    return 1
  fi
  case "$idle" in ''|*[!0-9]*) idle=0 ;; esac
  secs=$(fm_wedge_recover_secs)
  if [ "$idle" -lt "$secs" ]; then
    printf 'refuse pane-progressing: the pane moved %ss ago, short of the %ss bound' "$idle" "$secs"
    return 1
  fi
  if [ "$done" -eq 1 ]; then
    printf 'refuse episode-recovered: this freeze was already recovered once (%s)' "$episode"
    return 1
  fi
  printf 'go'
  return 0
}
