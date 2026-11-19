#!/bin/sh
# Network isolation check for mcp-service. Read-only; it only opens TCP connections and reads `docker inspect`.
#
#   In the MCP's network namespace (the Tailscale sidecar shares it with the app, whose image has no shell):
#     docker exec -i mcp-service-mesh sh -s < scripts/verify-mcp-isolation.sh
#   Without a sidecar (local stacks), from a throwaway container that joins the MCP's namespace:
#     docker run --rm -i --network container:<mcp container> busybox:1.37-musl sh -s < scripts/verify-mcp-isolation.sh
#   On the host, structural checks only (networks, neighbours, published ports):
#     sh scripts/verify-mcp-isolation.sh --host
#
# Expected: the gateway answers on :8080; EVERYTHING else is unreachable: Eureka (:8761), Kafka (:9092, LAN
# :9095), Redis (:6379), MySQL/Postgres (:3306/:5432), users-service direct (:8082), the gateway's management
# port (:8081), Vault (:8200) and the app and management port of every other micro, by Docker name, MagicDNS
# name, tailnet name and LAN address. A name that does not resolve counts as unreachable; on a stack where names
# do not resolve (local), pass container addresses in INTERNAL_TARGETS so the proof does not rest on DNS.
#
# Environment: MCP_CONTAINER, MCP_SIDECAR (host mode); GATEWAY_URL, TAILNET_SUFFIX, LAN_HOSTS,
# EXTRA_FORBIDDEN_HOSTS, CONNECT_TIMEOUT; INTERNAL_TARGETS (space separated host:port:label; replaces the
# default platform-internals table); ALLOWED_NEIGHBOURS (host mode, names that may share a network with the MCP).
set -u

rc=0
ok()   { echo "OK    $1"; }
fail() { echo "FAIL  $1"; rc=1; }

MCP_CONTAINER="${MCP_CONTAINER:-mcp-service}"
MCP_SIDECAR="${MCP_SIDECAR:-mcp-service-mesh}"
ALLOWED_NEIGHBOURS="${ALLOWED_NEIGHBOURS:-api-gateway tailscale mesh-edge}"

if [ "${1:-}" = "--host" ]; then
  command -v docker >/dev/null 2>&1 || { echo "FAIL  docker is required for --host"; exit 1; }
  echo "== structure =="
  docker inspect --type container -f '{{.Id}}' "$MCP_CONTAINER" >/dev/null 2>&1 || { echo "FAIL  container $MCP_CONTAINER not found"; exit 1; }
  owner="$MCP_CONTAINER"
  if docker inspect --type container -f '{{.Id}}' "$MCP_SIDECAR" >/dev/null 2>&1; then
    owner="$MCP_SIDECAR"
    mode="$(docker inspect --type container -f '{{.HostConfig.NetworkMode}}' "$MCP_CONTAINER")"
    if [ "$mode" = "container:$(docker inspect --type container -f '{{.Id}}' "$MCP_SIDECAR")" ]; then
      ok "$MCP_CONTAINER shares the namespace of $MCP_SIDECAR"
    else
      fail "$MCP_CONTAINER network mode is '$mode', expected the namespace of $MCP_SIDECAR"
    fi
  else
    echo "no sidecar $MCP_SIDECAR: the MCP container owns its namespace"
  fi
  nets="$(docker inspect --type container -f '{{range $k, $v := .NetworkSettings.Networks}}{{println $k}}{{end}}' "$owner" | sed '/^$/d')"
  echo "networks of $owner: $(echo "$nets" | tr '\n' ' ')"
  # One private network, and none of the platform networks (tpi-*, which also hold Eureka, Kafka, Redis, databases).
  if echo "$nets" | grep -Eq '(^|_)tpi-(edge|users|data|front|monitoring|notifications|mcp)$|^tpi-plataforma_'; then
    fail "$owner is attached to a platform network"
  elif [ "$(echo "$nets" | wc -l)" -ne 1 ]; then
    fail "$owner is attached to more than one network"
  else
    ok "$owner is attached to a single private network"
  fi
  # Nobody but the gateway (or the mesh stand-in) may share that network: no Eureka, Kafka, Redis, database, micro.
  for net in $nets; do
    for neighbour in $(docker network inspect -f '{{range .Containers}}{{println .Name}}{{end}}' "$net" | sed '/^$/d'); do
      [ "$neighbour" = "$owner" ] || [ "$neighbour" = "$MCP_CONTAINER" ] && continue
      allowed=0
      for name in $ALLOWED_NEIGHBOURS; do
        case "$neighbour" in *"$name"*) allowed=1 ;; esac
      done
      if [ "$allowed" -eq 1 ]; then ok "neighbour on $net: $neighbour (allowed)"; else fail "neighbour on $net: $neighbour"; fi
    done
  done
  for c in "$MCP_CONTAINER" "$owner"; do
    published="$(docker inspect --type container -f '{{json .NetworkSettings.Ports}}' "$c" | grep -c 'HostPort' || true)"
    if [ "$published" = "0" ]; then ok "$c publishes no ports"; else fail "$c publishes host ports"; fi
  done
  exit "$rc"
