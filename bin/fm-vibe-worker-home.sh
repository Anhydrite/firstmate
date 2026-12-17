#!/usr/bin/env bash
# Materialize the dedicated Vibe home a Firstmate worker launch runs in.
#
# Usage: fm-vibe-worker-home.sh <absolute-dest-dir>
#
# Prints the profile home path on success.
#
# Why a profile home exists. Vibe's pre-TUI update offer ("A new Vibe release is
# available / Update now / Continue with current version") is rendered before any
# config from the worker's own launch environment is read, and a spawned worker
# pane has nobody to answer it, so the worker never starts its brief. Measured on
# vibe 3.2.2 (docs/verification/vibe.md owns the evidence): the offer is gated by
# two files in the Vibe home and by nothing else a launcher can reach -
#   * `$VIBE_HOME/cache.toml` `[update_cache] latest_version`, written by the
#     daily background check; a value above the installed version is a pending
#     offer unless it equals `dismissed_version`, and
#   * `$VIBE_HOME/ui_startup_config.json` `enableUpdateChecks`, the cached config
#     snapshot the prompt reads, which is authoritative for that launch.
# `VIBE_ENABLE_UPDATE_CHECKS=false` reaches the config the app-server builds later
# (so it stops the background check from ever caching an offer) but it is too late
# for the startup prompt: a launch carrying that variable still showed the dialog
# while the cached snapshot said update checks were on. Vibe exposes no flag and
# no other variable for this, and the two files belong to the owner's own session,
# so a worker launch must not edit them in place.
#
# This helper therefore gives workers a private Vibe home that mirrors the owner's
# (`VIBE_HOME` when set, else `$HOME/.vibe`) through symlinks - credentials, user
# config, hooks, skills, plugin data, session journals, and the app-server
# registry stay shared, so `--resume` still finds the worker's own session and the
# owner's own `vibe` keeps working untouched - and owns exactly the two
# update-state files itself:
#   * `cache.toml` is seeded from the owner's with the `[update_cache]` table
#     removed, so a pending offer is never inherited, and is kept free of it on
#     every refresh;
#   * `ui_startup_config.json` is seeded from the owner's with
#     `enableUpdateChecks=false`, so the prompt's own gate is off.
# Combined with the `VIBE_ENABLE_UPDATE_CHECKS=false`/`VIBE_ENABLE_AUTO_UPDATE=false`
# variables fm-spawn puts on the launch line, no worker launch can accumulate or
# display an update offer, and a manual `vibe update` by the owner still works
# because the owner's own home is only ever read here.
#
# Every step is idempotent: a relaunch reuses the profile, a source entry that
# appears later gets linked on the next call, and a profile file that Vibe already
# wrote is left alone except for the update-state the profile exists to control.
# Nothing is ever written inside the source home, with one exception: the OIDC
# token store below, where a refresh that happened in the profile is copied back
# so the owner's next launch does not start from a stale token.
#
# Why oidc_tokens.json is copied instead of linked. Vibe reads its OIDC token
# store with O_NOFOLLOW and refuses a symlink outright ("Token store file must
# not be a symlink", vibe/utils/token_store.py, measured on vibe 3.2.2). Through
# a linked store every worker launch failed authentication and parked on the
# sign-in screen with "Missing MISTRAL_API_KEY environment variable for mistral
# provider", because the OIDC session could not be read and no API key exists.
# The profile therefore owns a real mode-0600 copy, synchronized newest-wins
# with the owner's on every call: a token refresh in either home propagates to
# the other at the next launch. Its read/write lock (.oidc_tokens.json.lock) is
# opened by the filelock package with O_NOFOLLOW too, so the profile owns a real
# lock file as well - correct anyway, since the token copies are per-home. The
# refresh lock (.oidc_tokens.json.refresh.lock) stays a shared link on purpose:
# it is taken through vibe's own exclusive_file_lock, which follows links, so
# refreshes remain serialized across both homes. Residual risk, documented
# rather than hidden: between two launches the two token copies can diverge,
# and if the issuer revokes a rotated refresh token the home that did not
# refresh can fail its own next refresh; shortest fix is another launch, which
# re-syncs.
set -euo pipefail

prog=$(basename "$0")

die() {
  printf '%s: error: %s\n' "$prog" "$*" >&2
  exit 1
}

usage() {
  printf 'usage: %s <absolute-dest-dir>\n' "$prog" >&2
  exit 2
}

