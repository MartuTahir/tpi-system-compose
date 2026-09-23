#!/usr/bin/env bash
# Validates every compose layering, the registry render and the unit tests.
set -euo pipefail
cd "$(dirname "$0")/.."

# Every file this script checks for is expected to exist now that phase 0 is done: a missing one
# is a broken repo (an accidental delete, a bad rebase), not "not built yet". Fail loudly instead
# of skipping, or CI would stay green after losing something essential.
export COMPOSE_PATH_SEPARATOR=:

fail=0
checked=0
# Under the repo, not the system tmp dir: on Git Bash, an absolute /tmp/... path gets mangled by
# MSYS's auto path-conversion before it reaches Docker Compose (which then looks for a literal
# "C:\tmp\..." path and fails). A relative path under the project has no such conversion to trip
# on either way.
tmp="$(mktemp -d ./.ci-tmp.XXXXXX)"
tmp="$(cd "$tmp" && pwd)"   # absolute now, so it still resolves correctly after a `cd team` below
trap 'rm -rf "$tmp"' EXIT

# `${VAR:?}` rejects empty values, so empty template values become a placeholder for CI only.
filled_env() {
  sed -E 's/^([A-Z0-9_]+)=$/\1=ci-placeholder/' "$1" > "$tmp/$(basename "$1")"
  echo "$tmp/$(basename "$1")"
}

# One row per machine, as in section 6 of the design: <label> <env template> <COMPOSE_FILE>.
check() {
  local label="$1" env_file="$2" files="$3"
  for f in "$env_file" ${files//:/ }; do
    [ -f "$f" ] || { echo "FAIL  $label (missing $f)"; fail=1; checked=$((checked + 1)); return 0; }
  done
  if COMPOSE_FILE="$files" docker compose --env-file "$(filled_env "$env_file")" config -q; then
    echo "OK    $label"
  else
    echo "FAIL  $label"; fail=1
  fi
  checked=$((checked + 1))
}

check "flow A" .env.example        "docker-compose.yml:registry/generated/micros.yml"
check "server" .env.server.example "docker-compose.yml:docker-compose.mesh.yml"
check "server with Vault" .env.server.example "docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml"

if [ -x scripts/render-registry.sh ] && [ -f registry/services.yml ]; then
  if scripts/render-registry.sh --check; then echo "OK    registry render"; else echo "FAIL  registry render"; fail=1; fi
else
  echo "FAIL  registry render (missing scripts/render-registry.sh or registry/services.yml)"; fail=1
fi
checked=$((checked + 1))

if [ -d tests ]; then
  if ! python3 -c 'import yaml' 2>/dev/null; then
    echo "SKIP  unit tests (no PyYAML here: pip install pyyaml==6.0.2; CI always installs it)"
  elif python3 -m unittest discover -s tests -v; then echo "OK    unit tests"
  else echo "FAIL  unit tests"; fail=1; fi
else
  echo "FAIL  unit tests (missing tests/)"; fail=1
fi
checked=$((checked + 1))

if [ -f team/docker-compose.yml ]; then
  (
    cd team
    export COMPOSE_PATH_SEPARATOR=:
    export SERVICE_ID=ci-service SEGMENT=ci PORT=8090 MGMT_PORT=8091 TS_AUTHKEY=x DB_PASSWORD=x VAULT_ADDR=https://tpi-vault:8200
    mkdir -p "$tmp/team" && sed -e "s/__SEGMENT__/ci/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/mysql.yml > "$tmp/team/db.yml"
    COMPOSE_FILE="docker-compose.yml:$tmp/team/db.yml" docker compose config -q
    COMPOSE_FILE="docker-compose.yml:docker-compose.mesh.yml:$tmp/team/db.yml" docker compose config -q
    COMPOSE_FILE="docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:$tmp/team/db.yml" docker compose config -q
  ) && echo "OK    team template" || { echo "FAIL  team template"; fail=1; }
else
  echo "FAIL  team template (missing team/docker-compose.yml)"; fail=1
fi
checked=$((checked + 1))

exit "$fail"
