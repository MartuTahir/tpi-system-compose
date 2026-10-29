#!/usr/bin/env bash
# ./verify.sh local | mesh   Read-only checks with the next action for each failure. Prints no secret.
set -u
# Git Bash rewrites "/hc/busybox" in docker exec into a Windows path; no-op elsewhere.
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")"
MODE="${1:-}"
case "$MODE" in local|mesh) ;; *) echo "usage: ./verify.sh local|mesh"; exit 2 ;; esac
set -a; . ./.env; set +a
. ./variant-lib.sh
. ./extras-lib.sh
. ./migrations-lib.sh
variant_resolve || exit 2
KAFKA_MODE_RESOLVED="$(variant_kafka_mode "$MODE" "${APP_VARIANT:-}" "${KAFKA_MODE:-}")" || exit 2
EXTRAS_RESOLVED="$(extras_resolve "${EXTRAS:-}")" || exit 2
MICRO="$INSTANCE"; SIDECAR="$INSTANCE-mesh"; MGMT_PORT=$((PORT + 1))
APP_UPPER="$(printf '%s' "$SERVICE_ID" | tr '[:lower:]' '[:upper:]')"
if [ "$MODE" = mesh ]; then HOST="tpi-plataforma.tail767776.ts.net"; EUREKA="$HOST"; GATEWAY="$HOST"
else EUREKA=eureka; GATEWAY=api-gateway; fi

ok()   { echo "OK    $1"; }
fail() { echo "FAIL  $1"; rc=1; }
warn() { echo "WARN  $1"; }
skip() { echo "SKIP  $1"; }
rc=0
bb() { docker exec "$MICRO" /hc/busybox "$@"; }
# ANSWERED if an HTTP status line came back (any code), BLOCKED otherwise.
http() { bb wget -S -O /dev/null -T 6 "$1" 2>&1 | grep -q 'HTTP/' && echo ANSWERED || echo BLOCKED; }

vault_cli() {
  if [ -z "${VAULT_DOCKER_NETWORK:-}" ] && command -v vault >/dev/null 2>&1; then
    vault "$@"
    return
  fi
  local ca_dir ca addr
  ca_dir="$(cd "$(dirname "$VAULT_CACERT")" && (pwd -W 2>/dev/null || pwd))"
  ca="$ca_dir/$(basename "$VAULT_CACERT")"
  if [ -n "${VAULT_DOCKER_NETWORK:-}" ]; then
    MSYS_NO_PATHCONV=1 docker run --rm -i --network "$VAULT_DOCKER_NETWORK" \
      -e VAULT_ADDR -e VAULT_TOKEN -e VAULT_CACERT=/vault-ca.pem \
      -v "$ca:/vault-ca.pem:ro" "$VAULT_IMAGE" vault "$@"
    return
  fi
  addr="${VAULT_ADDR/\/\/localhost/\/\/host.docker.internal}"
  addr="${addr/\/\/127.0.0.1/\/\/host.docker.internal}"
  MSYS_NO_PATHCONV=1 docker run --rm -i --add-host host.docker.internal:host-gateway \
    -e VAULT_ADDR="$addr" -e VAULT_TOKEN -e VAULT_CACERT=/vault-ca.pem \
    -v "$ca:/vault-ca.pem:ro" "$VAULT_IMAGE" vault "$@"
}

