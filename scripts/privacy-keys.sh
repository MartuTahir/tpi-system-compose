#!/usr/bin/env bash
# Helper for the two irreversible privacy keys (docs/privacy-keys.md).
#   scripts/privacy-keys.sh generate          prints PRIVACY_SEAL_KEY and PRIVACY_LEGAJO_PEPPER lines
#   scripts/privacy-keys.sh check [env-file]  fails unless both are set, base64 and at least 32 bytes
set -euo pipefail

min_bytes=32

decoded_bytes() { printf '%s' "$1" | base64 -d 2>/dev/null | wc -c | tr -d ' '; }

case "${1:-}" in
  generate)
    printf 'PRIVACY_SEAL_KEY=%s\n' "$(openssl rand -base64 32 | tr -d '\n')"
    printf 'PRIVACY_LEGAJO_PEPPER=%s\n' "$(openssl rand -base64 32 | tr -d '\n')"
    ;;
  check)
    file="${2:-.env}"
    [[ -f "$file" ]] || { echo "env file not found: $file" >&2; exit 1; }
    status=0
    for name in PRIVACY_SEAL_KEY PRIVACY_LEGAJO_PEPPER; do
      value="$(grep -E "^${name}=" "$file" | tail -n 1 | cut -d= -f2- | tr -d '\r' || true)"
      if [[ -z "$value" ]]; then
        echo "$name is empty in $file: run scripts/privacy-keys.sh generate" >&2; status=1
      elif [[ "$(decoded_bytes "$value")" -lt "$min_bytes" ]]; then
        echo "$name in $file is not base64 of at least $min_bytes bytes" >&2; status=1
      fi
    done
    exit "$status"
    ;;
  *)
    echo "usage: $0 generate | check [env-file]" >&2; exit 2
    ;;
esac
