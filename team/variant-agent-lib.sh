#!/usr/bin/env bash

ROUTED_AGENT_JAR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent/variant-agent.jar"
ROUTED_AGENT_SHA256="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent/variant-agent.jar.sha256"
ROUTED_AGENT_EXPECTED=""
ROUTED_AGENT_REASON=""

variant_agent_preflight() {
  local actual mode image detail dockerfile base="" java_version build_context dependency_file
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

  build_context="${BUILD_CONTEXT:-../..}"
  if [ -f "$build_context/pom.xml" ]; then
    dependency_file="$build_context/pom.xml"
  elif [ -f "$build_context/build.gradle" ]; then
    dependency_file="$build_context/build.gradle"
  elif [ -f "$build_context/build.gradle.kts" ]; then
    dependency_file="$build_context/build.gradle.kts"
  else
    dependency_file=""
  fi
  if [ -n "$dependency_file" ] && ! grep -Eqi 'spring-kafka|spring-boot-starter-kafka' "$dependency_file"; then
    ROUTED_AGENT_REASON="no se detectó Spring Kafka en las dependencias del micro"
    return 1
  fi
  if [ -n "$dependency_file" ] && ! grep -Eqi 'spring-webmvc|spring-boot-starter-web' "$dependency_file"; then
    ROUTED_AGENT_REASON="no se detectó Spring MVC para propagar la pista HTTP"
    return 1
  fi

  detail="$(docker inspect -f '{{.Config.Image}} {{json .Config.Entrypoint}} {{json .Config.Cmd}}' "$INSTANCE" 2>/dev/null || true)"
  if [ -z "$detail" ]; then
    image="$INSTANCE-app"
    detail="$(docker image inspect -f '{{json .Config.Entrypoint}} {{json .Config.Cmd}}' "$image" 2>/dev/null || true)"
  fi
  if [ -n "$detail" ]; then
    case "$(printf '%s' "$detail" | tr '[:upper:]' '[:lower:]')" in *java*|*jre*|*jdk*) ;; *) ROUTED_AGENT_REASON="la imagen disponible no muestra un arranque JVM"; return 1 ;; esac
    image="$(docker inspect -f '{{.Config.Image}}' "$INSTANCE" 2>/dev/null || true)"
  else
    dockerfile="${BUILD_CONTEXT:-../..}/Dockerfile"
    base="$(grep -i '^[[:space:]]*FROM[[:space:]]' "$dockerfile" 2>/dev/null | tail -1 | sed -E 's/^[[:space:]]*[Ff][Rr][Oo][Mm][[:space:]]+//')"
    case "$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')" in *java*|*jre*|*jdk*) ;; *) ROUTED_AGENT_REASON="no se pudo confirmar que la imagen del micro sea una JVM"; return 1 ;; esac
    image="$base"
  fi
  java_version="$(printf '%s\n' "$detail $image $base" | tr '[:upper:]' '[:lower:]' | sed -nE 's/.*(temurin|openjdk|java|jdk|jre)[^0-9]*([0-9]{2,}).*/\2/p' | head -1)"
  if [ -n "$java_version" ] && [ "$java_version" -lt 21 ]; then
    ROUTED_AGENT_REASON="la imagen usa Java $java_version y el agente requiere Java 21 o superior"
    return 1
  fi
  return 0
}

variant_agent_add_options() {
  local existing="${JAVA_TOOL_OPTIONS:-}"
  case "$existing" in
    *-javaagent:/opt/tpi/variant-agent.jar*) TPI_ROUTED_JAVA_TOOL_OPTIONS="$existing" ;;
    *) TPI_ROUTED_JAVA_TOOL_OPTIONS="${existing:+$existing }-javaagent:/opt/tpi/variant-agent.jar" ;;
  esac
  export TPI_ROUTED_JAVA_TOOL_OPTIONS
}
