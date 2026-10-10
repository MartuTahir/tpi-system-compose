#!/bin/sh
set -eu

ROOT=$(CDPATH= cd "$(dirname "$0")/.." && pwd)
STATE_DIR=${AGENT_STAGE2_STATE_DIR:-"$ROOT/.agent-stage2-backups"}
EUREKA_URL=${AGENT_STAGE2_EUREKA_URL:-http://127.0.0.1:8761/eureka}
TIMEOUT=${AGENT_STAGE2_TIMEOUT_SECONDS:-240}
SERVICE=${2:-}

usage() {
  cat <<'USAGE'
Usage:
  scripts/agent-stage2.sh [plan]
  scripts/agent-stage2.sh apply <api-gateway|users-service|notifications-service> --yes
  scripts/agent-stage2.sh rollback <api-gateway|users-service|notifications-service> --yes
USAGE
}

valid_service() {
  case "$1" in api-gateway|users-service|notifications-service) return 0 ;; *) return 1 ;; esac
}

compose() {
  docker compose --project-directory "$ROOT" -f "$ROOT/docker-compose.yml" \
    -f "$ROOT/docker-compose.mesh.yml" -f "$ROOT/docker-compose.vault.yml" \
    -f "$ROOT/docker-compose.notifications.yml" "$@"
}

compose_agent() {
  compose -f "$ROOT/docker-compose.agent.yml" "$@"
}

host_below_limit() {
  [ -r /proc/meminfo ] || { echo "Cannot read host memory." >&2; return 1; }
  awk '
    /^MemTotal:/ { total=$2 }
    /^MemAvailable:/ { available=$2 }
    END { if (!total || !available || (total-available)*100 > total*85) exit 1 }
  ' /proc/meminfo || { echo "Host RAM is above 85% used." >&2; return 1; }
}

container_id() {
  id=$(compose ps -q "$1") || return 1
  [ -n "$id" ] || { echo "Service $1 has no container." >&2; return 1; }
  printf '%s\n' "$id"
}

agent_checksum_ok() {
  if command -v sha256sum >/dev/null 2>&1; then
    (cd "$ROOT/team/agent" && sha256sum -c variant-agent.jar.sha256 >/dev/null)
  elif command -v shasum >/dev/null 2>&1; then
    (cd "$ROOT/team/agent" && shasum -a 256 -c variant-agent.jar.sha256 >/dev/null)
  else
    echo "No SHA-256 utility is available." >&2
    return 1
  fi
}

service_below_limit() {
  service_id=$1
  id=$(container_id "$service_id") || return 1
  percentage=$(docker stats --no-stream --format '{{.MemPerc}}' "$id" 2>/dev/null) || {
    echo "Cannot read memory usage for $service_id." >&2
    return 1
  }
  awk -v value="$percentage" 'BEGIN { gsub(/%/, "", value); if (value+0 > 85) exit 1 }' || {
    echo "Service $service_id is above 85% of its memory limit." >&2
    return 1
  }
}

check_resources() {
  host_below_limit && service_below_limit "$1"
}

health_ready() {
  state=$(compose ps --format '{{.Health}}' "$1" 2>/dev/null) || return 1
  [ "$state" = healthy ]
}

eureka_ready() {
  case "$1" in
    api-gateway) app=API-GATEWAY ;;
    users-service) app=USERS-SERVICE ;;
    notifications-service) app=NOTIFICATIONS-SERVICE ;;
  esac
  command -v curl >/dev/null 2>&1 || return 1
  curl -fsS "$EUREKA_URL/apps/$app" 2>/dev/null | grep -Eq '"status"[[:space:]]*:[[:space:]]*"UP"'
}

wait_ready() {
  elapsed=0
  while [ "$elapsed" -lt "$TIMEOUT" ]; do
    host_below_limit || return 1
    service_below_limit "$1" || return 1
    if health_ready "$1" && eureka_ready "$1"; then return 0; fi
    sleep 2
    elapsed=$((elapsed + 2))
  done
  echo "Timed out waiting for health and Eureka registration of $1." >&2
  return 1
}

