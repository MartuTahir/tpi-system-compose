#!/usr/bin/env bash
# Issues the AppRole credentials a Vault Agent authenticates with, and writes
# them where docker-compose.yml mounts them: secrets/vault/agents/<role>/.
#
#   ./scripts/vault-agent-creds.sh identity-users
#   ./scripts/vault-agent-creds.sh all          # every identity-* role
#
# Running it again issues a NEW secret_id (that is how one is rotated); the old
# one keeps working until it is revoked. The secret_id is never printed.
set -euo pipefail

cd "$(dirname "$0")/.."
[ -f .env ] && { set -a; . ./.env; set +a; }
# shellcheck source=lib/vault.sh
. scripts/lib/vault.sh

ROLE="${1:-}"
[ -n "$ROLE" ] || { echo "usage: $0 <role>|all" >&2; exit 1; }

if [ "$ROLE" = "all" ]; then
  ROLES=()
  for f in vault/policies/identity-*.hcl; do ROLES+=("$(basename "$f" .hcl)"); done
else
  [[ "$ROLE" =~ ^[a-z0-9-]+$ ]] || { echo "invalid role name: $ROLE" >&2; exit 1; }
  ROLES=("$ROLE")
fi

vault_login

for r in "${ROLES[@]}"; do
  role_id="$(vault_cli read -field=role_id "auth/approle/role/$r/role-id" </dev/null)"
  secret_id="$(vault_cli write -f -field=secret_id "auth/approle/role/$r/secret-id" </dev/null)"
  dir="secrets/vault/agents/$r"
  mkdir -p "$dir"
  printf '%s' "$role_id" > "$dir/role_id"
  printf '%s' "$secret_id" > "$dir/secret_id"
  # The Agent runs as uid 100 inside its container and reads these through a bind mount, and the
  # host user running this script rarely has that uid. Grant gid 1000 (the same pair the rendered
  # tmpfs volumes use) read access through the GROUP bit instead of making the files world-readable
  # (anyone with a shell on this host could otherwise read the AppRole credentials and, through
  # them, every secret that role's policy can reach) and instead of chown'ing them away from the
  # host user (running this again to rotate the secret_id would then fail to overwrite its own
  # files). The host user keeps ownership and can always re-run this.
  docker run --rm -v "$(pwd)/$dir:/out" alpine:3.20 sh -c \
    'chgrp -R 1000 /out && chmod 0750 /out && chmod 0640 /out/role_id /out/secret_id'
  echo "issued credentials for $r -> $dir"
done
