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
# checkout under `projects/`. Each no-mistakes call resolves the task copy's home
# through the opt-in `config/nm-home-resolver` when `NM_HOME` is unset, so an
# isolated workspace's gate is answered in the home that owns it. It never merges,
# tears down, commits, or edits a project: it only answers a pipeline gate that
# is already waiting.
#
# Policy, deliberately conservative:
#   - only a `review` or `document` gate is answered; a gate at any other step,
#     such as `test`, is left for its owner;
#   - a gate carrying an `ask-user` finding is left parked for a human;
#   - it answers a crew-owned task's review or document gate when no ask-user
#     answer is owed: this home's armed responder is the unattended answerer, so
#     a worker that is gone or blocked cannot strand the run;
#   - a review or document gate holding an `error` or `critical` finding is
#     answered with `--action fix --findings <all shown ids>`, so a blocking
#     defect is repaired rather than accepted;
#   - any other review or document gate is answered with `--action approve`, and
#     its findings stay recorded in the task's own validation record for
#     follow-up;
#   - `--yes` is never passed, no gate is answered twice (a cycle only answers a
#     gate the pipeline itself reports as parked), and a step that is working is
#     never interrupted.
#
# Interval: `config/nm-responder-interval` (seconds, default 90). Log:
# `state/night-responder.log`. Lock: `state/.night-responder.pid`, so a second
# arm cannot double-answer one gate.
set -u
usage() { sed -n '2,/^set -u/p' "$0" | sed -e '/^set -u/d' -e 's/^# \{0,1\}//'; }
case "${1:-status}" in
  start|stop|status|once|run) ;;
  -h|--help|help) usage; exit 0 ;;
  *) echo "nm-responder: unknown action $1" >&2; usage >&2; exit 2 ;;
esac
: "${FM_HOME:?FM_HOME must be set explicitly}"
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=bin/fm-nm-run-lib.sh
. "$SCRIPT_DIR/fm-nm-run-lib.sh"
# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"
state_dir=${FM_STATE_OVERRIDE:-$FM_HOME/state}
config_dir=${FM_CONFIG_OVERRIDE:-$FM_HOME/config}
interval_file="$config_dir/nm-responder-interval"
interval=90
[ -r "$interval_file" ] && interval=$(tr -dc '0-9' < "$interval_file" 2>/dev/null || echo 90)
[ -n "${interval:-}" ] && [ "$interval" -ge 15 ] 2>/dev/null || interval=90
pidf="$state_dir/.night-responder.pid"
log="$state_dir/night-responder.log"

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

claim_pidfile() {
  local lock="$pidf.lock" tmp pid have_lock=0 _ mtime now
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if mkdir "$lock" 2>/dev/null; then
      have_lock=1
      break
    fi
    pid=$(cat "$lock/pid" 2>/dev/null) || pid=''
    if [ -n "$pid" ]; then
      pid_matches "$pid" && return 1
      rm -rf "$lock"
      continue
    fi
    sleep 0.1
  done
  if [ "$have_lock" -eq 0 ]; then
    pid=$(cat "$lock/pid" 2>/dev/null) || pid=''
    if [ -n "$pid" ]; then
      pid_matches "$pid" && return 1
      rm -rf "$lock"
    else
      mtime=$(stat -c %Y "$lock" 2>/dev/null || stat -f %m "$lock" 2>/dev/null) || return 1
      now=$(date +%s)
      [ $((now - mtime)) -ge 5 ] || return 1
      rm -rf "$lock"
    fi
    mkdir "$lock" 2>/dev/null || return 1
  fi
  printf '%s\n' "$$" > "$lock/pid" || { rm -rf "$lock"; return 1; }
  if pid=$(responder_pid) && [ "$pid" != "$$" ]; then
    rm -rf "$lock"
    return 1
  fi
  tmp=$(umask 077; mktemp "$state_dir/.night-responder.pid.XXXXXX") || { rm -rf "$lock"; return 1; }
  printf '%s\n' "$$" > "$tmp" || { rm -f "$tmp"; rm -rf "$lock"; return 1; }
  mv -f "$tmp" "$pidf" || { rm -f "$tmp"; rm -rf "$lock"; return 1; }
  rm -rf "$lock"
  return 0
}