backup_compose() {
  service_id=$1
  stamp=$(date -u '+%Y%m%dT%H%M%SZ')
  backup="$STATE_DIR/$service_id-$stamp"
  mkdir -p "$backup"
  for file in docker-compose.yml docker-compose.mesh.yml docker-compose.vault.yml docker-compose.notifications.yml docker-compose.agent.yml; do
    [ ! -f "$ROOT/$file" ] || cp "$ROOT/$file" "$backup/$file"
  done
  cp "$ROOT/team/agent/variant-agent.jar" "$backup/variant-agent.jar"
  cp "$ROOT/team/agent/variant-agent.jar.sha256" "$backup/variant-agent.jar.sha256"
  printf '%s\n' "$backup" > "$STATE_DIR/$service_id.latest"
  printf 'Backup: %s (compose files and agent artifact; no .env files)\n' "$backup"
}

compose_apply() {
  service_id=$1
  output="$STATE_DIR/$service_id-compose-output.tmp"
  mkdir -p "$STATE_DIR"
  if compose_agent up -d --no-deps "$service_id" </dev/null >"$output" 2>&1; then
    if grep -qi 'secrets' "$output"; then
      echo "Compose mentioned a *-secrets volume; aborting for manual review." >&2
      return 1
    fi
    return 0
  fi
  if grep -qi 'secrets' "$output"; then
    echo "Compose failed while mentioning a *-secrets volume; no confirmation was sent." >&2
  else
    echo "Compose failed; output was saved to $output." >&2
  fi
  return 1
}

rollback_internal() {
  service_id=$1
  backup_ref="$STATE_DIR/$service_id.latest"
  [ -s "$backup_ref" ] || { echo "No backup recorded for $service_id." >&2; return 1; }
  backup=$(cat "$backup_ref")
  [ -d "$backup" ] || { echo "Backup directory is missing for $service_id." >&2; return 1; }
  if compose up -d --no-deps "$service_id" </dev/null; then
    echo "Rolled back $service_id without the agent overlay. Compose backup: $backup"
    return 0
  fi
  echo "Automatic rollback failed for $service_id; use the recorded backup at $backup." >&2
  return 1
}

plan() {
  printf '%s\n' "Plan only; no server changes will be made." \
    "1. Check host RAM and the selected service are at or below 85%." \
    "2. Back up compose files and the agent artifact without copying .env." \
    "3. Run docker compose with docker-compose.agent.yml: up -d --no-deps <service> </dev/null." \
    "4. Wait up to $TIMEOUT seconds for service health, Eureka UP, and memory below 85%." \
    "5. On any failure, automatically run the same service without docker-compose.agent.yml."
  if [ -n "$SERVICE" ]; then
    valid_service "$SERVICE" || { echo "Unsupported service: $SERVICE" >&2; return 2; }
    printf 'Selected service: %s\n' "$SERVICE"
  else
    printf '%s\n' 'Services: api-gateway, users-service, notifications-service'
  fi
}

if [ "$#" -eq 0 ] || [ "${1:-}" = plan ]; then plan; exit $?; fi
command=$1
case "$command" in
  apply|rollback)
    [ "$#" -eq 3 ] && [ "$3" = --yes ] || { usage >&2; exit 2; }
    valid_service "$2" || { usage >&2; exit 2; }
    SERVICE=$2
    ;;
  *) usage >&2; exit 2 ;;
esac

cd "$ROOT"
case "$command" in
  apply)
    [ -r "$ROOT/team/agent/variant-agent.jar" ] && [ -r "$ROOT/team/agent/variant-agent.jar.sha256" ] || {
      echo "Agent JAR or checksum is missing." >&2; exit 1;
    }
    agent_checksum_ok || {
      echo "Agent JAR checksum does not match." >&2; exit 1;
    }
    check_resources "$SERVICE" || exit 1
    health_ready "$SERVICE" && eureka_ready "$SERVICE" || {
      echo "Pre-deployment health or Eureka check failed for $SERVICE." >&2; exit 1;
    }
    backup_compose "$SERVICE"
    if ! compose_apply "$SERVICE" || ! wait_ready "$SERVICE"; then
      rollback_internal "$SERVICE" || exit 1
      exit 1
    fi
    echo "Passive agent is active on $SERVICE."
    ;;
  rollback)
    host_below_limit || exit 1
    rollback_internal "$SERVICE"
    ;;
esac
