#!/usr/bin/env bash
# fm-worker-model-lib.sh - the single owner of the home worker model pin
# (config/worker-model) and of the Vibe provider-credential preflight that keeps
# a worker launch from parking on a sign-in screen.
#
# docs/configuration.md "Worker model pin (config/worker-model)" owns the
# operator-facing contract. Sourced by bin/fm-spawn.sh; bin/fm-vibe-model-check.sh
# is the CLI entry point, and the tests source it directly.
#
# Why a pin exists. A launched worker inherits no model of its own: Vibe falls
# back to the operator's own global `active_model`, so the fleet silently
# changes model whenever the captain changes their personal session. A home that
# wants its workers on a known model writes one line to config/worker-model, and
# every launch from that home applies it - at dispatch and at relaunch alike -
# unless an explicit --model already selected one.
#
# Why the credential preflight exists. Vibe resolves a model's provider from its
# own config and needs that provider's credential: an environment variable, a
# value in `$VIBE_HOME/.env`, or the stored sign-in for the Mistral backend.
# A worker is launched unattended, so a model whose credential is absent does
# not report a usable error - the TUI opens its sign-in screen and the worker
# never starts. The check below refuses that launch with the model, the
# provider, and the missing credential named instead.
#
# Measured on vibe 3.2.2 (docs/verification/vibe.md owns the evidence):
#   * `vibe --resume <id> --model <alias>` is refused with "--model only applies
#     to a new session", and a resumed session keeps the model it recorded;
#   * `vibe/utils/api_keys.py` resolves a key from the run's credential, the
#     environment, a held setup value, `$VIBE_HOME/.env`, then the keyring, in
#     that order;
#   * `vibe/core/config/vibe_schema.py` ships the providers `mistral`
#     (`MISTRAL_API_KEY`), `llamacpp` (no key), and `opencode-go`
#     (`OPENCODE_API_KEY`).
#
# Scope: the check judges only models whose provider it can determine - a
# `[[models]]`/`[models.*]` entry that names a `provider`, or a provider Vibe
# ships. A model it cannot resolve is launched unvalidated rather than refused,
# so an unknown-but-working alias is never blocked by firstmate.

# The pinned worker model this home declares, or nothing when it declares none.
# <config-dir>
#
# The file holds one model alias on one line; blank lines and `#` comments are
# ignored. An absent file is no pin. A present file that is unreadable, or that
# names no model or more than one, is a configuration error: it prints the
# reason on stderr and returns non-zero rather than silently launching workers
# on the operator's own model.
fm_worker_model_pin() {
  local config=$1 file model count=0 line
  file=$config/worker-model
  [ -e "$file" ] || [ -L "$file" ] || { printf '' ; return 0 ; }
  if [ ! -f "$file" ] || [ ! -r "$file" ]; then
    printf 'error: config/worker-model must be a readable regular file\n' >&2
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case $line in
      '' | '#'*) continue ;;
    esac
    # A whitespace-only line is blank, not a malformed pin.
    case $line in
      *[![:space:]]*) ;;
      *) continue ;;
    esac
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    case $line in
      *[[:space:]]*)
        printf "error: config/worker-model must name one model alias with no spaces, got '%s'\n" "$line" >&2
        return 1
        ;;
    esac
    model=$line
    count=$((count + 1))
  done <"$file"
  if [ "$count" -eq 0 ]; then
    printf 'error: config/worker-model names no model; remove the file to launch without a pin\n' >&2
    return 1
  fi
  if [ "$count" -gt 1 ]; then
    printf 'error: config/worker-model must name exactly one model alias, found %s\n' "$count" >&2
    return 1
  fi
  printf '%s' "$model"
}

