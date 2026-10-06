#!/usr/bin/env bash
# Tests team/front-variant.sh. Everything but the last section needs no daemon: the generated files,
# the overlay render, the refusals, status and the start/stop decisions run with the fixture alone.
# The last section checks the header through a real nginx when a daemon is there.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
FRONT="$REPO/team/front-variant.sh"
FIXTURE="$REPO/tests/fixtures/local-front"
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
contains() { grep -c -F -e "$2" <<< "$1"; }
rc_nonzero() { [ "$1" -ne 0 ] && echo 1 || echo 0; }

work="$(mktemp -d)"
net="tpifv-$$-net"; echo_c="tpifv-$$-echo"; edge_c="tpifv-$$-edge"
cleanup() {
  docker rm -f "$echo_c" "$edge_c" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

# The fixture: the local-front files front-variant.sh was written against, without key material.
check "fixture: no key token placeholder" "0" "$(grep -r -i -l 'tsk[e]y' "$FIXTURE" 2>/dev/null | wc -l)"
check "fixture: no .env" "0" "$( [ -e "$FIXTURE/.env" ] && echo 1 || echo 0)"
check "fixture: every forwarding location includes proxy-common.inc" "4" \
  "$(contains "$(cat "$FIXTURE/nginx/default.conf")" 'include /etc/nginx/conf.d/proxy-common.inc;')"
check "fixture: the edge service is there" "1" "$(grep -c '^  edge:' "$FIXTURE/docker-compose.yml")"

# A refused name writes nothing.
d="$work/front"; cp -R "$FIXTURE" "$d"
out="$(bash "$FRONT" "$d" on --name Ramiro --no-start 2>&1)"; rc=$?
check "on: an invalid name is refused" "1" "$(rc_nonzero "$rc")"
check "on: the refusal names the variant" "1" "$(contains "$out" 'no sirve para una variante')"
check "on: a refused name writes nothing" "0" "$(ls "$d/nginx/proxy-common.variant.inc" "$d/docker-compose.variant.yml" 2>/dev/null | wc -l)"

# on --no-start generates the include and the overlay and leaves the original alone.
out="$(bash "$FRONT" "$d" on --name moito --no-start 2>&1)"; rc=$?
check "on: exits 0" "0" "$rc"
check "on: says the variant name" "1" "$(contains "$out" 'Tu variante se llama moito.')"
check "on: tells how another micro joins" "1" "$(contains "$out" 'APP_VARIANT=moito')"
check "on: writes the variant include" "1" "$( [ -f "$d/nginx/proxy-common.variant.inc" ] && echo 1 || echo 0)"
check "on: writes the overlay" "1" "$( [ -f "$d/docker-compose.variant.yml" ] && echo 1 || echo 0)"
check "on: the include is the original plus one line" "1" \
  "$(diff <(cat "$d/nginx/proxy-common.inc") <(sed '$d' "$d/nginx/proxy-common.variant.inc") >/dev/null && echo 1 || echo 0)"
check "on: the hint line is last" "1" "$(grep -c '^proxy_set_header X-Tpi-Variant "moito";$' "$d/nginx/proxy-common.variant.inc")"
check "on: the original is byte-identical" "1" "$(cmp -s "$d/nginx/proxy-common.inc" "$FIXTURE/nginx/proxy-common.inc" && echo 1 || echo 0)"

# The overlay merges into the edge service: same target, variant source, read only.
envfile="$work/test.env"
printf 'WEBAPP_IMAGE=img\nTS_HOSTNAME=group-00-frontend-x\nTS_AUTHKEY=x\nLOCAL_PORT=8000\n' > "$envfile"
cfg="$(cd "$d" && docker compose --env-file "$envfile" -f docker-compose.yml -f docker-compose.variant.yml config 2>&1)"
check "overlay: the edge mounts the variant include" "1" "$(contains "$cfg" "source: $d/nginx/proxy-common.variant.inc")"
check "overlay: the mount is on the edge service" "1" "$(contains "$(sed -n '/^  edge:/,/^  [a-z]/p' <<< "$cfg")" 'proxy-common.variant.inc')"
check "overlay: one mount for the shared include" "1" "$(contains "$cfg" 'target: /etc/nginx/conf.d/proxy-common.inc')"
check "overlay: the original include mount is replaced" "0" "$(contains "$cfg" "source: $d/nginx/proxy-common.inc")"
check "overlay: the mount is read only" "1" \
  "$(contains "$(grep -A2 "source: $d/nginx/proxy-common.variant.inc" <<< "$cfg")" 'read_only: true')"

# Repeating on gives the same files.
cp "$d/nginx/proxy-common.variant.inc" "$work/inc.run1"; cp "$d/docker-compose.variant.yml" "$work/overlay.run1"
bash "$FRONT" "$d" on --name moito --no-start >/dev/null 2>&1
check "on: repeating it gives the same include" "1" "$(cmp -s "$work/inc.run1" "$d/nginx/proxy-common.variant.inc" && echo 1 || echo 0)"
check "on: repeating it gives the same overlay" "1" "$(cmp -s "$work/overlay.run1" "$d/docker-compose.variant.yml" && echo 1 || echo 0)"

# Without --name the environment decides; status reads it back.
out="$(APP_VARIANT=martina bash "$FRONT" "$d" on --no-start 2>&1)"
check "on: without --name it uses APP_VARIANT" "1" "$(contains "$out" 'Tu variante se llama martina.')"
out="$(bash "$FRONT" "$d" status 2>&1)"
check "status: names the active variant" "1" "$(contains "$out" 'martina')"

# off removes both files, is idempotent and leaves the original alone.
bash "$FRONT" "$d" off --no-start >/dev/null 2>&1
check "off: removes the overlay" "0" "$( [ -e "$d/docker-compose.variant.yml" ] && echo 1 || echo 0)"
check "off: removes the include" "0" "$( [ -e "$d/nginx/proxy-common.variant.inc" ] && echo 1 || echo 0)"
check "off: the original is byte-identical" "1" "$(cmp -s "$d/nginx/proxy-common.inc" "$FIXTURE/nginx/proxy-common.inc" && echo 1 || echo 0)"
bash "$FRONT" "$d" off --no-start >/dev/null 2>&1; rc=$?
check "off: repeating it exits 0" "0" "$rc"
out="$(bash "$FRONT" "$d" status 2>&1)"
check "status: none without generated files" "1" "$(contains "$out" 'No hay variante activa')"

# The guard: an include that already carries the variant line is never a source.
d2="$work/generated-source"; cp -R "$FIXTURE" "$d2"
{ cat "$d2/nginx/proxy-common.inc"; echo 'proxy_set_header X-Tpi-Variant "x";'; } > "$d2/nginx/keep" && mv "$d2/nginx/keep" "$d2/nginx/proxy-common.inc"
out="$(bash "$FRONT" "$d2" on --name moito --no-start 2>&1)"; rc=$?
check "on: refuses an include that is already generated" "1" "$(rc_nonzero "$rc")"
check "on: explains the generated-include guard" "1" "$(contains "$out" 'ya parece un archivo generado')"

# The start and stop paths, decided by .env and by whether the front is running (stub docker).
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
calls="$work/docker-calls"

d3="$work/no-env"; cp -R "$FIXTURE" "$d3"; : > "$calls"
PATH="$fakebin:$PATH" DOCKER_CALLS="$calls" bash "$FRONT" "$d3" on --name moito >/dev/null 2>&1
check "on: starts the stack without .env" "1" "$(grep -c -F 'compose -f docker-compose.yml -f docker-compose.variant.yml up -d' "$calls")"
check "on: no dev overlay without FE_DIR" "0" "$(grep -c 'docker-compose.dev.yml' "$calls")"

d4="$work/dev-env"; cp -R "$FIXTURE" "$d4"; printf 'FE_DIR=/tmp/fe\n' > "$d4/.env"; : > "$calls"
PATH="$fakebin:$PATH" DOCKER_CALLS="$calls" bash "$FRONT" "$d4" on --name moito >/dev/null 2>&1
check "on: adds the dev overlay when FE_DIR has a value" "1" "$(grep -c -F 'compose -f docker-compose.yml -f docker-compose.dev.yml -f docker-compose.variant.yml up -d' "$calls")"

d5="$work/empty-fe"; cp -R "$FIXTURE" "$d5"; printf 'FE_DIR=\n' > "$d5/.env"; : > "$calls"
PATH="$fakebin:$PATH" DOCKER_CALLS="$calls" bash "$FRONT" "$d5" on --name moito >/dev/null 2>&1
rc=$?
check "on: an empty FE_DIR (the env.example default) does not abort the script" "0" "$rc"
check "on: an empty FE_DIR still starts the stack" "1" "$(grep -c -F 'compose -f docker-compose.yml -f docker-compose.variant.yml up -d' "$calls")"
check "on: an empty FE_DIR is no dev overlay" "0" "$(grep -c 'docker-compose.dev.yml' "$calls")"

d5b="$work/empty-fe-off"; cp -R "$FIXTURE" "$d5b"; printf 'FE_DIR=\n' > "$d5b/.env"; bash "$FRONT" "$d5b" on --name moito --no-start >/dev/null 2>&1; : > "$calls"
PATH="$fakebin:$PATH" DOCKER_CALLS="$calls" FAKE_EDGE_RUNNING=1 bash "$FRONT" "$d5b" off >/dev/null 2>&1
rc=$?
check "off: an empty FE_DIR does not abort the script" "0" "$rc"
check "off: an empty FE_DIR still reapplies a running front" "1" "$(grep -c 'up -d' "$calls")"

# A running front must pick up a new name: the include is a single-file bind mount, which keeps the inode it was
# created with, and nginx reads its includes once. Only recreating the edge container makes the change real.
d9="$work/rename-running"; cp -R "$FIXTURE" "$d9"; : > "$calls"
PATH="$fakebin:$PATH" DOCKER_CALLS="$calls" FAKE_EDGE_RUNNING=1 bash "$FRONT" "$d9" on --name uno >/dev/null 2>&1
PATH="$fakebin:$PATH" DOCKER_CALLS="$calls" FAKE_EDGE_RUNNING=1 bash "$FRONT" "$d9" on --name dos >/dev/null 2>&1
check "on: a running front has its edge recreated, and only the edge" "2" \
  "$(grep -c -F 'compose -f docker-compose.yml -f docker-compose.variant.yml up -d --force-recreate --no-deps edge' "$calls")"
check "on: the include on disk has the new name" "1" "$(grep -c '^proxy_set_header X-Tpi-Variant "dos";$' "$d9/nginx/proxy-common.variant.inc")"
: > "$calls"
PATH="$fakebin:$PATH" DOCKER_CALLS="$calls" bash "$FRONT" "$d9" on --name tres >/dev/null 2>&1
check "on: a stopped front is started whole, not just its edge" "0" "$(grep -c -e '--force-recreate' "$calls")"
check "on: a stopped front gets a plain up" "1" "$(grep -c -F 'compose -f docker-compose.yml -f docker-compose.variant.yml up -d' "$calls")"

d6="$work/off-stopped"; cp -R "$FIXTURE" "$d6"; bash "$FRONT" "$d6" on --no-start >/dev/null 2>&1; : > "$calls"
out="$(PATH="$fakebin:$PATH" DOCKER_CALLS="$calls" bash "$FRONT" "$d6" off 2>&1)"
check "off: does not start a stopped front" "0" "$(grep -c 'up -d' "$calls")"
check "off: says it did not start it" "1" "$(contains "$out" 'no estaba corriendo')"

d7="$work/off-running"; cp -R "$FIXTURE" "$d7"; bash "$FRONT" "$d7" on --no-start >/dev/null 2>&1; : > "$calls"
PATH="$fakebin:$PATH" DOCKER_CALLS="$calls" FAKE_EDGE_RUNNING=1 bash "$FRONT" "$d7" off >/dev/null 2>&1
check "off: re-ups a running front without the overlay, recreating the edge" "1" "$(grep -c -F 'compose -f docker-compose.yml up -d --force-recreate --no-deps edge' "$calls")"
check "off: that up does not carry the variant overlay" "0" "$(grep -c 'docker-compose.variant.yml' "$calls")"

# The header through a real nginx: the generated include goes on the edge, an echo upstream answers
# with the X-Tpi-Variant it received. Skipped, honestly, when there is no daemon.
if docker info >/dev/null 2>&1; then
  d8="$work/docker"; cp -R "$FIXTURE" "$d8"
  bash "$FRONT" "$d8" on --name moito --no-start >/dev/null 2>&1
  docker network create "$net" >/dev/null
  docker run -d --name "$echo_c" --network "$net" --network-alias platform-edge \
    -v "$FIXTURE/echo.conf:/etc/nginx/conf.d/default.conf:ro" nginx:1.27-alpine >/dev/null
  sed 's#server tpi-plataforma.tail767776.ts.net:80;#server platform-edge:80;#' "$d8/nginx/default.conf" > "$work/default.conf"
  docker run -d --name "$edge_c" --network "$net" -p 127.0.0.1::8000 \
    -v "$work/default.conf:/etc/nginx/conf.d/default.conf:ro" \
    -v "$d8/nginx/proxy-common.variant.inc:/etc/nginx/conf.d/proxy-common.inc:ro" nginx:1.27-alpine >/dev/null
  port="$(docker port "$edge_c" 8000/tcp | head -1 | sed 's/.*://')"
  for _ in $(seq 40); do curl -fs "http://127.0.0.1:$port/healthz" >/dev/null 2>&1 && break; sleep 0.5; done
  seen() { curl -s "$@" | tr -d '\r' | grep -o 'x-tpi-variant=[a-z0-9-]*' | cut -d= -f2; }
  check "docker: /api/ goes out with the variant" "moito" "$(seen "http://127.0.0.1:$port/api/course/public/ping")"
  check "docker: /.well-known/ goes out with the variant" "moito" "$(seen "http://127.0.0.1:$port/.well-known/jwks.json")"
  check "docker: a header the client sends is replaced" "moito" "$(seen -H 'X-Tpi-Variant: martina' "http://127.0.0.1:$port/api/course/public/ping")"
else
  echo "SKIP no docker daemon (the nginx header test needs one)"
fi

exit "$fail"
