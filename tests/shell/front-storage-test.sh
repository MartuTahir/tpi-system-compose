#!/usr/bin/env bash
# Tests team/front-storage.sh. The file checks need no daemon: the pieces, the markers, the backup,
# idempotence, the anchor refusal and status run against the fixture alone, with a stubbed docker
# and curl. The last section runs a real nginx -t over the result when a daemon is there.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
STORAGE="$REPO/team/front-storage.sh"
FIXTURE="$REPO/tests/fixtures/local-front"
BASE="$FIXTURE/nginx/default.conf.storage-off"
REFERENCE="$FIXTURE/nginx/default.conf.storage-on"
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
contains() { grep -c -F -e "$2" <<< "$1"; }
rc_nonzero() { [ "$1" -ne 0 ] && echo 1 || echo 0; }

# normalize: drop the markers and the two header-comment lines the reference carries. Those lines
# are cosmetic and are not one of the three pieces the script inserts, so on must not add them.
normalize() {
  grep -v -e '^# >>> tpi-front-storage$' -e '^# <<< tpi-front-storage$' "$1" |
    awk '
      index($0, "# micro, to the gateway") && index($0, "The one other") { sub(/ The one other$/, ""); print; next }
      index($0, "destination is the platform object storage (Garage)") { next }
      { print }
    '
}

work="$(mktemp -d)"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

# The stubs: the file checks never touch a daemon. `docker info` succeeds and everything returns 0
# except `ps`, which answers with an edge container only when FAKE_EDGE_RUNNING is set. The curl
# stub answers FAKE_HTTP_CODE and records the URL so status can be checked without a network.
fakebin="$work/bin"; mkdir -p "$fakebin"
cat > "$fakebin/docker" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "${DOCKER_CALLS:?}"
for a in "$@"; do
  if [ "$a" = ps ]; then [ -n "${FAKE_EDGE_RUNNING:-}" ] && echo "edge-id"; exit 0; fi
done
exit 0
STUB
chmod +x "$fakebin/docker"
cat > "$fakebin/curl" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "${CURL_CALLS:?}"
printf '%s' "${FAKE_HTTP_CODE:-000}"
STUB
chmod +x "$fakebin/curl"
calls="$work/docker-calls"; curl_calls="$work/curl-calls"
run() { : > "$calls"; : > "$curl_calls"; PATH="$fakebin:$PATH" DOCKER_CALLS="$calls" CURL_CALLS="$curl_calls" "$@"; }

# The fixtures: the edge config of a local front without the pieces, and the reference with them.
check "fixture: the base file has no storage pieces" "0" "$(grep -c -F -e 'platform_s3' -e 'location /_s3/' "$BASE")"
check "fixture: the base file has no marker" "0" "$(grep -c -F 'tpi-front-storage' "$BASE")"
check "fixture: the reference has the upstream" "1" "$(grep -c -F 'upstream platform_s3' "$REFERENCE")"
check "fixture: the reference has the location" "1" "$(grep -c -F 'location /_s3/' "$REFERENCE")"
check "fixture: the reference has the sub_filter" "1" "$(grep -c -F '/_s3"' "$REFERENCE")"

# Usage and a front without the edge config.
out="$(bash "$STORAGE" 2>&1)"; rc=$?
check "usage: no arguments is an error" "2" "$rc"
d0="$work/no-conf"; cp -R "$FIXTURE" "$d0"; rm "$d0/nginx/default.conf"
out="$(run bash "$STORAGE" "$d0" on 2>&1)"; rc=$?
check "on: a front without default.conf is refused" "1" "$(rc_nonzero "$rc")"
check "on: the refusal names the file" "1" "$(contains "$out" 'Falta')"

