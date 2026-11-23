#!/usr/bin/env bash
# Teacher Git launcher scripts carry the one-use bootstrap in the query string. Both edge topologies
# in this repo must forward that query untouched while keeping it out of the access and error logs
# of exactly those two routes. Needs Docker; run from anywhere, it cds to the repo root.
set -euo pipefail
cd "$(dirname "$0")/../.."

WORK="$(mktemp -d ./.ci-tmp.teachergitlauncher.XXXXXX)"
CONTAINERS=()
NETWORKS=()
cleanup() {
  for c in "${CONTAINERS[@]}"; do docker rm -f "$c" >/dev/null 2>&1 || true; done
  for n in "${NETWORKS[@]}"; do docker network rm "$n" >/dev/null 2>&1 || true; done
  rm -rf "$WORK"
}
trap cleanup EXIT
cat > "$WORK/echo.js" <<'JS'
const http = require('node:http');
http.createServer((req, res) => {
  if (req.url.includes('probe=abort')) {
    req.socket.destroy();
    return;
  }
  const body = JSON.stringify({method: req.method, url: req.url, accept: req.headers.accept || null});
  const headers = {
    'Content-Type': 'text/plain; charset=utf-8',
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff',
    'Content-Length': Buffer.byteLength(body),
  };
  const probe = req.url.includes('probe=status418');
  if (probe) headers['X-Fixture-Response'] = 'keep';
  res.writeHead(probe ? 418 : 200, headers);
  res.end(body);
}).listen(8080, '0.0.0.0');
JS

fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
contains() { grep -c -F -e "$1" "$2" || true; }
at_least_one() { if [ "$(contains "$1" "$2")" -ge 1 ]; then echo 1; else echo 0; fi; }
field() { tr -d '\r' < "$1" | grep -i "^$2:" | sed 's/^[^:]*: *//' | paste -sd'|' -; }
fetch() { local dir="$1"; shift; curl -sS -o "$dir/body" -D "$dir/headers" -w '%{http_code}' "$@"; }

start_echo() {
  local net="$1" name="$1-echo"
  docker network create "$net" >/dev/null
  NETWORKS+=("$net")
  docker run -d --name "$name" --network "$net" --memory=256m --memory-swap=512m --cpus=0.5 \
    --network-alias echo --network-alias api-gateway --network-alias webapp \
    --network-alias grafana --network-alias garage \
    -v "$PWD/$WORK/echo.js:/echo.js:ro" node:22-alpine node /echo.js >/dev/null
  CONTAINERS+=("$name")
}

wait_edge() {
  local base="$1" name="$2"
  for _ in $(seq 60); do curl -fs "$base/healthz" >/dev/null 2>&1 && break; sleep 0.5; done
  curl -fs "$base/healthz" >/dev/null || { echo "FAIL $name did not start"; docker logs "$name" | tail -20; exit 1; }
  docker exec "$name" nginx -t
}

CANARY="tpicanary$(date +%s)$$"
NEAR_CANARY="tpicanarynear$(date +%s)$$"
PS="/api/practical-challenge/public/teacher-git/clone.ps1"
SH="/api/practical-challenge/public/teacher-git/clone.sh"
PS_URL="$PS?bootstrap_code=$CANARY"
SH_URL="$SH?bootstrap_code=$CANARY"
NEAR_URL="$PS.bak?bootstrap_code=$NEAR_CANARY"

