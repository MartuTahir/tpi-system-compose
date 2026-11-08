#!/usr/bin/env bash
# Applies registry/storage.yml to the running Garage: credentials, buckets, quotas and permissions.
#
# Idempotent: an existing key or bucket is left alone; quotas and permissions are re-applied.
# It never prints a secret: read one with `garage key info --show-secret <name>` straight into
# Vault (docs/storage.md). It only adds: a permission removed from storage.yml is revoked by hand.
#
#   ./scripts/garage-provision.sh    (on the server, from the repo, with the storage layer up)
#   GARAGE_CONTAINER=tpi-local-garage ./scripts/garage-provision.sh    (a local Garage)
set -euo pipefail
cd "$(dirname "$0")/.."

# Same fallback as render-registry.sh: a local Python with PyYAML, or a throwaway container.
if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
  plan="$(python3 scripts/storage_plan.py)"
else
  plan="$(MSYS_NO_PATHCONV=1 docker run --rm -v "$PWD:/work:ro" -w /work python:3.12-slim \
    sh -c 'pip install -q --no-cache-dir --disable-pip-version-check --target /tmp/py pyyaml==6.0.2 \
           && PYTHONPATH=/tmp/py python scripts/storage_plan.py')"
fi
plan="${plan//$'\r'/}"   # a native Windows Python prints CRLF

# RUST_LOG=warn keeps Garage's connection INFO lines out of the output. GARAGE_CONTAINER targets a
# Garage outside this Compose project (the local one, docs/local-vault-garage.md).
if [ -n "${GARAGE_CONTAINER:-}" ]; then
  garage() { docker exec -i -e RUST_LOG=warn "$GARAGE_CONTAINER" /garage "$@" </dev/null; }
else
  garage() { MSYS_NO_PATHCONV=1 docker compose exec -T -e RUST_LOG=warn garage /garage "$@" </dev/null; }
fi

garage status >/dev/null || { echo "Garage is not reachable: is the storage layer up?" >&2; exit 1; }
# Captured first: `| grep -q` under pipefail can fail on SIGPIPE and fake a missing layout.
layout="$(garage layout show 2>/dev/null || true)"
[[ "$layout" == *"Current cluster layout version: "[1-9]* ]] \
  || { echo "Garage has no layout yet: run 'garage layout assign' and 'apply' first (docs/storage.md)." >&2; exit 1; }

while read -r action a b c; do
  case "$action" in
    key)
      # `key create` prints the secret: its output is discarded on purpose.
      if garage key info "$a" >/dev/null 2>&1; then echo "kept:    key $a"
      else garage key create "$a" >/dev/null; echo "created: key $a"; fi
      ;;
    bucket)
      if garage bucket info "$a" >/dev/null 2>&1; then echo "kept:    bucket $a"
      else garage bucket create "$a" >/dev/null; echo "created: bucket $a"; fi
      garage bucket set-quotas "$a" --max-size "$b" >/dev/null
      echo "quota:   $a $b"
      ;;
    allow)
      flags=()
      for p in ${c//,/ }; do flags+=("--$p"); done
      garage bucket allow "${flags[@]}" "$a" --key "$b" >/dev/null
      echo "allowed: $b on $a ($c)"
      ;;
    expire) ;;   # a lifecycle rule goes through the S3 API: scripts/garage-seed.sh, docs/storage.md
    *) echo "unknown plan line: $action" >&2; exit 1 ;;
  esac
done <<< "$plan"
