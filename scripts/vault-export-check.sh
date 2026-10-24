#!/usr/bin/env bash
# Verifies, key by key, that what a service reads matches the source (docs/local-vault-garage.md).
# Prints key names and ok/MISSING/DIFFERS only, never a value. Exit 1 on any mismatch.
#
#   scripts/vault-export-check.sh <service> [source] [--agent <container>] [--file <key> [local-file]]...
#
#   source, one of (what was loaded with scripts/vault-load-env.sh):
#     --env <file.env|->                                    a service env file
#     --compose <compose.yml> <compose-service> <stack.env> [--all]
#   --agent <container>   also compare the Agent's rendered /run/secrets/app.env with Vault
#   --file <key> [file]   compare /run/secrets/<key> in the Agent (and the local file, if given)
#                         with secret/tpi/<service>/files, by sha256
#
#   scripts/vault-export-check.sh users-service \
#     --compose ~/stack-onbranch/compose.yml users ~/stack-onbranch/.env --agent tpi-onbranch-vault-agent-users-1
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../local/vault-garage/lib.sh
. "$REPO/local/vault-garage/lib.sh"
PY=(python3 "$REPO/scripts/vault_env.py")

SERVICE="${1:-}"; [ -n "$SERVICE" ] && shift || { sed -n '2,17p' "$0" >&2; exit 2; }
valid_service "$SERVICE"
source_json="" agent="" files=() rc=0
while [ $# -gt 0 ]; do
  case "$1" in
    --env) source_json="$("${PY[@]}" dotenv "$2")"; shift 2 ;;
    --compose)
      all=(); [ "${5:-}" = --all ] && all=(--all)
      source_json="$("${PY[@]}" compose-map "$2" "$3" "$4" "${all[@]}")"; shift $((4 + ${#all[@]})) ;;
    --agent) agent="$2"; shift 2 ;;
    --file)
      if [ -n "${3:-}" ] && [ "${3:0:2}" != -- ]; then files+=("$2=$3"); shift 3; else files+=("$2="); shift 2; fi ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

local_vault_token
vault_env="$(vault_cli kv get -format=json -mount=secret "tpi/$SERVICE/env" </dev/null 2>/dev/null)" \
  || { echo "secret/tpi/$SERVICE/env does not exist" >&2; exit 1; }

if [ -n "$source_json" ]; then
  echo "== source -> Vault (secret/tpi/$SERVICE/env)"
  "${PY[@]}" compare <(printf '%s' "$source_json") <(printf '%s' "$vault_env") || rc=1
fi
if [ -n "$agent" ]; then
  echo "== Vault -> rendered app.env ($agent)"
  "${PY[@]}" compare <(printf '%s' "$vault_env") <(docker exec "$agent" cat /run/secrets/app.env) \
    --actual-format properties || rc=1
fi
sha() { sha256sum | cut -d' ' -f1; }
for spec in "${files[@]:-}"; do
  [ -z "$spec" ] && continue
  key="${spec%%=*}" local_file="${spec#*=}"
  want="$(vault_cli kv get -mount=secret -field="$key" "tpi/$SERVICE/files" </dev/null | sha)"
  echo "== file $key"
  if [ -n "$local_file" ]; then
    [ "$(sha < "$local_file")" = "$want" ] && echo "ok       local file = Vault" || { echo "DIFFERS  local file vs Vault"; rc=1; }
  fi
  if [ -n "$agent" ]; then
    [ "$(docker exec "$agent" cat "/run/secrets/$key" | sha)" = "$want" ] \
      && echo "ok       rendered = Vault" || { echo "DIFFERS  rendered vs Vault"; rc=1; }
  fi
done
exit $rc
