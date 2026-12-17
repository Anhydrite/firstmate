#!/usr/bin/env bash
# Install or remove Firstmate's guarded Mistral Vibe (vibe) event hooks.
#
# This command is the sole owner of the text-level edit to $HOME/.vibe/hooks.toml.
# It validates the existing TOML but never serializes it: install adds or replaces
# one marker-delimited Firstmate region, and remove excises only that region, so
# every hook the captain declared outside it stays byte-identical. Missing,
# malformed, symlinked, partially marked, or otherwise surprising config is
# refused without a config write.
#
# It also installs the hook receiver it registers, $HOME/.vibe/fm-firstmate-hook.sh
# (mode 0700), whose tracked source is bin/fm-vibe-hook.sh. The receiver is silent
# on every path and always exits 0, because Vibe runs these hooks in the background
# and reports a failing one's stderr in the conversation. It acts only for a
# Firstmate session: it resolves a single-root Firstmate home from the payload's
# cwd, and bin/fm-vibe-rewake.sh then proves the calling process runs inside the
# session holding that home's lock before it records a channel or arms anything.
#
# The registered events are the two this mechanism needs (docs/verification/vibe.md
# owns the measured contract):
#   notification (match re:turn_completed|turn_failed)  arm the detached rewaker
#   session_end                                         stand the rewaker down
#
# `ensure` is the automatic path a Vibe session start runs (bin/fm-bootstrap.sh),
# so the mechanism survives a firstmate update instead of depending on a manual
# install: it refreshes a missing or stale region and a stale receiver, creates
# hooks.toml only when $HOME/.vibe already exists and holds no file, and never
# forces anything it cannot prove safe. `ensure --check` is the same decision
# without a write, for a read-only session start: it is silent when current and
# otherwise exits non-zero with the reason, which bootstrap prints as an
# actionable `MISSING: ... (install: ...)` line.
#
# Usage:
#   fm-vibe-hook.sh install
#   fm-vibe-hook.sh remove
#   fm-vibe-hook.sh ensure [--check]
set -u

CHECK=0
case "${1:-}" in
  install | remove) ACTION=$1 ;;
  ensure)
    ACTION=ensure
    case "${2:-}" in
      '') ;;
      --check) CHECK=1 ;;
      *)
        printf 'usage: %s ensure [--check]\n' "${0##*/}" >&2
        exit 2
        ;;
    esac
    ;;
  -h | --help)
    sed -n '2,46{s/^# \{0,1\}//;p;}' "$0"
    exit 0
    ;;
  *)
    printf 'usage: %s install|remove|ensure [--check]\n' "${0##*/}" >&2
    exit 2
    ;;
esac

if [ -z "${HOME:-}" ]; then
  printf 'fm-vibe-hook: refused: HOME is unset.\n' >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  printf 'fm-vibe-hook: refused: python3 with tomllib is required to validate hooks.toml.\n' >&2
  exit 1
fi
if [ "$ACTION" != remove ] && [ "$CHECK" -eq 0 ] && ! command -v jq >/dev/null 2>&1; then
  printf 'fm-vibe-hook: refused: jq is required by the installed Vibe hook receiver.\n' >&2
  exit 1
fi

HOOK_SOURCE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-vibe-hook.sh"

python3 - "$ACTION" "$HOME/.vibe" "$HOOK_SOURCE" "$CHECK" <<'PY'
import os
import re
import stat
import sys
import tempfile

try:
    import tomllib
except ImportError:
    print(
        "fm-vibe-hook: refused: python3 with tomllib is required to validate hooks.toml.",
        file=sys.stderr,
    )
    raise SystemExit(1)

ACTION = sys.argv[1]
CONFIG_DIR = sys.argv[2]
CHECK = sys.argv[4] == "1"
CONFIG = os.path.join(CONFIG_DIR, "hooks.toml")
HOOK = os.path.join(CONFIG_DIR, "fm-firstmate-hook.sh")
BEGIN = b"# BEGIN FIRSTMATE VIBE HOOKS"
BEGIN_OWNS_NEWLINE = BEGIN + b" (OWNS PRECEDING NEWLINE)"
END = b"# END FIRSTMATE VIBE HOOKS"
IDENTIFIER = b"FIRSTMATE VIBE HOOKS"
HOOK_NAME = b"fm-firstmate-hook.sh"
HOOK_HEADER = b"#!/usr/bin/env bash\n# Firstmate Vibe hook receiver."