# One phase: transport unchanged while the upstream is up, then status preserved with it down, then
# the canary must be missing from both nginx logs.
phase() {
  local label="$1" base="$2" edge="$3" dir="$WORK/$1"
  mkdir -p "$dir"
  local name url status

  for pair in "clone.ps1:$PS_URL" "clone.sh:$SH_URL"; do
    name="${pair%%:*}"
    url="${pair#*:}"
    status="$(fetch "$dir" -H 'Accept: text/plain' "$base$url")"
    check "[$label] $name keeps the upstream status" "200" "$status"
    check "[$label] $name forwards the bootstrap query untouched" "1" \
      "$(contains "\"url\":\"$url\"" "$dir/body")"
    check "[$label] $name forwards the Accept header" "1" "$(contains '"accept":"text/plain"' "$dir/body")"
    check "[$label] $name keeps the text content type" "text/plain; charset=utf-8" "$(field "$dir/headers" content-type)"
    check "[$label] $name keeps Cache-Control: no-store" "no-store" "$(field "$dir/headers" cache-control)"
    check "[$label] $name keeps X-Content-Type-Options: nosniff" "nosniff" "$(field "$dir/headers" x-content-type-options)"
  done

  # Method, response status/header and odd queries cross the edge unchanged.
  fetch "$dir" -X POST "$base$PS_URL" >/dev/null
  check "[$label] a non-GET method reaches the upstream unchanged" "1" \
    "$(contains '"method":"POST"' "$dir/body")"
  check "[$label] an upstream error status is preserved" "418" "$(fetch "$dir" "$base$PS_URL&probe=status418")"
  check "[$label] an upstream response header is preserved" "keep" "$(field "$dir/headers" x-fixture-response)"
  fetch "$dir" "$base$PS?bootstrap_code=" >/dev/null
  check "[$label] an empty bootstrap is forwarded verbatim" "1" \
    "$(contains "\"url\":\"$PS?bootstrap_code=\"" "$dir/body")"
  fetch "$dir" "$base$PS?bootstrap_code=a&bootstrap_code=b" >/dev/null
  check "[$label] a repeated bootstrap is forwarded verbatim" "1" \
    "$(contains "\"url\":\"$PS?bootstrap_code=a&bootstrap_code=b\"" "$dir/body")"

  # Aliases that nginx normalizes or Spring maps to the same two handlers must not leak either.
  local alias
  for alias in \
    "/api/practical-challenge/public/teacher-git/clone%2Eps1?bootstrap_code=$CANARY" \
    "/api/practical-challenge/public/teacher-git/clone%2Esh?bootstrap_code=$CANARY" \
    "/api/practical-challenge/public%2Fteacher-git/clone.ps1?bootstrap_code=$CANARY" \
    "/api/practical-challenge/public%2Fteacher-git/clone.sh?bootstrap_code=$CANARY" \
    "/api//practical-challenge/public/teacher-git/clone.ps1?bootstrap_code=$CANARY" \
    "/api//practical-challenge/public/teacher-git/clone.sh?bootstrap_code=$CANARY" \
    "/api;p=1/practical-challenge/public/teacher-git/clone.ps1?bootstrap_code=$CANARY" \
    "/api/practical-challenge;p=1/public/teacher-git/clone.ps1?bootstrap_code=$CANARY" \
    "/api/practical-challenge/public;p=1/teacher-git/clone.ps1?bootstrap_code=$CANARY" \
    "/api/practical-challenge/public/teacher-git;p=1/clone.ps1?bootstrap_code=$CANARY" \
    "/api;p=1/practical-challenge/public/teacher-git/clone.sh?bootstrap_code=$CANARY" \
    "/api/practical-challenge;p=1/public/teacher-git/clone.sh?bootstrap_code=$CANARY" \
    "/api/practical-challenge/public;p=1/teacher-git/clone.sh?bootstrap_code=$CANARY" \
    "/api/practical-challenge/public/teacher-git;p=1/clone.sh?bootstrap_code=$CANARY" \
    "/api/practical-challenge/public/teacher-git/clone.ps1;jsessionid=x?bootstrap_code=$CANARY" \
    "/api/practical-challenge/public/teacher-git/clone.sh;jsessionid=x?bootstrap_code=$CANARY" \
    "/api;a=1/practical-challenge;b=1/public;c=1/teacher-git;d=1/clone.ps1;e=1?bootstrap_code=$CANARY" \
    "/api;a=1/practical-challenge;b=1/public;c=1/teacher-git;d=1/clone.sh;e=1?bootstrap_code=$CANARY"; do
    fetch "$dir" "$base$alias" >/dev/null
  done

  # A deliberate socket destroy gives nginx a deterministic 502 whose error line carries the
  # request target: the text that must not contain the bootstrap.
  check "[$label] clone.ps1 still answers when the upstream fails" "502" \
    "$(fetch "$dir" "$base$PS_URL&probe=abort")"
  check "[$label] clone.sh still answers when the upstream fails" "502" \
    "$(fetch "$dir" "$base$SH_URL&probe=abort")"
  check "[$label] a look-alike path is not the protected route" "502" \
    "$(fetch "$dir" "$base$NEAR_URL&probe=abort")"
  sleep 1
  docker logs "$edge" > "$dir/edge.log" 2>&1 || true

  check "[$label] the edge logs are readable" "1" "$([ -s "$dir/edge.log" ] && echo 1 || echo 0)"
  check "[$label] the logs record the look-alike query (logging is still on)" "1" \
    "$(at_least_one "$NEAR_CANARY" "$dir/edge.log")"
  check "[$label] the bootstrap canary is absent from the edge access and error logs" "0" \
    "$(contains "$CANARY" "$dir/edge.log")"
  check "[$label] no clone.ps1 access/error line is written" "0" \
    "$(contains '/teacher-git/clone.ps1?bootstrap_code=' "$dir/edge.log")"
  check "[$label] no clone.sh access/error line is written" "0" \
    "$(contains '/teacher-git/clone.sh?bootstrap_code=' "$dir/edge.log")"
}


