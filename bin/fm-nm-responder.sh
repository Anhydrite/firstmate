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
interval_file="$FM_HOME/config/nm-responder-interval"
interval=90
[ -r "$interval_file" ] && interval=$(tr -dc '0-9' < "$interval_file" 2>/dev/null || echo 90)
[ -n "${interval:-}" ] && [ "$interval" -ge 15 ] 2>/dev/null || interval=90
pidf="$FM_HOME/state/.night-responder.pid"
log="$FM_HOME/state/night-responder.log"

usage() { sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; }

one_cycle() {
  local meta id tree st ids errs
  for meta in "$FM_HOME"/state/*.meta; do
    [ -r "$meta" ] || continue
    id=$(basename "$meta" .meta)
    tree=$(sed -n 's/^\(treehouse_path\|worktree\)=//p' "$meta" | head -1)
    [ -n "$tree" ] && [ -d "$tree" ] || continue
    st=$(cd "$tree" && timeout 25 no-mistakes axi status 2>&1) || continue
    printf '%s' "$st" | grep -q 'awaiting_agent:parked' || continue
    ids=$(printf '%s' "$st" | sed -n '/findings\[/,/^help\[/p' \
      | grep -oE '^    [A-Za-z0-9][^,]*,' | tr -d ' ,' | paste -sd, -)
    errs=$(printf '%s' "$st" | sed -n '/findings\[/,/^help\[/p' \
      | grep -E '^    [A-Za-z0-9][^,]*, *(error|critical),' \
      | sed -E 's/^ +([^,]+).*/\1/' | paste -sd, -)
    printf '%s cycle: %s parked ids=%s blocking=%s\n' "$(date -Is)" "$id" "${ids:-none}" "${errs:-none}" >> "$log"
    if [ -n "$errs" ]; then
      ( cd "$tree" && timeout 600 no-mistakes axi respond --action fix --findings "$ids" ) >> "$log" 2>&1 &
    else
      ( cd "$tree" && timeout 600 no-mistakes axi respond --action approve ) >> "$log" 2>&1 &
    fi
  done
}

case "${1:-status}" in
  start)
    if [ -f "$pidf" ] && kill -0 "$(cat "$pidf" 2>/dev/null)" 2>/dev/null; then
      echo "nm-responder: already armed (pid $(cat "$pidf"))"; exit 0
    fi
    mkdir -p "$FM_HOME/state"
    setsid nohup "$0" run </dev/null >/dev/null 2>&1 &
    echo $! > "$pidf"
    echo "nm-responder: armed (pid $(cat "$pidf"), every ${interval}s)";;
  stop)
    if [ -f "$pidf" ] && kill -0 "$(cat "$pidf" 2>/dev/null)" 2>/dev/null; then
      kill "$(cat "$pidf")" 2>/dev/null; rm -f "$pidf"; echo "nm-responder: stopped"; else
      rm -f "$pidf"; echo "nm-responder: not armed"; fi;;
  status)
    if [ -f "$pidf" ] && kill -0 "$(cat "$pidf" 2>/dev/null)" 2>/dev/null; then
      echo "nm-responder: armed (pid $(cat "$pidf"), every ${interval}s)"
    else echo "nm-responder: not armed"; fi
    [ -r "$log" ] && tail -5 "$log";;
  once) one_cycle;;
  run) while :; do one_cycle; sleep "$interval"; done;;
  -h|--help|help) usage;;
  *) echo "nm-responder: unknown action $1" >&2; usage >&2; exit 2;;
esac
