#!/usr/bin/env bash
# Renders the team template with and without a variant (docker compose config, no daemon) and checks the names.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO/team"
. ./variant-lib.sh
. ./extras-lib.sh
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
has() { grep -c -F -x -e "$2" <<< "$1"; }
contains() { grep -c -F -e "$2" <<< "$1"; }

# render [TEST_MODE=local] [RAW_FILES=<list>] KEY=VALUE...: prints the merged config, composed with
# the same overlays up.sh picks (mesh is the default mode; RAW_FILES bypasses the Kafka overlays and
# is only there to compare against the configuration develop produced).
render() {
  ( export COMPOSE_PATH_SEPARATOR=:
    export SERVICE_ID=course-service SEGMENT=course PORT=8090 MGMT_PORT=8091 TS_AUTHKEY=x DB_PASSWORD=x VAULT_ADDR=https://tpi-vault:8200
    unset APP_VARIANT APP_VARIANT_GROUP APP_INSTANCE_ID INSTANCE KAFKA_MODE EXTRAS
    for kv in "$@"; do export "$kv"; done
    variant_resolve || exit 1
    dbfile="$(mktemp ./.db-test.XXXXXX)"; trap 'rm -f "$dbfile" "$dbfile.new"' EXIT
    sed -e "s/__SEGMENT__/$SEGMENT/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/postgres.yml > "$dbfile"
    if [ -n "${RAW_FILES:-}" ]; then
      files="$RAW_FILES"
    else
      kmode="$(variant_kafka_mode "${TEST_MODE:-mesh}" "${APP_VARIANT:-}" "${KAFKA_MODE:-}")" || exit 1
      files="docker-compose.yml"
      [ "${TEST_MODE:-mesh}" = mesh ] && files="$files:docker-compose.mesh.yml:docker-compose.vault.yml"
      [ -n "${APP_VARIANT:-}" ] && files="$files:docker-compose.variant.yml"
      case "$kmode" in
        isolated) files="$files:docker-compose.kafka-isolated.yml" ;;
        shared)   files="$files:docker-compose.kafka-shared.yml" ;;
        routed)   files="$files:docker-compose.kafka-routed.yml" ;;
      esac
      extras="$(extras_resolve "${EXTRAS:-}")" || exit 1
      for extra in ${extras//,/ }; do files="$files:docker-compose.$extra.yml"; done
    fi
    if [ -n "${APP_VARIANT:-}" ]; then variant_rename_db "$dbfile" "$SEGMENT" "$INSTANCE"; fi
    COMPOSE_FILE="$files:$dbfile" docker compose config )
}

servers() { grep -F 'KAFKA_SERVERS:' <<< "$1" | head -1 | sed 's/^ *KAFKA_SERVERS: *//'; }

plain="$(render)" || { echo "FAIL the plain render failed"; exit 1; }
check "plain: project" "1" "$(has "$plain" 'name: course-service')"
check "plain: sidecar" "1" "$(contains "$plain" 'container_name: course-service-mesh')"
check "plain: vault agent" "1" "$(contains "$plain" 'container_name: course-service-vault-agent')"
check "plain: database" "1" "$(contains "$plain" 'container_name: course-db')"
check "plain: tailnet hostname" "1" "$(contains "$plain" 'TS_HOSTNAME: course-service')"
check "plain: no hint metadata" "0" "$(contains "$plain" 'EUREKA_INSTANCE_METADATAMAP_HINT')"
check "plain: no group suffix" "0" "$(contains "$plain" 'APP_VARIANT_GROUP_SUFFIX')"
check "plain: no kafka service" "0" "$(has "$plain" '  kafka:')"
check "plain: no isolated broker" "0" "$(contains "$plain" 'KAFKA_SERVERS: kafka:9092')"
check "plain: no extras services" "0" "$(contains "$plain" '  redis:')"
check "plain: no cache env" "0" "$(contains "$plain" 'REDIS_HOST')"
check "plain: no mail env" "0" "$(contains "$plain" 'MAIL_HOST')"

