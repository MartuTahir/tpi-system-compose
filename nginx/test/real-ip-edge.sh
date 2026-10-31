#!/usr/bin/env bash
# Platform edge: the visitor's address from CF-Connecting-IP, honoured only from the edge gateway.
# Needs Docker; run from anywhere, it cds to the repo root.
set -euo pipefail
cd "$(dirname "$0")/../.."

# The template trusts the production gateway; here that role is played by a fixed address on a throwaway network.
GATEWAY_IN_TEMPLATE=172.25.0.1
TRUSTED=192.0.2.10     # the peer standing in for the gateway
OTHER=192.0.2.11       # same network and subnet, not the gateway
[ "$(grep -c "set_real_ip_from $GATEWAY_IN_TEMPLATE;" nginx/default.conf.template)" = 1 ] \
  || { echo "FAIL the template must trust exactly $GATEWAY_IN_TEMPLATE"; exit 1; }

NET="tpirealip-edge-$$"
OUT="$NET-out"
WORK="$(mktemp -d ./.ci-tmp.realip.XXXXXX)"
cleanup() { docker rm -f "$NET-echo" "$NET-edge" >/dev/null 2>&1 || true; docker network rm "$NET" "$OUT" >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT
sed "s/set_real_ip_from $GATEWAY_IN_TEMPLATE;/set_real_ip_from $TRUSTED;/" nginx/default.conf.template > "$WORK/default.conf.template"

docker network create --subnet 192.0.2.0/24 "$NET" >/dev/null
docker network create --subnet 198.51.100.0/24 "$OUT" >/dev/null
docker run -d --name "$NET-echo" --network "$NET" \
  --network-alias api-gateway --network-alias webapp --network-alias grafana --network-alias garage \
  -v "$PWD/nginx/test/echo.js:/echo/echo.js:ro" node:22-alpine node /echo/echo.js >/dev/null
docker run -d --name "$NET-edge" --network "$NET" --network-alias edge -p 127.0.0.1::3000 \
  -e WEBAPP_PORT=8080 -e MESH_ADDRESS=mesh-fixture.invalid \
  -v "$PWD/$WORK/default.conf.template:/etc/nginx/templates/default.conf.template:ro" \
  -v "$PWD/nginx/proxy-common.inc:/etc/nginx/conf.d/proxy-common.inc:ro" nginx:1.27-alpine >/dev/null
docker network connect --alias edge "$OUT" "$NET-edge"
BASE="http://127.0.0.1:$(docker port "$NET-edge" 3000/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 60); do curl -fs "$BASE/healthz" >/dev/null 2>&1 && break; sleep 0.5; done
curl -fs "$BASE/healthz" >/dev/null || { echo "FAIL edge did not start"; docker logs "$NET-edge" | tail -20; exit 1; }

fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
# <network> <ip or ""> <header line or ""> <name> -> the upstream's view of one header, fetched from a container.
upstream() {
  local network="$1" ip="$2" header="$3" name="$4" args=() ipargs=()
  [ -n "$header" ] && args=(--header="$header")
  [ -n "$ip" ] && ipargs=(--ip "$ip")
  docker run --rm --network "$network" "${ipargs[@]}" node:22-alpine wget -qO- "${args[@]}" http://edge:3000/api/x \
    | grep -i "^$name:" | sed 's/^[^:]*: *//' | tr -d '\r' | paste -sd'|' -
}
VISITOR=203.0.113.7
FORGED=198.51.100.66

check "the gateway: the visitor's address becomes X-Real-IP" "$VISITOR" "$(upstream "$NET" $TRUSTED "CF-Connecting-IP: $VISITOR" X-Real-IP)"
check "the gateway: and the only X-Forwarded-For entry" "$VISITOR" "$(upstream "$NET" $TRUSTED "CF-Connecting-IP: $VISITOR" X-Forwarded-For)"
check "the gateway: an IPv6 visitor is kept" "2001:db8::7" "$(upstream "$NET" $TRUSTED "CF-Connecting-IP: 2001:db8::7" X-Real-IP)"
check "the gateway: no header keeps the connection address" "$TRUSTED" "$(upstream "$NET" $TRUSTED "" X-Real-IP)"
check "the gateway: a malformed header keeps the connection address" "$TRUSTED" \
  "$(upstream "$NET" $TRUSTED "CF-Connecting-IP: not-an-ip" X-Real-IP)"
check "another container on the same network and range: a forged header is ignored" "$OTHER" \
  "$(upstream "$NET" $OTHER "CF-Connecting-IP: $FORGED" X-Real-IP)"
check "another container on the same network and range: X-Forwarded-For is its own address" "$OTHER" \
  "$(upstream "$NET" $OTHER "CF-Connecting-IP: $FORGED" X-Forwarded-For)"
check "outside the Docker ranges: the header is ignored" "198.51.100" \
  "$(upstream "$OUT" "" "CF-Connecting-IP: $VISITOR" X-Real-IP | cut -d. -f1-3)"

exit "$fail"
