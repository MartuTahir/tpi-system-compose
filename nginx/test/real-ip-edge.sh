#!/usr/bin/env bash
# Platform edge: the visitor's address from CF-Connecting-IP, honoured only for connections from a Docker network.
# Needs Docker; run from anywhere, it cds to the repo root.
set -euo pipefail
cd "$(dirname "$0")/../.."

NET="tpirealip-edge-$$"
OUT="$NET-out"
cleanup() { docker rm -f "$NET-echo" "$NET-edge" >/dev/null 2>&1 || true; docker network rm "$NET" "$OUT" >/dev/null 2>&1 || true; }
trap cleanup EXIT

# One network inside 172.16.0.0/12 (trusted) and one outside it (not trusted).
docker network create --subnet 172.29.77.0/24 "$NET" >/dev/null
docker network create --subnet 198.51.100.0/24 "$OUT" >/dev/null
docker run -d --name "$NET-echo" --network "$NET" \
  --network-alias api-gateway --network-alias webapp --network-alias grafana --network-alias garage \
  -v "$PWD/nginx/test/echo.js:/echo/echo.js:ro" node:22-alpine node /echo/echo.js >/dev/null
docker run -d --name "$NET-edge" --network "$NET" --network-alias edge -p 127.0.0.1::3000 -e WEBAPP_PORT=8080 \
  -v "$PWD/nginx/default.conf.template:/etc/nginx/templates/default.conf.template:ro" \
  -v "$PWD/nginx/proxy-common.inc:/etc/nginx/conf.d/proxy-common.inc:ro" nginx:1.27-alpine >/dev/null
docker network connect --alias edge "$OUT" "$NET-edge"
BASE="http://127.0.0.1:$(docker port "$NET-edge" 3000/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 60); do curl -fs "$BASE/healthz" >/dev/null 2>&1 && break; sleep 0.5; done
curl -fs "$BASE/healthz" >/dev/null || { echo "FAIL edge did not start"; docker logs "$NET-edge" | tail -20; exit 1; }

fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
# <network> <header-line or ""> -> the upstream's view of one header, fetched from a container on that network.
upstream() {
  local network="$1" header="$2" name="$3" args=()
  [ -n "$header" ] && args=(--header="$header")
  docker run --rm --network "$network" node:22-alpine wget -qO- "${args[@]}" http://edge:3000/api/x \
    | grep -i "^$name:" | sed 's/^[^:]*: *//' | tr -d '\r' | paste -sd'|' -
}
VISITOR=203.0.113.7

check "docker network: the visitor's address becomes X-Real-IP" "$VISITOR" "$(upstream "$NET" "CF-Connecting-IP: $VISITOR" X-Real-IP)"
check "docker network: and the only X-Forwarded-For entry" "$VISITOR" "$(upstream "$NET" "CF-Connecting-IP: $VISITOR" X-Forwarded-For)"
check "docker network: an IPv6 visitor works too" "2001:db8::7" "$(upstream "$NET" "CF-Connecting-IP: 2001:db8::7" X-Real-IP)"
check "docker network: no header keeps the connection address" "172.29.77" "$(upstream "$NET" "" X-Real-IP | cut -d. -f1-3)"
check "docker network: a malformed header keeps the connection address" "172.29.77" \
  "$(upstream "$NET" "CF-Connecting-IP: not-an-ip" X-Real-IP | cut -d. -f1-3)"
check "outside the Docker ranges: the header is ignored" "198.51.100" \
  "$(upstream "$OUT" "CF-Connecting-IP: $VISITOR" X-Real-IP | cut -d. -f1-3)"
check "outside the Docker ranges: X-Forwarded-For is the connection address too" "198.51.100" \
  "$(upstream "$OUT" "CF-Connecting-IP: $VISITOR" X-Forwarded-For | cut -d. -f1-3)"

exit "$fail"