# on: the three pieces, the markers, the backup and the reference match.
d="$work/front"; cp -R "$FIXTURE" "$d"; cp "$BASE" "$d/nginx/default.conf"
out="$(run bash "$STORAGE" "$d" on 2>&1)"; rc=$?
check "on: exits 0" "0" "$rc"
check "on: says it added the pieces" "1" "$(contains "$out" 'agregué las tres piezas')"
check "on: writes the backup" "1" "$( [ -f "$d/nginx/default.conf.pre-storage" ] && echo 1 || echo 0)"
check "on: the backup is the original" "1" "$(cmp -s "$d/nginx/default.conf.pre-storage" "$BASE" && echo 1 || echo 0)"
check "on: three start marks" "3" "$(grep -c -F -x '# >>> tpi-front-storage' "$d/nginx/default.conf")"
check "on: three end marks" "3" "$(grep -c -F -x '# <<< tpi-front-storage' "$d/nginx/default.conf")"
normalize "$d/nginx/default.conf" > "$work/on.got"
normalize "$REFERENCE" > "$work/reference"
check "on: equals the reference (markers and the cosmetic header lines aside)" "1" \
  "$(cmp -s "$work/on.got" "$work/reference" && echo 1 || echo 0)"

# Idempotence: a second on changes nothing and says so.
cp "$d/nginx/default.conf" "$work/on.run1"
out="$(run bash "$STORAGE" "$d" on 2>&1)"; rc=$?
check "on twice: exits 0" "0" "$rc"
check "on twice: says there is nothing to do" "1" "$(contains "$out" 'Ya está')"
check "on twice: the file does not change" "1" "$(cmp -s "$work/on.run1" "$d/nginx/default.conf" && echo 1 || echo 0)"
echo sentinel >> "$d/nginx/default.conf.pre-storage"

# off: byte for byte, idempotent, and the backup is only written the first time.
out="$(run bash "$STORAGE" "$d" off 2>&1)"; rc=$?
check "off: exits 0" "0" "$rc"
check "off: restores the fixture byte for byte" "1" "$(cmp -s "$d/nginx/default.conf" "$BASE" && echo 1 || echo 0)"
out="$(run bash "$STORAGE" "$d" off 2>&1)"; rc=$?
check "off twice: exits 0" "0" "$rc"
check "off twice: says there is nothing to remove" "1" "$(contains "$out" 'no hay nada que quitar')"
run bash "$STORAGE" "$d" on >/dev/null 2>&1
check "backup: not overwritten on a later on" "1" "$(grep -c -x 'sentinel' "$d/nginx/default.conf.pre-storage")"

# A file that already carries the pieces by hand is left alone.
dm="$work/manual"; cp -R "$FIXTURE" "$dm"; cp "$REFERENCE" "$dm/nginx/default.conf"
out="$(run bash "$STORAGE" "$dm" on 2>&1)"; rc=$?
check "manual: on exits 0" "0" "$rc"
check "manual: on says it is already there" "1" "$(contains "$out" 'Ya está')"
check "manual: on does not duplicate" "1" "$(cmp -s "$dm/nginx/default.conf" "$REFERENCE" && echo 1 || echo 0)"
out="$(run bash "$STORAGE" "$dm" off 2>&1)"; rc=$?
check "manual: off exits 0" "0" "$rc"
check "manual: off does not touch them" "1" "$(contains "$out" 'no las toco')"
check "manual: off leaves the file alone" "1" "$(cmp -s "$dm/nginx/default.conf" "$REFERENCE" && echo 1 || echo 0)"

# A file the script does not recognize: no anchor for the location, no backup, no change.
da="$work/anchor"; cp -R "$FIXTURE" "$da"
cat > "$da/nginx/default.conf" <<'EOF'
upstream platform_edge {
    server tpi-plataforma.tail767776.ts.net:80;
    keepalive 32;
}

server {
    listen 8000;

    location /api/ {
        proxy_pass http://platform_edge;
        include /etc/nginx/conf.d/proxy-common.inc;
        proxy_set_header Host tpi-plataforma.tail767776.ts.net;
        proxy_read_timeout 30s;
        proxy_send_timeout 30s;
    }
}
EOF
cp "$da/nginx/default.conf" "$work/anchor.before"
out="$(run bash "$STORAGE" "$da" on 2>&1)"; rc=$?
check "anchor: exits with an error" "1" "$(rc_nonzero "$rc")"
check "anchor: does not modify the file" "1" "$(cmp -s "$work/anchor.before" "$da/nginx/default.conf" && echo 1 || echo 0)"
check "anchor: names the missing location anchor" "1" "$(contains "$out" 'location /.well-known/ o, si no está, location /')"
check "anchor: points at the skill" "1" "$(contains "$out" 'sección "Object storage" de la skill local-front-through-tailscale-mesh')"
check "anchor: writes no backup" "0" "$( [ -e "$da/nginx/default.conf.pre-storage" ] && echo 1 || echo 0)"

