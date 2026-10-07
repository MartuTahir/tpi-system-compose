#!/usr/bin/env bash
# Unit tests for team/migrations-lib.sh, the migrations overlay and the up.sh file selection.
# No Docker daemon: `docker compose config` only parses files. The real database run lives in
# tests/shell/migrations-docker-test.sh.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO"
. team/migrations-lib.sh
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
contains() { grep -c -F -e "$2" <<< "$1"; }

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
unset MIGRATIONS MIGRATIONS_DIR BUILD_CONTEXT DATABASE MIGRATIONS_STATUS MIGRATIONS_PATH MIGRATIONS_FILES

# --- detection ----------------------------------------------------------------
mkdir -p "$tmp/plain/src/main/resources/db/migration/nested" \
         "$tmp/embedded/src/main/resources/db/migration" \
         "$tmp/gradle/src/main/resources/db/migration" \
         "$tmp/plain/other"
printf 'CREATE TABLE a (id int);\n' > "$tmp/plain/src/main/resources/db/migration/V1__a.sql"
printf 'CREATE TABLE b (id int);\n' > "$tmp/plain/src/main/resources/db/migration/V2__b.sql"
printf 'CREATE TABLE c (id int);\n' > "$tmp/plain/src/main/resources/db/migration/nested/V3__c.sql"
printf 'SELECT 1;\n' > "$tmp/plain/src/main/resources/db/migration/R__seed.sql"
printf 'not a migration\n' > "$tmp/plain/src/main/resources/db/migration/notes.txt"
printf 'CREATE TABLE x (id int);\n' > "$tmp/plain/other/V9__x.sql"
printf 'CREATE TABLE a (id int);\n' > "$tmp/embedded/src/main/resources/db/migration/V1__a.sql"
printf '<dependency><groupId>org.flywaydb</groupId><artifactId>flyway-core</artifactId></dependency>\n' > "$tmp/embedded/pom.xml"
printf 'CREATE TABLE a (id int);\n' > "$tmp/gradle/src/main/resources/db/migration/V1__a.sql"
printf 'dependencies { implementation("org.flywaydb:flyway-core") }\n' > "$tmp/gradle/build.gradle.kts"

# status KEY=VALUE...: prints "STATUS|PATH|FILES|MESSAGE", or "ERR|MESSAGE" when it refuses.
status() {
  ( for kv in "$@"; do export "$kv"; done
    if migrations_resolve 2>/dev/null; then
      echo "$MIGRATIONS_STATUS|${MIGRATIONS_PATH:-}|${MIGRATIONS_FILES:-}|${MIGRATIONS_MESSAGE:-}"
    else
      echo "ERR|${MIGRATIONS_MESSAGE:-}"
    fi )
}

check "auto applies the default folder" \
  "apply|$tmp/plain/src/main/resources/db/migration|3|migrations: applying 3 file(s) from $tmp/plain/src/main/resources/db/migration with Flyway" \
  "$(status MIGRATIONS=auto DATABASE=postgres BUILD_CONTEXT="$tmp/plain")"
check "auto steps back for a micro with Flyway in its pom" \
  "embedded|||migrations: the micro applies its own (Flyway in its build)" \
  "$(status MIGRATIONS=auto DATABASE=postgres BUILD_CONTEXT="$tmp/embedded")"
check "auto steps back for a micro with Flyway in its Gradle build" \
  "embedded|||migrations: the micro applies its own (Flyway in its build)" \
  "$(status MIGRATIONS=auto DATABASE=postgres BUILD_CONTEXT="$tmp/gradle")"
check "auto with no migration folder" \
  "none|||migrations: no migrations found under $tmp/empty/src/main/resources/db/migration" \
  "$(status MIGRATIONS=auto DATABASE=postgres BUILD_CONTEXT="$tmp/empty")"
check "off never applies" "off|||migrations: off (MIGRATIONS=off)" \
  "$(status MIGRATIONS=off DATABASE=postgres BUILD_CONTEXT="$tmp/plain")"
check "on applies even with an embedded Flyway" \
  "apply|$tmp/embedded/src/main/resources/db/migration|1|migrations: applying 1 file(s) from $tmp/embedded/src/main/resources/db/migration with Flyway (MIGRATIONS=on overrides the embedded Flyway)" \
  "$(status MIGRATIONS=on DATABASE=postgres BUILD_CONTEXT="$tmp/embedded")"