HOOK_BYTES = b'''#!/usr/bin/env bash
# Firstmate Vibe hook receiver. Installed by bin/fm-vibe-hook.sh - do not edit.
#
# Vibe runs `notification`, `session_start`, and `session_end` hooks outside a turn,
# and reports a failing hook's stderr in the conversation, so every path here is
# silent and exits 0. It acts only for a single-root Firstmate home, identified
# from the payload's cwd, and bin/fm-vibe-rewake.sh then proves this process runs
# inside the session that holds that home's lock.
set +e
exec >/dev/null 2>&1
payload=$(cat) || exit 0
[ -n "$payload" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
event=$(printf '%s' "$payload" | jq -er '.hook_event_name | select(type == "string")') || exit 0
case "$event" in
  notification | session_start | session_end) : ;;
  *) exit 0 ;;
esac
session=$(printf '%s' "$payload" | jq -r '.session_id // ""') || exit 0
case "$session" in
  '' | *[!A-Za-z0-9-]*) exit 0 ;;
esac
start=$(printf '%s' "$payload" | jq -r '.cwd // ""') || exit 0
[ -n "$start" ] || start=$PWD
home=
dir=${start%/}
levels=0
while [ -n "$dir" ] && [ "$levels" -lt 8 ]; do
  if [ -d "$dir/state" ] && [ ! -L "$dir/state" ] && [ -x "$dir/bin/fm-vibe-rewake.sh" ]; then
    home=$dir
    break
  fi
  [ "$dir" = / ] && break
  dir=${dir%/*}
  [ -n "$dir" ] || dir=/
  levels=$((levels + 1))
done
[ -n "$home" ] || exit 0
case "$event" in
  session_end)
    FM_HOME=$home "$home/bin/fm-vibe-rewake.sh" stop "$session"
    ;;
  session_start)
    # Supervision starts when the session opens, not when a turn first ends: after
    # a machine reboot no turn ends until the captain speaks, so a turn-end-only
    # arm left the home unclassified for as long as the silence lasted.
    FM_HOME=$home "$home/bin/fm-vibe-rewake.sh" arm "$session" session_start
    ;;
  notification)
    kind=$(printf '%s' "$payload" | jq -r '.notification_type // ""') || exit 0
    case "$kind" in
      turn_completed | turn_failed) FM_HOME=$home "$home/bin/fm-vibe-rewake.sh" arm "$session" "$kind" ;;
    esac
    ;;
esac
exit 0
'''


def refuse(reason: str) -> None:
    print(f"fm-vibe-hook: refused: {reason}", file=sys.stderr)
    raise SystemExit(1)


def regular_not_symlink(path: str, label: str) -> os.stat_result:
    try:
        info = os.lstat(path)
    except FileNotFoundError:
        refuse(f"{label} is missing at {path}.")
    if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
        refuse(f"{label} is not a regular non-symlink file at {path}.")
    return info


def parse_toml(data: bytes, label: str):
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as error:
        refuse(f"{label} is not UTF-8: {error}.")
    try:
        parsed = tomllib.loads(text)
    except tomllib.TOMLDecodeError as error:
        refuse(f"{label} is malformed TOML: {error}.")
    hooks = parsed.get("hooks")
    if hooks is not None and not isinstance(hooks, list):
        refuse(f"{label} has an unexpected non-array 'hooks' value.")
    if isinstance(hooks, list):
        for index, entry in enumerate(hooks):
            if not isinstance(entry, dict):
                refuse(f"{label} hook entry {index} is not a table.")
            for key in ("name", "type", "command"):
                if key not in entry:
                    refuse(f"{label} hook entry {index} has no '{key}'.")
    return parsed