# (c) Mesh without a variant: byte for byte the config without the Kafka overlays.
legacy="$(render RAW_FILES="docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml")" \
  || { echo "FAIL the legacy render failed"; exit 1; }
check "plain: identical to the config without the Kafka overlays" "$legacy" "$plain"

variant="$(render APP_VARIANT=ramiro)" || { echo "FAIL the variant render failed"; exit 1; }
check "variant: project" "1" "$(has "$variant" 'name: course-service-ramiro')"
check "variant: sidecar" "1" "$(contains "$variant" 'container_name: course-service-ramiro-mesh')"
check "variant: app container" "1" "$(has "$variant" '    container_name: course-service-ramiro')"
check "variant: vault agent" "1" "$(contains "$variant" 'container_name: course-service-ramiro-vault-agent')"
check "variant: database container" "1" "$(contains "$variant" 'container_name: course-service-ramiro-db')"
check "variant: tailnet hostname" "1" "$(contains "$variant" 'TS_HOSTNAME: course-service-ramiro')"
check "variant: eureka hint" "1" "$(contains "$variant" 'EUREKA_INSTANCE_METADATAMAP_HINT: ramiro')"
check "variant: instance id" "1" "$(contains "$variant" 'APP_INSTANCE_ID: course-service:ramiro')"
check "variant: no stable names left" "0" "$(contains "$variant" 'container_name: course-db')"
check "variant: isolated broker service" "1" "$(has "$variant" '  kafka:')"
check "variant: the micro points at its own broker" "1" "$(contains "$variant" 'KAFKA_SERVERS: kafka:9092')"
check "variant: no group suffix by default" "0" "$(contains "$variant" 'APP_VARIANT_GROUP_SUFFIX')"

# Extras: the instance's own cache and mail sink, only when EXTRAS asks for them.
extras="$(render APP_VARIANT=ramiro EXTRAS=redis,mail)" || { echo "FAIL the extras render failed"; exit 1; }
check "extras: the cache service" "1" "$(has "$extras" '  redis:')"
check "extras: the mail service" "1" "$(has "$extras" '  mailpit:')"
check "extras: the micro points at its own cache" "1" "$(contains "$extras" 'REDIS_HOST: redis')"
check "extras: the micro points at its own mail sink" "1" "$(contains "$extras" 'MAIL_HOST: mailpit')"
check "extras: the variant keeps its own broker" "1" "$(contains "$extras" 'KAFKA_SERVERS: kafka:9092')"

redis_only="$(render APP_VARIANT=ramiro EXTRAS=redis)" || { echo "FAIL the redis-only render failed"; exit 1; }
check "redis only: the cache service" "1" "$(has "$redis_only" '  redis:')"
check "redis only: no mail service" "0" "$(has "$redis_only" '  mailpit:')"
check "redis only: no mail env" "0" "$(contains "$redis_only" 'MAIL_HOST')"

mail_only="$(render APP_VARIANT=ramiro EXTRAS=mail)" || { echo "FAIL the mail-only render failed"; exit 1; }
check "mail only: the mail service" "1" "$(has "$mail_only" '  mailpit:')"
check "mail only: no cache service" "0" "$(has "$mail_only" '  redis:')"
check "mail only: no cache env" "0" "$(contains "$mail_only" 'REDIS_HOST')"

# (b) Shared opt-in: the platform's broker again, with the group suffix for the micro.
shared="$(render APP_VARIANT=ramiro KAFKA_MODE=shared)" || { echo "FAIL the shared render failed"; exit 1; }
check "shared: no kafka service" "0" "$(has "$shared" '  kafka:')"
check "shared: the same broker as without the Kafka overlays" "$(servers "$plain")" "$(servers "$shared")"
check "shared: not the isolated broker" "0" "$(contains "$shared" 'KAFKA_SERVERS: kafka:9092')"
check "shared: group suffix" "1" "$(contains "$shared" 'APP_VARIANT_GROUP_SUFFIX: .ramiro')"
check "shared: project" "1" "$(has "$shared" 'name: course-service-ramiro')"

