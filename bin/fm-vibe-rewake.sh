#!/usr/bin/env bash
# Mistral Vibe (vibe) primary supervision rewake: deliver a queued Firstmate wake
# back into an idle Vibe session instead of blocking a turn in a foreground wait.
#
# Why this exists: Vibe publishes no channel that injects a user message into an
# open session. Its event hooks (notification, session_start, session_end) run in
# the background with their output ignored, its app-server peer channel serves
# only read/interrupt/pending-callback methods, and `--agent-socket` belongs to
# headless `-p` runs (docs/verification/vibe.md owns the measured evidence). The
# one delivery channel Vibe does have is its own terminal: a typed line plus
# Enter starts a turn, which is exactly how bin/fm-send.sh steers Vibe workers.
# This script therefore mirrors bin/fm-agy-rewake.sh on that channel: the
# turn-end hook arms a detached rewaker, the rewaker owns the wait, and an
# actionable wake arrives in the session as a typed line. The session never holds
# a turn open while it waits.
#
# The wake itself stays durable: state/.wake-queue is the record, and the typed
# line only asks for a handling turn. If delivery cannot be proved the rewaker
# appends a durable `check vibe-rewake-delivery` wake so the loss surfaces at the
# next drain or session start.
#
# CLASSIFICATION. A queued wake only exists because something classified this
# home's status and pane signals into it, and that classifier is
# bin/fm-watch.sh. Hook mode forbids the session from holding a turn open on it,
# so the rewaker owns that work as well: while it waits for something to
# deliver, it keeps one bin/fm-watch-arm.sh cycle running as its own tracked
# child, absorbs that child's output into a private file, and never lets the
# child hold a turn open or write to the session. A cycle that queues an
# actionable row ends on the row the loop then delivers; a cycle that closes
# without a wake is restarted at once; a cycle that fails is retried
# FM_VIBE_REWAKE_WATCH_MAX_FAILS times (default 3) with linear backoff before a
# durable `check vibe-rewake-watch` wake records the failure; the same run then
# tries to deliver that queued wake before standing down, and the next turn end
# retries. A restart that cannot stage its output goes through the same
# accounted failure path. Every actionable watcher close - a signal, stale,
# check, or heartbeat wake - enqueues its own durable row first, so the queue
# shape stays the single delivery record and no wake is delivered twice.
#
# When Vibe's scrubbed hook environment has no TMUX_PANE, arm resolves the
# delivery channel from the home directory: the one tmux pane whose current
# directory is this home and whose command is not a shell. An ambiguous home
# pane or a plain shell pane is refused, never chosen by guesswork, and only a
# home with no candidate pane queues the durable `check vibe-rewake-channel`.
#
# The classification cycle is NOT gated on supervision already being needed.
# The measured 28-hour silence after a machine reboot had an empty queue and no
# task in flight, so every path that asked "is supervision needed?" answered no,
# nobody classified the work that had just finished, and the home stayed dark.
# A live session therefore keeps one classification cycle running for as long as
# it lives, whatever is or is not pending.
#
# The cycle is bounded by this process's own lifetime, which is bounded by the
# session: the rewaker is stopped on delivery, on stand-down, and by the
# session_end hook. Delivery and every stand-down that still owns the session
# stop this home's watcher through fm-watch-arm.sh's home-scoped --stop, so no
# supervision cycle outlives the session that started it, while a stand-down
# because another lock owner took over only releases this rewaker's own child
# and leaves the successor's cycle alone.
#
# Usage:
#   fm-vibe-rewake.sh arm <session-id> [turn_completed|turn_failed|session_start]
#       Called by the installed Vibe hook at a turn end and when a session opens.
#       Records this session's delivery channel (its tmux pane, its Vibe session
#       id, its session-lock owner) and arms one detached rewaker. A lock whose
#       owner is dead is reclaimed here, through bin/fm-lock.sh, so a reboot can
#       never leave supervision off; every refusal that would leave this home
#       unsupervised queues one durable check wake naming the reason instead of
#       returning silently. Does nothing, silently, only away mode.
#   fm-vibe-rewake.sh stop <session-id>
#       Called by the installed session_end hook: stands the session's rewaker
#       down and clears its channel.
#   fm-vibe-rewake.sh run <session-id> <pane> <lock-pid>
#       Internal: the detached rewaker started by arm. It owns both halves of
#       hook-mode supervision while it lives: one tracked watcher cycle that
#       classifies events into state/.wake-queue, and delivery of the queued
#       wake into the session's pane.
#   fm-vibe-rewake.sh status
#       Print the recorded channel, the rewaker's liveness, the classification
#       cycle's liveness, and the pending wake count. Read-only.
#
# The rewaker stands down, stopping its own tracked children, as soon as the
# recorded lock owner changes or dies, away mode starts, the channel moves to
# another session or pane, or the pane disappears.
# It delivers at most one wake shape per arming: the exact oldest-queued row and
# row count it delivered are recorded in the channel, so a turn that ends without
# acknowledging a wake does not re-wake the session for the same rows.
# Delivery types the doorbell once into an idle pane and proves it by the turn
# the typed line starts (Vibe's busy footer); retries (FM_VIBE_REWAKE_SEND_RETRIES,
# default 3) back off linearly (FM_VIBE_REWAKE_SEND_BACKOFF, default 2s) and are
# bounded by FM_VIBE_REWAKE_SEND_TIMEOUT, default 15s. Poll cadence is
# FM_VIBE_REWAKE_POLL, default 2s; the classification cycle's restart bound is
# FM_VIBE_REWAKE_WATCH_MAX_FAILS, default 3, with
# FM_VIBE_REWAKE_WATCH_BACKOFF, default 2s, and the pane is re-tested every
# FM_VIBE_REWAKE_PANE_CHECK, default 15s.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CHANNEL="$STATE/.vibe-rewake-channel"
PIDFILE="$STATE/.vibe-rewake.pid"
LOG="$STATE/.vibe-rewake.log"
POLL=${FM_VIBE_REWAKE_POLL:-2}
case "$POLL" in '' | *[!0-9]* | 0) POLL=2 ;; esac
SEND_RETRIES=${FM_VIBE_REWAKE_SEND_RETRIES:-3}
case "$SEND_RETRIES" in '' | *[!0-9]* | 0) SEND_RETRIES=3 ;; esac
SEND_BACKOFF=${FM_VIBE_REWAKE_SEND_BACKOFF:-2}
case "$SEND_BACKOFF" in '' | *[!0-9]*) SEND_BACKOFF=2 ;; esac
SEND_TIMEOUT=${FM_VIBE_REWAKE_SEND_TIMEOUT:-15}
case "$SEND_TIMEOUT" in '' | *[!0-9]* | 0) SEND_TIMEOUT=15 ;; esac
WATCH_ARM="$SCRIPT_DIR/fm-watch-arm.sh"
WATCHFILE="$STATE/.vibe-rewake-watch.pid"
WATCH_MAX_FAILS=${FM_VIBE_REWAKE_WATCH_MAX_FAILS:-3}
case "$WATCH_MAX_FAILS" in '' | *[!0-9]* | 0) WATCH_MAX_FAILS=3 ;; esac
WATCH_BACKOFF=${FM_VIBE_REWAKE_WATCH_BACKOFF:-2}
case "$WATCH_BACKOFF" in '' | *[!0-9]*) WATCH_BACKOFF=2 ;; esac
PANE_CHECK_SECS=${FM_VIBE_REWAKE_PANE_CHECK:-15}
case "$PANE_CHECK_SECS" in '' | *[!0-9]* | 0) PANE_CHECK_SECS=15 ;; esac
PANE_CHECK_TICKS=$((PANE_CHECK_SECS / POLL))
[ "$PANE_CHECK_TICKS" -ge 1 ] || PANE_CHECK_TICKS=1