release_pidfile() {
  [ "$(cat "$pidf" 2>/dev/null)" = "$$" ] || return 0
  rm -f "$pidf"
}

gate_step() {  # <toon-output>
  local step row
  step=$(fm_nm_strip_quotes "$(fm_nm_field "$1" gate)")
  if [ -n "$step" ]; then
    printf '%s' "$step"
    return
  fi
  step=$(printf '%s\n' "$1" \
    | sed -n '/^[[:space:]]*gate:[[:space:]]*$/,/^[^[:space:]][^:]*:/s/^[[:space:]]*step:[[:space:]]*\(.*\)/\1/p' \
    | head -1)
  step=$(fm_nm_strip_quotes "$step")
  if [ -n "$step" ]; then
    printf '%s' "$step"
    return
  fi
  row=$(printf '%s\n' "$1" | grep -E "$FM_NM_GATE_ROW_RE" | head -1)
  [ -n "$row" ] || return 0
  row=$(fm_nm_trim "$row")
  fm_nm_strip_quotes "$(fm_nm_trim "${row%%,*}")"
}

gate_findings() {  # <toon-output>
  local reported
  if ! printf '%s\n' "$1" | grep -qE '^[[:space:]]*findings\[[0-9]+\]\{'; then
    reported=$(fm_nm_strip_quotes "$(fm_nm_field "$1" findings)")
    case "$reported" in
      none|0|'0 awaiting'|'none awaiting') return 0 ;;
      *) return 1 ;;
    esac
  fi
  printf '%s\n' "$1" | awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function unquote(s) {
      s = trim(s)
      if (s ~ /^".*"$/) s = substr(s, 2, length(s) - 2)
      return trim(s)
    }
    function splitrow(s, arr,   i, ch, n, quoted, escaped, cur) {
      n = 1; cur = ""; quoted = 0; escaped = 0
      for (i = 1; i <= length(s); i++) {
        ch = substr(s, i, 1)
        if (escaped) { cur = cur ch; escaped = 0 }
        else if (quoted && ch == "\\") { cur = cur ch; escaped = 1 }
        else if (ch == "\"") { quoted = !quoted; cur = cur ch }
        else if (!quoted && ch == ",") { arr[n++] = cur; cur = "" }
        else cur = cur ch
      }
      arr[n] = cur
      return n
    }
    function colidx(cols, name,   n, parts, i) {
      n = split(cols, parts, ",")
      for (i = 1; i <= n; i++) if (unquote(parts[i]) == name) return i
      return 0
    }
    /^[ \t]*findings\[[0-9]+\]\{[^}]*\}:/ {
      if (inblock) exit
      header = $0
      match(header, /findings\[[0-9]+\]/)
      count = substr(header, RSTART + 9, RLENGTH - 10)
      if (count !~ /^[0-9]+$/) { bad = 1; exit }
      count += 0
      match(header, /\{[^}]*\}/)
      cols = substr(header, RSTART + 1, RLENGTH - 2)
      ididx = colidx(cols, "id")
      sevidx = colidx(cols, "severity")
      actidx = colidx(cols, "action")
      if (!ididx || !sevidx || !actidx) { bad = 1; exit }
      maxi = ididx
      if (sevidx > maxi) maxi = sevidx
      if (actidx > maxi) maxi = actidx
      ncols = split(cols, parts, ",")
      if (ncols < maxi) { bad = 1; exit }
      for (i = 1; i <= maxi; i++) {
        name = unquote(parts[i])
        if (name != "id" && name != "severity" && name != "file" && name != "line" && name != "action") { bad = 1; exit }
      }
      match(header, /[^ \t]/)
      hdrind = RSTART - 1
      inblock = 1; seen = 0
      if (count == 0) { done = 1; exit }
      next
    }
    inblock {
      if ($0 ~ /^[ \t]*$/) { inblock = 0; next }
      match($0, /[^ \t]/)
      if (RSTART - 1 <= hdrind) { inblock = 0; next }
      seen++
      n = splitrow($0, f)
      if (n < maxi) { bad = 1; exit }
      print unquote(f[ididx]) "\t" unquote(f[sevidx]) "\t" unquote(f[actidx])
      if (seen + 0 >= count + 0) { done = 1; exit }
    }
    END {
      if (bad) exit 2
      if (header != "" && !done && seen + 0 < count + 0) exit 3
    }
  '
}