routed="$(render APP_VARIANT=ramiro KAFKA_MODE=routed TPI_ROUTED_JAVA_TOOL_OPTIONS='-Xms64m -javaagent:/opt/tpi/variant-agent.jar')" \
  || { echo "FAIL the routed render failed"; exit 1; }
check "routed: no isolated broker" "0" "$(has "$routed" '  kafka:')"
check "routed: keeps the platform broker" "$(servers "$plain")" "$(servers "$routed")"
check "routed: injects the local agent" "1" "$(contains "$routed" 'JAVA_TOOL_OPTIONS: -Xms64m -javaagent:/opt/tpi/variant-agent.jar')"
check "routed: mounts the agent read-only" "1" "$(contains "$routed" 'target: /opt/tpi/variant-agent.jar')"
check "routed: marks the bind read-only" "1" "$(grep -c 'variant-agent.jar:ro' docker-compose.kafka-routed.yml)"
check "routed: forces latest offsets for new groups" "1" "$(contains "$routed" 'SPRING_KAFKA_CONSUMER_AUTO_OFFSET_RESET: latest')"
check "routed: passes the group suffix" "1" "$(contains "$routed" 'APP_VARIANT_GROUP_SUFFIX: .ramiro')"

two="$(render APP_VARIANT=ramiro,martina APP_VARIANT_GROUP=martina)" || { echo "FAIL the multi-hint render failed"; exit 1; }
check "multi-hint: hints in Eureka" "1" "$(contains "$two" 'EUREKA_INSTANCE_METADATAMAP_HINT: ramiro,martina')"
check "multi-hint: names use the group" "1" "$(has "$two" 'name: course-service-martina')"
check "multi-hint: isolated broker service" "1" "$(has "$two" '  kafka:')"
check "multi-hint: no group suffix by default" "0" "$(contains "$two" 'APP_VARIANT_GROUP_SUFFIX')"

# A platform service (notifications) renders from the values in .env: it has no registry entry to read.
notif="$(render SERVICE_ID=notifications-service SEGMENT=notifications PORT=8102 MGMT_PORT=8103 SPRING_PROFILES_ACTIVE=kafka DATABASE=postgres APP_VARIANT=ramiro EXTRAS=redis,mail)" \
  || { echo "FAIL the notifications render failed"; exit 1; }
check "notifications: project" "1" "$(has "$notif" 'name: notifications-service-ramiro')"
check "notifications: the kafka profile" "1" "$(contains "$notif" 'SPRING_PROFILES_ACTIVE: kafka')"
check "notifications: its own broker" "1" "$(contains "$notif" 'KAFKA_SERVERS: kafka:9092')"
check "notifications: its own mail sink" "1" "$(contains "$notif" 'MAIL_HOST: mailpit')"
check "notifications: the hint metadata" "1" "$(contains "$notif" 'EUREKA_INSTANCE_METADATAMAP_HINT: ramiro')"
check "notifications: the tailnet name" "1" "$(contains "$notif" 'TS_HOSTNAME: notifications-service-ramiro')"

# (d) Local with a variant: byte for byte the config without the Kafka overlays.
localv="$(render TEST_MODE=local APP_VARIANT=ramiro)" || { echo "FAIL the local variant render failed"; exit 1; }
local_legacy="$(render RAW_FILES="docker-compose.yml:docker-compose.variant.yml" TEST_MODE=local APP_VARIANT=ramiro)" \
  || { echo "FAIL the legacy local render failed"; exit 1; }
check "local variant: identical to the config without the Kafka overlays" "$local_legacy" "$localv"
check "local variant: no kafka service" "0" "$(has "$localv" '  kafka:')"
check "local variant: no group suffix" "0" "$(contains "$localv" 'APP_VARIANT_GROUP_SUFFIX')"
check "local variant: broker unchanged" "0" "$(contains "$localv" 'KAFKA_SERVERS: kafka:9092')"

