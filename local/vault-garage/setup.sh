#!/usr/bin/env bash
# Brings up the local Vault + Garage next to a developer stack and bootstraps them. Idempotent:
# run it again after a reboot or a change here; nothing that exists is regenerated.
#
#   STACK_DIR=~/stack-onbranch STACK_NETWORK=tpi-onbranch_default ./local/vault-garage/setup.sh
#
# 1. $STACK_DIR/secrets (700): Vault TLS (vault/tls), Garage's own tokens (garage/garage.env, 600)
#    and the directory where vault-init keeps the unseal key and the root token (vault/init, 700).
# 2. docker compose -p tpi-local-secrets up -d (vault, vault-init, garage), memory-capped.
# 3. Vault: waits for vault-init to initialize/unseal it, then enables the audit log, KV v2 at
#    secret/ and AppRole, and loads vault/policies/*.hcl.
# 4. Garage: assigns the single-node layout (GARAGE_CAPACITY, default 10G) if there is none.
#
# Buckets, keys and seed data: scripts/garage-seed.sh. Secrets: scripts/vault-load-env.sh.
# Nothing secret is printed.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
STACK_DIR="$(cd "${STACK_DIR:-$HOME/stack-onbranch}" && pwd)"
export TPI_COMPOSE_REPO="$REPO" STACK_NETWORK="${STACK_NETWORK:-tpi-onbranch_default}"
export HOST_UID="$(id -u)" HOST_GID="$(id -g)"
S="$STACK_DIR/secrets"

docker network inspect "$STACK_NETWORK" >/dev/null 2>&1 \
  || { echo "network $STACK_NETWORK does not exist: start the stack first or set STACK_NETWORK" >&2; exit 1; }

umask 077
mkdir -p "$S/vault/init" "$S/garage"
chmod 700 "$S" "$S/vault/init" "$S/garage"

if [ ! -s "$S/vault/tls/server.pem" ]; then
  mkdir -p "$S/vault/tls"
  VAULT_TLS_DIR="$S/vault/tls" "$REPO/vault/tls/gen-certs.sh" ${VAULT_TLS_EXTRA_SANS:+"$VAULT_TLS_EXTRA_SANS"} >/dev/null
  echo "created: Vault TLS in secrets/vault/tls"
fi
# vault (uid 100, gid 1000) reads server-key.pem through the group bit; the directory must be traversable.
chmod 755 "$S/vault" "$S/vault/tls"

if [ ! -s "$S/garage/garage.env" ]; then
  {
    echo "GARAGE_RPC_SECRET=$(openssl rand -hex 32)"
    echo "GARAGE_ADMIN_TOKEN=$(openssl rand -base64 32)"
    echo "GARAGE_METRICS_TOKEN=$(openssl rand -base64 32)"
  } > "$S/garage/garage.env"
  echo "created: secrets/garage/garage.env"
fi

compose() { docker compose -p tpi-local-secrets --project-directory "$STACK_DIR" -f "$REPO/local/vault-garage/compose.yml" "$@"; }
compose up -d

# shellcheck source=lib.sh
. "$REPO/local/vault-garage/lib.sh"

echo -n "waiting for Vault to be initialized and unsealed"
for _ in $(seq 1 60); do
  if [ -s "$S/vault/init/root.token" ] && vault_cli status >/dev/null 2>&1; then break; fi
  echo -n .; sleep 2
done
echo
vault_cli status >/dev/null 2>&1 || { echo "Vault is still sealed: docker logs tpi-local-vault-init" >&2; exit 1; }
chmod 600 "$S/vault/init/"*

local_vault_token
vault_cli audit list 2>/dev/null | grep -q '^file/' \
  || vault_cli audit enable file file_path=/vault/logs/audit.log >/dev/null
vault_cli secrets list | grep -q '^secret/' || vault_cli secrets enable -path=secret -version=2 kv >/dev/null
vault_cli auth list | grep -q '^approle/' || vault_cli auth enable approle >/dev/null
for f in "$REPO"/vault/policies/*.hcl; do
  vault_cli policy write "$(basename "$f" .hcl)" - < "$f" >/dev/null
done
echo "vault: unsealed; audit, secret/ (kv v2), approle and $(ls "$REPO"/vault/policies/*.hcl | wc -l) policies in place"

garage() { docker exec -i -e RUST_LOG=warn "$GARAGE_CONTAINER" /garage "$@" </dev/null; }
for _ in $(seq 1 30); do garage status >/dev/null 2>&1 && break; sleep 2; done
layout="$(garage layout show 2>/dev/null || true)"
if [[ "$layout" != *"Current cluster layout version: "[1-9]* ]]; then
  id="$(garage node id -q | cut -d@ -f1)"
  garage layout assign -z local -c "${GARAGE_CAPACITY:-10G}" "$id" >/dev/null
  garage layout apply --version 1 >/dev/null
  echo "garage: layout assigned (${GARAGE_CAPACITY:-10G})"
else
  echo "garage: layout already applied"
fi
echo "next: scripts/garage-seed.sh (buckets, keys into Vault), scripts/vault-load-env.sh (secrets)"
