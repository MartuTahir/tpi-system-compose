#!/usr/bin/env bash
# ./up.sh local | mesh   Starts the micro against a flow-A platform on this PC, or against the server.
set -euo pipefail
cd "$(dirname "$0")"
MODE="${1:-}"
case "$MODE" in local|mesh) ;; *) echo "usage: ./up.sh local|mesh"; exit 2 ;; esac
[ -f .env ] || { echo "missing .env: copy .env.example (levantar-micro fills it)"; exit 1; }
set -a; . ./.env; set +a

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
  owner="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$SERVICE_ID" 2>/dev/null || true)"
  if [ -n "$owner" ] && [ "$owner" != "$SERVICE_ID" ]; then
    echo "container $SERVICE_ID belongs to project '$owner' (the platform runs your image)."
    echo "Remove the image line of your entry in the platform's registry/services.yml, render, and:"
    echo "  docker compose -p $owner rm -sf $SERVICE_ID"
    exit 1
  fi
  export EUREKA_HOST=eureka GATEWAY_HOST=api-gateway KAFKA_SERVERS=event-bus:29092
else
  files="$files:docker-compose.mesh.yml"
  export EUREKA_HOST="$TAILNET_HOST" GATEWAY_HOST="$TAILNET_HOST" KAFKA_SERVERS="event-bus.tail767776.ts.net:9092"
fi

if [ "${DATABASE:-none}" != none ]; then
  mkdir -p .generated
  sed -e "s/__SEGMENT__/$SEGMENT/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" \
    "db/$DATABASE.yml" > .generated/db.yml
  files="$files:.generated/db.yml"
  case "$DATABASE" in
    mysql)    export DB_URL="jdbc:mysql://$SEGMENT-db:3306/$SEGMENT?connectionTimeZone=UTC&preserveInstants=true" ;;
    postgres) export DB_URL="jdbc:postgresql://$SEGMENT-db:5432/$SEGMENT" ;;
    *) echo "DATABASE must be mysql, postgres or none"; exit 2 ;;
  esac
fi

export COMPOSE_FILE="$files"
docker compose up -d --build
echo "started ($MODE). Next: ./verify.sh $MODE"
