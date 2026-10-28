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

echo "== running config matches registry/generated/platform.env =="
while IFS='=' read -r key value; do
  case "$key" in ''|\#*) continue ;; esac
  for c in api-gateway users-service; do
    if [ "$(env_of "$c" "$key")" = "$value" ]; then ok "$c has the current $key"
    else fail "$c runs an old $key: docker compose up -d"; fi
  done
done < registry/generated/platform.env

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