WAKE_TEXT='firstmate: a supervision wake is queued for this home. Run bin/fm-wake-drain.sh, handle every entry it prints, then run the exact WAKE_ACK_REQUIRED --ack-through command. The session and turn-end hooks own continuity, so do not run bin/fm-watch.sh or bin/fm-watch-arm.sh.'

# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-session-lock-lib.sh
. "$SCRIPT_DIR/fm-session-lock-lib.sh"
# shellcheck source=bin/fm-busy-lib.sh
. "$SCRIPT_DIR/fm-busy-lib.sh"
# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"

usage() {
  sed -n '2,/^set -u/p' "${BASH_SOURCE[0]}" | sed -e '/^set -u/d' -e 's/^# \{0,1\}//'
}

log() {
  printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$*" >>"$LOG" 2>/dev/null || true
}

# --- channel ------------------------------------------------------------------

valid_session() {
  case "${1:-}" in '' | *[!A-Za-z0-9-]*) return 1 ;; esac
  return 0
}

valid_pane() {
  case "${1:-}" in '%'*) : ;; *) return 1 ;; esac
  case "${1#%}" in '' | *[!0-9]*) return 1 ;; esac
  return 0
}

# The Vibe fork runs its hooks from a scrubbed environment, so TMUX_PANE is
# absent even when the session really is drawn in a tmux pane. The primary
# session's own working directory is this home, so an idle pane sitting on it is
# the delivery channel; ambiguity refuses rather than typing into another task's
# pane, and a pane that is not the home never matches. A pane sitting on the home
# but running a plain shell is not a session at all - the crew host opens one of
# those in its own tmux session, in this very directory - so only a pane whose
# current command is not a shell counts.
delivery_pane_by_home() {  # <dir>
  local dir=${1%/} panes pane_id cmd path match='' count=0
  command -v tmux >/dev/null 2>&1 || return 1
  panes=$(tmux list-panes -a -F $'#{pane_id}\t#{pane_current_command}\t#{pane_current_path}' 2>/dev/null) || return 1
  [ -n "$panes" ] || return 1
  while IFS=$'\t' read -r pane_id cmd path; do
    [ -n "$pane_id" ] || continue
    [ "$path" = "$dir" ] || continue
    [ "$(fm_agent_process_classify_name "$cmd")" != shell ] || continue
    match=$pane_id
    count=$((count + 1))
  done <<EOF
$panes
EOF
  [ "$count" -eq 1 ] || return 1
  printf '%s' "$match"
}

