#!/usr/bin/env bash
# ./up.sh local | mesh [--vault]   Starts the micro against a flow-A platform on this PC, or
# against the server. --vault (mesh only) adds the team's own Vault Agent; needs .vault/ set up
# by vault-onboard-team.sh (see docs/vault-teams.md). APP_VARIANT=<hint> in .env starts a variant
# next to the stable micro, with its own Kafka unless KAFKA_MODE=shared or routed (docs/variants.md).
# EXTRAS=redis,mail adds the instance's own cache and mail sink. Add --down
# (and --volumes to drop the volumes) to remove the same containers: the micro, the sidecar, the Vault
# Agent, the database, the isolated broker and the extras.
set -euo pipefail
cd "$(dirname "$0")"
MODE="${1:-}"
VAULT=0; DOWN=0; VOLUMES=""
USAGE="usage: ./up.sh local|mesh [--vault] [--down [--volumes]]"
for arg in "${@:2}"; do
  case "$arg" in --vault) VAULT=1 ;; --down) DOWN=1 ;; --volumes) VOLUMES="-v" ;; *) echo "$USAGE"; exit 2 ;; esac
done
case "$MODE" in local|mesh) ;; *) echo "$USAGE"; exit 2 ;; esac
[ "$VAULT" -eq 1 ] && [ "$MODE" != mesh ] && { echo "--vault only applies to mesh mode"; exit 2; }
[ -f .env ] || { echo "missing .env: copy .env.example (levantar-micro fills it)"; exit 1; }
set -a; . ./.env; set +a
. ./variant-lib.sh
. ./extras-lib.sh
variant_resolve || exit 2
KAFKA_MODE_RESOLVED="$(variant_kafka_mode "$MODE" "${APP_VARIANT:-}" "${KAFKA_MODE:-}")" || exit 2
if [ "$KAFKA_MODE_RESOLVED" = routed ]; then
  . ./variant-agent-lib.sh
  if [ "$MODE" = mesh ] && [ -n "${APP_VARIANT:-}" ] && variant_agent_preflight; then
    variant_agent_add_options
  else
    echo "Aviso: no se activó el enrutamiento Kafka (${ROUTED_AGENT_REASON:-solo está disponible para variantes mesh}); se inicia en modo aislado." >&2
    KAFKA_MODE_RESOLVED=isolated
  fi
fi
EXTRAS_RESOLVED="$(extras_resolve "${EXTRAS:-}")" || exit 2

export MGMT_PORT=$((PORT + 1))
TAILNET_HOST="tpi-plataforma.tail767776.ts.net"
files="docker-compose.yml"

if [ "$MODE" = local ]; then
  if ! docker network inspect "tpi-$SEGMENT" >/dev/null 2>&1; then
    echo "network tpi-$SEGMENT does not exist. In your local clone of tpi-system-compose:"
    echo "  1. add your entry to registry/services.yml WITHOUT the image line"
    echo "  2. scripts/render-registry.sh && docker compose up -d"
    exit 1
  fi
  owner="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$INSTANCE" 2>/dev/null || true)"
  if [ -n "$owner" ] && [ "$owner" != "$INSTANCE" ]; then
    echo "container $INSTANCE belongs to project '$owner' (the platform runs your image)."
    echo "Remove the image line of your entry in the platform's registry/services.yml, render, and:"
    echo "  docker compose -p $owner rm -sf $SERVICE_ID"
    exit 1
  fi
  export EUREKA_HOST=eureka GATEWAY_HOST=api-gateway KAFKA_SERVERS=event-bus:29092 S3_HOST=garage:3900
else
  files="$files:docker-compose.mesh.yml"
  export EUREKA_HOST="$TAILNET_HOST" GATEWAY_HOST="$TAILNET_HOST" KAFKA_SERVERS="$TAILNET_HOST:9092" S3_HOST="$TAILNET_HOST:3900"
  if [ "$VAULT" -eq 1 ]; then
    for f in .vault/agent.hcl .vault/role_id .vault/secret_id .vault/ca.pem; do
      [ -f "$f" ] || { echo "missing $f: run vault-onboard-team.sh's setup steps first (docs/vault-teams.md)"; exit 1; }
    done
    files="$files:docker-compose.vault.yml"
  fi
fi
export S3_ENDPOINT="http://$S3_HOST" S3_PUBLIC_ENDPOINT="http://$S3_HOST"
[ -n "$APP_VARIANT_HINTS" ] && files="$files:docker-compose.variant.yml"
case "$KAFKA_MODE_RESOLVED" in
  isolated) files="$files:docker-compose.kafka-isolated.yml" ;;
  shared)   files="$files:docker-compose.kafka-shared.yml" ;;
  routed)   files="$files:docker-compose.kafka-routed.yml" ;;
