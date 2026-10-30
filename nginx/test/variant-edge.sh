#!/usr/bin/env bash
# Platform edge: X-Tpi-Variant validation, cookie to header, and the same-origin cookie endpoint.
# Needs Docker; run from anywhere, it cds to the repo root.
set -euo pipefail
cd "$(dirname "$0")/../.."

NET="tpivariant-edge-$$"
cleanup() { docker rm -f "$NET-echo" "$NET-edge" >/dev/null 2>&1 || true; docker network rm "$NET" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker network create "$NET" >/dev/null
docker run -d --name "$NET-echo" --network "$NET" \
  --network-alias api-gateway --network-alias webapp --network-alias grafana --network-alias garage \
  -v "$PWD/nginx/test/echo.js:/echo/echo.js:ro" node:22-alpine node /echo/echo.js >/dev/null
docker run -d --name "$NET-edge" --network "$NET" -p 127.0.0.1::3000 \
  -e WEBAPP_PORT=8080 -e MESH_ADDRESS=mesh-fixture.invalid \
  -v "$PWD/nginx/default.conf.template:/etc/nginx/templates/default.conf.template:ro" \
  -v "$PWD/nginx/proxy-common.inc:/etc/nginx/conf.d/proxy-common.inc:ro" nginx:1.27-alpine >/dev/null
BASE="http://127.0.0.1:$(docker port "$NET-edge" 3000/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 60); do curl -fs "$BASE/healthz" >/dev/null 2>&1 && break; sleep 0.5; done
curl -fs "$BASE/healthz" >/dev/null || { echo "FAIL edge did not start"; docker logs "$NET-edge" | tail -20; exit 1; }

fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
upstream_variant() { grep -i '^x-tpi-variant:' | sed 's/^[^:]*: *//' | tr -d '\r' | paste -sd'|' -; }
upstream_cookie() { grep -i '^cookie:' | sed 's/^[^:]*: *//' | tr -d '\r'; }
names() { cut -d: -f1 | sort | paste -sd, -; }
ignored_flag() { curl -s -o /dev/null -D - "$@" | grep -i '^x-tpi-variant-ignored:' | sed 's/^[^:]*: *//' | tr -d '\r'; }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
setcookie() { curl -s -o /dev/null -D - "$@" | grep -i '^set-cookie:' | sed 's/^[^:]*: *//' | tr -d '\r'; }
H24="$(printf 'a%.0s' $(seq 24))"; H25="$(printf 'a%.0s' $(seq 25))"

# Parity: nothing changes for traffic without header or cookie.
check "no header, no cookie: nothing reaches the upstream" "" "$(curl -s "$BASE/api/x" | upstream_variant)"
check "no header, no cookie: original header set" "Accept,Host,User-Agent,X-Forwarded-For,X-Forwarded-Host,X-Forwarded-Proto,X-Real-IP" \
  "$(curl -s "$BASE/api/x" | names)"
check "no header: not flagged" "" "$(ignored_flag "$BASE/api/x")"
check "the Cookie header still reaches the upstream" "fu_at=abc; theme=dark" "$(curl -s -H 'Cookie: fu_at=abc; theme=dark' "$BASE/api/x" | upstream_cookie)"

# The header.
for v in "ramiro" "a" "$H24" "ramiro,martina" "a,b,c,d,e"; do
  check "valid header [$v] passes intact" "$v" "$(curl -s -H "X-Tpi-Variant: $v" "$BASE/api/x" | upstream_variant)"
  check "valid header [$v] not flagged" "" "$(ignored_flag -H "X-Tpi-Variant: $v" "$BASE/api/x")"
done
check "valid header on /.well-known too" "ramiro" "$(curl -s -H 'X-Tpi-Variant: ramiro' "$BASE/.well-known/jwks.json" | upstream_variant)"
for v in "RAMIRO" "ramiro, qa" "ra miro" "$H25" "a,b,c,d,e,f" "-a" "a-" "a,,b" "a_b"; do
  check "invalid header [$v] dropped" "" "$(curl -s -H "X-Tpi-Variant: $v" "$BASE/api/x" | upstream_variant)"
  check "invalid header [$v] flagged" "invalid" "$(ignored_flag -H "X-Tpi-Variant: $v" "$BASE/api/x")"
done
check "two header lines dropped" "" "$(curl -s -H 'X-Tpi-Variant: ramiro' -H 'X-Tpi-Variant: martina' "$BASE/api/x" | upstream_variant)"
check "two header lines flagged" "invalid" "$(ignored_flag -H 'X-Tpi-Variant: ramiro' -H 'X-Tpi-Variant: martina' "$BASE/api/x")"

# The cookie.
check "cookie becomes the header" "ramiro" "$(curl -s -b 'tpi_variant=ramiro' "$BASE/api/x" | upstream_variant)"
check "multi-hint cookie" "ramiro,martina" "$(curl -s -b 'tpi_variant=ramiro,martina' "$BASE/api/x" | upstream_variant)"
check "invalid cookie is ignored" "" "$(curl -s -b 'tpi_variant=RAMIRO' "$BASE/api/x" | upstream_variant)"
check "invalid cookie is not flagged" "" "$(ignored_flag -b 'tpi_variant=RAMIRO' "$BASE/api/x")"
check "explicit header beats the cookie" "martina" "$(curl -s -b 'tpi_variant=ramiro' -H 'X-Tpi-Variant: martina' "$BASE/api/x" | upstream_variant)"
check "invalid header falls back to the cookie" "ramiro" "$(curl -s -b 'tpi_variant=ramiro' -H 'X-Tpi-Variant: BAD' "$BASE/api/x" | upstream_variant)"
check "invalid header with a cookie is still flagged" "invalid" "$(ignored_flag -b 'tpi_variant=ramiro' -H 'X-Tpi-Variant: BAD' "$BASE/api/x")"

# The cookie endpoint: POST with the custom header, answered by nginx itself. A browser on plain HTTP sends no Sec-Fetch-Site.
SET='X-Tpi-Variant-Set: 1'
COOKIE="tpi_variant=ramiro; Path=/; Max-Age=3600; HttpOnly; SameSite=Lax"
check "POST with the header and same-origin sets the cookie" "204 $COOKIE" \
  "$(code -X POST -H "$SET" -H 'Sec-Fetch-Site: same-origin' "$BASE/api/__variant/ramiro") $(setcookie -X POST -H "$SET" -H 'Sec-Fetch-Site: same-origin' "$BASE/api/__variant/ramiro")"
check "POST with the header and no Sec-Fetch-Site (plain-HTTP browser) sets the cookie" "204 $COOKIE" \
  "$(code -X POST -H "$SET" "$BASE/api/__variant/ramiro") $(setcookie -X POST -H "$SET" "$BASE/api/__variant/ramiro")"
for site in none cross-site same-site; do
  check "POST with the header but Sec-Fetch-Site $site refused, no cookie" "403 " \
    "$(code -X POST -H "$SET" -H "Sec-Fetch-Site: $site" "$BASE/api/__variant/ramiro") $(setcookie -X POST -H "$SET" -H "Sec-Fetch-Site: $site" "$BASE/api/__variant/ramiro")"
done
check "POST same-origin without the header refused (a form or a link)" "403 " \
  "$(code -X POST -H 'Sec-Fetch-Site: same-origin' "$BASE/api/__variant/ramiro") $(setcookie -X POST -H 'Sec-Fetch-Site: same-origin' "$BASE/api/__variant/ramiro")"
check "POST with nothing refused" "403 " "$(code -X POST "$BASE/api/__variant/ramiro") $(setcookie -X POST "$BASE/api/__variant/ramiro")"
check "the header value must be 1" "403 " "$(code -X POST -H 'X-Tpi-Variant-Set: 0' "$BASE/api/__variant/ramiro") $(setcookie -X POST -H 'X-Tpi-Variant-Set: 0' "$BASE/api/__variant/ramiro")"
check "GET on a valid name refused" "405" "$(code -H "$SET" "$BASE/api/__variant/ramiro")"
check "POST with a space" "404" "$(code -X POST -H "$SET" "$BASE/api/__variant/Ra%20Miro")"
check "POST with upper case" "404" "$(code -X POST -H "$SET" "$BASE/api/__variant/RAMIRO")"
check "POST with six hints" "404" "$(code -X POST -H "$SET" "$BASE/api/__variant/a,b,c,d,e,f")"
check "path traversal" "400" "$(code -X POST --path-as-is -H "$SET" "$BASE/api/__variant/../x")"
check "clear with the header removes the cookie" "204 tpi_variant=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax" \
  "$(code -H "$SET" "$BASE/api/__variant/clear") $(setcookie -H "$SET" "$BASE/api/__variant/clear")"
check "clear without the header is refused" "403 " "$(code "$BASE/api/__variant/clear") $(setcookie "$BASE/api/__variant/clear")"
check "clear from another site is refused" "403 " "$(code -H "$SET" -H 'Sec-Fetch-Site: cross-site' "$BASE/api/__variant/clear") $(setcookie -H "$SET" -H 'Sec-Fetch-Site: cross-site' "$BASE/api/__variant/clear")"
check "status shows the active value" "ramiro" "$(curl -s -b 'tpi_variant=ramiro' "$BASE/api/__variant/status" | tr -d '\n')"
check "status is empty without a cookie" "" "$(curl -s "$BASE/api/__variant/status" | tr -d '\n')"
check "the endpoint never reaches the upstream" "" "$(curl -s -X POST -H "$SET" "$BASE/api/__variant/ramiro" | head -c 100)"

exit "$fail"