channel_get() {  # <key>
  [ -f "$CHANNEL" ] && [ ! -L "$CHANNEL" ] || return 1
  awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; found=1; exit } END { exit !found }' "$CHANNEL"
}

channel_write() {  # <session> <pane> <lock-pid> <delivered>
  local session=$1 pane=$2 lock_pid=$3 delivered=$4 tmp
  tmp=$(umask 077; mktemp "$STATE/.vibe-rewake-channel.XXXXXX") || return 1
  {
    printf 'session=%s\n' "$session"
    printf 'pane=%s\n' "$pane"
    printf 'lock_pid=%s\n' "$lock_pid"
    printf 'delivered=%s\n' "$delivered"
  } >"$tmp" || { rm -f "$tmp" 2>/dev/null; return 1; }
  chmod 0600 "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$CHANNEL" || { rm -f "$tmp" 2>/dev/null; return 1; }
}

channel_clear() {  # <session>
  [ -n "$(channel_get session 2>/dev/null)" ] || return 0
  [ -z "${1:-}" ] || [ "$(channel_get session 2>/dev/null)" = "$1" ] || return 0
  rm -f "$CHANNEL" 2>/dev/null || true
}

lock_pid_now() {
  cat "$STATE/.lock" 2>/dev/null || true
}

# --- pidfile ------------------------------------------------------------------

rewaker_pid_matches() {  # <pid> <session> <pane> <lock-pid>
  local pid=$1
  fm_pid_alive "$pid" || return 1
  ps -o args= -p "$pid" 2>/dev/null | grep -q 'fm-vibe-rewake\.sh run' || return 1
  ps -o args= -p "$pid" 2>/dev/null | grep -Fq " $2 $3 $4" || return 1
}

rewaker_running() {  # <session> <pane> <lock-pid>
  local pid _session _pane _lock
  [ -f "$PIDFILE" ] || return 1
  { read -r pid _session _pane _lock <"$PIDFILE"; } 2>/dev/null || return 1
  [ "$_session" = "$1" ] && [ "$_pane" = "$2" ] && [ "$_lock" = "$3" ] || return 1
  fm_pid_alive "$pid" || return 1
  ps -o args= -p "$pid" 2>/dev/null | grep -q 'fm-vibe-rewake\.sh run'
}

claim_pidfile() {
  local tmp
  tmp=$(umask 077; mktemp "$STATE/.vibe-rewake.pid.XXXXXX") || return 1
  printf '%s %s %s %s\n' "$$" "$RUN_SESSION" "$RUN_PANE" "$RUN_LOCK_PID" >"$tmp" || {
    rm -f "$tmp" 2>/dev/null
    return 1
  }
  mv -f "$tmp" "$PIDFILE" || { rm -f "$tmp" 2>/dev/null; return 1; }
}

still_ours_pidfile() {
  local pid _session _pane _lock
  { read -r pid _session _pane _lock <"$PIDFILE"; } 2>/dev/null || return 1
  [ "$pid" = "$$" ] || return 1
}

release_pidfile() {
  still_ours_pidfile || return 0
  rm -f "$PIDFILE" 2>/dev/null || true
  return 0
}

# --- delivery -----------------------------------------------------------------

pane_capture() {  # <pane>
  fm_backend_tmux_capture "$1" 40 2>/dev/null || true
}

pane_idle() {  # <pane>
  local capture
  capture=$(pane_capture "$1")
  [ -n "$capture" ] || return 1
  printf '%s\n' "$capture" | fm_busy_vibe_tail_busy && return 1
  printf '%s\n' "$capture" | fm_busy_vibe_tail_idle
}

pane_turn_started() {  # <pane>
  local capture
  capture=$(pane_capture "$1")
  [ -n "$capture" ] && printf '%s\n' "$capture" | fm_busy_vibe_tail_busy
}

# The wake shape a delivery answers: the oldest queued row's sequence and the
# queue's row count. A redelivery of the same shape is what a handling turn that
# ended without acknowledging would otherwise repeat forever.
queue_shape() {
  [ -s "$FM_WAKE_QUEUE" ] || return 1
  awk -F '\t' '
    NR == 1 { oldest = $2 }
    { rows++ }
    END {
      if (rows == 0) exit 1
      printf "%s:%s\n", oldest, rows
    }
  ' "$FM_WAKE_QUEUE" 2>/dev/null
}