# up.sh must refuse a bad mode before it touches Docker (no .env needed beyond the variables below).
cd "$REPO/team"
tmpenv="$(mktemp -d)"; cp -R . "$tmpenv/t"; cd "$tmpenv/t"
fakebin="$tmpenv/bin"; mkdir -p "$fakebin"
printf '#!/usr/bin/env bash\nif [ "$1" = inspect ] && [[ "${3:-}" == *Entrypoint* ]]; then echo "${FAKE_JAVA_DETAIL:-java -jar}"; exit 0; fi\nif [ "$1" = inspect ] && [[ "${3:-}" == *Config.Image* ]]; then echo "${FAKE_JAVA_IMAGE:-java -jar}"; exit 0; fi\nif [ "$1" = image ] && [ "${2:-}" = inspect ]; then echo "${FAKE_JAVA_IMAGE:-java -jar}"; exit 0; fi\necho "$* | $COMPOSE_FILE | ${TPI_ROUTED_JAVA_TOOL_OPTIONS:-}" >> "${DOCKER_CALLS:?}"\nexit 0\n' > "$fakebin/docker"; chmod +x "$fakebin/docker"
export DOCKER_CALLS="$tmpenv/docker-calls"
up() { : > "$DOCKER_CALLS"; PATH="$fakebin:$PATH" ./up.sh "$@" 2>&1; }
composed() { grep -o ' | .*' "$DOCKER_CALLS" | tail -1 | sed 's/^ | //'; }

printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nTS_AUTHKEY=x\nAPP_VARIANT=Ramiro\n' > .env
out="$(up mesh)"; rc=$?
check "up.sh refuses an invalid variant" "1" "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
check "up.sh explains why" "1" "$(grep -c "APP_VARIANT" <<< "$out")"
check "up.sh does not reach Docker" "0" "$(wc -l < "$DOCKER_CALLS")"

printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nTS_AUTHKEY=x\nAPP_VARIANT=ramiro\nKAFKA_MODE=platform\n' > .env
out="$(up mesh)"; rc=$?
check "up.sh refuses an unknown KAFKA_MODE" "1" "$([ "$rc" -eq 2 ] && echo 1 || echo 0)"
check "up.sh names KAFKA_MODE in Spanish" "1" "$(grep -c 'KAFKA_MODE.*no es válido' <<< "$out")"
check "up.sh does not reach Docker with a bad KAFKA_MODE" "0" "$(wc -l < "$DOCKER_CALLS")"

# (a) Mesh + variant, default mode: the variant overlay and the isolated broker, after the database.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nTS_AUTHKEY=x\nAPP_VARIANT=ramiro\n' > .env
out="$(up mesh)"; rc=$?
check "mesh variant: up.sh succeeds" "0" "$rc"
check "mesh variant: composes the variant and the isolated broker" "1" \
  "$(grep -c -F 'compose up -d --build | docker-compose.yml:docker-compose.mesh.yml:docker-compose.variant.yml:docker-compose.kafka-isolated.yml:.generated/db.yml' "$DOCKER_CALLS")"
check "mesh variant: announces the isolated mode, in Spanish" "1" "$(grep -c 'Kafka de la variante: propio y aislado' <<< "$out")"

# (b) Mesh + variant + KAFKA_MODE=shared: no broker of its own, just the group suffix.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nTS_AUTHKEY=x\nAPP_VARIANT=ramiro\nKAFKA_MODE=shared\n' > .env
out="$(up mesh)"; rc=$?
check "mesh variant shared: up.sh succeeds" "0" "$rc"
check "mesh variant shared: composes the shared overlay" "1" \
  "$(grep -c -F 'docker-compose.yml:docker-compose.mesh.yml:docker-compose.variant.yml:docker-compose.kafka-shared.yml:.generated/db.yml' <<< "$(composed)")"