respond_caps() {  # <tree>
  local help can_run=0 can_step=0
  help=$(nm_run "$1" 10 axi respond --help 2>&1) || true
  if printf '%s\n' "$help" | grep -qE '^[[:space:]]+--run([[:space:]]|$)'; then can_run=1; fi
  if printf '%s\n' "$help" | grep -qE '^[[:space:]]+--step([[:space:]]|$)'; then can_step=1; fi
  printf '%s %s\n' "$can_run" "$can_step"
}

SLEEP_PID=''
ACTIVE_CHILDREN=''

signal_tree() {  # <signal> <pid>
  local signal=$1 pid=$2 pgid
  pgid=$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d '[:space:]')
  if [ "$pgid" = "$pid" ]; then
    kill -s "$signal" -- "-$pid" 2>/dev/null && return 0
  fi
  kill -s "$signal" "$pid" 2>/dev/null
}

stop_children() {
  local pids=${ACTIVE_CHILDREN:-} pid alive i
  [ -n "$pids" ] || return 0
  for pid in $pids; do signal_tree TERM "$pid"; done
  for i in 1 2 3 4 5 6 7 8 9 10; do
    alive=0
    for pid in $pids; do
      kill -0 "$pid" 2>/dev/null && alive=1
    done
    [ "$alive" -eq 0 ] && break
    sleep 0.1
  done
  for pid in $pids; do
    kill -0 "$pid" 2>/dev/null && signal_tree KILL "$pid"
  done
  for pid in $pids; do wait "$pid" 2>/dev/null; done
  ACTIVE_CHILDREN=''
}

nm_run() {  # <tree> <timeout_secs> <args...>
  local tree=$1 timeout_secs=$2 home
  shift 2
  home=$(fm_nm_home_resolver_home "$tree")
  if [ -n "$home" ]; then
    ( cd "$tree" && NM_HOME="$home" fm_run_timed "$timeout_secs" no-mistakes "$@" )
  else
    ( cd "$tree" && fm_run_timed "$timeout_secs" no-mistakes "$@" )
  fi
}

nm_exec() {  # <tree> <timeout_secs> <grace_secs> <args...>
  local tree=$1 timeout_secs=$2 grace_secs=$3 home
  shift 3
  home=$(fm_nm_home_resolver_home "$tree")
  cd "$tree" || return 1
  if [ -n "$home" ]; then
    NM_HOME="$home" fm_exec_timed "$timeout_secs" "$grace_secs" no-mistakes "$@"
  else
    fm_exec_timed "$timeout_secs" "$grace_secs" no-mistakes "$@"
  fi
}