delivery_due() {  # <pane> -> prints the pending shape when a delivery is due
  local pane=$1 shape delivered
  shape=$(queue_shape) || return 1
  delivered=$(channel_get delivered 2>/dev/null) || delivered=
  [ "$shape" = "$delivered" ] && return 1
  fm_backend_tmux_target_exists "$pane" || return 1
  pane_idle "$pane" || return 1
  printf '%s\n' "$shape"
}

deliver() {  # <pane> <text> <shape>
  local pane=$1 text=$2 shape=$3 attempt=0 rc=0 delay waited
  DELIVER_LAST_RC=0
  DELIVER_ATTEMPTS=0
  while [ "$attempt" -lt "$SEND_RETRIES" ]; do
    attempt=$((attempt + 1))
    DELIVER_ATTEMPTS=$attempt
    session_still_ours || { DELIVER_LAST_RC=1; return 1; }
    # Release the pidfile before typing so the handling turn's own turn-end hook
    # can start the next cycle immediately, as bin/fm-agy-rewake.sh does.
    release_pidfile
    if [ "$attempt" -eq 1 ]; then
      # Type once. Every later attempt presses Enter only, because a swallowed
      # Enter leaves our doorbell in the composer and retyping would duplicate it
      # (the tracked submit-retry contract bin/fm-send.sh documents).
      fm_backend_tmux_send_text_submit "$pane" "$text" 3 0.25 0.3 >/dev/null 2>&1 || true
    else
      fm_backend_send_key tmux "$pane" Enter >/dev/null 2>&1 || true
    fi
    waited=0
    while [ "$waited" -lt "$SEND_TIMEOUT" ]; do
      if pane_turn_started "$pane"; then
        # A close that landed while this delivery was being proved has already
        # cleared the channel; recording the shape now would resurrect it.
        session_still_ours || return 1
        channel_write "$RUN_SESSION" "$RUN_PANE" "$RUN_LOCK_PID" "$shape" || true
        return 0
      fi
      sleep 1
      waited=$((waited + 1))
    done
    DELIVER_LAST_RC=$rc
    log "run: delivery attempt $attempt/$SEND_RETRIES not proven pid=$$"
    if [ "$attempt" -lt "$SEND_RETRIES" ]; then
      session_still_ours || return 1
      delay=$((SEND_BACKOFF * attempt))
      [ "$delay" -gt 0 ] && sleep "$delay"
      claim_pidfile || return 1
      rc=0
    fi
  done
  return 1
}

record_delivery_failure() {  # <last-rc> <attempts>
  local last_rc=$1 attempts=$2 notice
  session_still_ours || return 0
  notice="vibe wake delivery failed after $attempts attempts (last exit $last_rc) to pane $RUN_PANE; the queued wake is intact, so the next turn end retries; see state/.vibe-rewake.log"
  log "run: delivery exhausted ($attempts attempts, last rc=$last_rc) pid=$$"
  fm_wake_append check vibe-rewake-delivery "$notice" >/dev/null 2>&1 || true
}

# --- classification -----------------------------------------------------------

# A cycle this shell started but has not reaped is still ours to stop; a reaped
# one is gone. fm_pid_alive answers "kill reached it", which stays true for a
# zombie child until this shell reaps it, so the child's own process state is the
# honest test here.
watch_pid_alive() {  # <pid>
  local st=''
  [ -n "${1:-}" ] || return 1
  st=$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' ')
  [ -n "$st" ] || return 1
  case "$st" in Z*) return 1 ;; esac
  return 0
}

record_watch_failure() {  # <last line>
  local last=${1:-} notice
  session_still_ours || return 0
  notice="vibe background supervision could not keep a watcher cycle alive ($WATCH_FAILS attempts, last output: ${last:-none}); no supervision event can be classified until the next turn end retries; see state/.vibe-rewake.log"
  log "run: watcher cycle failed $WATCH_FAILS times, standing down pid=$$"
  fm_wake_append check vibe-rewake-watch "$notice" >/dev/null 2>&1 || true
}

start_watch_cycle() {
  WATCH_OUT=$(umask 077; mktemp "$STATE/.vibe-rewake-watch.XXXXXX") || {
    WATCH_OUT=
    return 1
  }
  # The arm owns the watcher fork, its startup verification, and the home-scoped
  # stop this script uses; its output is absorbed here so no cycle can reach the
  # session or hold a turn open.
  "$WATCH_ARM" >>"$WATCH_OUT" 2>&1 &
  WATCH_PID=$!
  printf '%s %s\n' "$WATCH_PID" "$RUN_SESSION" >"$WATCHFILE" 2>/dev/null || true
  log "run: watcher cycle started arm=$WATCH_PID pid=$$"
  return 0
}

