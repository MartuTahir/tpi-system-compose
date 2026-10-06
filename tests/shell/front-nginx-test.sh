#!/usr/bin/env bash
# Tests the edge config the template ships for a local front (team/front-nginx) and the warning
# front-variant.sh gives when a front still has an older one. The file checks need no daemon; the
# nginx -t check runs when a daemon is there.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
CONF="$REPO/team/front-nginx/default.conf"
INC="$REPO/team/front-nginx/proxy-common.inc"
FRONT="$REPO/team/front-variant.sh"
FIXTURE="$REPO/tests/fixtures/local-front"
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
contains() { grep -c -F -e "$2" <<< "$1"; }
# block <file> <header>: the lines of one location, from its header to the closing brace at four spaces.
block() { awk -v h="$2" 'index($0, h) { on = 1 } on { print } on && /^    }$/ { exit }' "$1"; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The two files exist and carry the routes and timeouts the local front needs.
check "files: default.conf is shipped" "1" "$( [ -f "$CONF" ] && echo 1 || echo 0)"
check "files: proxy-common.inc is shipped" "1" "$( [ -f "$INC" ] && echo 1 || echo 0)"
conf="$(cat "$CONF")"
check "storage: the upstream to Garage" "1" "$(contains "$conf" 'upstream platform_s3 {')"
check "storage: the origin rewrite in /api/" "1" "$(contains "$conf" 'sub_filter "http://tpi-plataforma.tail767776.ts.net:3900" "$scheme://$http_host/_s3";')"
s3="$(block "$CONF" 'location /_s3/ {')"
check "storage: the /_s3/ location exists" "1" "$( [ -n "$s3" ] && echo 1 || echo 0)"
check "storage: only GET, HEAD and PUT" "1" "$(contains "$s3" 'if ($request_method !~ ^(GET|HEAD|PUT)$) {')"
check "storage: the signed host is sent" "1" "$(contains "$s3" 'proxy_set_header Host tpi-plataforma.tail767776.ts.net:3900;')"
check "storage: the request target is kept byte for byte" "1" "$(contains "$s3" 'rewrite ^ $request_uri;')"
check "storage: Cookie is not forwarded" "1" "$(contains "$s3" 'proxy_set_header Cookie "";')"
check "storage: Authorization is not forwarded" "1" "$(contains "$s3" 'proxy_set_header Authorization "";')"
check "storage: the query is never logged" "1" "$(contains "$s3" 'access_log off;')"
check "streams: a regex location for /stream" "1" "$(contains "$conf" 'location ~ ^/api/.+/stream {')"
check "streams: one hour and no buffering" "2" \
  "$(( $(contains "$(block "$CONF" 'location ~ ^/api/.+/stream {')" 'proxy_read_timeout 1h;') + $(contains "$(block "$CONF" 'location ~ ^/api/.+/stream {')" 'proxy_buffering off;') ))"
check "hot reload: the front location keeps the socket for an hour" "1" \
  "$(contains "$(block "$CONF" 'location / {')" 'proxy_read_timeout 1h;')"
check "hot reload: the API keeps the short timeout" "1" \
  "$(contains "$(block "$CONF" 'location /api/ {')" 'proxy_read_timeout 30s;')"
check "include: no timeout is set in the shared include" "0" \
  "$(grep -v '^[[:space:]]*#' "$INC" | grep -c -E 'proxy_(read|send)_timeout')"
check "include: the upgrade headers are there" "2" \
  "$(grep -c -E '^proxy_set_header (Connection|Upgrade) ' "$INC")"
check "no secret placeholder in the shipped files" "0" "$(cat "$CONF" "$INC" | grep -c -i 'tsk[e]y')"

# nginx accepts the pair (the tailnet name only has to resolve, so pin it).
if docker info >/dev/null 2>&1; then
  out="$(docker run --rm --add-host tpi-plataforma.tail767776.ts.net:127.0.0.1 \
    -v "$CONF:/etc/nginx/conf.d/default.conf:ro" -v "$INC:/etc/nginx/conf.d/proxy-common.inc:ro" \
    nginx:1.27-alpine nginx -t 2>&1)"; rc=$?
  check "nginx -t accepts the shipped pair" "0" "$rc"
  check "nginx -t says the test is successful" "1" "$(contains "$out" 'test is successful')"
else
  echo "skip nginx -t: no docker daemon"
fi

# front-variant.sh warns about an older edge config, and stays quiet about the shipped one.
d="$work/front"; cp -R "$FIXTURE" "$d"
out="$(bash "$FRONT" "$d" status 2>&1)"
check "warning: an older default.conf is flagged" "1" "$(contains "$out" 'Aviso: el nginx/default.conf de este front es de una versión vieja')"
check "warning: it names the catalogue entry" "1" "$(contains "$out" 'local-front-through-tailscale-mesh (skillhub)')"
check "warning: it says to overwrite both files and recreate" "1" "$(contains "$out" 'Sobrescribí nginx/default.conf y nginx/proxy-common.inc')"
check "warning: it points at the copy in the template" "1" "$(contains "$out" '.tpi/platform/front-nginx/')"
cp "$CONF" "$d/nginx/default.conf"; cp "$INC" "$d/nginx/proxy-common.inc"
out="$(bash "$FRONT" "$d" status 2>&1)"
check "warning: the shipped pair raises none" "0" "$(contains "$out" 'Aviso:')"
out="$(bash "$FRONT" "$d" on --name moito --no-start 2>&1)"; rc=$?
check "on: works over the shipped pair" "0" "$rc"
check "on: the variant include is the shipped include plus the hint" "1" \
  "$(diff <(cat "$d/nginx/proxy-common.inc") <(sed '$d' "$d/nginx/proxy-common.variant.inc") >/dev/null && echo 1 || echo 0)"
check "on: no warning over the shipped pair" "0" "$(contains "$out" 'Aviso:')"

exit "$fail"