# Platform edge: the server block of docker-compose.yml's nginx, rendered from the template.
NET_PLATFORM="tpiteachergitlauncher-edge-platform-$$"
start_echo "$NET_PLATFORM"
ECHO_PLATFORM="$NET_PLATFORM-echo"
EDGE_PLATFORM="$NET_PLATFORM-edge"
docker run -d --name "$EDGE_PLATFORM" --network "$NET_PLATFORM" --memory=256m --memory-swap=512m --cpus=0.5 \
  -p 127.0.0.1::3000 -e WEBAPP_PORT=8080 -e MESH_ADDRESS=mesh-fixture.invalid \
  -v "$PWD/nginx/default.conf.template:/etc/nginx/templates/default.conf.template:ro" \
  -v "$PWD/nginx/proxy-common.inc:/etc/nginx/conf.d/proxy-common.inc:ro" nginx:1.27-alpine >/dev/null
CONTAINERS+=("$EDGE_PLATFORM")
BASE_PLATFORM="http://127.0.0.1:$(docker port "$EDGE_PLATFORM" 3000/tcp | head -1 | sed 's/.*://')"
wait_edge "$BASE_PLATFORM" "$EDGE_PLATFORM"
phase "platform edge" "$BASE_PLATFORM" "$EDGE_PLATFORM"
docker rm -f "$EDGE_PLATFORM" "$ECHO_PLATFORM" >/dev/null 2>&1 || true
docker network rm "$NET_PLATFORM" >/dev/null 2>&1 || true

# Local front edge: the same protection in team/front-nginx/default.conf, with the tailnet upstreams
# pointed at the disposable echo so the file runs unchanged as a fixture.
NET_FRONT="tpiteachergitlauncher-edge-front-$$"
start_echo "$NET_FRONT"
ECHO_FRONT="$NET_FRONT-echo"
EDGE_FRONT="$NET_FRONT-edge"
sed -e 's|server tpi-plataforma\.tail767776\.ts\.net:80;|server echo:8080;|' \
    -e 's|server tpi-plataforma\.tail767776\.ts\.net:3900;|server echo:8080;|' \
    team/front-nginx/default.conf > "$WORK/front.conf"
docker run -d --name "$EDGE_FRONT" --network "$NET_FRONT" --memory=256m --memory-swap=512m --cpus=0.5 \
  -p 127.0.0.1::8000 \
  -v "$PWD/$WORK/front.conf:/etc/nginx/conf.d/default.conf:ro" \
  -v "$PWD/team/front-nginx/proxy-common.inc:/etc/nginx/conf.d/proxy-common.inc:ro" \
  nginx:1.27-alpine >/dev/null
CONTAINERS+=("$EDGE_FRONT")
BASE_FRONT="http://127.0.0.1:$(docker port "$EDGE_FRONT" 8000/tcp | head -1 | sed 's/.*://')"
wait_edge "$BASE_FRONT" "$EDGE_FRONT"
phase "local front edge" "$BASE_FRONT" "$EDGE_FRONT"
docker rm -f "$EDGE_FRONT" "$ECHO_FRONT" >/dev/null 2>&1 || true
docker network rm "$NET_FRONT" >/dev/null 2>&1 || true

exit "$fail"
