#!/usr/bin/env bash
# Unit tests for team/extras-lib.sh. No Docker needed.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO/team"
. ./extras-lib.sh
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }

# resolve <csv>: prints the normalized list, or ERR when it refuses.
resolve() { extras_resolve "${1:-}" 2>/dev/null || { echo ERR; return 0; }; }

check "no extras changes nothing" "" "$(resolve)"
check "redis" "redis" "$(resolve redis)"
check "mail" "mail" "$(resolve mail)"
check "both, in a fixed order" "redis,mail" "$(resolve mail,redis)"
check "a repeat is the same extra" "redis,mail" "$(resolve redis,mail,redis)"
check "an unknown extra is refused" "ERR" "$(resolve kafka)"
check "a space is refused" "ERR" "$(resolve 'redis, mail')"
msg="$(extras_resolve kafka 2>&1 >/dev/null)"
check "the refusal names EXTRAS" "1" "$(grep -c 'EXTRAS' <<< "$msg")"
check "the refusal is in Spanish" "1" "$(grep -c 'no es válido' <<< "$msg")"

exit "$fail"