check "on without migrations is an error" "1" \
  "$([ "$(status MIGRATIONS=on DATABASE=postgres BUILD_CONTEXT="$tmp/empty")" = "ERR|MIGRATIONS=on but no V*__*.sql under $tmp/empty/src/main/resources/db/migration (MIGRATIONS_DIR points at the micro's folder)" ] && echo 1 || echo 0)"
check "an unknown MIGRATIONS value is an error" "1" \
  "$([ "$(status MIGRATIONS=yes DATABASE=postgres BUILD_CONTEXT="$tmp/plain")" = "ERR|MIGRATIONS must be on, off or auto (got 'yes')" ] && echo 1 || echo 0)"
check "MIGRATIONS_DIR is relative to the build context" \
  "apply|$tmp/plain/other|1|migrations: applying 1 file(s) from $tmp/plain/other with Flyway" \
  "$(status MIGRATIONS=auto MIGRATIONS_DIR=other DATABASE=postgres BUILD_CONTEXT="$tmp/plain")"
check "MIGRATIONS_DIR can be absolute" \
  "apply|$tmp/plain/other|1|migrations: applying 1 file(s) from $tmp/plain/other with Flyway" \
  "$(status MIGRATIONS=auto MIGRATIONS_DIR="$tmp/plain/other" DATABASE=postgres BUILD_CONTEXT="$tmp/empty")"
mkdir -p "$tmp/repeat/src/main/resources/db/migration"
printf 'SELECT 1;\n' > "$tmp/repeat/src/main/resources/db/migration/R__seed.sql"
check "only repeatable migrations count as none" \
  "none|||migrations: no migrations found under $tmp/repeat/src/main/resources/db/migration" \
  "$(status MIGRATIONS=auto DATABASE=postgres BUILD_CONTEXT="$tmp/repeat")"
check "auto with no database does nothing" "none|||migrations: no database, nothing to apply" \
  "$(status MIGRATIONS=auto DATABASE=none BUILD_CONTEXT="$tmp/plain")"
check "on without a database is an error" "ERR|MIGRATIONS=on needs DATABASE=postgres or mysql" \
  "$(status MIGRATIONS=on DATABASE=none BUILD_CONTEXT="$tmp/plain")"

# --- up.sh file selection and the rendered overlay -----------------------------
tmpenv="$(mktemp -d)"; cp -R team "$tmpenv/t"
micro="$tmpenv/micro"; mkdir -p "$micro/src/main/resources/db/migration"
printf 'CREATE TABLE a (id int);\n' > "$micro/src/main/resources/db/migration/V1__a.sql"
fakebin="$tmpenv/bin"; mkdir -p "$fakebin"
printf '#!/usr/bin/env bash\necho "$* | $COMPOSE_FILE" >> "${DOCKER_CALLS:?}"\nexit 0\n' > "$fakebin/docker"; chmod +x "$fakebin/docker"
export DOCKER_CALLS="$tmpenv/docker-calls"
run_up() { # <env> <up.sh args...>: prints the DOCKER_CALLS lines
  printf '%s\n' "$1" > "$tmpenv/t/.env"
  : > "$DOCKER_CALLS"
  ( cd "$tmpenv/t" && PATH="$fakebin:$PATH" ./up.sh "${@:2}" >/dev/null 2>&1 ) || true
  cat "$DOCKER_CALLS"
}
render() { # <COMPOSE_FILE> <KEY=VALUE...>: merged config of the generated project
  local file="$1"; shift
  ( cd "$tmpenv/t"
    export COMPOSE_PATH_SEPARATOR=: COMPOSE_FILE="$file" SERVICE_ID=course-service SEGMENT=course PORT=8090 MGMT_PORT=8091 \
      DATABASE=postgres DB_PASSWORD=x BUILD_CONTEXT="$micro"
    for kv in "$@"; do export "$kv"; done
    docker compose config )
}
postgres_env="SERVICE_ID=course-service
SEGMENT=course
PORT=8090
DATABASE=postgres
BUILD_CONTEXT=$micro
DB_PASSWORD=x"

calls="$(run_up "$postgres_env" local)"
check "plain micro: up.sh loads the migrations overlay" "1" \
  "$(contains "$calls" 'compose up -d --build | docker-compose.yml:.generated/db.yml:.generated/migrate.yml')"
check "plain micro: the database service is substituted" "1" \
  "$(contains "$(cat "$tmpenv/t/.generated/migrate.yml")" 'course-db: {condition: service_healthy}')"
plain="$(render "docker-compose.yml:.generated/db.yml:.generated/migrate.yml" \
  MIGRATIONS_URL="jdbc:postgresql://course-db:5432/course" MIGRATIONS_PATH="$micro/src/main/resources/db/migration")" \
  || { echo "FAIL the overlay render failed"; fail=1; }
check "render: flyway image" "1" "$(contains "$plain" 'image: flyway/flyway:13.7.0-alpine')"
check "render: one-shot services" "2" "$(contains "$plain" "restart: 'no'")"
check "render: locations" "1" "$(contains "$plain" 'FLYWAY_LOCATIONS: filesystem:/flyway/sql')"
check "render: postgres URL" "1" "$(contains "$plain" 'FLYWAY_URL: jdbc:postgresql://course-db:5432/course')"
check "render: migrate container named after the instance" "1" "$(contains "$plain" 'container_name: course-service-migrate')"
check "render: the migrations folder is mounted read-only" "1" "$(contains "$plain" 'target: /flyway/sql')"
check "render: read-only mounts" "2" "$(contains "$plain" 'read_only: true')"
check "render: app and migrate wait for their dependencies" "2" "$(contains "$plain" 'condition: service_completed_successfully')"
check "render: migrate waits for the healthy database" "1" "$(contains "$plain" 'condition: service_healthy')"

printf '<dependency>flyway-core</dependency>\n' > "$micro/pom.xml"
check "embedded Flyway: up.sh composes exactly the old files" "1" \
  "$(contains "$(run_up "$postgres_env" local)" 'compose up -d --build | docker-compose.yml:.generated/db.yml')"
rm "$micro/pom.xml"
check "MIGRATIONS=off: up.sh composes exactly the old files" "1" \
  "$(contains "$(run_up "$postgres_env
MIGRATIONS=off" local)" 'compose up -d --build | docker-compose.yml:.generated/db.yml')"
check "no migration folder: up.sh composes exactly the old files" "1" \
  "$(contains "$(run_up "$(printf '%s\n' "$postgres_env" | sed "s|BUILD_CONTEXT=$micro|BUILD_CONTEXT=$tmpenv/empty|")" local)" 'compose up -d --build | docker-compose.yml:.generated/db.yml')"
check "down also removes the migrate container" "1" \
  "$(contains "$(run_up "$postgres_env" local --down)" 'compose down --remove-orphans | docker-compose.yml:.generated/db.yml:.generated/migrate.yml')"

# Failure path: compose gives up, the migrate container exited non-zero, up.sh shows the log tail
# and the two ways out instead of leaving the app restarting.
failbin="$tmpenv/failbin"; mkdir -p "$failbin"
cat > "$failbin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "compose up") echo 'service "migrate" didn'"'"'t complete successfully: exit 1' >&2; exit 1 ;;
  "compose logs") echo "ERROR: migration V1 failed"; exit 0 ;;
