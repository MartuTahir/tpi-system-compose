# Shared setup for the scripts that drive the LOCAL Vault + Garage (docs/local-vault-garage.md).
# Source it, do not run it. Needs REPO (this checkout) set by the caller.
#
#   STACK_DIR        the developer stack that owns ./secrets (default: ~/stack-onbranch)
#   VAULT_CONTAINER  default tpi-local-vault;  GARAGE_CONTAINER  default tpi-local-garage
#
# VAULT_TOKEN, when not already set, is the local root token that vault-init wrote to
# $STACK_DIR/secrets/vault/init/root.token (mode 600). It is exported, never printed.
#
# shellcheck shell=bash

STACK_DIR="${STACK_DIR:-$HOME/stack-onbranch}"
STACK_DIR="$(cd "$STACK_DIR" && pwd)" || { echo "STACK_DIR does not exist" >&2; exit 1; }
VAULT_CONTAINER="${VAULT_CONTAINER:-tpi-local-vault}"
GARAGE_CONTAINER="${GARAGE_CONTAINER:-tpi-local-garage}"
SECRETS_DIR="$STACK_DIR/secrets"
export STACK_DIR VAULT_CONTAINER GARAGE_CONTAINER SECRETS_DIR

export VAULT_ADDR="${VAULT_ADDR:-https://127.0.0.1:8200}"
export VAULT_CACERT="${VAULT_CACERT:-$SECRETS_DIR/vault/tls/ca.pem}"

local_vault_token() {
  [ -n "${VAULT_TOKEN:-}" ] && return 0
  local f="$SECRETS_DIR/vault/init/root.token"
  [ -s "$f" ] || { echo "no root token at $f: is the local Vault initialized (setup.sh)?" >&2; exit 1; }
  VAULT_TOKEN="$(cat "$f")"
  export VAULT_TOKEN
}

# shellcheck source=../../scripts/lib/vault.sh
. "$REPO/scripts/lib/vault.sh"

# The 'files' and storage paths a service may own, by convention:
#   secret/tpi/<service>/env          KEY=value pairs, rendered as /run/secrets/app.env
#   secret/tpi/<service>/files        one key per secret file (a PEM, a JSON key), rendered to /run/secrets/<key>
#   secret/tpi/<stack>/dotenv         a whole stack .env as it was imported (restore source, no Agent reads it)
valid_service() { [[ "$1" =~ ^[a-z][a-z0-9-]{1,40}$ ]] || { echo "invalid service name: $1" >&2; exit 1; }; }