check_service_client_secret_mirror() {
  [ -n "${APP_CLIENT_SECRET:-}" ] || { skip "APP_CLIENT_SECRET is empty; no local M2M secret mirror to verify"; return; }
  echo "== M2M client secret mirror =="
  local team role_id secret_id team_token vault_secret local_hash vault_hash
  team="${TEAM:-}"
  if [ -z "$team" ] && [ -f .vault/agent.hcl ]; then
    team="$(sed -n 's|.*secret/data/tpi/\([^/]*\)/env.*|\1|p' .vault/agent.hcl | head -1)"
  fi
  if [[ ! "$team" =~ ^[a-z][a-z0-9-]*$ ]]; then
    fail "TEAM is missing or invalid; refresh .env from the latest handover"
    return
  fi
  VAULT_ADDR="${VAULT_ADDR:-}"
  if [ -z "$VAULT_ADDR" ]; then
    fail "VAULT_ADDR is missing from .env; set it from the team handover"
    return
  fi
  VAULT_CACERT="${VAULT_CACERT:-.vault/ca.pem}"
  VAULT_IMAGE="${VAULT_IMAGE:-hashicorp/vault:2.1.1}"
  if [ ! -f "$VAULT_CACERT" ] || [ ! -s .vault/role_id ] || [ ! -s .vault/secret_id ]; then
    fail "Vault CA, role ID, or secret ID is missing from .vault"
    return
  fi
  if ! command -v openssl >/dev/null 2>&1; then
    fail "openssl is required to compare the M2M secret mirror"
    return
  fi
  if [ "$MODE" = mesh ]; then VAULT_DOCKER_NETWORK="container:$SIDECAR"; fi
  export VAULT_ADDR VAULT_CACERT VAULT_IMAGE VAULT_DOCKER_NETWORK
  VAULT_TOKEN=""
  role_id="$(tr -d '[:space:]' < .vault/role_id)"
  secret_id="$(tr -d '[:space:]' < .vault/secret_id)"
  if ! team_token="$(VAULT_TOKEN= vault_cli write -field=token auth/approle/login \
      role_id="$role_id" secret_id="$secret_id" </dev/null 2>/dev/null)" || [ -z "$team_token" ]; then
    fail "could not authenticate to Vault with the team AppRole"
    return
  fi
  if ! vault_secret="$(VAULT_TOKEN="$team_token" vault_cli kv get -mount=secret -field=client_secret \
      "tpi/shared/clients/$team" </dev/null 2>/dev/null)" || [ -z "$vault_secret" ]; then
    fail "could not read the M2M client secret for TEAM=$team from Vault"
    return
  fi
  local_hash="$(printf '%s' "$APP_CLIENT_SECRET" | openssl dgst -sha256 2>/dev/null | sed 's/^.*= //')"
  vault_hash="$(printf '%s' "$vault_secret" | openssl dgst -sha256 2>/dev/null | sed 's/^.*= //')"
  if [ -n "$local_hash" ] && [ "$local_hash" = "$vault_hash" ]; then
    ok "APP_CLIENT_SECRET matches the Vault client secret for TEAM=$team"
  else
    fail "APP_CLIENT_SECRET differs from Vault for TEAM=$team; refresh the local .env mirror before deployment"
  fi
}

check_service_client_secret_mirror

echo "== template =="
if [ -f VERSION ]; then
  latest="$(git ls-remote https://github.com/2026-P4-BE/tpi-system-compose.git refs/heads/main 2>/dev/null | cut -f1)"
  if [ -z "$latest" ]; then skip "cannot reach GitHub to compare VERSION"
  elif [ "$latest" = "$(tr -d '[:space:]' < VERSION)" ]; then ok "template is current with main"
  else warn "template is behind main: repeat levantar-micro Step 1 before debugging"; fi
else skip "no VERSION file (template not installed by levantar-micro)"; fi

echo "== micro =="
st="$(docker inspect -f '{{.State.Health.Status}}' "$MICRO" 2>/dev/null || echo missing)"
[ "$st" = healthy ] && ok "$MICRO healthy" || fail "$MICRO is $st (docker logs $MICRO)"
authz_mode="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$MICRO" 2>/dev/null | sed -n 's/^AUTHZ_MODE=//p')"
if [ "$authz_mode" = on ]; then
  ok "$MICRO runs with AUTHZ_MODE=on"
else
  fail "$MICRO runs AUTHZ_MODE=${authz_mode:-unset}; set AUTHZ_MODE=on in .env and run ./up.sh $MODE"
fi
multi_org_mode="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$MICRO" 2>/dev/null | sed -n 's/^MULTI_ORG_MODE=//p')"
if [ "$multi_org_mode" = on ]; then
  ok "$MICRO runs with MULTI_ORG_MODE=on"
else
  fail "$MICRO runs MULTI_ORG_MODE=${multi_org_mode:-unset}; set MULTI_ORG_MODE=on in .env and run ./up.sh $MODE"
fi

