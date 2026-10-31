#!/usr/bin/env bash
# Unit tests for scripts/seed-service-client-v2.sh: where each client's secret lands when several
# clients share one team. Vault, Docker and MySQL are stubbed; nothing leaves this machine.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/scripts/lib" "$WORK/bin"
cp "$REPO/scripts/seed-service-client-v2.sh" "$WORK/scripts/"
: > "$WORK/.env"
CALLS="$WORK/vault-calls.log"
PRIMARY_FILE="$WORK/primary"

# The stub answers the reads the script makes and records the writes (never the secret values).
cat > "$WORK/scripts/lib/vault.sh" <<STUB
vault_login() { :; }
vault_cli() {
  case "\$*" in
    "kv get -mount=secret -field=client_id tpi/shared/clients/"*) [ -s "$PRIMARY_FILE" ] && cat "$PRIMARY_FILE" || return 2 ;;
    "kv get -mount=secret -field=app_password"*) echo app-pass ;;
    "read -field=role_id"*) echo role ;;
    "write -f -field=secret_id"*) echo sid ;;
    "write -field=token"*) echo tok ;;
    "kv put"*) echo "put \$(printf '%s' "\$*" | sed -E 's/client_secret=[^ ]*//; s/-mount=secret //')" >> "$CALLS" ;;
    "kv patch"*) shift 3; echo "patch \$1 keys: \$(for a in "\${@:2}"; do printf '%s ' "\${a%%=*}"; done)" >> "$CALLS" ;;
  esac
}
STUB
# openssl: fixed secret; docker: swallows the MySQL script and answers htpasswd with a bcrypt-looking hash.
printf '#!/bin/sh\nprintf "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"\n' > "$WORK/bin/openssl"
printf '#!/bin/sh\ncat >/dev/null\nif [ "$2" = run ] || [ "$1" = run ]; then printf ":\\$2y\\$12\\$stub"; fi\n' > "$WORK/bin/docker"
chmod +x "$WORK/bin/"*

seed() { (cd "$WORK" && PATH="$WORK/bin:$PATH" bash scripts/seed-service-client-v2.sh "$@" 2>&1); }

# 1. A team with no client yet: the client is primary and keeps the legacy slots.
: > "$CALLS"; : > "$PRIMARY_FILE"
out="$(seed --team g08 community-service users.authz.read)"
check "first client writes its own slot" 1 "$(grep -c 'put tpi/shared/clients/g08/community-service ' "$CALLS")"
check "first client writes the legacy team slot" 1 "$(grep -c 'put tpi/shared/clients/g08 client_id=community-service' "$CALLS")"
check "first client patches both env keys" "patch tpi/g08/env keys: APP_CLIENT_SECRET_COMMUNITY_SERVICE APP_CLIENT_SECRET " "$(grep '^patch' "$CALLS")"

# 2. A second client of the same team must not touch the legacy slots.
: > "$CALLS"; echo -n community-service > "$PRIMARY_FILE"
out="$(seed --team g08 sandbox-service users.authz.read)"
check "second client writes its own slot" 1 "$(grep -c 'put tpi/shared/clients/g08/sandbox-service ' "$CALLS")"
check "second client leaves the legacy team slot alone" 0 "$(grep -c 'put tpi/shared/clients/g08 client_id' "$CALLS")"
check "second client patches only its own env key" "patch tpi/g08/env keys: APP_CLIENT_SECRET_SANDBOX_SERVICE " "$(grep '^patch' "$CALLS")"
check "second client is told which key to read" 1 "$(grep -c 'must read APP_CLIENT_SECRET_SANDBOX_SERVICE' <<< "$out")"

# 3. Re-seeding the primary keeps it primary.
: > "$CALLS"; echo -n community-service > "$PRIMARY_FILE"
out="$(seed --team g08 community-service users.authz.read)"
check "re-seeding the primary refreshes the legacy slot" 1 "$(grep -c 'put tpi/shared/clients/g08 client_id=community-service' "$CALLS")"

# 4. Nothing in the output is the secret.
check "the secret is not printed" 0 "$(grep -c 'AAAAAAAA' <<< "$out")"

exit "$fail"