# Unbalanced marks are never half-edited.
du="$work/unbalanced"; cp -R "$FIXTURE" "$du"
{ printf '# >>> tpi-front-storage\n'; cat "$BASE"; } > "$du/nginx/default.conf"
cp "$du/nginx/default.conf" "$work/unbalanced.before"
out="$(run bash "$STORAGE" "$du" on 2>&1)"; rc=$?
check "marks: an unbalanced file is refused" "1" "$(rc_nonzero "$rc")"
check "marks: the refusal mentions the marks" "1" "$(contains "$out" 'marcas de front-storage.sh están desbalanceadas')"
check "marks: the file is untouched" "1" "$(cmp -s "$work/unbalanced.before" "$du/nginx/default.conf" && echo 1 || echo 0)"

# A stopped front: a throwaway nginx -t, no compose command.
dd="$work/down"; cp -R "$FIXTURE" "$dd"; cp "$BASE" "$dd/nginx/default.conf"
out="$(run bash "$STORAGE" "$dd" on 2>&1)"; rc=$?
check "down on: exits 0" "0" "$rc"
check "down on: validates with a throwaway nginx" "1" "$(grep -c -F 'run --rm --add-host tpi-plataforma.tail767776.ts.net:127.0.0.1' "$calls")"
check "down on: touches no container" "0" "$(grep -c -E 'up -d|exec -T' "$calls")"
check "down on: says the front was not running" "1" "$(contains "$out" 'no estaba corriendo')"

# A running front: nginx -t inside the edge and only the edge recreated, with the dev overlay
# when .env defines FE_DIR. The variant overlay front-variant.sh may have left is kept too.
dr="$work/running"; cp -R "$FIXTURE" "$dr"; cp "$BASE" "$dr/nginx/default.conf"; printf 'FE_DIR=/tmp/fe\n' > "$dr/.env"
out="$(run env FAKE_EDGE_RUNNING=1 bash "$STORAGE" "$dr" on 2>&1)"; rc=$?
check "running on: exits 0" "0" "$rc"
check "running on: validates with nginx -t in the edge" "1" \
  "$(grep -c -F 'compose -f docker-compose.yml -f docker-compose.dev.yml exec -T edge nginx -t' "$calls")"
check "running on: recreates only the edge" "1" \
  "$(grep -c -F 'compose -f docker-compose.yml -f docker-compose.dev.yml up -d --force-recreate --no-deps edge' "$calls")"
check "running on: says the edge was recreated" "1" "$(contains "$out" 'recreé el edge')"
out="$(run env FAKE_EDGE_RUNNING=1 bash "$STORAGE" "$dr" off 2>&1)"; rc=$?
check "running off: exits 0" "0" "$rc"
check "running off: recreates only the edge" "1" \
  "$(grep -c -F 'compose -f docker-compose.yml -f docker-compose.dev.yml up -d --force-recreate --no-deps edge' "$calls")"
check "running off: runs no nginx -t" "0" "$(grep -c 'exec -T edge nginx -t' "$calls")"
check "running off: restores the fixture" "1" "$(cmp -s "$dr/nginx/default.conf" "$BASE" && echo 1 || echo 0)"
dv="$work/variant"; cp -R "$FIXTURE" "$dv"; cp "$BASE" "$dv/nginx/default.conf"; : > "$dv/docker-compose.variant.yml"
run env FAKE_EDGE_RUNNING=1 bash "$STORAGE" "$dv" on >/dev/null 2>&1
check "running on: keeps the variant overlay it finds" "1" \
  "$(grep -c -F 'compose -f docker-compose.yml -f docker-compose.variant.yml up -d --force-recreate --no-deps edge' "$calls")"