# Stop the tracked cycle. `own` also stops this home's watcher by its recorded
# identity, which is the only way to be certain nothing is left classifying
# events for a session that can no longer receive them; `leave` releases only
# this rewaker's own child, so a successor lock owner keeps its cycle.
stop_watch_cycle() {  # <own|leave>
  local mode=$1 pid=${WATCH_PID:-} i=0
  WATCH_PID=
  fm_rm_present "$WATCHFILE"
  if watch_pid_alive "$pid"; then
    kill -TERM "$pid" 2>/dev/null || true
    while [ "$i" -lt 50 ] && watch_pid_alive "$pid"; do
      sleep 0.1
      i=$((i + 1))
    done
    if watch_pid_alive "$pid"; then
      kill -KILL "$pid" 2>/dev/null || true
    fi
    log "run: watcher cycle arm=$pid stopped ($mode) pid=$$"
  fi
  if [ -n "${WATCH_OUT:-}" ]; then
    rm -f "$WATCH_OUT" 2>/dev/null || true
    WATCH_OUT=
  fi
  if [ "$mode" = own ] && [ -x "$WATCH_ARM" ]; then
    "$WATCH_ARM" --stop >>"$LOG" 2>&1 || true
  fi
  return 0
}

start_watch_cycle_accounted() {
  if start_watch_cycle; then
    return 0
  fi
  WATCH_FAILS=$((WATCH_FAILS + 1))
  log "run: watcher cycle could not start (failure $WATCH_FAILS/$WATCH_MAX_FAILS) pid=$$"
  if [ "$WATCH_FAILS" -ge "$WATCH_MAX_FAILS" ]; then
    record_watch_failure "watcher output could not be staged"
    return 1
  fi
  sleep "$((WATCH_BACKOFF * WATCH_FAILS))"
  session_still_ours || return 1
  return 0
}

# Keep exactly one watcher cycle alive and record what it did. A cycle that
# surfaced an actionable wake enqueued its own durable row before it printed the
# reason, so the caller's queue check delivers it; a cycle that closed cleanly is
# restarted at once; a failing one is retried a bounded number of times.
watch_cycle_maintain() {
  local out='' last='' pid rc=0
  if [ -z "$WATCH_PID" ]; then
    start_watch_cycle_accounted
    return $?
  fi
  watch_pid_alive "$WATCH_PID" && return 0
  pid=$WATCH_PID
  wait "$pid" 2>/dev/null
  rc=$?
  out=$(cat "${WATCH_OUT:-/dev/null}" 2>/dev/null || true)
  rm -f "${WATCH_OUT:-}" 2>/dev/null || true
  WATCH_OUT=
  WATCH_PID=
  last=$(printf '%s\n' "$out" | awk 'NF { line = $0 } END { print line }')
  if printf '%s\n' "$out" | grep -Eq '^(signal:|stale:|check:|heartbeat)'; then
    WATCH_FAILS=0
    log "run: watcher cycle surfaced a queued wake pid=$$"
    return 0
  fi
  if [ "$rc" -eq 0 ] \
    && printf '%s\n' "$out" | grep -Eq '^watcher: (started|attached)' \
    && ! printf '%s\n' "$out" | grep -Eq '^watcher: FAILED'; then
    WATCH_FAILS=0
    log "run: watcher cycle closed with nothing to surface, restarting pid=$$"
    start_watch_cycle_accounted
    return $?
  fi
  WATCH_FAILS=$((WATCH_FAILS + 1))
  log "run: watcher cycle closed without a wake (failure $WATCH_FAILS/$WATCH_MAX_FAILS): ${last:-no output}"
  if [ "$WATCH_FAILS" -ge "$WATCH_MAX_FAILS" ]; then
    record_watch_failure "$last"
    return 1
  fi
  sleep "$((WATCH_BACKOFF * WATCH_FAILS))"
  session_still_ours || return 1
  start_watch_cycle_accounted
}

# --- lifecycle ----------------------------------------------------------------

RUN_SESSION=
RUN_PANE=
RUN_LOCK_PID=
RUN_LOCK_IDENTITY=
DELIVER_LAST_RC=0
DELIVER_ATTEMPTS=0
WATCH_PID=
WATCH_OUT=
WATCH_FAILS=0
PANE_TICKS=0

session_still_ours() {
  [ "$(channel_get session 2>/dev/null)" = "$RUN_SESSION" ] || return 1
  [ "$(channel_get pane 2>/dev/null)" = "$RUN_PANE" ] || return 1
  [ "$(lock_pid_now)" = "$RUN_LOCK_PID" ] || return 1
  fm_session_pid_alive "$RUN_LOCK_PID" || return 1
  [ "$(fm_session_pid_identity "$RUN_LOCK_PID" 2>/dev/null)" = "$RUN_LOCK_IDENTITY" ] || return 1
  [ ! -e "$STATE/.afk" ] || return 1
  # Nothing here asks whether supervision is needed: a session that exists keeps
  # its classification cycle, so work that finishes while the queue is empty and
  # nothing is in flight still becomes a wake.
  return 0
}