def locate_region(data: bytes):
    normal_count = data.count(BEGIN + b"\n")
    owned_count = data.count(BEGIN_OWNS_NEWLINE + b"\n")
    end_count = data.count(END)
    identifier_count = data.count(IDENTIFIER)
    if normal_count + owned_count == 0 and end_count == 0 and identifier_count == 0:
        return None
    if normal_count + owned_count != 1 or end_count != 1 or identifier_count != 2:
        refuse("hooks.toml has partial, duplicated, or altered Firstmate region markers.")
    marker = BEGIN_OWNS_NEWLINE if owned_count else BEGIN
    marker_at = data.find(marker)
    if marker_at != 0 and data[marker_at - 1 : marker_at] != b"\n":
        refuse("the Firstmate begin marker is not at a line boundary.")
    start = marker_at
    if owned_count:
        if marker_at == 0 or data[marker_at - 1 : marker_at] != b"\n":
            refuse("the Firstmate region claims a preceding newline that is absent.")
        start -= 1
    end_at = data.find(END, marker_at + len(marker))
    if end_at < 0:
        refuse("the Firstmate end marker is missing.")
    after = end_at + len(END)
    if after < len(data):
        if data[after : after + 1] != b"\n":
            refuse("the Firstmate end marker is not a complete line.")
        after += 1
    return start, after, marker


def block(marker: bytes) -> bytes:
    return b"\n".join(
        (
            marker,
            b"[[hooks]]",
            b'name = "firstmate-vibe-turn-end"',
            b'type = "notification"',
            b'match = "re:turn_completed|turn_failed"',
            b'command = \'bash "$HOME/.vibe/fm-firstmate-hook.sh"\'',
            b"timeout = 5.0",
            b'description = "Arm Firstmate wake delivery when a turn ends, and record a failed turn"',
            b"",
            b"[[hooks]]",
            b'name = "firstmate-vibe-session-start"',
            b'type = "session_start"',
            b'command = \'bash "$HOME/.vibe/fm-firstmate-hook.sh"\'',
            b"timeout = 5.0",
            b'description = "Start Firstmate supervision when a session opens, so a reboot needs no turn to end"',
            b"",
            b"[[hooks]]",
            b'name = "firstmate-vibe-session-end"',
            b'type = "session_end"',
            b'command = \'bash "$HOME/.vibe/fm-firstmate-hook.sh"\'',
            b"timeout = 5.0",
            b'description = "Stand Firstmate wake delivery down when this session closes"',
            END,
            b"",
        )
    )


def without_region(data: bytes, region) -> bytes:
    prefix = data[: region[0]]
    suffix = data[region[1] :]
    # Retain a newline so removal cannot join the captain's preceding line to content appended after installation.
    separator = b"\n" if region[2] == BEGIN_OWNS_NEWLINE and suffix else b""
    return prefix + separator + suffix


def atomic_write(path: str, data: bytes, mode: int) -> None:
    fd, temporary = tempfile.mkstemp(
        prefix=f".{os.path.basename(path)}.", dir=os.path.dirname(path)
    )
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "wb") as stream:
            fd = -1
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    except Exception:
        if fd >= 0:
            os.close(fd)
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass
        raise


def hook_bytes() -> bytes:
    return HOOK_BYTES


def validate_firstmate_files_for_remove() -> None:
    if os.path.lexists(HOOK):
        info = regular_not_symlink(HOOK, "Firstmate hook receiver")
        with open(HOOK, "rb") as stream:
            if stream.read() != hook_bytes():
                refuse(f"Firstmate hook receiver has unexpected content at {HOOK}.")
        if stat.S_IMODE(info.st_mode) & 0o077:
            refuse(f"Firstmate hook receiver has unexpectedly broad permissions at {HOOK}.")


def expected_region(region) -> bytes:
    separator = b"\n" if region[2] == BEGIN_OWNS_NEWLINE else b""
    return separator + block(region[2])


def planned_config(original: bytes, allow_create: bool):
    """(candidate, state, created) for one Firstmate region; refuses anything unsafe."""
    region = locate_region(original)
    outside = original if region is None else without_region(original, region)
    if HOOK_NAME in outside:
        refuse(
            "hooks.toml references fm-firstmate-hook.sh outside the Firstmate-owned region."
        )
    if region is None:
        if not original and not allow_create:
            refuse(f"the Vibe hooks config is missing at {CONFIG}.")
        created = not original
        marker = BEGIN if (created or original.endswith(b"\n")) else BEGIN_OWNS_NEWLINE
        separator = b"" if (created or original.endswith(b"\n")) else b"\n"
        return original + separator + block(marker), "missing", created
    expected = expected_region(region)
    current = original[region[0] : region[1]] == expected
    candidate = original[: region[0]] + expected + original[region[1] :]
    return candidate, "current" if current else "stale", False