check "mesh variant shared: no isolated broker" "0" "$(grep -c 'kafka-isolated' <<< "$(composed)")"
check "mesh variant shared: explains real broker and manual group in Spanish" "1" "$(grep -c 'Kafka compartido real: configurá un grupo propio' <<< "$out")"

# Routed preflight: valid jar keeps existing JVM flags; missing or mismatched artifacts fall back to isolated.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nTS_AUTHKEY=x\nAPP_VARIANT=ramiro\nKAFKA_MODE=routed\nJAVA_TOOL_OPTIONS=-Xms64m\n' > .env
out="$(up mesh)"; rc=$?
check "routed preflight accepts the bundled agent" "0" "$rc"
check "routed preflight selects the routed overlay" "1" "$(grep -c 'docker-compose.kafka-routed.yml' <<< "$(composed)")"
check "routed preflight preserves existing JVM options" "1" "$(grep -F 'compose up' "$DOCKER_CALLS" | grep -c -- '-Xms64m -javaagent:/opt/tpi/variant-agent.jar')"
check "routed preflight leaves real Kafka selected" "0" "$(grep -c 'docker-compose.kafka-isolated.yml' <<< "$(composed)")"
check "routed preflight explains filtering and stable-instance limits" "1" "$(grep -c 'filtrado por pista; no garantiza efectos únicos frente a la estable' <<< "$out")"

rm -f agent/variant-agent.jar
out="$(up mesh)"; rc=$?
check "routed missing jar falls back successfully" "0" "$rc"
check "routed missing jar warns in Spanish" "1" "$(grep -c 'no se encontró' <<< "$out")"
check "routed missing jar does not add Java options" "0" "$(grep -c -- '-javaagent:' "$DOCKER_CALLS")"
check "routed missing jar starts isolated" "1" "$(grep -c 'docker-compose.kafka-isolated.yml' <<< "$(composed)")"
cp "$REPO/team/agent/variant-agent.jar" agent/variant-agent.jar 2>/dev/null || true
cp "$REPO/team/agent/variant-agent.jar.sha256" agent/variant-agent.jar.sha256
printf '%064d  variant-agent.jar\n' 0 > agent/variant-agent.jar.sha256
out="$(up mesh)"; rc=$?
check "routed bad checksum falls back successfully" "0" "$rc"
check "routed bad checksum warns in Spanish" "1" "$(grep -c 'checksum del agente no coincide' <<< "$out")"
check "routed bad checksum does not add Java options" "0" "$(grep -c -- '-javaagent:' "$DOCKER_CALLS")"
check "routed bad checksum starts isolated" "1" "$(grep -c 'docker-compose.kafka-isolated.yml' <<< "$(composed)")"
cp "$REPO/team/agent/variant-agent.jar.sha256" agent/variant-agent.jar.sha256

