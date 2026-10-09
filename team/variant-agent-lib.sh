#!/usr/bin/env bash

ROUTED_AGENT_JAR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent/variant-agent.jar"
ROUTED_AGENT_SHA256="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent/variant-agent.jar.sha256"
ROUTED_AGENT_EXPECTED=""
ROUTED_AGENT_REASON=""

variant_agent_preflight() {
  local actual mode image detail dockerfile base
  ROUTED_AGENT_REASON=""
  if [ ! -f "$ROUTED_AGENT_JAR" ] || [ ! -r "$ROUTED_AGENT_JAR" ]; then
    ROUTED_AGENT_REASON="no se encontró o no se puede leer team/agent/variant-agent.jar"
    return 1
  fi
  if [ ! -f "$ROUTED_AGENT_SHA256" ] || [ ! -r "$ROUTED_AGENT_SHA256" ]; then
    ROUTED_AGENT_REASON="falta el checksum de team/agent/variant-agent.jar"
    return 1
  fi
  ROUTED_AGENT_EXPECTED="$(awk 'NR == 1 {print $1}' "$ROUTED_AGENT_SHA256")"
  case "$ROUTED_AGENT_EXPECTED" in
    *[!0-9a-fA-F]*|'') ROUTED_AGENT_REASON="el checksum configurado no es válido"; return 1 ;;
  esac
  [ "${#ROUTED_AGENT_EXPECTED}" -eq 64 ] || { ROUTED_AGENT_REASON="el checksum configurado no es válido"; return 1; }
  actual="$(sha256sum "$ROUTED_AGENT_JAR" | awk '{print $1}')"
  [ "$actual" = "$ROUTED_AGENT_EXPECTED" ] || { ROUTED_AGENT_REASON="el checksum del agente no coincide"; return 1; }
  mode="$(stat -c '%a' "$ROUTED_AGENT_JAR" 2>/dev/null || stat -f '%Lp' "$ROUTED_AGENT_JAR" 2>/dev/null || true)"
  case "$mode" in *[!0-7]*|'') ROUTED_AGENT_REASON="no se pudieron comprobar los permisos del agente"; return 1 ;; esac
  # The JVM may run under a different UID, so the bind-mounted artifact must be world-readable.
  [ $((8#$mode & 4)) -eq 4 ] || { ROUTED_AGENT_REASON="el agente no tiene permiso de lectura para el usuario del contenedor"; return 1; }

  detail="$(docker inspect -f '{{.Config.Image}} {{json .Config.Entrypoint}} {{json .Config.Cmd}}' "$INSTANCE" 2>/dev/null || true)"
  if [ -z "$detail" ]; then
    image="$INSTANCE-app"
    detail="$(docker image inspect -f '{{json .Config.Entrypoint}} {{json .Config.Cmd}}' "$image" 2>/dev/null || true)"
  fi
  if [ -n "$detail" ]; then
    case "${detail,,}" in *java*|*jre*|*jdk*) ;; *) ROUTED_AGENT_REASON="la imagen disponible no muestra un arranque JVM"; return 1 ;; esac
  else
    dockerfile="${BUILD_CONTEXT:-../..}/Dockerfile"
    base="$(sed -n 's/^[[:space:]]*FROM[[:space:]]\+//Ip' "$dockerfile" 2>/dev/null | tail -1)"
    case "${base,,}" in *java*|*jre*|*jdk*) ;; *) ROUTED_AGENT_REASON="no se pudo confirmar que la imagen del micro sea una JVM"; return 1 ;; esac
  fi
  return 0
}

variant_agent_add_options() {
  local existing="${JAVA_TOOL_OPTIONS:-}"
  TPI_ROUTED_JAVA_TOOL_OPTIONS="${existing:+$existing }-javaagent:/opt/tpi/variant-agent.jar"
  export TPI_ROUTED_JAVA_TOOL_OPTIONS
}