if [ "$MODE" = mesh ]; then
  echo "== sidecar =="
  IP="$(docker exec "$SIDECAR" tailscale ip -4 2>/dev/null | head -1)"
  if [ -n "$IP" ]; then ok "tailnet IP $IP"
  elif docker logs "$SIDECAR" 2>&1 | grep -q "node not found"; then
    fail "the node was deleted from the tailnet: tailscale logout in the sidecar, rm it and its mesh-state volume, up.sh mesh again"
  else fail "no tailnet IP (TS_AUTHKEY valid and tagged tag:microservicio?)"; fi
  SELF_LABEL="$(variant_tailnet_label "$SIDECAR")"
  if [ -n "$SELF_LABEL" ] && [ "$SELF_LABEL" != "$INSTANCE" ]; then
    warn "Tailscale nombró tu nodo '$SELF_LABEL' en vez de '$INSTANCE': ya existe otro nodo con ese nombre (uno viejo sin borrar, o una segunda instancia). Pedí que borren el viejo de la tailnet o revisá que no tengas otra instancia levantada"
  fi
  bb nslookup "$HOST" >/dev/null 2>&1 && ok "MagicDNS resolves $HOST" || fail "MagicDNS does not resolve $HOST (sidecar dns: 100.100.100.100?)"
fi
if [ "${DATABASE:-none}" != none ]; then
  DB_HOST="$(variant_db_host "$SEGMENT")"
  if bb nslookup "$DB_HOST" >/dev/null 2>&1; then ok "database $DB_HOST resolves"
  else
    db_state="$(docker inspect -f '{{.State.Health.Status}}' "$DB_HOST" 2>/dev/null || echo missing)"
    fail "database $DB_HOST does not resolve from the micro (its container is $db_state): if the app is healthy and its migrations ran, the app reaches the database and this is a resolver difference of the mesh network; otherwise check docker logs $DB_HOST"
  fi
fi

echo "== migrations =="
if ! migrations_resolve; then
  fail "migrations: $MIGRATIONS_MESSAGE"
fi
case "${MIGRATIONS_STATUS:-}" in
  embedded) ok "the micro applies its own migrations" ;;
  off)      ok "migrations off (MIGRATIONS=off)" ;;
  none)     skip "$MIGRATIONS_MESSAGE" ;;
esac
mig_dir="$(migrations_dir)"
mig_ok=""
tables=""
if [ "${DATABASE:-none}" != none ]; then
  if [ "$DATABASE" = postgres ]; then
    tables="$(docker exec "$DB_HOST" psql -U "$SEGMENT" -d "$SEGMENT" -tAc \
      "SELECT count(*) FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog','information_schema')" 2>/dev/null || true)"
  else
    tables="$(docker exec -e MYSQL_PWD="${DB_PASSWORD:-}" "$DB_HOST" mysql -N -B -u"$SEGMENT" -D "$SEGMENT" -e \
      "SELECT count(*) FROM information_schema.tables WHERE table_schema = DATABASE()" 2>/dev/null || true)"
  fi
  tables="$(printf '%s' "$tables" | tr -d '[:space:]')"
  case "$tables" in ''|*[!0-9]*) tables="" ;; esac
fi
if [ "$MIGRATIONS_STATUS" = apply ]; then
  if [ "$DATABASE" = postgres ]; then
    history="$(docker exec "$DB_HOST" psql -U "$SEGMENT" -d "$SEGMENT" -tAc "SELECT count(*) FROM flyway_schema_history" 2>/dev/null || true)"
    failed="$(docker exec "$DB_HOST" psql -U "$SEGMENT" -d "$SEGMENT" -tAc "SELECT count(*) FROM flyway_schema_history WHERE NOT success" 2>/dev/null || true)"
  else
    history="$(docker exec -e MYSQL_PWD="${DB_PASSWORD:-}" "$DB_HOST" mysql -N -B -u"$SEGMENT" -D "$SEGMENT" -e "SELECT count(*) FROM flyway_schema_history" 2>/dev/null || true)"
    failed="$(docker exec -e MYSQL_PWD="${DB_PASSWORD:-}" "$DB_HOST" mysql -N -B -u"$SEGMENT" -D "$SEGMENT" -e "SELECT count(*) FROM flyway_schema_history WHERE NOT success" 2>/dev/null || true)"
  fi
  history="$(printf '%s' "$history" | tr -d '[:space:]')"; case "$history" in ''|*[!0-9]*) history=0 ;; esac
  failed="$(printf '%s' "$failed" | tr -d '[:space:]')"; case "$failed" in ''|*[!0-9]*) failed=0 ;; esac
  if [ "$history" -gt 0 ] && [ "$failed" -eq 0 ]; then
    ok "migrations applied: $history row(s) in flyway_schema_history"
    mig_ok=1
  else
    fail "the migrations did not apply cleanly (docker logs $INSTANCE-migrate; fix the migration and ./up.sh $MODE, or set MIGRATIONS=off)"
    mig_ok=0
  fi
