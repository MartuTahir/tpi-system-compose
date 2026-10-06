#!/usr/bin/env bash
# ./front-storage.sh <local-front-dir> on|off|status
# Puts the shared object storage (Garage on the tailnet) behind the local front's edge: the
# `upstream platform_s3`, the sub_filter that rewrites the presigned URLs to /_s3, and the /_s3/
# location. The pieces are the ones the local-front-through-tailscale-mesh skill documents under
# "Object storage". There is no local Garage: the front reaches the shared one through its sidecar.
# The script marks each piece, so `off` takes back exactly what it added.
set -euo pipefail

usage() { echo "usage: $0 <local-front-dir> on|off|status" >&2; exit 2; }

[ "$#" -eq 2 ] || usage
dir="$1"; action="$2"
case "$action" in on|off|status) ;; *) usage ;; esac
[ -d "$dir" ] || { echo "No existe el directorio '$dir'." >&2; exit 2; }
dir="$(cd "$dir" && pwd)"
compose="$dir/docker-compose.yml"
conf="$dir/nginx/default.conf"
common="$dir/nginx/proxy-common.inc"
backup="$conf.pre-storage"

[ -f "$conf" ] || { echo "Falta $conf: pasá el directorio del front local (skill local-front-through-tailscale-mesh)." >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

begin_mark='# >>> tpi-front-storage'
end_mark='# <<< tpi-front-storage'

# The three pieces, verbatim from the skill, each wrapped in its own pair of markers. In the first
# and third blocks the blank line that sets the piece apart from its neighbours lives inside the
# marked region, so `off` gives the original file back byte for byte.
piece_a="$(cat <<'EOF'
# >>> tpi-front-storage

# Object storage (Garage) on the tailnet: the host:port the platform and every micro put in the
# presigned URLs (S3_PUBLIC_ENDPOINT). Keep it in sync, here and in the two sub_filter / Host lines
# below, if the platform moves.
upstream platform_s3 {
    server tpi-plataforma.tail767776.ts.net:3900;
    keepalive 8;
}
# <<< tpi-front-storage
EOF
)"

piece_b="$(cat <<'EOF'
# >>> tpi-front-storage
        # Presigned storage URLs are signed for the tailnet name, which a browser outside the mesh
        # cannot resolve, and the bucket CORS allows only the platform origin. Rewrite just that
        # origin to this same front, so the browser uploads and downloads same-origin through
        # /_s3/ below. The path and the query - what the signature covers - are left untouched.
        # sub_filter only sees uncompressed bodies, so ask the upstream for plain JSON.
        proxy_set_header Accept-Encoding "";
        sub_filter_types application/json application/problem+json;
        sub_filter_once off;
        sub_filter "http://tpi-plataforma.tail767776.ts.net:3900" "$scheme://$http_host/_s3";
# <<< tpi-front-storage
EOF
)"

piece_c="$(cat <<'EOF'
# >>> tpi-front-storage
    # Storage bytes for the browser: /_s3/<bucket>/<key>?<signature> is forwarded to Garage as
    # /<bucket>/<key>?<signature>. Garage checks the SigV4 signature against the Host header, the
    # encoded path and the query, so: send the exact host:port the URL was signed with, and forward
    # the request target as the browser sent it (rewrite from $request_uri keeps it byte for byte;
    # a plain `proxy_pass .../;` would decode and re-encode the path first). Cookie and
    # Authorization never go to storage, only the signature authorizes it, and the query - which
    # carries that signature - is never logged. Raise client_max_body_size if you upload more.
    location /_s3/ {
        if ($request_method !~ ^(GET|HEAD|PUT)$) {
            return 405;
        }
        rewrite ^ $request_uri;
        rewrite ^/_s3/(.*) /$1 break;
        return 400;
        proxy_pass http://platform_s3$uri;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host tpi-plataforma.tail767776.ts.net:3900;
        proxy_set_header Origin "";
        proxy_set_header Referer "";
        proxy_set_header Cookie "";
        proxy_set_header Authorization "";
        client_max_body_size 128m;
        proxy_request_buffering off;
        proxy_buffering off;
        proxy_connect_timeout 5s;
        proxy_read_timeout 120s;
        proxy_send_timeout 120s;
        access_log off;
    }

