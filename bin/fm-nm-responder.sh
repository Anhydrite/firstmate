#!/usr/bin/env bash
# Keep every live validation moving by answering its parked gates.
#
# A no-mistakes `review` or `document` step parks as soon as it has a finding and
# waits for a human answer. With `auto_fix.review` at 0 nothing answers, so a task
# can sit parked for hours while its supervisor believes it is working. This
# responder closes that hole: on every cycle it visits each validation tree this
# home owns, and answers a parked gate - blocking findings are fixed, the rest are
# accepted so the run advances instead of starting another correction round.
#
# Usage:
#   fm-nm-responder.sh start     arm the responder (idempotent, one per home)
#   fm-nm-responder.sh stop      disarm it
#   fm-nm-responder.sh status    report whether it is armed and its last cycles
#   fm-nm-responder.sh once      run one cycle in the foreground (diagnosis)
#   fm-nm-responder.sh -h | --help
#
# Home scoping: everything lives under $FM_HOME, which must be explicit. The
# responder reads `state/<id>.meta` for each live task's `worktree=` and
# only visits those trees, so it never touches another home's work or a project
# checkout under `projects/`. It never merges, tears down, commits, or edits a
# project: it only answers a pipeline gate that is already waiting.
#
# Policy, deliberately conservative:
#   - a review or document gate holding an `error` or `critical` finding is
#     answered with `--action fix --findings <all shown ids>`, so a blocking
#     defect is repaired rather than accepted;
#   - any other gate is answered with `--action approve`, and its findings stay
#     recorded in the task's own validation record for follow-up;
#   - `--yes` is never passed, no gate is answered twice (a cycle only answers a
#     gate the pipeline itself reports as parked), and a step that is working is
#     never interrupted.
#
# Interval: `config/nm-responder-interval` (seconds, default 90). Log:
# `state/night-responder.log`. Lock: `state/.night-responder.pid`, so a second
# arm cannot double-answer one gate.
set -u
: "${FM_HOME:?FM_HOME must be set explicitly}"
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=bin/fm-nm-run-lib.sh
. "$SCRIPT_DIR/fm-nm-run-lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
interval_file="$FM_HOME/config/nm-responder-interval"
interval=90
[ -r "$interval_file" ] && interval=$(tr -dc '0-9' < "$interval_file" 2>/dev/null || echo 90)
[ -n "${interval:-}" ] && [ "$interval" -ge 15 ] 2>/dev/null || interval=90
pidf="$FM_HOME/state/.night-responder.pid"
log="$FM_HOME/state/night-responder.log"

usage() { sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; }

pid_matches() {  # <pid>
  local pid=${1:-}
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$pid" 2>/dev/null || return 1
  ps -o args= -p "$pid" 2>/dev/null | grep -q 'fm-nm-responder\.sh run'
}

responder_pid() {
  local pid
  [ -f "$pidf" ] || return 1
  read -r pid < "$pidf" 2>/dev/null || return 1
  pid_matches "$pid" || return 1
  printf '%s\n' "$pid"
}

other_responder_running() {
  local pid
  pid=$(responder_pid) || return 1
  [ "$pid" != "$$" ]
}

claim_pidfile() {
  local tmp
  other_responder_running && return 1
  tmp=$(umask 077; mktemp "$FM_HOME/state/.night-responder.pid.XXXXXX") || return 1
  printf '%s\n' "$$" > "$tmp" || { rm -f "$tmp"; return 1; }
  if ( set -C; cat "$tmp" > "$pidf" ) 2>/dev/null; then
    rm -f "$tmp"; return 0
  fi
  rm -f "$tmp"
  other_responder_running && return 1
  rm -f "$pidf"
  tmp=$(umask 077; mktemp "$FM_HOME/state/.night-responder.pid.XXXXXX") || return 1
  printf '%s\n' "$$" > "$tmp" || { rm -f "$tmp"; return 1; }
  if ( set -C; cat "$tmp" > "$pidf" ) 2>/dev/null; then
    rm -f "$tmp"; return 0
  fi
  rm -f "$tmp"; return 1
}

release_pidfile() {
  [ "$(cat "$pidf" 2>/dev/null)" = "$$" ] || return 0
  rm -f "$pidf"
}

