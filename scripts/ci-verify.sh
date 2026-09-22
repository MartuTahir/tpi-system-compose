#!/usr/bin/env bash
# Validates every compose layering, the registry render and the unit tests.
# Missing files are skipped, so the script stays green while the repo is built up.
set -euo pipefail
cd "$(dirname "$0")/.."

fail=0
checked=0
tmp="$(mktemp -d)"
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
    [ -f "$f" ] || { echo "SKIP  $label (missing $f)"; return 0; }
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
  checked=$((checked + 1))
fi

if [ -d tests ]; then
  if ! python3 -c 'import yaml' 2>/dev/null; then
    echo "SKIP  unit tests (no PyYAML here: pip install pyyaml==6.0.2; CI always installs it)"
  elif python3 -m unittest discover -s tests -v; then echo "OK    unit tests"
  else echo "FAIL  unit tests"; fail=1; fi
  checked=$((checked + 1))
fi

if [ -f team/docker-compose.yml ]; then
  (
    cd team
    export SERVICE_ID=ci-service SEGMENT=ci PORT=8090 MGMT_PORT=8091 TS_AUTHKEY=x DB_PASSWORD=x VAULT_ADDR=https://tpi-vault:8200
    mkdir -p "$tmp/team" && sed -e "s/__SEGMENT__/ci/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/mysql.yml > "$tmp/team/db.yml"
    COMPOSE_FILE="docker-compose.yml:$tmp/team/db.yml" docker compose config -q
    COMPOSE_FILE="docker-compose.yml:docker-compose.mesh.yml:$tmp/team/db.yml" docker compose config -q
    COMPOSE_FILE="docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:$tmp/team/db.yml" docker compose config -q
  ) && echo "OK    team template" || { echo "FAIL  team template"; fail=1; }
  checked=$((checked + 1))
fi

[ "$checked" -gt 0 ] || echo "Nothing to verify yet."
exit "$fail"
