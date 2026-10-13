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

# The Kafka mode: none without a variant or outside mesh, isolated by default, shared by opt-in.
kafka() {
  local out
  out="$(variant_kafka_mode "${1:-}" "${2:-}" "${3:-}" 2>/dev/null)" || { echo ERR; return 0; }
  echo "$out"
}
check "kafka: no variant" "none" "$(kafka mesh '' '')"
check "kafka: no variant with KAFKA_MODE=shared" "none" "$(kafka mesh '' shared)"
check "kafka: a variant in local mode" "none" "$(kafka local ramiro '')"
check "kafka: mesh variant, no KAFKA_MODE" "isolated" "$(kafka mesh ramiro '')"
check "kafka: explicit isolated" "isolated" "$(kafka mesh ramiro isolated)"
check "kafka: shared opt-in" "shared" "$(kafka mesh ramiro shared)"
check "kafka: an unknown mode is an error" "ERR" "$(kafka mesh ramiro platform)"
kafka_msg="$(variant_kafka_mode mesh ramiro platform 2>&1 >/dev/null)"
check "kafka: the error names KAFKA_MODE" "1" "$(grep -c 'KAFKA_MODE' <<< "$kafka_msg")"
check "kafka: the error is in Spanish" "1" "$(grep -c 'no es válido' <<< "$kafka_msg")"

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

# The variant identity by IP: the instanceId is read back, the hint is checked on that IP alone.
by_ip='<instance><instanceId>c:ramiro</instanceId><ipAddr>1.2.3.4</ipAddr><metadata><hint>ramiro</hint></metadata></instance><instance><instanceId>c:stable</instanceId><ipAddr>5.6.7.8</ipAddr><metadata><management.port>8091</management.port></metadata></instance>'
check "the id of the instance on an IP" "c:ramiro" "$(variant_instance_id_for_ip "$by_ip" 1.2.3.4 || true)"
check "no id without an instance on that IP" "" "$(variant_instance_id_for_ip "$by_ip" 9.9.9.9 || true)"
variant_hint_on_ip "$by_ip" "ramiro" 1.2.3.4; check "the hint on that IP" "0" "$?"
variant_hint_on_ip "$by_ip" "ramiro" 5.6.7.8; check "another IP does not answer for it" "1" "$?"
variant_hint_on_ip "$by_ip" "ramiro" 9.9.9.9; check "no instance on that IP has the hint" "1" "$?"

# The suggested name: a slug plus the first usable candidate, in order.
tmpd="$(mktemp -d)"
trap 'rm -f "$tmp" "$tmp.new"; rm -rf "$tmpd"' EXIT
mkdir -p "$tmpd/bin"
cat > "$tmpd/bin/git" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = config ] && [ "${2:-}" = user.name ]; then printf '%s\n' "${FAKE_GIT_NAME:-}"; exit 0; fi
exit 1
STUB
chmod +x "$tmpd/bin/git"
export PATH="$tmpd/bin:$PATH"

check "slug: spaces become a dash" "ramiro-ibazeta" "$(variant_slug 'Ramiro Ibazeta')"
check "slug: accents transliterate" "perez" "$(variant_slug 'Pérez')"
check "slug: a legajo prefix is dropped" "ibazeta" "$(variant_slug '412061-Ibazeta')"
check "slug: punctuation becomes a dash" "maria-jose-perez" "$(variant_slug 'María José Pérez')"
check "slug: dashes collapse and trim" "a-b" "$(variant_slug '--a   b--')"
check "slug: 40 letters truncate to 24" "aaaaaaaaaaaaaaaaaaaaaaaa" "$(variant_slug 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')"
check "slug: nothing usable is empty" "" "$(variant_slug '!!!')"

# suggest KEY=VALUE...: prints the hint, or ERR when no candidate is usable.
suggest() {
  local out
  out="$( ( unset APP_VARIANT TS_HOSTNAME FAKE_GIT_NAME USER
           for kv in "$@"; do export "$kv"; done
           variant_suggest_name ) 2>/dev/null )" || { echo ERR; return 0; }
  echo "$out"
}
check "suggest: APP_VARIANT wins" "ramiro" "$(suggest APP_VARIANT=ramiro)"
check "suggest: an APP_VARIANT list takes the first hint" "ramiro" "$(suggest APP_VARIANT=ramiro,martina)"
check "suggest: the TS_HOSTNAME surname" "moya" "$(suggest TS_HOSTNAME=group-07-frontend-moya)"
check "suggest: a TS_HOSTNAME without a surname falls through" "ramiro" "$(suggest TS_HOSTNAME=group-07-frontend USER=ramiro)"
check "suggest: the last word of git user.name" "ibazeta" "$(suggest FAKE_GIT_NAME='Ramiro Ibazeta')"
check "suggest: an accented surname" "perez" "$(suggest FAKE_GIT_NAME='María José Pérez')"
check "suggest: a legajo in git user.name" "ibazeta" "$(suggest FAKE_GIT_NAME='412061-Ibazeta')"
check "suggest: USER is the last resort" "ramiro" "$(suggest USER=ramiro)"
check "suggest: 40 letters truncate to 24" "aaaaaaaaaaaaaaaaaaaaaaaa" "$(suggest USER=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)"
check "suggest: reserved status is skipped" "ERR" "$(suggest USER=status)"
check "suggest: reserved clear is skipped" "ERR" "$(suggest FAKE_GIT_NAME=clear)"
check "suggest: nothing usable" "ERR" "$(suggest)"

# variant_unhinted_other_ips: the instances the gateway would take for stable replicas.
xml='<application><instance><instanceId>a</instanceId><ipAddr>100.1.1.1</ipAddr><metadata></metadata></instance>'
xml="$xml"'<instance><instanceId>b</instanceId><ipAddr>100.2.2.2</ipAddr><metadata><hint>ramiro</hint></metadata></instance>'
xml="$xml"'<instance><instanceId>c</instanceId><ipAddr>100.3.3.3</ipAddr><metadata></metadata></instance></application>'
check "unhinted others: skips mine and the hinted ones" "100.3.3.3" "$(variant_unhinted_other_ips "$xml" 100.1.1.1 | tr '\n' ' ' | sed 's/ $//')"
check "unhinted others: none when only mine has no hint" "" "$(variant_unhinted_other_ips "$(sed 's#<instance><instanceId>c.*</instance>##' <<< "$xml")" 100.1.1.1)"
check "unhinted others: empty registry" "" "$(variant_unhinted_other_ips '' 100.1.1.1)"

exit "$fail"