# The model tables and provider tables declared in one Vibe config.toml, one
# record per line:
#   m<TAB><alias><TAB><name><TAB><provider>
#   p<TAB><name><TAB><api_key_env_var><TAB><backend>
# <config.toml path>
#
# Both the `[[models]]` array form Vibe writes and the `[models.<alias>]` map
# form are read, because the schema accepts either. A missing or unreadable file
# prints nothing: an unresolvable model is launched unvalidated.
fm_vibe_config_tables() {
  local file=$1
  [ -f "$file" ] && [ -r "$file" ] || return 0
  awk '
    function flush() {
      if (ctx == "model") printf "m\t%s\t%s\t%s\n", m_alias, m_name, m_prov
      else if (ctx == "provider") printf "p\t%s\t%s\t%s\n", p_name, p_env, p_backend
    }
    function strip_comment(text) {
      sub(/[[:space:]]*#.*$/, "", text)
      return text
    }
    function table_name(text, prefix,   name) {
      name = text
      sub("^\\[[[:space:]]*" prefix "[[:space:]]*\\.", "", name)
      sub(/\]\].*$/, "", name)
      sub(/\].*$/, "", name)
      gsub(/["[:space:]]/, "", name)
      return name
    }
    function clean_value(text,   value) {
      value = text
      sub(/^[^=]*=[[:space:]]*/, "", value)
      if (value ~ /^"/) {
        sub(/^"/, "", value)
        sub(/".*$/, "", value)
      } else {
        sub(/[[:space:]]*#.*$/, "", value)
        gsub(/[[:space:]]/, "", value)
      }
      return value
    }
    /^[[:space:]]*\[/ {
      flush()
      m_alias = ""; m_name = ""; m_prov = ""
      p_name = ""; p_env = ""; p_backend = ""
      line = strip_comment($0)
      if (line ~ /^\[\[[[:space:]]*models[[:space:]]*\]\]/) { ctx = "model"; next }
      if (line ~ /^\[[[:space:]]*models[[:space:]]*\./) { ctx = "model"; m_alias = table_name(line, "models"); next }
      if (line ~ /^\[[[:space:]]*providers[[:space:]]*\./) { ctx = "provider"; p_name = table_name(line, "providers"); next }
      ctx = "other"
      next
    }
    {
      line = strip_comment($0)
      if (line !~ /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/) next
      key = line
      sub(/^[[:space:]]*/, "", key)
      sub(/[[:space:]]*=.*$/, "", key)
      value = clean_value(line)
      if (ctx == "model") {
        if (key == "alias") m_alias = value
        else if (key == "name") m_name = value
        else if (key == "provider") m_prov = value
      } else if (ctx == "provider") {
        if (key == "name") p_name = value
        else if (key == "api_key_env_var") p_env = value
        else if (key == "backend") p_backend = value
      }
    }
    END { flush() }
  ' "$file"
}

# The provider and backend firstmate's provider table assigns to one provider
# name Vibe ships, as `<api_key_env_var><TAB><backend>`, or nothing when the name
# is not one of them. Verified against vibe 3.2.2.
fm_vibe_builtin_provider() {  # <provider-name>
  case ${1-} in
    mistral) printf 'MISTRAL_API_KEY\tmistral' ;;
    opencode-go) printf 'OPENCODE_API_KEY\tgeneric' ;;
    llamacpp) printf '\tgeneric' ;;
  esac
}

# Whether one credential name resolves for a launch: set non-empty in this
# environment (where the Vibe process reads it first), or present with a
# non-empty value in the launch's own `$VIBE_HOME/.env`, which is the next source
# Vibe's own key resolution reads. <name> <vibe-home>
fm_vibe_credential_present() {
  local name=$1 home=$2 value
  [ -z "${!name:-}" ] || return 0
  [ -f "$home/.env" ] && [ -r "$home/.env" ] || return 1
  value=$(sed -n "s/^[[:space:]]*\(export[[:space:]]\{1,\}\)\{0,1\}${name}[[:space:]]*=[[:space:]]*//p" "$home/.env" | tail -1)
  value=${value%$'\r'}
  case $value in
    '' | '""' | "''") return 1 ;;
    '"'*) value=${value#\"}; value=${value%%\"*} ;;
    "'"*) value=${value#\'}; value=${value%%\'*} ;;
  esac
  [ -n "$value" ]
}

# The credential verdict for one model on the Vibe home a launch will read.
# <vibe-home> <model-alias>
#
# Prints one record: `<verdict><TAB><provider><TAB><credential>` where verdict is
#   ok       - the provider's credential is resolvable, or no provider could be
#              determined, or the provider needs no credential;
#   missing  - the provider needs <credential> and it is absent from both this
#              environment and `$VIBE_HOME/.env`.
# A credential the Vibe process could still find in its keyring is treated as
# missing: the sign-in screen it would otherwise reach is what this check exists
# to prevent, and the refusal names the two sources firstmate can prove absent.
fm_vibe_model_credential() {
  local home=$1 model=$2 tables provider envvar backend found prow had_row=0 builtin
  tables=$(fm_vibe_config_tables "$home/config.toml")
  provider=
  envvar=
  backend=
  prow=
  if [ -n "$tables" ]; then
    found=$(printf '%s\n' "$tables" | awk -F '\t' -v want="$model" '
      $1 == "m" && ($2 == want || $3 == want) { print $4; exit }')
    provider=${found:-}
    if [ -n "$provider" ]; then
      prow=$(printf '%s\n' "$tables" | awk -F '\t' -v want="$provider" '
        $1 == "p" && $2 == want { print $3 "\t" $4; exit }')
      if [ -n "$prow" ]; then
        had_row=1
        envvar=${prow%%$'\t'*}
        backend=${prow#*$'\t'}
      fi
    fi
  fi
  if [ -z "$provider" ]; then
    # No declared provider for this alias: firstmate cannot judge it.
    printf 'ok\t%s\t' ""
    return 0
  fi
  if [ "$had_row" -eq 0 ]; then
    builtin=$(fm_vibe_builtin_provider "$provider")
    if [ -n "$builtin" ]; then
      envvar=${builtin%%$'\t'*}
      backend=${builtin#*$'\t'}
    else
      printf 'ok\t%s\t' "$provider"
      return 0
    fi
  fi
  # The Mistral backend authenticates with a stored sign-in as well as with
  # MISTRAL_API_KEY, so either satisfies it; any other provider's credential is
  # the key its provider row names.
  if [ "${backend:-generic}" = mistral ] || [ "$provider" = mistral ]; then
    if [ -n "$envvar" ] && fm_vibe_credential_present "$envvar" "$home"; then
      printf 'ok\t%s\t%s' "$provider" "$envvar"
      return 0
    fi
    if [ -s "$home/oidc_tokens.json" ]; then
      # The stored sign-in, which bin/fm-vibe-worker-home.sh copies into the
      # worker's own home as a real file.
      printf 'ok\t%s\t%s' "$provider" "$home/oidc_tokens.json"
      return 0
    fi
    printf 'missing\t%s\t%s' "$provider" "${envvar:-MISTRAL_API_KEY} or $home/oidc_tokens.json"
    return 0
  fi
  if [ -z "$envvar" ]; then
    # A local or keyless provider (llamacpp) needs no credential.
    printf 'ok\t%s\t' "$provider"
    return 0
  fi
  if fm_vibe_credential_present "$envvar" "$home"; then
    printf 'ok\t%s\t%s' "$provider" "$envvar"
    return 0
  fi
  printf 'missing\t%s\t%s' "$provider" "$envvar"
}
