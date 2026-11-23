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
# Under the repo, not the system tmp dir, and kept RELATIVE (never resolved with `pwd`): on
# Git Bash, only argv gets MSYS's automatic POSIX->Windows path translation — an absolute POSIX
# path stuffed into an env var like COMPOSE_FILE reaches Docker Compose unconverted and gets
# mis-joined with its own (Windows-style) idea of the current directory. A relative path has
# nothing for either side to mistranslate. This dir is only ever read from the repo root (no `cd`
# happens between creating it and using it in filled_env below).
tmp="$(mktemp -d ./.ci-tmp.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT

# `${VAR:?}` rejects empty values, so empty template values become a placeholder for CI only.
filled_env() {
  sed -E 's/^([A-Z0-9_]+)=$/\1=ci-placeholder/' "$1" > "$tmp/$(basename "$1")"
  echo "$tmp/$(basename "$1")"
}

# Vault owns the identity passwords in this flow. Keep every unrelated CI placeholder while
# proving that Compose accepts those two values as explicitly empty before applying the override.
vault_env() {
  local source
  source="$(filled_env "$1")"
  sed -E 's/^(MYSQL_ROOT_PASSWORD|USERS_DB_PASSWORD)=ci-placeholder$/\1=/' \
    "$source" > "$tmp/vault-$(basename "$1")"
  echo "$tmp/vault-$(basename "$1")"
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
check "server with notifications" .env.server.example "docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:docker-compose.notifications.yml"
check "server with storage" .env.server.example "docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:docker-compose.notifications.yml:docker-compose.storage.yml"

if COMPOSE_FILE="docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml" \
    docker compose --env-file "$(vault_env .env.server.example)" config -q; then
  echo "OK    server with Vault-owned identity passwords"
else
  echo "FAIL  server with Vault-owned identity passwords"; fail=1
fi
checked=$((checked + 1))

if [ -x scripts/render-registry.sh ] && [ -f registry/services.yml ]; then
  if scripts/render-registry.sh --check; then echo "OK    registry render"; else echo "FAIL  registry render"; fail=1; fi
else
  echo "FAIL  registry render (missing scripts/render-registry.sh or registry/services.yml)"; fail=1
fi
checked=$((checked + 1))

if python3 -c 'import yaml' 2>/dev/null; then
  permission_args=(--known-gaps registry/permission-known-gaps.yml)
  if [ -n "${TPI_PERMISSION_MATRIX:-}" ]; then
    permission_args+=(--matrix "$TPI_PERMISSION_MATRIX")
  fi
  if python3 scripts/check-permissions.py "${permission_args[@]}"; then
    echo "OK    permission consistency report (non-blocking)"
  else
    echo "WARN  permission consistency report could not run (non-blocking)"
  fi
else
  echo "SKIP  permission consistency report (no PyYAML here)"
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

if bash tests/shell/variant-lib-test.sh >/dev/null && bash tests/shell/variant-template-test.sh >/dev/null \
    && bash tests/shell/variant-verify-test.sh >/dev/null; then
  echo "OK    variant template"
else
  echo "FAIL  variant template (run bash tests/shell/variant-lib-test.sh, variant-template-test.sh and variant-verify-test.sh)"; fail=1
fi
checked=$((checked + 1))

if bash tests/shell/extras-lib-test.sh >/dev/null; then
  echo "OK    extras template"
else
  echo "FAIL  extras template (run bash tests/shell/extras-lib-test.sh)"; fail=1
fi
checked=$((checked + 1))

if bash tests/shell/migrations-test.sh >/dev/null; then
  echo "OK    migrations template"
else
  echo "FAIL  migrations template (run bash tests/shell/migrations-test.sh)"; fail=1
fi
checked=$((checked + 1))

if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  if bash tests/shell/migrations-docker-test.sh >/dev/null; then
    echo "OK    migrations database"
  else
    echo "FAIL  migrations database (run bash tests/shell/migrations-docker-test.sh)"; fail=1
  fi
  checked=$((checked + 1))
  if bash tests/shell/kafka-isolated-docker-test.sh >/dev/null; then
    echo "OK    kafka isolated"
  else
    echo "FAIL  kafka isolated (run bash tests/shell/kafka-isolated-docker-test.sh)"; fail=1
  fi
  checked=$((checked + 1))
  if bash tests/shell/extras-docker-test.sh >/dev/null; then
    echo "OK    extras containers"
  else
    echo "FAIL  extras containers (run bash tests/shell/extras-docker-test.sh)"; fail=1
  fi
  checked=$((checked + 1))
else
  echo "SKIP  migrations database (no Docker daemon)"
  echo "SKIP  kafka isolated (no Docker daemon)"
  echo "SKIP  extras containers (no Docker daemon)"
fi

if bash tests/shell/variant-front-test.sh >/dev/null; then
  echo "OK    variant front"
else
  echo "FAIL  variant front (run bash tests/shell/variant-front-test.sh)"; fail=1
fi
checked=$((checked + 1))

if bash tests/shell/front-nginx-test.sh >/dev/null; then
  echo "OK    front nginx"
else
  echo "FAIL  front nginx (run bash tests/shell/front-nginx-test.sh)"; fail=1
fi
checked=$((checked + 1))

if [ -f team/docker-compose.yml ]; then
  (
    cd team
    # A scratch file of its own, relative to team/ itself: reusing the top-level $tmp here would
    # mean crossing the `cd` above with a path computed from the other side of it, which is
    # exactly the kind of absolute-path handoff that breaks on Git Bash (see the note above).
    dbfile=".ci-tmp.db.yml"
    trap 'rm -f "$dbfile"' EXIT
    export COMPOSE_PATH_SEPARATOR=:
    export SERVICE_ID=ci-service SEGMENT=ci PORT=8090 MGMT_PORT=8091 TS_AUTHKEY=x DB_PASSWORD=x VAULT_ADDR=https://tpi-vault:8200
    sed -e "s/__SEGMENT__/ci/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/mysql.yml > "$dbfile"
    COMPOSE_FILE="docker-compose.yml:$dbfile" docker compose config -q
    COMPOSE_FILE="docker-compose.yml:docker-compose.mesh.yml:$dbfile" docker compose config -q
    COMPOSE_FILE="docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:$dbfile" docker compose config -q
  ) && echo "OK    team template" || { echo "FAIL  team template"; fail=1; }
else
  echo "FAIL  team template (missing team/docker-compose.yml)"; fail=1
fi
checked=$((checked + 1))

if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 && [ -f nginx/test/variant-edge.sh ]; then
  if bash nginx/test/variant-edge.sh >/dev/null; then
    echo "OK    variant edge"
  else
    echo "FAIL  variant edge (run bash nginx/test/variant-edge.sh)"; fail=1
  fi
  checked=$((checked + 1))
fi

if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 && [ -f nginx/test/real-ip-edge.sh ]; then
  if bash nginx/test/real-ip-edge.sh >/dev/null; then
    echo "OK    real ip edge"
  else
    echo "FAIL  real ip edge (run bash nginx/test/real-ip-edge.sh)"; fail=1
  fi
  checked=$((checked + 1))
fi

if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 && [ -f nginx/test/assessment-ai-edge.sh ]; then
  if bash nginx/test/assessment-ai-edge.sh >/dev/null; then
    echo "OK    assessment ai edge"
  else
    echo "FAIL  assessment ai edge (run bash nginx/test/assessment-ai-edge.sh)"; fail=1
  fi
  checked=$((checked + 1))
fi

exit "$fail"