# <<< tpi-front-storage
EOF
)"

# has_pieces <file>: the three signatures that say the front already reaches the shared Garage,
# whether the pieces carry this script's markers or were added by hand.
has_pieces() {
  grep -q -F 'platform_s3' "$1" \
    && grep -q -F 'location /_s3/' "$1" \
    && grep -q -F '/_s3"' "$1"
}

marks_balanced() {
  [ "$(grep -c -F "$begin_mark" "$1" || true)" = "$(grep -c -F "$end_mark" "$1" || true)" ]
}

# strip_marks <file>: drop every marked region, endpoints included.
strip_marks() {
  awk -v b="$begin_mark" -v e="$end_mark" '
    $0 ~ ("^[[:space:]]*" b "[[:space:]]*$") { skip = 1; next }
    $0 ~ ("^[[:space:]]*" e "[[:space:]]*$") { skip = 0; next }
    !skip
  ' "$1"
}

# Anchors: the line after which (or before which) each piece goes. Empty output means the file is
# not the one the skill generates.
anchor_upstream_end() {
  awk '
    /^[[:space:]]*upstream[[:space:]]+platform_edge[[:space:]]*\{/ { inblk = 1; next }
    inblk && /^[[:space:]]*\}[[:space:]]*$/ { print NR; exit }
  ' "$1"
}

anchor_api_host() {
  awk '
    /^[[:space:]]*location[[:space:]]+\/api\/[[:space:]]*\{/ { inblk = 1; next }
    inblk && /^[[:space:]]*\}[[:space:]]*$/ { exit }
    inblk && /^[[:space:]]*proxy_set_header[[:space:]]+Host[[:space:]]+tpi-plataforma\.tail767776\.ts\.net;[[:space:]]*$/ { print NR; exit }
  ' "$1"
}

anchor_well_known() {
  awk '/^[[:space:]]*location[[:space:]]+\/\.well-known\/[[:space:]]*\{/ { print NR; exit }' "$1"
}

anchor_root() {
  awk '/^[[:space:]]*location[[:space:]]+\/[[:space:]]*\{/ { print NR; exit }' "$1"
}

missing_anchors() {
  echo "No modifiqué nada: este nginx/default.conf no es el que arma la skill local-front-through-tailscale-mesh." >&2
  echo "Anclas que no encontré:" >&2
  [ -n "$an1" ] || echo "  - el cierre del upstream platform_edge (ahí va el upstream platform_s3);" >&2
  [ -n "$an2" ] || echo "  - la línea 'proxy_set_header Host tpi-plataforma.tail767776.ts.net;' dentro de location /api/ (ahí va el sub_filter);" >&2
  [ -n "$an3" ] || echo "  - location /.well-known/ o, si no está, location / (ahí va el location /_s3/);" >&2
  cat >&2 <<'EOF'
Agregá las tres piezas a mano siguiendo la sección "Object storage" de la skill local-front-through-tailscale-mesh:
  1. junto a los otros upstreams: upstream platform_s3 { server tpi-plataforma.tail767776.ts.net:3900; keepalive 8; }
  2. dentro de location /api/, después del proxy_set_header Host: proxy_set_header Accept-Encoding ""; sub_filter_types application/json application/problem+json; sub_filter_once off; sub_filter "http://tpi-plataforma.tail767776.ts.net:3900" "$scheme://$http_host/_s3";
  3. dentro del mismo server, antes de location /.well-known/: el location /_s3/ completo de la skill.
EOF
}