run_cleanup() {
  stop_watch_cycle leave
  release_pidfile
}

cmd_run() {
  local shape
  RUN_SESSION=${1:-}
  RUN_PANE=${2:-}
  RUN_LOCK_PID=${3:-}
  valid_session "$RUN_SESSION" || exit 2
  valid_pane "$RUN_PANE" || exit 2
  fm_session_pid_valid "$RUN_LOCK_PID" || exit 2
  RUN_LOCK_IDENTITY=$(fm_session_pid_identity "$RUN_LOCK_PID" 2>/dev/null) || exit 2
  [ -n "$RUN_LOCK_IDENTITY" ] || exit 2
  [ -d "$STATE" ] && [ ! -L "$STATE" ] || exit 2
  trap run_cleanup EXIT
  trap 'exit 0' HUP INT TERM
  claim_pidfile || exit 1
  log "run: started pid=$$ session=$RUN_SESSION pane=$RUN_PANE lock_pid=$RUN_LOCK_PID"
  while session_still_ours; do
    if shape=$(delivery_due "$RUN_PANE"); then
      if deliver "$RUN_PANE" "$WAKE_TEXT" "$shape"; then
        log "run: delivered wake shape $shape pid=$$"
        [ "$(lock_pid_now)" = "$RUN_LOCK_PID" ] && stop_watch_cycle own
        exit 0
      fi
      record_delivery_failure "$DELIVER_LAST_RC" "$DELIVER_ATTEMPTS"
      [ "$(lock_pid_now)" = "$RUN_LOCK_PID" ] && stop_watch_cycle own
      exit 0
    fi
    if ! watch_cycle_maintain; then
      if session_still_ours && shape=$(delivery_due "$RUN_PANE"); then
        if deliver "$RUN_PANE" "$WAKE_TEXT" "$shape"; then
          log "run: delivered wake shape $shape pid=$$"
          [ "$(lock_pid_now)" = "$RUN_LOCK_PID" ] && stop_watch_cycle own
          exit 0
        fi
        record_delivery_failure "$DELIVER_LAST_RC" "$DELIVER_ATTEMPTS"
        [ "$(lock_pid_now)" = "$RUN_LOCK_PID" ] && stop_watch_cycle own
      fi
      exit 0
    fi
    # A pane that is gone can never receive the doorbell again, so this rewaker
    # stands its cycle down rather than classifying for a session it cannot
    # reach. Bounded cadence: a tmux call on every poll is pure overhead.
    PANE_TICKS=$((PANE_TICKS + 1))
    if [ "$PANE_TICKS" -ge "$PANE_CHECK_TICKS" ]; then
      PANE_TICKS=0
      if ! fm_backend_tmux_target_exists "$RUN_PANE"; then
        log "run: pane $RUN_PANE is gone, standing down pid=$$"
        [ "$(lock_pid_now)" = "$RUN_LOCK_PID" ] && stop_watch_cycle own
        exit 0
      fi
    fi
    sleep "$POLL"
  done
  log "run: standing down pid=$$"
  # A lock that still names this owner means no session can receive a wake any
  # more (it died, or away mode started), so nothing should keep classifying for
  # it. A lock naming a successor leaves that successor its own cycle.
  if [ "$(lock_pid_now)" = "$RUN_LOCK_PID" ]; then
    stop_watch_cycle own
  fi
  exit 0
}

cmd_stop() {
  local session=${1:-} pid _session current foreign
  if [ -f "$PIDFILE" ]; then
    { read -r pid _session _ _ <"$PIDFILE"; } 2>/dev/null || {
      pid=
      _session=
    }
    # A close only stops the delivery this session owns: another session may
    # hold this home's rewaker, and it must survive this one's exit.
    if [ -z "$session" ] || [ -z "${_session:-}" ] || [ "$_session" = "$session" ]; then
      if [ -n "${pid:-}" ] && fm_pid_alive "$pid" \
        && ps -o args= -p "$pid" 2>/dev/null | grep -q 'fm-vibe-rewake\.sh run'; then
        kill -TERM "$pid" 2>/dev/null || true
        log "stop: terminated rewaker pid=$pid session=${session:-unknown}"
      fi
      rm -f "$PIDFILE" 2>/dev/null || true
    fi
  fi
  current=$(channel_get session 2>/dev/null) || current=
  if [ -z "$session" ] || [ -z "$current" ] || [ "$current" = "$session" ]; then
    channel_clear "$session"
    # A close also ends the classification cycle this session started: nothing
    # may keep classifying events for a session that can no longer receive
    # them. Another session's live rewaker still owns its own cycle, so the
    # home-scoped stop runs only once no foreign delivery remains.
    foreign=
    if [ -f "$PIDFILE" ]; then
      { read -r pid _session _ <"$PIDFILE"; } 2>/dev/null || _session=
      if [ -n "${_session:-}" ] && [ -n "$session" ] && [ "$_session" != "$session" ] \
        && fm_pid_alive "${pid:-}" \
        && ps -o args= -p "$pid" 2>/dev/null | grep -q 'fm-vibe-rewake\.sh run'; then
        foreign=1
      fi
    fi
    if [ -z "$foreign" ]; then
      fm_rm_present "$WATCHFILE"
      if [ -x "$WATCH_ARM" ]; then
        "$WATCH_ARM" --stop >>"$LOG" 2>&1 || true
      fi
      log "stop: stood the classification cycle down session=${session:-unknown}"
    fi
  fi
  exit 0
}

