#!/bin/sh
# Network isolation check for mcp-service. Read-only; it only opens TCP connections and reads `docker inspect`.
#
#   In the MCP's network namespace (the Tailscale sidecar shares it with the app, whose image has no shell):
#     docker exec -i mcp-service-mesh sh -s < scripts/verify-mcp-isolation.sh
#   On the host, structural checks only (networks, published ports):
#     sh scripts/verify-mcp-isolation.sh --host
#
# Expected: the gateway answers; every other micro is unreachable by Docker name, MagicDNS name,
# tailnet name and LAN address. A name that does not resolve counts as unreachable.
# Override through the environment: MCP_CONTAINER, MCP_SIDECAR, GATEWAY_URL, TAILNET_SUFFIX,
# LAN_HOSTS, EXTRA_FORBIDDEN_HOSTS, CONNECT_TIMEOUT.
set -u

rc=0
ok()   { echo "OK    $1"; }
fail() { echo "FAIL  $1"; rc=1; }

MCP_CONTAINER="${MCP_CONTAINER:-mcp-service}"
MCP_SIDECAR="${MCP_SIDECAR:-mcp-service-mesh}"

if [ "${1:-}" = "--host" ]; then
  command -v docker >/dev/null 2>&1 || { echo "FAIL  docker is required for --host"; exit 1; }
  echo "== structure =="
  mode="$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$MCP_CONTAINER" 2>/dev/null)" \
    || { echo "FAIL  container $MCP_CONTAINER not found"; exit 1; }
  if [ "$mode" = "container:$(docker inspect -f '{{.Id}}' "$MCP_SIDECAR" 2>/dev/null)" ]; then
    ok "$MCP_CONTAINER shares the namespace of $MCP_SIDECAR"
  else
    fail "$MCP_CONTAINER network mode is '$mode', expected the namespace of $MCP_SIDECAR"
  fi
  nets="$(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{println $k}}{{end}}' "$MCP_SIDECAR" | sed '/^$/d')"
  echo "sidecar networks: $(echo "$nets" | tr '\n' ' ')"
  # The sidecar must sit alone on its own project network: no tpi-* platform or backend network.
  if echo "$nets" | grep -Eq '^tpi-|^tpi-plataforma_'; then
    fail "sidecar is attached to a platform or backend network"
  elif [ "$(echo "$nets" | wc -l)" -ne 1 ]; then
    fail "sidecar is attached to more than one network"
  else
    ok "sidecar is attached to a single private network"
  fi
  for c in "$MCP_CONTAINER" "$MCP_SIDECAR"; do
    published="$(docker inspect -f '{{json .NetworkSettings.Ports}}' "$c" | grep -c 'HostPort' || true)"
    if [ "$published" = "0" ]; then ok "$c publishes no ports"; else fail "$c publishes host ports"; fi
  done
  exit "$rc"
fi

CONNECT_TIMEOUT="${CONNECT_TIMEOUT:-3}"
TAILNET_SUFFIX="${TAILNET_SUFFIX:-tail767776.ts.net}"
GATEWAY_URL="${GATEWAY_URL:-http://tpi-plataforma.${TAILNET_SUFFIX}:8080}"
LAN_HOSTS="${LAN_HOSTS:-192.168.10.101 192.168.10.102}"
EXTRA_FORBIDDEN_HOSTS="${EXTRA_FORBIDDEN_HOSTS:-}"

# <service id>:<app port>; the management port is the next one.
FORBIDDEN_SERVICES="course-service:8086 theoretical-challenge-service:8088 engine-challenge-service:8096 practical-challenge-service:8094"

reachable() { nc -w "$CONNECT_TIMEOUT" "$1" "$2" </dev/null >/dev/null 2>&1; }

echo "== reachable: the gateway =="
if wget -q -T "$((CONNECT_TIMEOUT + 2))" -O /dev/null "${GATEWAY_URL}/.well-known/jwks.json" 2>/dev/null; then
  ok "gateway answers at ${GATEWAY_URL}/.well-known/jwks.json"
else
  fail "gateway does not answer at ${GATEWAY_URL} (the MCP cannot work without it)"
fi

echo "== unreachable: every other micro =="
probe() {
  # $1 host, $2 port, $3 label
  if reachable "$1" "$2"; then fail "$3 is reachable at $1:$2"; else ok "$3 unreachable at $1:$2"; fi
}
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

echo "== unreachable: platform internals the MCP does not use =="
for host in "tpi-plataforma.${TAILNET_SUFFIX}"; do
  probe "$host" 8082 "users-service direct"
  probe "$host" 9092 "kafka"
done
probe "tpi-vault.${TAILNET_SUFFIX}" 8200 "vault"

if [ "$rc" -eq 0 ]; then echo "RESULT  isolated"; else echo "RESULT  NOT isolated"; fi
exit "$rc"
