#!/usr/bin/env bash
# Buckets, credentials and seed data for the LOCAL Garage (docs/local-vault-garage.md).
#
#   scripts/garage-seed.sh provision                       buckets/keys/quotas from registry/storage.yml,
#                                                          each key into Vault, CORS for the local front
#                                                          and the `expire` lifecycle rules of storage.yml
#   scripts/garage-seed.sh upload <bucket> <path> [prefix] a file or a directory tree into a bucket
#   scripts/garage-seed.sh ls <bucket> [prefix]            what a bucket holds
#
# provision is idempotent (scripts/garage-provision.sh does the Garage side). Where the credentials go:
#   a bucket owner <service>  ->  S3_ACCESS_KEY, S3_SECRET_KEY merged into secret/tpi/<service>/env,
#                                 the names the services read, so the Agent renders them in app.env
#   tpi-admin (bucket owner flag, CORS) -> secret/tpi/platform/garage-admin (access_key, secret_key)
# upload uses the bucket owner's credential, read from Vault, and skips an object that is already
# there with the same content. Nothing secret is printed.
#
#   STACK_DIR         default ~/stack-onbranch;  STACK_NETWORK  default tpi-onbranch_default
#   CORS_ORIGINS      default http://localhost:4200,http://127.0.0.1:4200 (the local ng serve)
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../local/vault-garage/lib.sh
. "$REPO/local/vault-garage/lib.sh"
STACK_NETWORK="${STACK_NETWORK:-tpi-onbranch_default}"
CORS_ORIGINS="${CORS_ORIGINS:-http://localhost:4200,http://127.0.0.1:4200}"

garage() { docker exec -i -e RUST_LOG=warn "$GARAGE_CONTAINER" /garage "$@" </dev/null; }

# Runs scripts/garage_s3.py with boto3 cached in a volume, so only the first run downloads it.
# The credential reaches the container by name (-e VAR), never on a command line.
s3py() {
  local mounts=()
  [ -n "${S3PY_MOUNT:-}" ] && mounts=(-v "$S3PY_MOUNT:/data:ro")
  docker run --rm -i --memory 256m --network "$STACK_NETWORK" \
    -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e S3_ENDPOINT=http://garage:3900 \
    -v tpi-local-s3tools:/py -v "$REPO/scripts/garage_s3.py:/garage_s3.py:ro" "${mounts[@]}" \
    python:3.12-alpine sh -c '
      [ -d /py/boto3 ] || pip install -q --no-cache-dir --disable-pip-version-check --root-user-action=ignore \
        --target /py boto3==1.35.99 >/dev/null
      PYTHONPATH=/py exec python /garage_s3.py "$@"' sh "$@" </dev/null
}

owner_of() {
  python3 - "$REPO/registry/storage.yml" "$1" <<'EOF'
import sys, yaml
b = (yaml.safe_load(open(sys.argv[1])) or {}).get("buckets", {}).get(sys.argv[2])
if not b: sys.exit(f"bucket {sys.argv[2]} is not in registry/storage.yml")
print(b["owner"])
EOF
}

# Exports AWS_* for a credential stored by `provision`.
use_key() {
  local_vault_token
  if [ "$1" = tpi-admin ]; then
    AWS_ACCESS_KEY_ID="$(vault_cli kv get -mount=secret -field=access_key tpi/platform/garage-admin </dev/null)"
    AWS_SECRET_ACCESS_KEY="$(vault_cli kv get -mount=secret -field=secret_key tpi/platform/garage-admin </dev/null)"
  else
    AWS_ACCESS_KEY_ID="$(vault_cli kv get -mount=secret -field=S3_ACCESS_KEY "tpi/$1/env" </dev/null)"
    AWS_SECRET_ACCESS_KEY="$(vault_cli kv get -mount=secret -field=S3_SECRET_KEY "tpi/$1/env" </dev/null)"
  fi
  export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
}

provision() {
  GARAGE_CONTAINER="$GARAGE_CONTAINER" "$REPO/scripts/garage-provision.sh"
  local keys
  keys="$(python3 "$REPO/scripts/storage_plan.py" | awk '$1=="key"{print $2}')"
  for k in $keys; do
    local info id secret
    info="$(garage key info --show-secret "$k")"
    id="$(sed -n 's/^Key ID: *//p' <<<"$info" | tr -d '\r')"
    secret="$(sed -n 's/^Secret key: *//p' <<<"$info" | tr -d '\r')"
    [ -n "$id" ] && [ -n "$secret" ] || { echo "no credential '$k' in Garage" >&2; exit 1; }
    if [ "$k" = tpi-admin ]; then
      printf 'access_key=%s\nsecret_key=%s\n' "$id" "$secret" \
        | "$REPO/scripts/vault-load-env.sh" env platform - --path garage-admin
    else
      printf 'S3_ACCESS_KEY=%s\nS3_SECRET_KEY=%s\n' "$id" "$secret" \
        | "$REPO/scripts/vault-load-env.sh" env "$k" -
    fi
  done
  unset info id secret
  use_key tpi-admin
  local b
  for b in $(python3 "$REPO/scripts/storage_plan.py" | awk '$1=="bucket"{print $2}'); do
    if [ "$b" = users-avatars ]; then s3py cors "$b" "$CORS_ORIGINS" --expire-pending
    else s3py cors "$b" "$CORS_ORIGINS"; fi
  done
  # Lifecycle rules declared as `expire` in storage.yml (the privacy exports and evidence buckets).
  local _ bucket prefix days
  while read -r _ bucket prefix days; do s3py expire "$bucket" "$prefix" "$days"; done     < <(python3 "$REPO/scripts/storage_plan.py" | awk '$1=="expire"')
}

cmd="${1:-}"; shift || true
case "$cmd" in
  provision) provision ;;
  upload)
    bucket="${1:?usage: upload <bucket> <path> [prefix]}" src="${2:?usage: upload <bucket> <path> [prefix]}"
    [ -e "$src" ] || { echo "$src does not exist" >&2; exit 1; }
    src="$(cd "$(dirname "$src")" && pwd)/$(basename "$src")"
    use_key "$(owner_of "$bucket")"
    if [ -d "$src" ]; then S3PY_MOUNT="$src" s3py upload "$bucket" /data "${3:-}"
    else S3PY_MOUNT="$(dirname "$src")" s3py upload "$bucket" "/data/$(basename "$src")" "${3:-}"; fi
    ;;
  ls)
    bucket="${1:?usage: ls <bucket> [prefix]}"
    use_key "$(owner_of "$bucket")"
    s3py ls "$bucket" "${2:-}"
    ;;
  *) sed -n '2,18p' "$0" >&2; exit 2 ;;
esac