gate_step() {  # <toon-output>
  local step
  step=$(printf '%s\n' "$1" \
    | sed -n '/^[[:space:]]*gate:[[:space:]]*$/,/^[^[:space:]][^:]*:/s/^[[:space:]]*step:[[:space:]]*\(.*\)/\1/p' \
    | head -1)
  fm_nm_strip_quotes "$step"
}

one_cycle() {
  local meta id tree st ids errs run_id step pids='' pid
  for meta in "$FM_HOME"/state/*.meta; do
    [ -r "$meta" ] || continue
    id=$(basename "$meta" .meta)
    tree=$(sed -n 's/^\(treehouse_path\|worktree\)=//p' "$meta" | head -1)
    [ -n "$tree" ] && [ -d "$tree" ] || continue
    st=$(cd "$tree" && fm_run_timed 25 no-mistakes axi status 2>&1) || continue
    fm_nm_run_is_parked "$st" || continue
    run_id=$(fm_nm_strip_quotes "$(fm_nm_field "$st" id)")
    case "$run_id" in
      ''|*[!A-Za-z0-9_-]*)
        printf '%s cycle: %s parked but run id is unavailable; not answering\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$id" >> "$log"
        continue ;; esac
    step=$(gate_step "$st")
    if [ -z "$step" ]; then
      printf '%s cycle: %s parked but gate step is unavailable; not answering\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$id" >> "$log"
      continue
    fi
    ids=$(printf '%s\n' "$st" | sed -n '/findings\[/,/^help\[/p' \
      | grep -oE '^    [A-Za-z0-9][^,]*,' | tr -d ' ,' | paste -sd, -)
    errs=$(printf '%s\n' "$st" | sed -n '/findings\[/,/^help\[/p' \
      | grep -E '^    [A-Za-z0-9][^,]*, *(error|critical),' \
      | sed -E 's/^ +([^,]+).*/\1/' | paste -sd, -)
    printf '%s cycle: %s parked run=%s step=%s ids=%s blocking=%s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$id" "$run_id" "$step" "${ids:-none}" "${errs:-none}" >> "$log"
    if [ -n "$errs" ]; then
      ( cd "$tree" && fm_run_timed 600 no-mistakes axi respond --run "$run_id" --step "$step" --action fix --findings "$ids" ) >> "$log" 2>&1 &
    else
      ( cd "$tree" && fm_run_timed 600 no-mistakes axi respond --run "$run_id" --step "$step" --action approve ) >> "$log" 2>&1 &
    fi
    pids="$pids $!"
  done
  for pid in $pids; do wait "$pid"; done
}

case "${1:-status}" in
  start)
    if pid=$(responder_pid); then
      echo "nm-responder: already armed (pid $pid)"; exit 0
    fi
    mkdir -p "$FM_HOME/state"
    set -m 2>/dev/null || true
    nohup "$SCRIPT_DIR/fm-nm-responder.sh" run "$FM_HOME/" </dev/null >> "$log" 2>&1 &
    child=$!
    set +m 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      if pid=$(responder_pid); then
        if [ "$pid" = "$child" ]; then
          echo "nm-responder: armed (pid $pid, every ${interval}s)"
        else
          echo "nm-responder: already armed (pid $pid)"
        fi
        exit 0
      fi
      sleep 0.2
    done
    kill "$child" 2>/dev/null
    echo "nm-responder: failed to arm" >&2; exit 1;;
  stop)
    if pid=$(responder_pid); then
      kill "$pid" 2>/dev/null
      rm -f "$pidf"; echo "nm-responder: stopped"; else
      rm -f "$pidf"; echo "nm-responder: not armed"; fi;;
  status)
    if pid=$(responder_pid); then
      echo "nm-responder: armed (pid $pid, every ${interval}s)"
    else echo "nm-responder: not armed"; fi
    [ -r "$log" ] && tail -5 "$log";;
  once) one_cycle;;
  run)
    claim_pidfile || { echo "nm-responder: could not claim $pidf" >&2; exit 1; }
    trap 'release_pidfile' EXIT
    trap 'release_pidfile; exit 0' HUP INT TERM
    while :; do one_cycle; sleep "$interval"; done;;
  -h|--help|help) usage;;
  *) echo "nm-responder: unknown action $1" >&2; usage >&2; exit 2;;
esac
