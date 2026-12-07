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
# Usage:
#   fm-vibe-hook.sh install
#   fm-vibe-hook.sh remove
set -u

case "${1:-}" in
  install | remove) ACTION=$1 ;;
  -h | --help)
    sed -n '2,30{s/^# \{0,1\}//;p;}' "$0"
    exit 0
    ;;
  *)
    printf 'usage: %s install|remove\n' "${0##*/}" >&2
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
if [ "$ACTION" = install ] && ! command -v jq >/dev/null 2>&1; then
  printf 'fm-vibe-hook: refused: jq is required by the installed Vibe hook receiver.\n' >&2
  exit 1
fi

HOOK_SOURCE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-vibe-hook.sh"

python3 - "$ACTION" "$HOME/.vibe" "$HOOK_SOURCE" <<'PY'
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
# Vibe runs `notification` and `session_end` hooks in the background and reports a
# failing hook's stderr in the conversation, so every path here is silent and
# exits 0. It acts only for a single-root Firstmate home, identified from the
# payload's cwd, and bin/fm-vibe-rewake.sh then proves this process runs inside the
# session that holds that home's lock.
set +e
exec >/dev/null 2>&1
payload=$(cat) || exit 0
[ -n "$payload" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0
event=$(printf '%s' "$payload" | jq -er '.hook_event_name | select(type == "string")') || exit 0
case "$event" in
  notification | session_end) : ;;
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


try:
    if not os.path.isdir(CONFIG_DIR) or os.path.islink(CONFIG_DIR):
        refuse(f"Vibe config directory is missing or unexpected at {CONFIG_DIR}.")
    config_info = regular_not_symlink(CONFIG, "Vibe hooks config")
    with open(CONFIG, "rb") as stream:
        original = stream.read()
    parse_toml(original, "hooks.toml")
    region = locate_region(original)
    outside = original if region is None else without_region(original, region)
    if HOOK_NAME in outside:
        refuse("hooks.toml references fm-firstmate-hook.sh outside the Firstmate-owned region.")

    if ACTION == "install":
        if region is None:
            marker = BEGIN if original.endswith(b"\n") else BEGIN_OWNS_NEWLINE
            addition = block(marker)
            candidate = original + (b"" if original.endswith(b"\n") else b"\n") + addition
        else:
            candidate = (
                original[: region[0]]
                + ((b"\n" if region[2] == BEGIN_OWNS_NEWLINE else b"") + block(region[2]))
                + original[region[1] :]
            )
        parse_toml(candidate, "updated hooks.toml")
        installed = None
        installed_mode = 0
        if os.path.lexists(HOOK):
            info = regular_not_symlink(HOOK, "Firstmate hook receiver")
            installed_mode = stat.S_IMODE(info.st_mode)
            with open(HOOK, "rb") as stream:
                installed = stream.read()
            if installed != hook_bytes() and not installed.startswith(HOOK_HEADER):
                refuse(f"Firstmate hook receiver path has unexpected content at {HOOK}.")
        if installed != hook_bytes() or installed_mode != 0o700:
            atomic_write(HOOK, hook_bytes(), 0o700)
        if candidate != original:
            atomic_write(CONFIG, candidate, stat.S_IMODE(config_info.st_mode))
    else:
        validate_firstmate_files_for_remove()
        candidate = outside
        parse_toml(candidate, "hooks.toml after Firstmate region removal")
        if candidate != original:
            atomic_write(CONFIG, candidate, stat.S_IMODE(config_info.st_mode))
        if os.path.lexists(HOOK):
            os.unlink(HOOK)
except OSError as error:
    refuse(f"filesystem operation failed: {error}.")
PY
