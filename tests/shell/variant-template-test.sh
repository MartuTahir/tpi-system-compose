#!/usr/bin/env bash
# Renders the team template with and without a variant (docker compose config, no daemon) and checks the names.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO/team"
. ./variant-lib.sh
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
has() { grep -c -F -x -e "$2" <<< "$1"; }
contains() { grep -c -F -e "$2" <<< "$1"; }

render() { # KEY=VALUE...: prints the merged config for mesh + vault + database
  ( export COMPOSE_PATH_SEPARATOR=:
    export SERVICE_ID=course-service SEGMENT=course PORT=8090 MGMT_PORT=8091 TS_AUTHKEY=x DB_PASSWORD=x VAULT_ADDR=https://tpi-vault:8200
    unset APP_VARIANT APP_VARIANT_GROUP APP_INSTANCE_ID INSTANCE
    for kv in "$@"; do export "$kv"; done
    variant_resolve || exit 1
    dbfile="$(mktemp ./.db-test.XXXXXX)"; trap 'rm -f "$dbfile" "$dbfile.new"' EXIT
    sed -e "s/__SEGMENT__/$SEGMENT/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/postgres.yml > "$dbfile"
    files="docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml"
    if [ -n "${APP_VARIANT:-}" ]; then
      files="$files:docker-compose.variant.yml"
      variant_rename_db "$dbfile" "$SEGMENT" "$INSTANCE"
    fi
    COMPOSE_FILE="$files:$dbfile" docker compose config )
}

plain="$(render)" || { echo "FAIL the plain render failed"; exit 1; }
check "plain: project" "1" "$(has "$plain" 'name: course-service')"
check "plain: sidecar" "1" "$(contains "$plain" 'container_name: course-service-mesh')"
check "plain: vault agent" "1" "$(contains "$plain" 'container_name: course-service-vault-agent')"
check "plain: database" "1" "$(contains "$plain" 'container_name: course-db')"
check "plain: tailnet hostname" "1" "$(contains "$plain" 'TS_HOSTNAME: course-service')"
check "plain: no hint metadata" "0" "$(contains "$plain" 'EUREKA_INSTANCE_METADATAMAP_HINT')"
check "plain: no group suffix" "0" "$(contains "$plain" 'APP_VARIANT_GROUP_SUFFIX')"

variant="$(render APP_VARIANT=ramiro)" || { echo "FAIL the variant render failed"; exit 1; }
check "variant: project" "1" "$(has "$variant" 'name: course-service-ramiro')"
check "variant: sidecar" "1" "$(contains "$variant" 'container_name: course-service-ramiro-mesh')"
check "variant: app container" "1" "$(has "$variant" '    container_name: course-service-ramiro')"
check "variant: vault agent" "1" "$(contains "$variant" 'container_name: course-service-ramiro-vault-agent')"
check "variant: database container" "1" "$(contains "$variant" 'container_name: course-service-ramiro-db')"
check "variant: tailnet hostname" "1" "$(contains "$variant" 'TS_HOSTNAME: course-service-ramiro')"
check "variant: eureka hint" "1" "$(contains "$variant" 'EUREKA_INSTANCE_METADATAMAP_HINT: ramiro')"
check "variant: group suffix" "1" "$(contains "$variant" 'APP_VARIANT_GROUP_SUFFIX: .ramiro')"
check "variant: instance id" "1" "$(contains "$variant" 'APP_INSTANCE_ID: course-service:ramiro')"
check "variant: no stable names left" "0" "$(contains "$variant" 'container_name: course-db')"

two="$(render APP_VARIANT=ramiro,martina APP_VARIANT_GROUP=martina)" || { echo "FAIL the multi-hint render failed"; exit 1; }
check "multi-hint: hints in Eureka" "1" "$(contains "$two" 'EUREKA_INSTANCE_METADATAMAP_HINT: ramiro,martina')"
check "multi-hint: names use the group" "1" "$(has "$two" 'name: course-service-martina')"

# up.sh must refuse an invalid variant before it touches Docker (no .env needed beyond the variables below).
cd "$REPO/team"
tmpenv="$(mktemp -d)"; cp -R . "$tmpenv/t"; cd "$tmpenv/t"
fakebin="$tmpenv/bin"; mkdir -p "$fakebin"
printf '#!/usr/bin/env bash\necho "$* | $COMPOSE_FILE" >> "${DOCKER_CALLS:?}"\nexit 0\n' > "$fakebin/docker"; chmod +x "$fakebin/docker"
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nTS_AUTHKEY=x\nAPP_VARIANT=Ramiro\n' > .env
export DOCKER_CALLS="$tmpenv/docker-calls"; : > "$DOCKER_CALLS"
out="$(PATH="$fakebin:$PATH" ./up.sh mesh 2>&1)"; rc=$?
check "up.sh refuses an invalid variant" "1" "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
check "up.sh explains why" "1" "$(grep -c "APP_VARIANT" <<< "$out")"
check "up.sh does not reach Docker" "0" "$(wc -l < "$DOCKER_CALLS")"

# Parity: without a variant the script composes exactly the files it always did (the stub prints COMPOSE_FILE).
mkdir -p .vault; touch .vault/agent.hcl .vault/role_id .vault/secret_id .vault/ca.pem
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nTS_AUTHKEY=x\n' > .env
: > "$DOCKER_CALLS"; PATH="$fakebin:$PATH" ./up.sh mesh --vault >/dev/null 2>&1
check "plain mesh --vault composes the same files" "1" \
  "$(grep -c -F 'compose up -d --build | docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:.generated/db.yml' "$DOCKER_CALLS")"

# --down removes everything the variant started, not only the app service.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nTS_AUTHKEY=x\nAPP_VARIANT=ramiro\n' > .env
: > "$DOCKER_CALLS"; PATH="$fakebin:$PATH" ./up.sh mesh --down --volumes >/dev/null 2>&1
check "down removes the variant's services, orphans and volumes" "1" \
  "$(grep -c -F 'compose down --remove-orphans -v | docker-compose.yml:docker-compose.mesh.yml:docker-compose.variant.yml:.generated/db.yml' "$DOCKER_CALLS")"
cd "$REPO/team" && rm -rf "$tmpenv"

# verify.sh must derive its names from the instance (static check: no daemon, it only reads the script).
cd "$REPO/team"
check "verify.sh sources the variant library" "1" "$(grep -c '^\. \./variant-lib.sh' verify.sh)"
check "verify.sh names the container from the instance" "1" "$(grep -c 'MICRO="\$INSTANCE"' verify.sh)"
check "verify.sh checks the database host of the instance" "1" "$(grep -c 'variant_db_host' verify.sh)"
check "verify.sh checks the Eureka hint" "1" "$(grep -c 'variant_hint_registered' verify.sh)"
check "verify.sh finds the instance registered on an IP" "1" "$(grep -c 'variant_instance_id_for_ip' verify.sh)"
check "verify.sh checks the hint on that IP" "1" "$(grep -c 'variant_hint_on_ip' verify.sh)"

exit "$fail"