# Known Java 17 images must fall back; Java 21 and custom Java entrypoints remain supported.
export FAKE_JAVA_IMAGE=eclipse-temurin:17-jre
out="$(up mesh)"; rc=$?
check "routed Java 17 falls back successfully" "0" "$rc"
check "routed Java 17 warns about the minimum" "1" "$(grep -c 'Java 17 y el agente requiere Java 21' <<< "$out")"
check "routed Java 17 starts isolated" "1" "$(grep -c 'docker-compose.kafka-isolated.yml' <<< "$(composed)")"
export FAKE_JAVA_IMAGE=eclipse-temurin:21-jre
export FAKE_JAVA_DETAIL='eclipse-temurin:21-jre ["/opt/custom/java-wrapper"] ["--app"]'
cat > .env <<'ENV'
SERVICE_ID=course-service
SEGMENT=course
PORT=8090
DATABASE=none
TS_AUTHKEY=x
APP_VARIANT=ramiro
KAFKA_MODE=routed
JAVA_TOOL_OPTIONS='-Xms64m -Dlabel=two words -Dquote="a b" -javaagent:/opt/tpi/variant-agent.jar'
ENV
out="$(up mesh)"; rc=$?
check "routed Java 21 with custom entrypoint succeeds" "0" "$rc"
check "existing routed javaagent is not duplicated" "1" "$(grep -F 'compose up' "$DOCKER_CALLS" | grep -c -- '-javaagent:/opt/tpi/variant-agent.jar')"
check "JVM options with spaces and quotes are preserved" "1" "$(grep -F 'compose up' "$DOCKER_CALLS" | grep -F -c -- '-Xms64m -Dlabel=two words -Dquote="a b" -javaagent:/opt/tpi/variant-agent.jar')"
mkdir -p "$tmpenv/app"
printf '<project><dependencies><dependency><artifactId>spring-boot-starter-web</artifactId></dependency></dependencies></project>\n' > "$tmpenv/app/pom.xml"
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nTS_AUTHKEY=x\nAPP_VARIANT=ramiro\nKAFKA_MODE=routed\nBUILD_CONTEXT=../app\n' > .env
out="$(up mesh)"; rc=$?
check "routed micro without Spring Kafka falls back successfully" "0" "$rc"
check "routed micro without Spring Kafka warns clearly" "1" "$(grep -c 'no se detectó Spring Kafka' <<< "$out")"
check "routed micro without Spring Kafka starts isolated" "1" "$(grep -c 'docker-compose.kafka-isolated.yml' <<< "$(composed)")"
printf '<project><dependencies><dependency><artifactId>spring-boot-starter-kafka</artifactId></dependency></dependencies></project>\n' > "$tmpenv/app/pom.xml"
out="$(up mesh)"; rc=$?
check "routed micro without Spring MVC falls back successfully" "0" "$rc"
check "routed micro without Spring MVC warns clearly" "1" "$(grep -c 'no se detectó Spring MVC' <<< "$out")"
check "routed micro without Spring MVC starts isolated" "1" "$(grep -c 'docker-compose.kafka-isolated.yml' <<< "$(composed)")"
printf '<project><dependencies><dependency><artifactId>spring-boot-starter-kafka</artifactId></dependency><dependency><artifactId>spring-boot-starter-web</artifactId></dependency></dependencies></project>\n' > "$tmpenv/app/pom.xml"
out="$(up mesh)"; rc=$?
check "routed micro with Spring Kafka and MVC remains enabled" "0" "$rc"
check "routed micro with Spring Kafka and MVC keeps routed overlay" "1" "$(grep -c 'docker-compose.kafka-routed.yml' <<< "$(composed)")"
unset FAKE_JAVA_IMAGE FAKE_JAVA_DETAIL

# Extras: the overlays load after the Kafka one and the run announces them.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nTS_AUTHKEY=x\nAPP_VARIANT=ramiro\nEXTRAS=redis,mail\n' > .env
out="$(up mesh)"; rc=$?
check "extras: up.sh succeeds" "0" "$rc"
check "extras: composes both extras after the broker" "1" \
  "$(grep -c -F 'docker-compose.yml:docker-compose.mesh.yml:docker-compose.variant.yml:docker-compose.kafka-isolated.yml:docker-compose.redis.yml:docker-compose.mail.yml:.generated/db.yml' <<< "$(composed)")"
check "extras: announces them in Spanish" "1" "$(grep -c 'Extras: redis,mail' <<< "$out")"
check "extras: names the mail read command" "1" "$(grep -c 'mailpit-1' <<< "$out")"

# An unknown extra is refused before Docker, like a bad KAFKA_MODE.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nTS_AUTHKEY=x\nAPP_VARIANT=ramiro\nEXTRAS=redis,platform\n' > .env
out="$(up mesh)"; rc=$?
check "up.sh refuses an unknown EXTRAS value" "1" "$([ "$rc" -eq 2 ] && echo 1 || echo 0)"
check "up.sh names EXTRAS in Spanish" "1" "$(grep -c 'EXTRAS.*no es válido' <<< "$out")"
check "up.sh does not reach Docker with a bad EXTRAS" "0" "$(wc -l < "$DOCKER_CALLS")"