one_cycle() {
  local meta id tree st rows ids errs ask run_id step caps can_run can_step
  local pids='' pid
  local -a respond_args
  for meta in "$state_dir"/*.meta; do
    [ -r "$meta" ] || continue
    id=$(basename "$meta" .meta)
    tree=$(sed -n 's/^worktree=//p' "$meta" | tail -1)
    [ -n "$tree" ] && [ -d "$tree" ] || continue
    st=$(nm_run "$tree" 25 axi status 2>&1) || continue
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
    case "$step" in
      review|document) ;;
      *)
        printf '%s cycle: %s parked at step=%s, not review/document; not answering\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$id" "$step" >> "$log"
        continue ;;
    esac
    if ! rows=$(gate_findings "$st"); then
      printf '%s cycle: %s parked run=%s step=%s with an unreadable findings table; not answering\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$id" "$run_id" "$step" >> "$log"
      continue
    fi
    ask=$(printf '%s\n' "$rows" | awk -F '\t' '$3 == "ask-user" { print $1 }' | paste -sd, -)
    if [ -n "$ask" ]; then
      printf '%s cycle: %s parked run=%s step=%s ask-user=%s; leaving for a human\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$id" "$run_id" "$step" "$ask" >> "$log"
      continue
    fi
    ids=$(printf '%s\n' "$rows" | awk -F '\t' 'NF && $1 != "" { print $1 }' | paste -sd, -)
    errs=$(printf '%s\n' "$rows" | awk -F '\t' '$2 == "error" || $2 == "critical" { print $1 }' | paste -sd, -)
    caps=$(respond_caps "$tree")
    can_run=${caps%% *}
    can_step=${caps#* }
    if [ "$can_run" != 1 ] && [ "$can_step" != 1 ]; then
      printf '%s cycle: %s parked run=%s step=%s but respond cannot target a run or step; not answering\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$id" "$run_id" "$step" >> "$log"
      continue
    fi
    respond_args=()
    [ "$can_run" = 1 ] && respond_args+=(--run "$run_id")
    [ "$can_step" = 1 ] && respond_args+=(--step "$step")
    printf '%s cycle: %s parked run=%s step=%s ids=%s blocking=%s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$id" "$run_id" "$step" "${ids:-none}" "${errs:-none}" >> "$log"
    set -m 2>/dev/null || true
    if [ -n "$errs" ]; then
      ( nm_exec "$tree" 600 1 axi respond "${respond_args[@]}" --action fix --findings "$ids" ) >> "$log" 2>&1 &
    else
      ( nm_exec "$tree" 600 1 axi respond "${respond_args[@]}" --action approve ) >> "$log" 2>&1 &
    fi
    pids="$pids $!"
    ACTIVE_CHILDREN="$pids"
    set +m 2>/dev/null || true
  done
  for pid in $pids; do wait "$pid"; done
  ACTIVE_CHILDREN=''
}

case "${1:-status}" in
  start)
    if pid=$(responder_pid); then
      echo "nm-responder: already armed (pid $pid)"; exit 0
    fi
    mkdir -p "$state_dir"
    set -m 2>/dev/null || true
    FM_STATE_OVERRIDE="$state_dir" FM_CONFIG_OVERRIDE="$config_dir" \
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
      signal_tree TERM "$pid"
      for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
      done
      kill -0 "$pid" 2>/dev/null && signal_tree KILL "$pid"
      rm -f "$pidf"; echo "nm-responder: stopped"; else
      rm -f "$pidf"; echo "nm-responder: not armed"; fi;;
  status)
    if pid=$(responder_pid); then
      echo "nm-responder: armed (pid $pid, every ${interval}s)"
    else echo "nm-responder: not armed"; fi
    [ -r "$log" ] && tail -5 "$log";;
  once)
    if pid=$(responder_pid); then
      echo "nm-responder: already armed (pid $pid); not starting a second cycle" >&2
      exit 1
    fi
    one_cycle;;
  run)
    claim_pidfile || { echo "nm-responder: could not claim $pidf" >&2; exit 1; }
    run_cleanup() {
      [ -n "${SLEEP_PID:-}" ] && kill "$SLEEP_PID" 2>/dev/null
      stop_children
      release_pidfile
    }
    trap run_cleanup EXIT
    trap 'run_cleanup; exit 0' HUP INT TERM
    while :; do
      [ -d "$FM_HOME" ] && [ -d "$state_dir" ] || exit 0
      one_cycle
      sleep "$interval" &
      SLEEP_PID=$!
      wait "$SLEEP_PID" 2>/dev/null || true
      SLEEP_PID=''
    done;;
  -h|--help|help) usage;;
  *) echo "nm-responder: unknown action $1" >&2; usage >&2; exit 2;;
esac
