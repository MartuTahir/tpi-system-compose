#!/usr/bin/env bash
# Loads secrets into the local Vault, per service, idempotently (docs/local-vault-garage.md).
#
#   scripts/vault-load-env.sh env     <service> <file.env|->  [--path env] [--replace]
#   scripts/vault-load-env.sh compose <service> <compose.yml> <compose-service> <stack.env> [--all]
#   scripts/vault-load-env.sh file    <service> <key> <file|->   [--path files]
#   scripts/vault-load-env.sh dotenv  <stack-name> <stack.env>
#
#   env      KEY=value lines (a service's own env file) -> secret/tpi/<service>/env
#   compose  the entries of <compose-service>'s `environment:` that are a plain ${VAR} reference to
#            <stack.env>, under the entry's name (what the app reads), not the stack variable's.
#            Only secret-looking names (PASSWORD, SECRET, KEY, TOKEN...) unless --all.
#   file     a whole file (a PEM, a JSON key) as one key of secret/tpi/<service>/files
#   dotenv   a whole stack .env as it is -> secret/tpi/<stack-name>/dotenv (a restore source)
#
# Merges by default: keys not in the input stay; --replace makes the input the whole secret.
# Re-running with the same input writes nothing (no new KV version). Prints key names and
# counts only, never a value. `-` reads stdin, so another host's file can be streamed:
#   ssh pc2 cat tpi/env/market-service.env | scripts/vault-load-env.sh env market-service -
#
# STACK_DIR (default ~/stack-onbranch) locates the local Vault's CA and root token.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../local/vault-garage/lib.sh
. "$REPO/local/vault-garage/lib.sh"
PY=(python3 "$REPO/scripts/vault_env.py")

usage() { sed -n '2,24p' "$0" >&2; exit 2; }
[ $# -ge 3 ] || usage
mode="$1" service="$2"; shift 2
valid_service "$service"

opt() { local name="$1" default="$2"; shift 2; local i; for ((i = 1; i <= $#; i++)); do
  [ "${!i}" = "$name" ] && { local j=$((i + 1)); echo "${!j}"; return; }; done; echo "$default"; }
has() { local name="$1"; shift; local a; for a in "$@"; do [ "$a" = "$name" ] && return 0; done; return 1; }

replace=()
case "$mode" in
  env)
    src="$1"; shift
    sub="$(opt --path env "$@")"
    has --replace "$@" && replace=(--replace)
    new="$("${PY[@]}" dotenv "$src")"
    ;;
  compose)
    [ $# -ge 3 ] || usage
    compose_file="$1" compose_service="$2" stack_env="$3"; shift 3
    sub=env
    all=(); has --all "$@" && all=(--all)
    new="$("${PY[@]}" compose-map "$compose_file" "$compose_service" "$stack_env" "${all[@]}")"
    ;;
  file)
    key="$1" src="${2:?usage: file <service> <key> <file|->}"; shift 2
    [[ "$key" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "invalid file key: $key" >&2; exit 2; }
    sub="$(opt --path files "$@")"
    new="$("${PY[@]}" file "$key" "$src")"
    ;;
  dotenv)
    src="$1"; sub=dotenv; replace=(--replace)
    new="$("${PY[@]}" dotenv "$src")"
    ;;
  *) usage ;;
esac
[[ "$sub" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "invalid --path: $sub" >&2; exit 2; }

local_vault_token
path="tpi/$service/$sub"
current="$(vault_cli kv get -format=json -mount=secret "$path" 2>/dev/null </dev/null || true)"
echo "secret/$path:"
to_write="$("${PY[@]}" merge <(printf '%s' "$current") <(printf '%s' "$new") "${replace[@]}")"
if [ -z "$to_write" ]; then
  echo "  unchanged: nothing written"
else
  printf '%s' "$to_write" | vault_cli kv put -mount=secret "$path" - >/dev/null
  echo "  written (version $(vault_cli kv metadata get -format=json -mount=secret "$path" </dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["current_version"])'))"
fi