# (c) Mesh without a variant: exactly the files and the output of before.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nTS_AUTHKEY=x\n' > .env
out="$(up mesh)"; rc=$?
check "mesh without a variant: up.sh succeeds" "0" "$rc"
check "mesh without a variant: composes exactly the old files" "1" \
  "$(grep -c -F 'compose up -d --build | docker-compose.yml:docker-compose.mesh.yml:.generated/db.yml' "$DOCKER_CALLS")"
check "mesh without a variant: no Kafka overlay" "0" "$(grep -c 'kafka-' <<< "$(composed)")"
check "mesh without a variant: no Kafka line" "0" "$(grep -c 'Kafka de la variante' <<< "$out")"

# (d) Local with a variant: same files as before, no broker in local mode.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nAPP_VARIANT=ramiro\n' > .env
out="$(up local)"; rc=$?
check "local variant: up.sh succeeds" "0" "$rc"
check "local variant: composes exactly the old files" "1" \
  "$(grep -c -F 'compose up -d --build | docker-compose.yml:docker-compose.variant.yml:.generated/db.yml' "$DOCKER_CALLS")"
check "local variant: no Kafka overlay" "0" "$(grep -c 'kafka-' <<< "$(composed)")"
check "local variant: no Kafka line" "0" "$(grep -c 'Kafka de la variante' <<< "$out")"

# Parity: without a variant the script composes exactly the files it always did (the stub prints COMPOSE_FILE).
mkdir -p .vault; touch .vault/agent.hcl .vault/role_id .vault/secret_id .vault/ca.pem
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nTS_AUTHKEY=x\n' > .env
: > "$DOCKER_CALLS"; PATH="$fakebin:$PATH" ./up.sh mesh --vault >/dev/null 2>&1
check "plain mesh --vault composes the same files" "1" \
  "$(grep -c -F 'compose up -d --build | docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:.generated/db.yml' "$DOCKER_CALLS")"

# --down removes everything the variant started, the broker included.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nTS_AUTHKEY=x\nAPP_VARIANT=ramiro\n' > .env
: > "$DOCKER_CALLS"; PATH="$fakebin:$PATH" ./up.sh mesh --down --volumes >/dev/null 2>&1
check "down removes the variant's services, orphans, volumes and broker" "1" \
  "$(grep -c -F 'compose down --remove-orphans -v | docker-compose.yml:docker-compose.mesh.yml:docker-compose.variant.yml:docker-compose.kafka-isolated.yml:.generated/db.yml' "$DOCKER_CALLS")"
cd "$REPO/team" && rm -rf "$tmpenv"

# verify.sh must derive its names from the instance (static check: no daemon, it only reads the script).
cd "$REPO/team"
check "verify.sh sources the variant library" "1" "$(grep -c '^\. \./variant-lib.sh' verify.sh)"
check "verify.sh names the container from the instance" "1" "$(grep -c 'MICRO="\$INSTANCE"' verify.sh)"
check "verify.sh checks the database host of the instance" "1" "$(grep -c 'variant_db_host' verify.sh)"
check "verify.sh checks the Eureka hint" "1" "$(grep -c 'variant_hint_registered' verify.sh)"
check "verify.sh finds the instance registered on an IP" "1" "$(grep -c 'variant_instance_id_for_ip' verify.sh)"
check "verify.sh checks the hint on that IP" "1" "$(grep -c 'variant_hint_on_ip' verify.sh)"
check "verify.sh resolves the Kafka mode" "1" "$(grep -c 'variant_kafka_mode' verify.sh)"
check "verify.sh checks the isolated broker" "1" "$(grep -c -F 'INSTANCE}-kafka-1' verify.sh)"

exit "$fail"