def installed_receiver():
    """(bytes or None, mode) of the installed receiver."""
    if not os.path.lexists(HOOK):
        return None, 0
    info = regular_not_symlink(HOOK, "Firstmate hook receiver")
    with open(HOOK, "rb") as stream:
        return stream.read(), stat.S_IMODE(info.st_mode)


def planned_receiver():
    """(needs_write, replaced) for the installed receiver."""
    installed, mode = installed_receiver()
    if installed is None:
        return True, False
    if installed != hook_bytes() and not installed.startswith(HOOK_HEADER):
        refuse(f"Firstmate hook receiver path has unexpected content at {HOOK}.")
    return installed != hook_bytes() or mode != 0o700, installed != hook_bytes()


try:
    if not os.path.isdir(CONFIG_DIR) or os.path.islink(CONFIG_DIR):
        refuse(f"Vibe config directory is missing or unexpected at {CONFIG_DIR}.")

    if ACTION == "remove":
        config_info = regular_not_symlink(CONFIG, "Vibe hooks config")
        with open(CONFIG, "rb") as stream:
            original = stream.read()
        parse_toml(original, "hooks.toml")
        region = locate_region(original)
        candidate = original if region is None else without_region(original, region)
        if region is not None and HOOK_NAME in candidate.decode("utf-8", "replace").encode():
            refuse(
                "hooks.toml references fm-firstmate-hook.sh outside the Firstmate-owned region."
            )
        validate_firstmate_files_for_remove()
        parse_toml(candidate, "hooks.toml after Firstmate region removal")
        if candidate != original:
            atomic_write(CONFIG, candidate, stat.S_IMODE(config_info.st_mode))
        if os.path.lexists(HOOK):
            os.unlink(HOOK)
        raise SystemExit(0)

    allow_create = ACTION == "ensure"
    if os.path.lexists(CONFIG):
        config_info = regular_not_symlink(CONFIG, "Vibe hooks config")
        with open(CONFIG, "rb") as stream:
            original = stream.read()
    elif allow_create:
        config_info = None
        original = b""
    else:
        refuse(f"Vibe hooks config is missing at {CONFIG}.")

    parse_toml(original, "hooks.toml")
    candidate, state, created = planned_config(original, allow_create)
    receiver_needs_write, receiver_replaced = (
        (False, False) if CHECK else planned_receiver()
    )
    if CHECK:
        # bootstrap prints this reason on its own actionable MISSING line.
        if state != "current":
            if state == "missing":
                print(
                    f"fm-vibe-hook: the Firstmate Vibe hook region is missing from {CONFIG}.",
                    file=sys.stderr,
                )
            else:
                print(
                    f"fm-vibe-hook: the Firstmate Vibe hook region in {CONFIG} is stale.",
                    file=sys.stderr,
                )
            raise SystemExit(3)
        installed, mode = installed_receiver()
        if installed != hook_bytes() or mode != 0o700:
            print(
                f"fm-vibe-hook: the Firstmate Vibe hook receiver at {HOOK} is "
                + ("missing" if installed is None else "stale")
                + ".",
                file=sys.stderr,
            )
            raise SystemExit(3)
        raise SystemExit(0)

    parse_toml(candidate, "updated hooks.toml")
    actions = []
    if state != "current":
        if created:
            candidate = b"# Vibe hooks for this machine.\n" + candidate
            parse_toml(candidate, "new hooks.toml")
        mode = 0o600 if config_info is None else stat.S_IMODE(config_info.st_mode)
        atomic_write(CONFIG, candidate, mode)
        actions.append("created hooks.toml with the Firstmate region" if created
                       else ("installed the Firstmate region" if state == "missing"
                             else "refreshed the Firstmate region"))
    if receiver_needs_write:
        atomic_write(HOOK, hook_bytes(), 0o700)
        actions.append("refreshed the hook receiver" if receiver_replaced
                       else "installed the hook receiver")
    if actions:
        print(
            "the Vibe turn-end supervision hook in "
            + CONFIG_DIR
            + " "
            + "; ".join(actions)
            + "."
        )
except OSError as error:
    refuse(f"filesystem operation failed: {error}.")
PY