# --- arm refusals -------------------------------------------------------------

# An arm refusal that leaves this home without supervision must never be silent:
# the measured 28-hour silence was produced by arm paths returning quietly, so
# nobody could ever observe that supervision was off. Queue one durable check
# wake naming the reason, at most once per reason, and log it. The queue is the
# authority for "already reported": a row for this key that is still unread
# means the loss is already recorded and awaiting handling.
arm_refusal() {  # <key> <reason>
  local key=$1 reason=$2
  log "arm: refused ($reason)"
  fm_wake_queued_keys check 2>/dev/null | grep -Fx "$key" >/dev/null 2>&1 && return 0
  fm_wake_append check "$key" \
    "check: vibe supervision is not running ($reason); inspect state/.vibe-rewake.log and bin/fm-vibe-rewake.sh status" \
    >/dev/null 2>&1 || true
}

# Make this session the recorded lock owner before anything is armed.
#
# The measured reboot failure: state/.lock kept naming a pid the boot had
# killed, and this path only asked whether the lock was ALREADY this session's,
# so every arm refused and supervision never restarted. A live session therefore
# reclaims a lock whose owner is dead or otherwise reclaimable, through
# bin/fm-lock.sh, which owns takeover semantics - it replaces such an owner under
# its claim lock and still refuses a different live session, so the ownership
# guard is unchanged. The takeover itself is recorded as one durable trace wake.
# A live foreign owner is not an outage for this home (it is supervising it), so
# that case stays a log line.
arm_own_session_lock() {  # <session>
  local session=$1 lock_pid
  fm_session_lock_owned_by_self "$STATE" && return 0
  lock_pid=$(lock_pid_now)
  if [ -n "$lock_pid" ] && ! fm_session_pid_valid "$lock_pid"; then
    arm_refusal vibe-rewake-lock-unreadable \
      "state/.lock records an owner that is not a usable pid ($(printf '%s' "$lock_pid" | fm_wake_clean_field))"
    return 1
  fi
  if fm_session_lock_pid_blocks_reclaim "$lock_pid"; then
    log "arm: another live session holds state/.lock pid=$lock_pid session=$session"
    return 1
  fi
  if [ ! -x "$SCRIPT_DIR/fm-lock.sh" ] || ! "$SCRIPT_DIR/fm-lock.sh" >/dev/null 2>&1; then
    arm_refusal vibe-rewake-lock-unclaimed \
      "state/.lock (pid ${lock_pid:-none}) could not be reclaimed by this session"
    return 1
  fi
  if ! fm_session_lock_owned_by_self "$STATE"; then
    arm_refusal vibe-rewake-lock-unclaimed \
      "state/.lock was reclaimed but does not name this session"
    return 1
  fi
  log "arm: reclaimed session lock from pid ${lock_pid:-none} session=$session"
  if ! fm_wake_queued_keys check 2>/dev/null | grep -Fx vibe-rewake-lock-reclaimed >/dev/null 2>&1; then
    fm_wake_append check vibe-rewake-lock-reclaimed \
      "check: this home's session lock named ${lock_pid:-no pid}, which no live session owned; session $session reclaimed it and restarted supervision without waiting for a turn to end" \
      >/dev/null 2>&1 || true
  fi
  return 0
}