fi
if [ -n "$tables" ] && [ "$tables" -eq 0 ] && migrations_has_files "$mig_dir" && [ -z "$mig_ok" ]; then
  warn "the micro ships migrations but the database has no tables (docker logs $MICRO; with MIGRATIONS=auto the template applies them unless the micro embeds Flyway)"
fi

if docker inspect "$INSTANCE-vault-agent" >/dev/null 2>&1; then
  echo "== vault =="
  st="$(docker inspect -f '{{.State.Health.Status}}' "$INSTANCE-vault-agent" 2>/dev/null || echo missing)"
  [ "$st" = healthy ] && ok "$INSTANCE-vault-agent healthy" || fail "$INSTANCE-vault-agent is $st (docker logs $INSTANCE-vault-agent)"
  bb test -s /run/secrets/app.env && ok "app.env present in the micro" || fail "app.env missing (Agent not healthy yet, or wrong AppRole)"
fi

echo "== registry =="
CONTROL=0
if [ "$(http "http://$EUREKA:8761/eureka/apps")" = ANSWERED ]; then CONTROL=1; ok "reaches Eureka (positive control)"
else fail "cannot reach Eureka: negatives below are SKIP"; fi
APPS="$(bb wget -qO- -T 8 "http://$EUREKA:8761/eureka/apps/$APP_UPPER" 2>/dev/null | tr -d '\n')"
if printf '%s' "$APPS" | grep -q '<ipAddr>'; then
  IPS="$(printf '%s' "$APPS" | grep -o '<ipAddr>[^<]*' | sed 's/<ipAddr>//')"
  PORTS="$(printf '%s' "$APPS" | grep -o '<port enabled="[^"]*">[^<]*' | sed 's/.*>//')"
  PAIRS="$(paste -d: <(printf '%s\n' "$IPS") <(printf '%s\n' "$PORTS"))"
  DUP="$(printf '%s\n' "$PAIRS" | sort | uniq -d)"
  if [ -n "$DUP" ]; then fail "duplicate ip:port in Eureka: $DUP (shared APP_INSTANCE_ID or orphan)"
  elif [ "$MODE" = mesh ] && ! printf '%s\n' "$IPS" | grep -qx "$IP"; then fail "Eureka does not announce the current IP $IP (preferred-networks \"100.\"?)"
  else ok "registered: $(printf '%s' "$PAIRS" | tr '\n' ' ')"; fi
  if [ "$MODE" = mesh ] && [ -z "$APP_VARIANT_HINTS" ] && [ -n "${IP:-}" ]; then
    OTHERS="$(variant_unhinted_other_ips "$APPS" "$IP" | tr '\n' ' ')"
    if [ -n "$OTHERS" ] && [ "${ALLOW_STABLE_REPLICA:-0}" = 1 ]; then
      warn "hay otra instancia de $APP_UPPER sin hint en $OTHERS; ALLOW_STABLE_REPLICA=1 lo permite como réplica de la estable"
    elif [ -n "$OTHERS" ]; then
      fail "Eureka ya tiene otra instancia de $APP_UPPER sin hint ($OTHERS): el gateway la trata como la estable y le manda tráfico de todos los equipos. Si esta es tu versión de prueba, poné APP_VARIANT=<tu-nombre> en .env y corré ./up.sh mesh; si es una réplica a propósito, ALLOW_STABLE_REPLICA=1; si acabás de reiniciar la estable, esperá 90 s a que venza la anterior"
    fi
  fi
else
  warn "$APP_UPPER not in Eureka yet (spring.application.name = $SERVICE_ID?)"
fi

REG_ID=""
if [ -n "$APP_VARIANT_HINTS" ]; then
  echo "== variant =="
  # In mesh the variant is identified by its tailnet IP and its hint metadata, not by the literal
  # APP_INSTANCE_ID: a micro that does not bind eureka.instance.instance-id registers a hostname-derived id.
  if [ "$MODE" = mesh ] && [ -n "${IP:-}" ]; then
    REG_ID="$(variant_instance_id_for_ip "$APPS" "$IP" || true)"
    if variant_hint_on_ip "$APPS" "$APP_VARIANT_HINTS" "$IP"; then
      if [ "$REG_ID" = "$APP_INSTANCE_ID" ]; then ok "Eureka shows hint=$APP_VARIANT_HINTS on $APP_INSTANCE_ID"
      elif [ -n "$REG_ID" ]; then ok "Eureka shows hint=$APP_VARIANT_HINTS on $IP (instance id $REG_ID)"
      else ok "Eureka shows hint=$APP_VARIANT_HINTS on $IP"; fi
    elif [ -n "$REG_ID" ]; then
      fail "Eureka instance $REG_ID on IP $IP does not declare hint=$APP_VARIANT_HINTS: the variant overlay was not loaded or the hint env var did not bind (restart with ./up.sh $MODE)"
    else
      fail "Eureka has no $APP_UPPER instance on IP $IP: it did not register or it announces another address (wait 30-60 s and re-run; preferred-networks \"100.\"?)"
    fi
  elif variant_hint_registered "$APPS" "$APP_VARIANT_HINTS" "$APP_INSTANCE_ID"; then
    ok "Eureka shows hint=$APP_VARIANT_HINTS on $APP_INSTANCE_ID"
  else
    fail "Eureka does not show hint=$APP_VARIANT_HINTS on $APP_INSTANCE_ID: the variant overlay was not loaded, the env var did not bind, or another instance took this id (restart with ./up.sh $MODE)"
  fi
fi

if [ "$KAFKA_MODE_RESOLVED" != none ]; then
  echo "== kafka =="
  if [ "$KAFKA_MODE_RESOLVED" = isolated ]; then
    st="$(docker inspect -f '{{.State.Health.Status}}' "$INSTANCE-kafka-1" 2>/dev/null || echo missing)"
    if [ "$st" = healthy ]; then ok "$INSTANCE-kafka-1 healthy: the variant uses its own broker, not the platform's"
    else fail "${INSTANCE}-kafka-1 is $st: run ./up.sh $MODE (docker logs $INSTANCE-kafka-1)"; fi
  elif [ "$KAFKA_MODE_RESOLVED" = routed ]; then
    echo "== kafka routed =="
    . ./variant-agent-lib.sh
    if ! variant_agent_preflight; then
      fail "modo routed no puede activarse: $ROUTED_AGENT_REASON; ./up.sh mesh lo inicia en aislado"
    else
      ROUTED_LOGS="$(docker logs "$MICRO" 2>&1 | grep -F '[TPI-ROUTED]' || true)"
      if grep -Fq '[TPI-ROUTED] installed' <<< "$ROUTED_LOGS" \
          && ! grep -Fq 'routing disabled' <<< "$ROUTED_LOGS"; then
        ok "agente Kafka cargado en modo routed"
      elif grep -Fq 'routing disabled' <<< "$ROUTED_LOGS"; then
        fail "el agente cargó, pero desactivó el enrutamiento: revisá los avisos [TPI-ROUTED] en docker logs $MICRO"
      else
        fail "no se confirmó la carga del agente routed; revisá JAVA_TOOL_OPTIONS y docker logs $MICRO"
      fi
      GROUP_LOG="$(grep -F 'consumer group=' <<< "$ROUTED_LOGS" | grep -F ".variant.${APP_VARIANT_GROUP}" | grep -F 'auto.offset.reset=latest' | head -1 || true)"
      if [ -n "$GROUP_LOG" ]; then
        ok "grupo Kafka con sufijo .variant.${APP_VARIANT_GROUP} y auto.offset.reset=latest"
      elif grep -Fq 'consumer group=' <<< "$ROUTED_LOGS"; then
        warn "el agente registró grupos, pero no se encontró el sufijo esperado .variant.${APP_VARIANT_GROUP}"
      else
        warn "todavía no hay un grupo Kafka iniciado; se comprobará cuando el micro cree su consumidor"
      fi
    fi
  else
    warn "Kafka compartido: el micro tiene que sumar \${APP_VARIANT_GROUP_SUFFIX:} a su grupo o competirá con la estable"
  fi
fi

if [ -n "$EXTRAS_RESOLVED" ]; then
  echo "== extras =="
  for extra in ${EXTRAS_RESOLVED//,/ }; do
    case "$extra" in
      redis) container="$INSTANCE-redis-1"; label="its own Redis" ;;
      mail)  container="$INSTANCE-mailpit-1"; label="its own Mailpit" ;;
    esac
    st="$(docker inspect -f '{{.State.Health.Status}}' "$container" 2>/dev/null || echo missing)"
    if [ "$st" = healthy ]; then ok "$container healthy: the instance uses $label, not the platform's"
    else fail "$container is $st: run ./up.sh $MODE (docker logs $container)"; fi
  done
fi

echo "== closed to the micro (negatives) =="
if [ "$CONTROL" -ne 1 ]; then skip "no positive control"
elif [ "$MODE" = mesh ]; then
  [ "$(http "http://$HOST:8082/")" = BLOCKED ] && ok ":8082 closed" || fail "SECURITY: :8082 answers (users-service exposed past the gateway)"
  [ "$(http "http://$HOST:8081/actuator/health")" = BLOCKED ] && ok ":8081 closed" || fail "SECURITY: gateway management :8081 answers"
else skip "local mode: Docker networks isolate, the ACL does not apply"; fi

echo "== through the gateway =="
[ "$(http "http://$GATEWAY:8080/.well-known/jwks.json")" = ANSWERED ] && ok "JWKS through the gateway" || fail "JWKS does not answer through the gateway"
code="$(bb wget -S -O /dev/null -T 10 "http://$GATEWAY:8080/api/$SEGMENT/public/ping" 2>&1 | grep -o 'HTTP/[0-9.]* [0-9]*' | tail -1 | awk '{print $2}')"
case "$code" in
  200) ok "gateway routes /api/$SEGMENT/public/ping" ;;
  404) warn "404: $SERVICE_ID not in GATEWAY_ALLOWLIST yet (onboarding PR merged and deployed?)" ;;
  503)
    if [ "$MODE" = mesh ] && [ -n "$APP_VARIANT_HINTS" ]; then
      warn "503 on the route without a header: it goes to the stable instance, which may not be running; the variant route is checked below with X-Tpi-Variant"
    else
      fail "503: gateway cannot reach the micro (ACL, stale IP in Eureka, or micro not ready); right after a restart the caches need 30-60 s: re-run"
    fi ;;
  *)   warn "gateway answered '${code:-nothing}' for /api/$SEGMENT/public/ping (does that route exist?)" ;;
esac

if [ -n "$APP_VARIANT_HINTS" ]; then
  served="$(bb wget -S -O /dev/null -T 10 --header "X-Tpi-Variant: $APP_VARIANT_HINTS" "http://$GATEWAY:8080/api/$SEGMENT/public/ping" 2>&1 | tr -d '\r' | grep -i 'x-tpi-served-by' | tail -1 | sed 's/^[^:]*: *//')"
  expected="${REG_ID:-$APP_INSTANCE_ID}"
  if [ "$served" = "$expected" ]; then ok "the gateway routes hint $APP_VARIANT_HINTS to $expected"
  elif [ -z "$served" ]; then warn "no X-Tpi-Served-By: the gateway variant flag is off, GATEWAY_VARIANTS_HINTS is empty (set it to * to let any declared hint select), or the caches need 30-60 s"
  else warn "hint $APP_VARIANT_HINTS was served by '$served', not by $expected (another instance declares the hint, or the caches still point at it)"; fi
fi
exit "$rc"