esac
for extra in ${EXTRAS_RESOLVED//,/ }; do files="$files:docker-compose.$extra.yml"; done

if [ "${DATABASE:-none}" != none ]; then
  mkdir -p .generated
  sed -e "s/__SEGMENT__/$SEGMENT/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" \
    "db/$DATABASE.yml" > .generated/db.yml
  [ "$INSTANCE" = "$SERVICE_ID" ] || variant_rename_db .generated/db.yml "$SEGMENT" "$INSTANCE"
  files="$files:.generated/db.yml"
  DB_HOST="$(variant_db_host "$SEGMENT")"
  case "$DATABASE" in
    mysql)    export DB_URL="jdbc:mysql://$DB_HOST:3306/$SEGMENT?connectionTimeZone=UTC&preserveInstants=true" ;;
    postgres) export DB_URL="jdbc:postgresql://$DB_HOST:5432/$SEGMENT" ;;
    *) echo "DATABASE must be mysql, postgres or none"; exit 2 ;;
  esac
fi

. ./migrations-lib.sh
migrations_resolve || { echo "$MIGRATIONS_MESSAGE" >&2; exit 2; }
[ "$DOWN" -eq 1 ] || echo "$MIGRATIONS_MESSAGE"
if [ "$MIGRATIONS_STATUS" = apply ]; then
  case "$DATABASE" in
    mysql)    MIGRATIONS_URL="jdbc:mysql://$DB_HOST:3306/$SEGMENT" ;;
    postgres) MIGRATIONS_URL="jdbc:postgresql://$DB_HOST:5432/$SEGMENT" ;;
  esac
  export MIGRATIONS_URL
  sed -e "s/__DB_SERVICE__/$DB_HOST/g" docker-compose.migrate.yml > .generated/migrate.yml
  files="$files:.generated/migrate.yml"
fi

# ":" is Linux/macOS's default already; native Windows defaults to ";" (":" collides with a drive
# letter). Force it so this script behaves the same in Git Bash too.
export COMPOSE_FILE="$files" COMPOSE_PATH_SEPARATOR=:
if [ "$DOWN" -eq 1 ]; then
  docker compose down --remove-orphans $VOLUMES
  exit 0
fi
up_rc=0
docker compose up -d --build || up_rc=$?
if [ "$up_rc" -ne 0 ]; then
  if [ "$MIGRATIONS_STATUS" = apply ]; then
    migrate_rc="$(docker inspect -f '{{.State.ExitCode}}' "$INSTANCE-migrate" 2>/dev/null || true)"
    if [ -n "$migrate_rc" ] && [ "$migrate_rc" != 0 ]; then
      echo "migrations failed (flyway exit $migrate_rc). Last lines of the log:" >&2
      docker compose logs --tail=30 migrate 2>&1 || true
      echo "fix the failing migration and re-run ./up.sh $MODE, or set MIGRATIONS=off in .env to start the app without it" >&2
    fi
  fi
  exit "$up_rc"
fi
suffix=""; [ "$VAULT" -eq 1 ] && suffix=", vault"
echo "started ($MODE$suffix). Next: ./verify.sh $MODE"
if [ -n "$EXTRAS_RESOLVED" ]; then
  echo "Extras: $EXTRAS_RESOLVED propios de la instancia (no tocan los de la plataforma)"
  case ",$EXTRAS_RESOLVED," in
    *,mail,*) echo "  mails: docker exec $INSTANCE-mailpit-1 wget -qO- http://127.0.0.1:8025/api/v1/messages" ;;
  esac
fi
if [ "$MODE" = mesh ]; then
  SELF_LABEL="$(variant_tailnet_label "$INSTANCE-mesh")"
  if [ -n "$SELF_LABEL" ] && [ "$SELF_LABEL" != "$INSTANCE" ]; then
    echo "Aviso: Tailscale nombró tu nodo '$SELF_LABEL' en vez de '$INSTANCE': ya hay otro nodo con ese nombre (uno viejo sin borrar, o una segunda instancia tuya). Revisalo antes de usar el front." >&2
  fi
  if [ -z "$APP_VARIANT_HINTS" ]; then
    echo "Aviso: sin APP_VARIANT esto es tu instancia ESTABLE de $SERVICE_ID y recibe el tráfico de todos. Si ya hay una estable y querés probar una versión tuya, poné APP_VARIANT=<tu-nombre> en .env; ./verify.sh mesh avisa si hay otra instancia sin hint."
  fi
fi
if [ -n "$APP_VARIANT_HINTS" ]; then
  echo "variant $APP_VARIANT_HINTS: instance $INSTANCE, Eureka id $APP_INSTANCE_ID (if the gateway ignores the hint: the variant flag is off, GATEWAY_VARIANTS_HINTS is empty (set it to * to let any declared hint select), or the caches need 30-60 s; docs/variants.md)"
  case "$KAFKA_MODE_RESOLVED" in
    isolated) echo "Kafka de la variante: propio y aislado; no recibe eventos reales" ;;
    shared)   echo "Kafka compartido real: configurá un grupo propio; shared no filtra records y puede repetir efectos de la estable" ;;
    routed)   echo "Kafka compartido real con grupo propio y filtrado por pista; no garantiza efectos únicos frente a la estable; revisá ./verify.sh mesh" ;;
  esac
fi
if [ "$VAULT" -eq 0 ] && [ -z "${APP_CLIENT_SECRET:-}" ]; then
  echo "note: APP_CLIENT_SECRET is empty; if this micro calls other services, its service-token calls will fail (ask Identity for its client secret)"
fi