cmd_arm() {
  local session=${1:-} kind=${2:-turn_completed} pane lock_pid delivered
  valid_session "$session" || {
    arm_refusal vibe-rewake-session "the Vibe hook reported no usable session id"
    exit 0
  }
  if [ ! -d "$STATE" ] || [ -L "$STATE" ]; then
    # There is no home to record into, so the log is the only evidence available.
    log "arm: refused (this home has no usable state directory at $STATE) session=$session"
    exit 0
  fi
  # Away mode is the one deliberate stand-down: the away daemon owns supervision,
  # so this is not a loss to report.
  [ ! -e "$STATE/.afk" ] || exit 0
  case "$kind" in
    turn_failed) log "arm: turn_failed session=$session" ;;
    session_start) log "arm: session_start session=$session" ;;
    *) kind=turn_completed ;;
  esac
  if [ "$kind" = turn_failed ] \
    && ! fm_wake_queued_keys check 2>/dev/null | grep -Fx vibe-turn-failed >/dev/null 2>&1; then
    fm_wake_append check vibe-turn-failed \
      "check: vibe session $session reported a failed turn; inspect the session before relying on supervision" \
      >/dev/null 2>&1 || true
  fi
  arm_own_session_lock "$session" || exit 0
  lock_pid=$(lock_pid_now)
  fm_session_pid_valid "$lock_pid" || {
    arm_refusal vibe-rewake-lock-unreadable "state/.lock records an owner that is not a usable pid"
    exit 0
  }
  pane=${TMUX_PANE:-}
  if ! valid_pane "$pane"; then
    pane=$(delivery_pane_by_home "$FM_HOME") || pane=
  fi
  if ! valid_pane "$pane"; then
    arm_refusal vibe-rewake-channel \
      "vibe session $session has no tmux pane in its hook environment, so a queued wake cannot be delivered into it; run this session in a tmux pane"
    exit 0
  fi
  delivered=
  if [ "$(channel_get session 2>/dev/null)" = "$session" ] \
    && [ "$(channel_get pane 2>/dev/null)" = "$pane" ]; then
    delivered=$(channel_get delivered 2>/dev/null) || delivered=
  fi
  channel_write "$session" "$pane" "$lock_pid" "$delivered" || {
    arm_refusal vibe-rewake-channel-write \
      "the delivery channel record state/.vibe-rewake-channel could not be written, so a wake cannot reach session $session"
    exit 0
  }
  ensure_rewaker "$session" "$pane" "$lock_pid" || {
    arm_refusal vibe-rewake-start \
      "the background supervision process did not start for session $session, so nothing classifies this home's events"
    exit 0
  }
  exit 0
}

ensure_rewaker() {  # <session> <pane> <lock-pid>
  local session=$1 pane=$2 lock_pid=$3 i
  rewaker_running "$session" "$pane" "$lock_pid" && return 0
  set -m 2>/dev/null || true
  nohup "$SCRIPT_DIR/fm-vibe-rewake.sh" run "$session" "$pane" "$lock_pid" >>"$LOG" 2>&1 </dev/null &
  set +m 2>/dev/null || true
  for i in 1 2 3 4 5 6 7 8 9 10; do
    rewaker_running "$session" "$pane" "$lock_pid" && return 0
    sleep 0.2
    : "$i"
  done
  log "arm: rewaker did not start session=$session"
  return 1
}

cmd_status() {
  local pid _session _pane _lock rows shape
  if [ -f "$CHANNEL" ]; then
    printf 'channel: session=%s pane=%s lock_pid=%s delivered=%s\n' \
      "$(channel_get session 2>/dev/null || printf none)" \
      "$(channel_get pane 2>/dev/null || printf none)" \
      "$(channel_get lock_pid 2>/dev/null || printf none)" \
      "$(channel_get delivered 2>/dev/null || printf none)"
  else
    printf 'channel: none\n'
  fi
  if [ -f "$PIDFILE" ] && { read -r pid _session _pane _lock <"$PIDFILE"; } 2>/dev/null \
    && fm_pid_alive "$pid" && ps -o args= -p "$pid" 2>/dev/null | grep -q 'fm-vibe-rewake\.sh run'; then
    printf 'rewaker: running pid=%s session=%s pane=%s\n' "$pid" "$_session" "$_pane"
  else
    printf 'rewaker: stopped\n'
  fi
  rows=0
  [ -s "$FM_WAKE_QUEUE" ] && rows=$(wc -l <"$FM_WAKE_QUEUE" 2>/dev/null || printf 0)
  shape=$(queue_shape 2>/dev/null || printf none)
  printf 'queue: pending=%s shape=%s\n' "${rows:-0}" "$shape"
  if [ -f "$WATCHFILE" ] && { read -r pid _session <"$WATCHFILE"; } 2>/dev/null \
    && watch_pid_alive "$pid"; then
    printf 'watch: running pid=%s session=%s\n' "$pid" "${_session:-unknown}"
  else
    printf 'watch: stopped\n'
  fi
}

COMMAND=${1:-}
case "$COMMAND" in
  arm | stop | run | status | -h | --help) ;;
  *)
    usage >&2
    exit 2
    ;;
esac

if [ "$COMMAND" = arm ] || [ "$COMMAND" = run ]; then
  # The tmux backend adapter owns every pane command this mechanism runs.
  if ! fm_backend_source tmux >/dev/null 2>&1; then
    printf 'fm-vibe-rewake: the tmux backend adapter is unavailable; delivery is impossible\n' >&2
    # A hook path must never fail loudly: Vibe would show the failure in the session.
    [ "$COMMAND" = arm ] && exit 0
    exit 1
  fi
fi

case "$COMMAND" in
  arm) shift; cmd_arm "$@" ;;
  stop) shift; cmd_stop "$@" ;;
  run) shift; cmd_run "$@" ;;
  status) cmd_status ;;
  -h | --help) usage ;;
esac