esac
if [ "$1" = inspect ] && [ "$2" = -f ]; then
  case "$3" in
    *ExitCode*) echo 3 ;;
    *) echo "" ;;
  esac
fi
exit 0
STUB
chmod +x "$failbin/docker"
printf '%s\n' "$postgres_env" > "$tmpenv/t/.env"
out="$( cd "$tmpenv/t" && PATH="$failbin:$PATH" ./up.sh local 2>&1 )"; up_rc=$?
check "up.sh fails when the migration fails" "1" "$([ "$up_rc" -ne 0 ] && echo 1 || echo 0)"
check "up.sh shows the migrate log tail" "1" "$(contains "$out" 'ERROR: migration V1 failed')"
check "up.sh names both ways out" "1" "$(contains "$out" 'set MIGRATIONS=off in .env')"

mysql_variant_env="SERVICE_ID=course-service
SEGMENT=course
PORT=8090
DATABASE=mysql
BUILD_CONTEXT=$micro
DB_PASSWORD=x
APP_VARIANT=ramiro"
calls="$(run_up "$mysql_variant_env" local)"
check "variant: up.sh loads the migrations overlay" "1" \
  "$(contains "$calls" 'compose up -d --build | docker-compose.yml:docker-compose.variant.yml:.generated/db.yml:.generated/migrate.yml')"
check "variant: the variant database is substituted" "1" \
  "$(contains "$(cat "$tmpenv/t/.generated/migrate.yml")" 'course-service-ramiro-db: {condition: service_healthy}')"
variant="$(render "docker-compose.yml:docker-compose.variant.yml:.generated/db.yml:.generated/migrate.yml" \
  DATABASE=mysql APP_VARIANT_HINTS=ramiro APP_VARIANT_GROUP_SUFFIX=.ramiro INSTANCE=course-service-ramiro \
  MIGRATIONS_URL="jdbc:mysql://course-service-ramiro-db:3306/course" MIGRATIONS_PATH="$micro/src/main/resources/db/migration")" \
  || { echo "FAIL the variant overlay render failed"; fail=1; }
check "variant render: mysql URL and its own database" "1" "$(contains "$variant" 'FLYWAY_URL: jdbc:mysql://course-service-ramiro-db:3306/course')"
check "variant render: migrate container named after the instance" "1" "$(contains "$variant" 'container_name: course-service-ramiro-migrate')"