fi

CONNECT_TIMEOUT="${CONNECT_TIMEOUT:-3}"
TAILNET_SUFFIX="${TAILNET_SUFFIX:-tail767776.ts.net}"
GATEWAY_URL="${GATEWAY_URL:-http://tpi-plataforma.${TAILNET_SUFFIX}:8080}"
LAN_HOSTS="${LAN_HOSTS:-192.168.10.101 192.168.10.102}"
EXTRA_FORBIDDEN_HOSTS="${EXTRA_FORBIDDEN_HOSTS:-}"
RESULTS="$(mktemp -d)"
trap 'rm -rf "$RESULTS"' EXIT

# <service id>:<app port>; the management port is the next one.
FORBIDDEN_SERVICES="course-service:8086 theoretical-challenge-service:8088 engine-challenge-service:8096 practical-challenge-service:8094"

# Platform internals the MCP never needs, as host:port:label (the default table; INTERNAL_TARGETS replaces it).
if [ -z "${INTERNAL_TARGETS:-}" ]; then
  INTERNAL_TARGETS=""
  for host in "tpi-plataforma.${TAILNET_SUFFIX}" $LAN_HOSTS; do
    for entry in 8761:eureka 9092:kafka 9095:kafka-lan 6379:redis 3306:mysql 5432:postgres 8082:users-direct \
                 8081:gateway-management 8200:vault; do
      INTERNAL_TARGETS="$INTERNAL_TARGETS $host:${entry%%:*}:${entry#*:}"
    done
  done
  for entry in eureka:8761:eureka event-bus:9092:kafka kafka:9092:kafka redis:6379:redis mysql:3306:mysql \
               users-service:8082:users-direct api-gateway:8081:gateway-management; do
    INTERNAL_TARGETS="$INTERNAL_TARGETS $entry"
  done
  INTERNAL_TARGETS="$INTERNAL_TARGETS tpi-vault.${TAILNET_SUFFIX}:8200:vault"
fi

reachable() { nc -w "$CONNECT_TIMEOUT" "$1" "$2" </dev/null >/dev/null 2>&1; }

# probe <host> <port> <label>: runs in the background, one result file per probe (names sort the output).
n=0
probe() {
  n=$((n + 1))
  (
    if reachable "$1" "$2"; then echo "FAIL  $3 is reachable at $1:$2"; else echo "OK    $3 unreachable at $1:$2"; fi
  ) > "$RESULTS/$(printf '%05d' "$n")" &
  # at most 40 probes at a time (a local stack passes hundreds of addresses)
  if [ $((n % 40)) -eq 0 ]; then wait; fi
}

echo "== reachable: the gateway =="
if wget -q -T "$((CONNECT_TIMEOUT + 2))" -O /dev/null "${GATEWAY_URL}/.well-known/jwks.json" 2>/dev/null; then
  ok "gateway answers at ${GATEWAY_URL}/.well-known/jwks.json"
else
  fail "gateway does not answer at ${GATEWAY_URL} (the MCP cannot work without it)"
fi

for entry in $FORBIDDEN_SERVICES; do
  svc="${entry%%:*}"; port="${entry##*:}"; mgmt="$((port + 1))"
  for host in "$svc" "${svc}.${TAILNET_SUFFIX}" "${svc%-service}" $EXTRA_FORBIDDEN_HOSTS; do
    probe "$host" "$port" "$svc app"
    probe "$host" "$mgmt" "$svc management"
  done
  # The LAN edge publishes every micro port on both hosts; any host can serve any of them.
  for host in $LAN_HOSTS; do
    probe "$host" "$port" "$svc app (LAN)"
    probe "$host" "$mgmt" "$svc management (LAN)"
  done
done
for target in $INTERNAL_TARGETS; do
  host="${target%%:*}"; rest="${target#*:}"; port="${rest%%:*}"; label="${rest#*:}"
  probe "$host" "$port" "$label"
done
wait

echo "== unreachable: every micro and every platform internal (Eureka, Kafka, Redis, databases, users, gateway management, Vault) =="
cat "$RESULTS"/0* 2>/dev/null | sort
if cat "$RESULTS"/0* 2>/dev/null | grep -q '^FAIL'; then rc=1; fi
echo "probes: $n"

if [ "$rc" -eq 0 ]; then echo "RESULT  isolated"; else echo "RESULT  NOT isolated"; fi
exit "$rc"
