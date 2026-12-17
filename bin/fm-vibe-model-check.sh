#!/usr/bin/env bash
# fm-vibe-model-check.sh - refuse a Vibe worker launch whose model needs a
# provider credential this launch cannot supply.
#
# Usage: fm-vibe-model-check.sh <model-alias> [--vibe-home <dir>]
#
# Exit 0 when the launch may proceed: the model's provider credential resolves,
# the provider needs no credential, or firstmate cannot determine the provider
# at all (an unknown alias is launched unvalidated rather than refused).
# Exit 1 with one actionable line on stderr when the provider's credential is
# absent from both this launch's environment and `$VIBE_HOME/.env`.
#
# Why this exists: a Vibe worker is unattended. A model whose provider key is
# missing does not fail loudly - Vibe opens its sign-in screen and the worker
# never starts its brief, which reads exactly like a dead worker.
# bin/fm-worker-model-lib.sh owns the resolution and the evidence;
# docs/configuration.md "Worker model pin (config/worker-model)" owns the
# operator-facing contract.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=bin/fm-worker-model-lib.sh
. "$SCRIPT_DIR/fm-worker-model-lib.sh"

prog=$(basename "$0")

die() {
  printf '%s: error: %s\n' "$prog" "$*" >&2
  exit 1
}

usage() {
  printf 'usage: %s <model-alias> [--vibe-home <dir>]\n' "$prog" >&2
  exit 2
}

model=
model_set=0
vibe_home=
while [ $# -gt 0 ]; do
  case $1 in
    -h | --help) usage ;;
    --vibe-home)
      [ $# -ge 2 ] || usage
      vibe_home=$2
      shift 2
      ;;
    --vibe-home=*)
      vibe_home=${1#--vibe-home=}
      shift
      ;;
    -*)
      die "unknown option '$1'"
      ;;
    *)
      [ "$model_set" -eq 0 ] || die "expected exactly one model alias, got a second: '$1'"
      model=$1
      model_set=1
      shift
      ;;
  esac
done
[ "$model_set" -eq 1 ] || usage
# An empty model is "the operator's own default" - no model flag reaches the
# launch, so there is nothing to judge.
case $model in
  '' | default | -) exit 0 ;;
esac

if [ -z "$vibe_home" ]; then
  vibe_home=${VIBE_HOME:-$HOME/.vibe}
fi

record=$(fm_vibe_model_credential "$vibe_home" "$model") || exit 1
verdict=${record%%$'\t'*}
rest=${record#*$'\t'}
provider=${rest%%$'\t'*}
credential=${rest#*$'\t'}

[ "$verdict" = missing ] || exit 0

if [ "$provider" = mistral ]; then
  die "worker model '$model' runs on the mistral provider, which needs a stored sign-in, and $credential is missing or empty; run 'vibe' once as the owner to sign in, or launch this worker on another model"
fi
die "worker model '$model' runs on provider '$provider', which needs $credential, and this launch supplies it neither in the environment nor in $vibe_home/.env; set $credential for the launch (config/launch-env-allowlist plus the environment a worker inherits) or add '$credential=...' to $vibe_home/.env, or launch this worker on another model"