front_running() {
  [ -f "$compose" ] || return 1
  ( cd "$dir" && docker compose -f docker-compose.yml ps -q edge 2>/dev/null | grep -q . )
}

docker_usable() { command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; }

# compose_files: sets `files` to the base file plus the dev overlay when .env defines FE_DIR and
# plus the variant overlay front-variant.sh may have left, without reading or printing other values.
compose_files() {
  files=(-f docker-compose.yml)
  if [ -f "$dir/.env" ]; then
    local fe_dir
    fe_dir="$(sed -n 's/^FE_DIR=[[:space:]]*//p' "$dir/.env" | tail -n 1 | tr -d '\r')"
    fe_dir="$(printf '%s' "$fe_dir" | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'\$//")"
    if [ -n "${fe_dir//[[:space:]]/}" ]; then files+=(-f docker-compose.dev.yml); fi
  fi
  if [ -f "$dir/docker-compose.variant.yml" ]; then files+=(-f docker-compose.variant.yml); fi
}

# validate_with_nginx: nginx -t on the file on disk through a throwaway container, for when the
# front is not running. The upstream hostnames only have to resolve, so pin the tailnet name.
validate_with_nginx() {
  docker run --rm --add-host tpi-plataforma.tail767776.ts.net:127.0.0.1 \
    -v "$conf:/etc/nginx/conf.d/default.conf:ro" \
    -v "$common:/etc/nginx/conf.d/proxy-common.inc:ro" \
    nginx:1.27-alpine nginx -t
}

# local_port: LOCAL_PORT from .env when it has one, 8000 otherwise. No other value is read.
local_port() {
  local value port
  port=8000
  if [ -f "$dir/.env" ]; then
    value="$(sed -n 's/^LOCAL_PORT=[[:space:]]*//p' "$dir/.env" | tail -n 1 | tr -d '\r')"
    value="$(printf '%s' "$value" | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'\$//")"
    if [ -n "$value" ]; then port="$value"; fi
  fi
  printf '%s\n' "$port"
}

if [ "$action" = on ]; then
  if has_pieces "$conf"; then
    echo "Ya está: nginx/default.conf tiene las tres piezas y el front local llega al Garage compartido. No toqué nada."
    exit 0
  fi
  if ! marks_balanced "$conf"; then
    echo "Las marcas de front-storage.sh están desbalanceadas en $conf: revisá el archivo a mano. No toqué nada." >&2
    exit 2
  fi
  src="$conf"
  if grep -q -F "$begin_mark" "$conf"; then
    strip_marks "$conf" > "$tmp/stripped"
    src="$tmp/stripped"
  fi
  an1="$(anchor_upstream_end "$src")"
  an2="$(anchor_api_host "$src")"
  an3="$(anchor_well_known "$src")"
  [ -n "$an3" ] || an3="$(anchor_root "$src")"
  if [ -z "$an1" ] || [ -z "$an2" ] || [ -z "$an3" ]; then
    missing_anchors
    exit 2
  fi
  awk -v pa="$piece_a" -v pb="$piece_b" -v pc="$piece_c" \
      -v ia="$an1" -v ib="$an2" -v ic="$an3" '
    {
      if (NR == ic) print pc
      print
      if (NR == ia) print pa
      if (NR == ib) print pb
    }
  ' "$src" > "$tmp/candidate"
  if ! has_pieces "$tmp/candidate" || [ "$(grep -c -F "$begin_mark" "$tmp/candidate" || true)" -ne 3 ]; then
    echo "No pude insertar las tres piezas: el archivo cambió de una forma que no esperaba. No toqué nada." >&2
    exit 1
  fi
  backed=0
  if [ ! -f "$backup" ]; then cp "$conf" "$backup"; backed=1; fi
  cp "$conf" "$tmp/before"
  cat "$tmp/candidate" > "$conf"
  if front_running; then
    compose_files
    if ! out="$( ( cd "$dir" && docker compose "${files[@]}" exec -T edge nginx -t ) 2>&1 )"; then
      cat "$tmp/before" > "$conf"
      printf '%s\n' "$out" >&2
      echo "El nginx -t del edge falló con el archivo nuevo: lo dejé como estaba." >&2
      exit 2
    fi
    ( cd "$dir" && docker compose "${files[@]}" up -d --force-recreate --no-deps edge >/dev/null )
    echo "Listo: agregué las tres piezas a nginx/default.conf y recreé el edge. El front local ya llega al Garage compartido por /_s3/."
  else
    if docker_usable && [ -f "$common" ]; then
      if ! out="$(validate_with_nginx 2>&1)"; then
        cat "$tmp/before" > "$conf"
        printf '%s\n' "$out" >&2
        echo "El nginx -t del archivo nuevo falló: lo dejé como estaba." >&2
        exit 2
      fi
    fi
    echo "Listo: agregué las tres piezas a nginx/default.conf. El front no estaba corriendo: las va a tomar al levantarlo."
  fi
  if [ "$backed" -eq 1 ]; then echo "Guardé el original en nginx/default.conf.pre-storage."; fi
  exit 0