# status: the pieces and the /_s3/ code, with LOCAL_PORT from .env.
ds="$work/status"; cp -R "$FIXTURE" "$ds"; cp "$BASE" "$ds/nginx/default.conf"; printf 'LOCAL_PORT=8123\n' > "$ds/.env"
out="$(run bash "$STORAGE" "$ds" status 2>&1)"
check "status: no pieces" "1" "$(contains "$out" 'Piezas de storage en nginx/default.conf: no.')"
check "status: a stopped edge is reported" "1" "$(contains "$out" 'El edge no está corriendo')"
out="$(run env FAKE_EDGE_RUNNING=1 FAKE_HTTP_CODE=403 bash "$STORAGE" "$ds" status 2>&1)"
check "status 403: reaches the shared Garage" "1" "$(contains "$out" 'el front llega al Garage compartido')"
check "status: uses LOCAL_PORT from .env" "1" "$(grep -c -F 'http://localhost:8123/_s3/' "$curl_calls")"
out="$(run env FAKE_EDGE_RUNNING=1 FAKE_HTTP_CODE=000 bash "$STORAGE" "$ds" status 2>&1)"
check "status 000: the sidecar does not reach :3900" "1" "$(contains "$out" 'el sidecar no llega al Garage :3900')"
out="$(run env FAKE_EDGE_RUNNING=1 FAKE_HTTP_CODE=504 bash "$STORAGE" "$ds" status 2>&1)"
check "status 504: the sidecar does not reach :3900" "1" "$(contains "$out" 'el sidecar no llega al Garage :3900')"
run bash "$STORAGE" "$ds" on >/dev/null 2>&1
out="$(run bash "$STORAGE" "$ds" status 2>&1)"
check "status: the pieces are there" "1" "$(contains "$out" 'Piezas de storage en nginx/default.conf: sí (las puso front-storage.sh).')"

# The interlock with front-variant.sh: its on and status point at front-storage.sh while the edge
# has no /_s3, and stay quiet once the pieces are there.
dw="$work/variant-warning"; cp -R "$FIXTURE" "$dw"
out="$(bash "$REPO/team/front-variant.sh" "$dw" on --name moito --no-start 2>&1)"
check "front-variant on: warns about the missing /_s3" "1" "$(contains "$out" '.tpi/platform/front-storage.sh')"
out="$(bash "$REPO/team/front-variant.sh" "$dw" status 2>&1)"
check "front-variant status: warns about the missing /_s3" "1" "$(contains "$out" '.tpi/platform/front-storage.sh')"
cp "$REFERENCE" "$dw/nginx/default.conf"
out="$(bash "$REPO/team/front-variant.sh" "$dw" status 2>&1)"
check "front-variant status: quiet once /_s3 is there" "0" "$(contains "$out" 'front-storage.sh')"

# The real thing: nginx -t over the result, with the fixture's proxy-common.inc. The compose file
# is renamed in the copy so no command can ever land on the owner's front-local project.
if docker info >/dev/null 2>&1; then
  dz="$work/docker"; cp -R "$FIXTURE" "$dz"; cp "$BASE" "$dz/nginx/default.conf"
  sed 's/^name: front-local$/name: tpist-storage-test/' "$dz/docker-compose.yml" > "$work/dz.yml" && mv "$work/dz.yml" "$dz/docker-compose.yml"
  out="$(bash "$STORAGE" "$dz" on 2>&1)"; rc=$?
  check "docker: on exits 0" "0" "$rc"
  normalize "$dz/nginx/default.conf" > "$work/docker.got"
  check "docker: the result equals the reference" "1" "$(cmp -s "$work/docker.got" "$work/reference" && echo 1 || echo 0)"
  docker run --rm --add-host tpi-plataforma.tail767776.ts.net:127.0.0.1 \
    -v "$dz/nginx/default.conf:/etc/nginx/conf.d/default.conf:ro" \
    -v "$FIXTURE/nginx/proxy-common.inc:/etc/nginx/conf.d/proxy-common.inc:ro" \
    nginx:1.27-alpine nginx -t >/dev/null 2>&1
  check "docker: nginx -t accepts the result" "0" "$?"
  bash "$STORAGE" "$dz" off >/dev/null 2>&1
  check "docker: off restores the fixture" "1" "$(cmp -s "$dz/nginx/default.conf" "$BASE" && echo 1 || echo 0)"
else
  echo "SKIP no docker daemon (the nginx -t over the result needs one)"
fi

exit "$fail"
