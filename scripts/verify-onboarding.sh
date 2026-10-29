#!/usr/bin/env bash
# ./scripts/verify-onboarding.sh <serviceId> <segment>   Identity's last server step. Read-only.
set -u
cd "$(dirname "$0")/.."
SID="${1:?usage: verify-onboarding.sh <serviceId> <segment>}"
SEG="${2:?usage: verify-onboarding.sh <serviceId> <segment>}"
UPPER="$(printf '%s' "$SID" | tr '[:lower:]' '[:upper:]')"
ok()   { echo "OK    $1"; }
fail() { echo "FAIL  $1"; rc=1; }
warn() { echo "WARN  $1"; }
rc=0
env_of() { docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null | sed -n "s/^$2=//p"; }

check_notifications_client_secret_mirror() {
  [ "$SID" = notifications-service ] || return 0
  local vault_secret local_hash vault_hash
  echo "== M2M client secret mirror =="
  if [ ! -f .env ]; then
    fail "platform .env is missing; set NOTIFICATIONS_CLIENT_SECRET from Vault"
    return
  fi
  set -a; . ./.env; set +a
  if [ -z "${NOTIFICATIONS_CLIENT_SECRET:-}" ]; then
    fail "NOTIFICATIONS_CLIENT_SECRET is empty in platform .env"
    return
  fi
  if [ -z "${VAULT_ADDR:-}" ]; then
    fail "VAULT_ADDR is missing from platform .env; cannot verify the M2M secret mirror"
    return
  fi
  VAULT_CACERT="${VAULT_CACERT:-secrets/vault/tls/ca.pem}"
  if [ ! -f "$VAULT_CACERT" ]; then
    fail "Vault CA certificate is missing at $VAULT_CACERT"
    return
  fi
  if ! command -v openssl >/dev/null 2>&1; then
    fail "openssl is required to compare the M2M secret mirror"
    return
  fi
  . scripts/lib/vault.sh
  vault_login
  if ! vault_secret="$(vault_cli kv get -mount=secret -field=client_secret tpi/shared/clients/notifications 2>/dev/null </dev/null)"; then
    fail "could not read secret/tpi/shared/clients/notifications from Vault"
    return
  fi
  if [ -z "$vault_secret" ]; then
    fail "secret/tpi/shared/clients/notifications has no client_secret in Vault"
    return
  fi
  local_hash="$(printf '%s' "$NOTIFICATIONS_CLIENT_SECRET" | openssl dgst -sha256 2>/dev/null | sed 's/^.*= //')"
  vault_hash="$(printf '%s' "$vault_secret" | openssl dgst -sha256 2>/dev/null | sed 's/^.*= //')"
  if [ -n "$local_hash" ] && [ "$local_hash" = "$vault_hash" ]; then
    ok "NOTIFICATIONS_CLIENT_SECRET matches Vault"
  else
    fail "NOTIFICATIONS_CLIENT_SECRET differs from Vault; update the local mirror before deployment"
  fi
}

check_notifications_client_secret_mirror

echo "== running config matches registry/generated/platform.env =="
while IFS='=' read -r key value; do
  case "$key" in ''|\#*) continue ;; esac
  for c in api-gateway users-service; do
    if [ "$(env_of "$c" "$key")" = "$value" ]; then ok "$c has the current $key"
    else fail "$c runs an old $key: docker compose up -d"; fi
  done
done < registry/generated/platform.env

is_authz_consumer() {
  awk -v service="$1" '$1 == service {
    count = split($3, scopes, ",")
    for (i = 1; i <= count; i++) if (scopes[i] == "users.authz.read") found = 1
  }
  END { exit !found }' registry/generated/clients.txt
}

check_authz_mode() {
  local service="$1" mode
  mode="$(env_of "$service" AUTHZ_MODE)"
  if [ "$mode" = on ]; then ok "$service runs with AUTHZ_MODE=on"
  else fail "$service runs AUTHZ_MODE=${mode:-unset}; docker compose up -d"; fi
}

check_multi_org_mode() {
  local service="$1" mode
  mode="$(env_of "$service" MULTI_ORG_MODE)"
  if [ "$mode" = on ]; then ok "$service runs with MULTI_ORG_MODE=on"
  else fail "$service runs MULTI_ORG_MODE=${mode:-unset}; docker compose up -d"; fi
}

echo "== authorization mode =="
check_authz_mode users-service
if [ "$SID" != users-service ] && is_authz_consumer "$SID"; then
  check_authz_mode "$SID"
fi

echo "== multi-organization mode =="
check_multi_org_mode users-service
if [ "$SID" != users-service ] && is_authz_consumer "$SID"; then
  check_multi_org_mode "$SID"
fi

echo "== Users reads the current permission catalogue =="
if docker exec users-service /hc/busybox cat /etc/tpi/permissions.json 2>/dev/null | cmp -s - registry/generated/permissions.json; then
  ok "users-service mounts the current registry/generated/permissions.json"
else
  fail "users-service does not see the current permissions.json: docker compose up -d users-service"
fi

echo "== Eureka =="
if docker exec eureka wget -qO- -T 5 "http://127.0.0.1:8761/eureka/apps/$UPPER" 2>/dev/null | grep -q '<status>UP</status>'; then
  ok "$UPPER registered and UP"
else
  warn "$UPPER not UP in Eureka: the team has not started it yet (levantar-micro), or it is failing"
fi

echo "== route through the gateway =="
code="$(docker exec nginx wget -S -O /dev/null -T 10 "http://api-gateway:8080/api/$SEG/public/ping" 2>&1 | grep -o 'HTTP/[0-9.]* [0-9]*' | tail -1 | awk '{print $2}')"
case "$code" in
  200) ok "/api/$SEG/public/ping answers 200" ;;
  404) fail "404: the gateway does not route $SID (allowlist not applied?)" ;;
  503) warn "503: routed, but no instance reachable (team not up yet, ACL, or stale IP)" ;;
  *)   warn "/api/$SEG/public/ping answered '${code:-nothing}' (does the micro expose that route?)" ;;
esac
exit "$rc"