[ $# -eq 1 ] || usage
dest=$1
case $dest in
  /*) ;;
  *) die "destination must be an absolute path, got '$dest'" ;;
esac

source_home=${VIBE_HOME:-$HOME/.vibe}

# Vibe creates its home owner-only; a profile holding credentials inherits that.
mkdir -p "$dest" || die "cannot create profile home '$dest'"
chmod 700 "$dest" 2>/dev/null || true

# Share every owner entry except the two files this profile owns. The pattern
# covers dotfiles too, and a missing source home simply links nothing.
if [ -d "$source_home" ]; then
  source_home=$(cd "$source_home" && pwd -P) || die "cannot resolve '$source_home'"
  for entry in "$source_home"/* "$source_home"/.[!.]* "$source_home"/..?*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    name=$(basename "$entry")
    case $name in
      cache.toml | ui_startup_config.json | oidc_tokens.json | .oidc_tokens.json.lock) continue ;;
    esac
    link=$dest/$name
    if [ -L "$link" ]; then
      [ "$(readlink "$link")" = "$entry" ] || { rm -f "$link" && ln -s "$entry" "$link"; } \
        || die "cannot relink '$link'"
    elif [ -e "$link" ]; then
      : # A file the profile already owns (the launcher may write `active/` here).
    else
      ln -s "$entry" "$link" || die "cannot link '$link'"
    fi
  done
fi

# Drop every `[update_cache]` table from a TOML text on stdin.
strip_update_cache() {
  awk '
    /^[[:space:]]*\[/ {
      in_section = ($0 ~ /^[[:space:]]*\[update_cache\]/)
    }
    !in_section { print }
  '
}

# Write stdin to <path> atomically, keeping the file's own permissions.
write_atomic() {
  local path=$1 tmp
  tmp=$(mktemp "$path.XXXXXX") || die "cannot stage '$path'"
  cat >"$tmp" || { rm -f "$tmp"; die "cannot write '$path'"; }
  chmod 600 "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$path" || { rm -f "$tmp"; die "cannot install '$path'"; }
}

# cache.toml: the profile's own. Seeded from the owner's telemetry and feedback
# sections but never with a pending offer, and kept that way on every launch.
cache_file=$dest/cache.toml
cache_seed=
if [ -f "$source_home/cache.toml" ]; then
  cache_seed=$(strip_update_cache <"$source_home/cache.toml")
fi
if [ -f "$cache_file" ]; then
  current=$(cat "$cache_file")
  if printf '%s\n' "$current" | grep -q '^[[:space:]]*\[update_cache\]'; then
    printf '%s\n' "$current" | strip_update_cache | write_atomic "$cache_file"
  fi
elif [ -n "$cache_seed" ]; then
  printf '%s\n' "$cache_seed" | write_atomic "$cache_file"
fi

# ui_startup_config.json: the snapshot the update prompt reads. Seeded from the
# owner's so the rest of the TUI's cached settings still apply.
startup_file=$dest/ui_startup_config.json
startup_seed=
if [ -f "$source_home/ui_startup_config.json" ]; then
  startup_seed=$(cat "$source_home/ui_startup_config.json")
fi
if command -v jq >/dev/null 2>&1; then
  if [ -n "$startup_seed" ]; then
    printf '%s' "$startup_seed" \
      | jq -c '.enableUpdateChecks = false' 2>/dev/null \
      | write_atomic "$startup_file"
  elif [ ! -f "$startup_file" ]; then
    printf '%s\n' '{"enableUpdateChecks":false}' | write_atomic "$startup_file"
  fi
else
  # Without jq the snapshot cannot be rewritten field by field, so drop it: with
  # no pending offer cached above there is nothing for a rebuilt snapshot to
  # prompt about.
  rm -f "$startup_file"
fi

# oidc_tokens.json: a real copy, never a link (see the header). Newest-wins
# sync in both directions; cp -p keeps mtimes comparable across calls.
token_file=$dest/oidc_tokens.json
owner_token=$source_home/oidc_tokens.json
if [ -L "$token_file" ]; then
  rm -f "$token_file"
fi
if [ -f "$owner_token" ]; then
  if [ ! -f "$token_file" ] || [ "$owner_token" -nt "$token_file" ]; then
    cp -p "$owner_token" "$token_file" || die "cannot copy the OIDC token store into '$token_file'"
    chmod 600 "$token_file" 2>/dev/null || true
  elif [ "$token_file" -nt "$owner_token" ]; then
    cp -p "$token_file" "$owner_token" || die "cannot copy the refreshed OIDC token store back to '$owner_token'"
    chmod 600 "$owner_token" 2>/dev/null || true
  fi
fi

# .oidc_tokens.json.lock: the filelock package opens it with O_NOFOLLOW, so the
# profile owns a real one too (see the header). The refresh lock stays linked.
token_lock=$dest/.oidc_tokens.json.lock
if [ -L "$token_lock" ]; then
  rm -f "$token_lock"
fi
if [ ! -e "$token_lock" ]; then
  : >"$token_lock" || die "cannot create '$token_lock'"
  chmod 600 "$token_lock" 2>/dev/null || true
fi

printf '%s\n' "$dest"
