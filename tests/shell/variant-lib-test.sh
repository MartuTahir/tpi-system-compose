#!/usr/bin/env bash
# Unit tests for team/variant-lib.sh. No Docker needed.
set -u
cd "$(dirname "$0")/../.."
. team/variant-lib.sh
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }

# resolve KEY=VALUE...: prints "INSTANCE|HINTS|SUFFIX|INSTANCE_ID" or "ERR".
resolve() {
  ( SERVICE_ID=course-service; unset APP_VARIANT APP_VARIANT_GROUP APP_INSTANCE_ID
    for kv in "$@"; do export "$kv"; done
    variant_resolve 2>/dev/null || { echo ERR; exit 0; }
    echo "$INSTANCE|$APP_VARIANT_HINTS|$APP_VARIANT_GROUP_SUFFIX|${APP_INSTANCE_ID:-}" )
}

check "no variant changes nothing" "course-service|||" "$(resolve)"
check "empty variant is no variant" "course-service|||" "$(resolve APP_VARIANT=)"
check "one hint" "course-service-ramiro|ramiro|.ramiro|course-service:ramiro" "$(resolve APP_VARIANT=ramiro)"
check "an explicit instance id is kept" "course-service-ramiro|ramiro|.ramiro|custom" "$(resolve APP_VARIANT=ramiro APP_INSTANCE_ID=custom)"
check "several hints need a group" "ERR" "$(resolve APP_VARIANT=ramiro,martina)"
check "several hints with a group" "course-service-martina|ramiro,martina|.martina|course-service:martina" \
  "$(resolve APP_VARIANT=ramiro,martina APP_VARIANT_GROUP=martina)"
check "the group must be one of the hints" "ERR" "$(resolve APP_VARIANT=ramiro,martina APP_VARIANT_GROUP=qa)"
check "upper case" "ERR" "$(resolve APP_VARIANT=Ramiro)"
check "space after the comma" "ERR" "$(resolve 'APP_VARIANT=ramiro, martina' APP_VARIANT_GROUP=ramiro)"
check "reserved word clear" "ERR" "$(resolve APP_VARIANT=clear)"
check "reserved word status" "ERR" "$(resolve APP_VARIANT=status)"
check "six hints" "ERR" "$(resolve APP_VARIANT=a,b,c,d,e,f APP_VARIANT_GROUP=a)"
check "25 characters" "ERR" "$(resolve APP_VARIANT=aaaaaaaaaaaaaaaaaaaaaaaaa)"
check "24 characters" "course-service-aaaaaaaaaaaaaaaaaaaaaaaa|aaaaaaaaaaaaaaaaaaaaaaaa|.aaaaaaaaaaaaaaaaaaaaaaaa|course-service:aaaaaaaaaaaaaaaaaaaaaaaa" \
  "$(resolve APP_VARIANT=aaaaaaaaaaaaaaaaaaaaaaaa)"
check "instance name over 63 characters" "ERR" "$(resolve SERVICE_ID=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb APP_VARIANT=aaaaaaaaaaaaaaaaaaaaaaaa)"

# Names derived from the instance.
check "db host without a variant" "course-db" "$( SERVICE_ID=course-service; unset APP_VARIANT; variant_resolve; variant_db_host course )"
check "db host of a variant" "course-service-ramiro-db" "$( SERVICE_ID=course-service; APP_VARIANT=ramiro; variant_resolve; variant_db_host course )"

tmp="$(mktemp)"; trap 'rm -f "$tmp" "$tmp.new"' EXIT
printf 'services:\n  course-db:\n    container_name: course-db\n    environment:\n      POSTGRES_DB: course\n    volumes: ["course-db-data:/var/lib/postgresql/data"]\nvolumes:\n  course-db-data: {}\n' > "$tmp"
variant_rename_db "$tmp" course course-service-ramiro
check "rename: service" "1" "$(grep -c '^  course-service-ramiro-db:$' "$tmp")"
check "rename: container" "1" "$(grep -c 'container_name: course-service-ramiro-db$' "$tmp")"
check "rename: volume" "2" "$(grep -c 'course-service-ramiro-db-data' "$tmp")"
check "rename leaves the database name alone" "1" "$(grep -c 'POSTGRES_DB: course$' "$tmp")"

xml='<instance><metadata><management.port>8091</management.port><hint>qa,martina</hint></metadata></instance>'
variant_hint_registered "$xml" "qa,martina"; check "hint registered" "0" "$?"
variant_hint_registered "$xml" "qa"; check "a different hint is not registered" "1" "$?"
variant_hint_registered '<instance><metadata><management.port>8091</management.port></metadata></instance>' "qa"; check "no hint at all" "1" "$?"
two='<instance><instanceId>c:ramiro</instanceId><metadata><hint>ramiro</hint></metadata></instance><instance><instanceId>c:martina</instanceId><metadata><hint>martina</hint></metadata></instance>'
variant_hint_registered "$two" "ramiro" "c:ramiro"; check "the hint is on its own instance" "0" "$?"
variant_hint_registered "$two" "ramiro" "c:martina"; check "the same hint on another instance does not count" "1" "$?"

exit "$fail"
