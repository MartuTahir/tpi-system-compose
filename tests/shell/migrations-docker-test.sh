#!/usr/bin/env bash
# Real-database test for team/docker-compose.migrate.yml, in its own tpimg- project: a fixture of
# two migrations applies, a second run is a no-op and a broken migration fails. Set
# MIGRATIONS_REAL_DIR=<folder> to also apply a real micro's migrations to a second project.
# Skips itself, honestly, when there is no Docker daemon.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  echo "SKIP  migrations docker (no Docker daemon)"
  exit 0
fi
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }

work="$(mktemp -d)"
projects=""
cleanup() {
  local entry project seg
  for entry in $projects; do
    project="${entry%%|*}"
    seg="$(printf '%s' "${entry#*|}" | cut -d'|' -f1)"
    docker rm -f "$project-migrate" "$project-app" "$seg-db" >/dev/null 2>&1 || true
    docker network rm "${project}_internal" "${project}_default" >/dev/null 2>&1 || true
    docker volume rm "${project}_${seg}-db-data" >/dev/null 2>&1 || true
  done
  rm -rf "$work"
}
trap cleanup EXIT

wait_exited() { # <container>: prints its exit code, or "timeout" after 120 s
  local i state
  for i in $(seq 1 120); do
    state="$(docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null || true)"
    if [ "$state" = exited ]; then docker inspect -f '{{.State.ExitCode}}' "$1"; return 0; fi
    sleep 1
  done
  echo timeout
}

q() { # <segment> <sql>: scalar query against the project's database
  docker exec "$1-db" psql -U "$1" -d "$1" -tAc "$2" | tr -d '[:space:]'
}

start() { # <project> <segment> <compose dir> <migrations path>: renders the db + migrate files and starts them
  local project="$1" seg="$2" cdir="$3" mpath="$4"
  mkdir -p "$cdir"
  sed -e "s/__SEGMENT__/$seg/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" \
    "$REPO/team/db/postgres.yml" > "$cdir/db.yml"
  sed -e "s/__DB_SERVICE__/$seg-db/g" "$REPO/team/docker-compose.migrate.yml" > "$cdir/migrate.yml"
  # The overlay only adds app.depends_on; the test never builds the micro, so app is a stub that
  # exits immediately after the migration (it also proves the dependency order Compose enforces).
  printf 'services:\n  app:\n    image: busybox:1.37-musl\n    container_name: ${INSTANCE:?}-app\n    command: ["true"]\n    restart: "no"\nnetworks:\n  internal: {}\n' > "$cdir/app.yml"
  ( cd "$cdir"
    INSTANCE="$project" SEGMENT="$seg" DB_PASSWORD="tpimg-test-password" \
      MIGRATIONS_URL="jdbc:postgresql://$seg-db:5432/$seg" MIGRATIONS_PATH="$mpath" \
      COMPOSE_FILE="db.yml:migrate.yml:app.yml" docker compose -p "$project" up -d >/dev/null ) || true
  projects="$projects $project|$seg|$cdir"
}

project="tpimg-$$"; seg="tpimg$$"
fixture="$work/fixture"
mkdir -p "$fixture/migrations"
printf 'CREATE TABLE alpha (id int);\n' > "$fixture/migrations/V1__alpha.sql"
printf 'CREATE TABLE beta (id int);\n' > "$fixture/migrations/V2__beta.sql"
start "$project" "$seg" "$fixture" migrations
check "fixture: flyway exits 0" "0" "$(wait_exited "$project-migrate")"
check "fixture: two successful rows" "2" "$(q "$seg" 'select count(*) from flyway_schema_history where success')"
check "fixture: both tables exist" "2" \
  "$(q "$seg" "select count(*) from information_schema.tables where table_schema='public' and table_name in ('alpha','beta')")"

# Idempotent: a second run applies nothing and the history does not grow.
docker rm -f "$project-migrate" >/dev/null
start "$project" "$seg" "$fixture" migrations
check "second run: flyway exits 0" "0" "$(wait_exited "$project-migrate")"
check "second run: the history does not grow" "2" "$(q "$seg" 'select count(*) from flyway_schema_history')"

# A broken migration fails with a non-zero exit and leaves a failed row in the history.
printf 'CREATE TABLE gamma (id int);\nTHIS IS NOT SQL;\n' > "$fixture/migrations/V3__broken.sql"
docker rm -f "$project-migrate" >/dev/null
start "$project" "$seg" "$fixture" migrations
code="$(wait_exited "$project-migrate")"
check "broken migration: non-zero exit" "1" "$([ "$code" != 0 ] && echo 1 || echo 0)"
check "broken migration: it is not recorded as applied" "2" "$(q "$seg" 'select count(*) from flyway_schema_history where success')"
check "broken migration: its version has no row" "0" "$(q "$seg" "select count(*) from flyway_schema_history where version = '3'")"

# Optional: a real micro's folder, read-only, in its own project.
if [ -n "${MIGRATIONS_REAL_DIR:-}" ] && [ -d "$MIGRATIONS_REAL_DIR" ]; then
  project="tpimg-$$-real"; seg="tpimgreal$$"
  expected="$(find "$MIGRATIONS_REAL_DIR" -type f -name 'V*__*.sql' | wc -l | tr -d ' ')"
  start "$project" "$seg" "$work/real" "$MIGRATIONS_REAL_DIR"
  check "real folder: flyway exits 0" "0" "$(wait_exited "$project-migrate")"
  check "real folder: $expected migrations applied" "$expected" "$(q "$seg" 'select count(*) from flyway_schema_history where success')"
  check "real folder: no failed rows" "0" "$(q "$seg" 'select count(*) from flyway_schema_history where not success')"
elif [ -n "${MIGRATIONS_REAL_DIR:-}" ]; then
  echo "SKIP  real folder (MIGRATIONS_REAL_DIR does not exist)"
fi

exit "$fail"