# --- verify.sh: the migrations section ----------------------------------------
# A stub docker returns a healthy micro and controls the database answers, so the block runs with
# no daemon. The WARN case is the failure this work fixes: migrations on disk, zero tables.
vbin="$tmpenv/vbin"; mkdir -p "$vbin"
cat > "$vbin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  inspect)
    if [ "$2" = "-f" ]; then
      case "$3" in
        *Health.Status*) echo "${FAKE_HEALTH:-healthy}" ;;
        *ExitCode*) echo 0 ;;
        *) echo "" ;;
      esac
      exit 0
    fi
    exit 1 ;;
  exec)
    container="$2"; shift 2
    case "$container" in
      *-db)
        sql="${*: -1}"
        case "$sql" in
          *"WHERE NOT success"*) echo "${FAKE_FAILED:-0}" ;;
          *flyway_schema_history*) echo "${FAKE_HISTORY:-}" ;;
          *information_schema.tables*) echo "${FAKE_TABLES:-0}" ;;
        esac ;;
    esac
    exit 0 ;;
esac
exit 0
STUB
chmod +x "$vbin/docker"
micro_embedded="$tmpenv/micro-embedded"
mkdir -p "$micro_embedded/src/main/resources/db/migration"
printf 'CREATE TABLE a (id int);\n' > "$micro_embedded/src/main/resources/db/migration/V1__a.sql"
printf '<dependency>flyway-core</dependency>\n' > "$micro_embedded/pom.xml"
verify_env="SERVICE_ID=course-service
SEGMENT=course
PORT=8090
DATABASE=postgres
BUILD_CONTEXT=$micro
DB_PASSWORD=x
MIGRATIONS=auto"
embedded_env="$(printf '%s\n' "$verify_env" | sed "s|BUILD_CONTEXT=$micro|BUILD_CONTEXT=$micro_embedded|")"
run_verify() { # <env> [KEY=VALUE...]: prints verify.sh's migrations section
  printf '%s\n' "$1" > "$tmpenv/t/.env"; shift
  ( cd "$tmpenv/t"
    export PATH="$vbin:$PATH"
    for kv in "$@"; do export "$kv"; done
    ./verify.sh local 2>&1 ) | sed -n '/^== migrations ==/,/^== /p'
}
check "verify: embedded micro with an empty database warns" "1" \
  "$(contains "$(run_verify "$embedded_env" FAKE_TABLES=0)" 'WARN  the micro ships migrations but the database has no tables')"
check "verify: apply without history fails" "1" \
  "$(contains "$(run_verify "$verify_env" FAKE_TABLES=0 FAKE_HISTORY=)" 'FAIL  the migrations did not apply cleanly')"
check "verify: a failed migration fails" "1" \
  "$(contains "$(run_verify "$verify_env" FAKE_TABLES=3 FAKE_HISTORY=3 FAKE_FAILED=1)" 'FAIL  the migrations did not apply cleanly')"
check "verify: a good history is OK" "1" \
  "$(contains "$(run_verify "$verify_env" FAKE_TABLES=12 FAKE_HISTORY=5 FAKE_FAILED=0)" 'OK    migrations applied: 5 row(s) in flyway_schema_history')"

# --- parity when migrations do not apply --------------------------------------
if git rev-parse --verify -q origin/develop >/dev/null 2>&1; then
  pd="$tmp/parity"; mkdir -p "$pd"
  git archive origin/develop team | tar -x -C "$pd"
  ( cd "$pd/team" && mkdir -p .generated
    sed -e "s/__SEGMENT__/course/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/postgres.yml > .generated/db.yml )
  parity_render() { ( cd "$pd/team"
    export COMPOSE_PATH_SEPARATOR=: COMPOSE_FILE="$1" SERVICE_ID=course-service SEGMENT=course PORT=8090 MGMT_PORT=8091 \
      DATABASE=postgres DB_PASSWORD=x BUILD_CONTEXT=../.. TS_AUTHKEY=x VAULT_ADDR=https://tpi-vault:8200
    docker compose config ); }
  old_local="$(parity_render docker-compose.yml:.generated/db.yml)"
  old_mesh="$(parity_render docker-compose.yml:docker-compose.mesh.yml:.generated/db.yml)"
  old_vault="$(parity_render docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:.generated/db.yml)"
  cp -R team/. "$pd/team/"
  check "parity: local render unchanged" "0" "$(diff <(printf '%s\n' "$old_local") <(parity_render docker-compose.yml:.generated/db.yml) | wc -l)"
  check "parity: mesh render unchanged" "0" "$(diff <(printf '%s\n' "$old_mesh") <(parity_render docker-compose.yml:docker-compose.mesh.yml:.generated/db.yml) | wc -l)"
  check "parity: mesh + vault render unchanged" "0" "$(diff <(printf '%s\n' "$old_vault") <(parity_render docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:.generated/db.yml) | wc -l)"
else
  echo "skip parity vs origin/develop (no origin/develop ref)"
fi

exit "$fail"