fi

if [ "$action" = off ]; then
  if ! grep -q -F "$begin_mark" "$conf" && ! grep -q -F "$end_mark" "$conf"; then
    if has_pieces "$conf"; then
      echo "Las piezas de storage están pero sin las marcas de front-storage.sh (las agregaste a mano): no las toco."
    else
      echo "No hay piezas de storage en nginx/default.conf: no hay nada que quitar."
    fi
    exit 0
  fi
  if ! marks_balanced "$conf"; then
    echo "Las marcas de front-storage.sh están desbalanceadas en $conf: revisá el archivo a mano. No toqué nada." >&2
    exit 2
  fi
  strip_marks "$conf" > "$tmp/stripped"
  cat "$tmp/stripped" > "$conf"
  if front_running; then
    compose_files
    ( cd "$dir" && docker compose "${files[@]}" up -d --force-recreate --no-deps edge >/dev/null )
    echo "Quité las piezas de storage y recreé el edge: el front ya no usa /_s3/."
  else
    echo "Quité las piezas de storage. El front no estaba corriendo: no lo levanté."
  fi
  exit 0
fi

# status
if has_pieces "$conf"; then
  if grep -q -F "$begin_mark" "$conf" || grep -q -F "$end_mark" "$conf"; then
    if marks_balanced "$conf"; then
      echo "Piezas de storage en nginx/default.conf: sí (las puso front-storage.sh)."
    else
      echo "Piezas de storage en nginx/default.conf: sí, pero las marcas están desbalanceadas; volvé a correr 'on'."
    fi
  else
    echo "Piezas de storage en nginx/default.conf: sí (agregadas a mano: front-storage.sh no las puede quitar)."
  fi
else
  if grep -q -F "$begin_mark" "$conf"; then
    echo "Piezas de storage en nginx/default.conf: incompletas (hay marcas pero faltan piezas); volvé a correr 'on'."
  else
    echo "Piezas de storage en nginx/default.conf: no."
  fi
fi
if front_running; then
  port="$(local_port)"
  code="$(curl -s -o /dev/null -m 5 -w '%{http_code}' "http://localhost:$port/_s3/" || true)"
  case "$code" in
    403) echo "GET http://localhost:$port/_s3/ -> 403: el front llega al Garage compartido." ;;
    000) echo "GET http://localhost:$port/_s3/ -> sin respuesta (timeout): el sidecar no llega al Garage :3900 (ACL o sidecar caído)." ;;
    502|504) echo "GET http://localhost:$port/_s3/ -> $code: el sidecar no llega al Garage :3900 (ACL o sidecar caído)." ;;
    *) echo "GET http://localhost:$port/_s3/ -> $code (esperaba 403)." ;;
  esac
else
  echo "El edge no está corriendo: no pude probar /_s3/."
fi
exit 0
