#!/usr/bin/env bash
# Tests team/verify.sh's variant checks in mesh mode with a stubbed docker: no daemon, no mesh.
# The stub answers `docker exec ... busybox wget` from a fixture, so every Eureka shape is under control.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
contains() { grep -c -F -e "$2" <<< "$1"; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp -R "$REPO/team" "$work/team"

# .env of the variant: no database here, so the stub never has to answer a client of one.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nAPP_VARIANT=ramiro\n' > "$work/team/.env"
mkdir -p "$work/bin"
cat > "$work/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DOCKER_CALLS:-/dev/null}"
if [ "${1:-}" = exec ]; then
  shift
  container="${1:-}"; shift || true
  case "$container" in *-mesh)
    case "${1:-}" in tailscale)
      if [ "${2:-}" = status ]; then
        [ -n "${FAKE_TAILNET_DNS:-}" ] && printf '{"Self":{"DNSName": "%s.tail767776.ts.net."}}\n' "$FAKE_TAILNET_DNS"
        exit 0
      fi
      printf '%s\n' "${FAKE_TAILNET_IP:?}"; exit 0 ;; esac
    exit 0
  esac
  [ "${1:-}" = /hc/busybox ] && shift
  case "${1:-}" in
    nslookup) exit 0 ;;
    wget)
      shift
      url=""; hinted=0
      for a in "$@"; do
        case "$a" in
          http*) url="$a" ;;
          X-Tpi-Variant:*) hinted=1 ;;
        esac
      done
      case "$url" in
        *:8082/*|*:8081/*) exit 1 ;;
        */eureka/apps/*) cat "${FAKE_EUREKA_XML:?}"; exit 0 ;;
        */eureka/apps) printf 'HTTP/1.1 200 OK\n'; exit 0 ;;
      esac
      if [ "$hinted" = 0 ]; then printf 'HTTP/1.1 %s X\n' "${FAKE_GATEWAY_CODE:-200}"; else printf 'HTTP/1.1 200 OK\n'; fi
      [ "$hinted" = 1 ] && printf 'X-Tpi-Served-By: %s\n' "${FAKE_SERVED_BY:-}"
      exit 0 ;;
  esac
  exit 0
fi
if [ "${1:-}" = logs ]; then printf '%s\n' "${FAKE_AGENT_LOGS:-}"; exit 0; fi
if [ "${1:-}" = inspect ]; then
  if [[ "${3:-}" == *Config.Env* ]]; then
    printf 'AUTHZ_MODE=%s\n' "${FAKE_AUTHZ_MODE:-on}"
    if [ "${FAKE_MULTI_ORG_MODE:-on}" != __unset__ ]; then
      printf 'MULTI_ORG_MODE=%s\n' "${FAKE_MULTI_ORG_MODE:-on}"
    fi
    exit 0
  fi
  if [[ "${3:-}" == *Config.Image* ]]; then
    if [[ "${3:-}" == *json* ]]; then printf 'java -jar\n'; else printf 'eclipse-temurin:21-jre\n'; fi
    exit 0
  fi
  for a in "$@"; do
    case "$a" in
      *-vault-agent) exit 1 ;;
      *-kafka-1) printf '%s\n' "${FAKE_KAFKA_HEALTH:-healthy}"; exit 0 ;;
      *-redis-1) printf '%s\n' "${FAKE_REDIS_HEALTH:-healthy}"; exit 0 ;;
      *-mailpit-1) printf '%s\n' "${FAKE_MAIL_HEALTH:-healthy}"; exit 0 ;;
    esac
  done
  printf 'healthy\n'
  exit 0
fi
exit 0
STUB
chmod +x "$work/bin/docker"

IP=100.78.207.43
ID_LITERAL='course-service:ramiro'
ID_FQDN='course-service-ramiro.tail767776.ts.net:course-service:8086'
ID_STABLE='course-service.tail767776.ts.net:course-service:8086'

# instance() prints one Eureka <instance>; app() wraps the elements in <application>.
instance() {
  printf '<instance><instanceId>%s</instanceId><hostName>%s</hostName><ipAddr>%s</ipAddr><port enabled="true">8086</port><metadata>' "$2" "$2" "$1"
  [ -n "${3:-}" ] && printf '<hint>%s</hint>' "$3"
  printf '</metadata></instance>\n'
}
app() { printf '<application><name>COURSE-SERVICE</name>%s</application>' "$1"; }

# run <eureka_xml> [served_by]: verbatim output of verify.sh mesh under the stub; its exit status is the caller's.
run() {
  printf '%s' "$1" > "$work/eureka.xml"
  FAKE_EUREKA_XML="$work/eureka.xml" FAKE_TAILNET_IP="$IP" FAKE_SERVED_BY="${2:-}" \
    PATH="$work/bin:$PATH" bash "$work/team/verify.sh" mesh 2>&1
}

# (a) Literal instance id with the hint on our IP: the shape verify.sh always accepted.
literal="$(app "$(instance "$IP" "$ID_LITERAL" ramiro)")"
out="$(run "$literal" "$ID_LITERAL")"; rc=$?
check "(a) literal id: exit 0" "0" "$rc"
check "(a) literal id: Eureka hint OK" "1" "$(contains "$out" "OK    Eureka shows hint=ramiro on $ID_LITERAL")"
check "(a) literal id: gateway route OK" "1" "$(contains "$out" "OK    the gateway routes hint ramiro to $ID_LITERAL")"
check "(a) literal id: authz mode is on" "1" "$(contains "$out" 'OK    course-service-ramiro runs with AUTHZ_MODE=on')"
check "(a) literal id: multi-org mode is on" "1" "$(contains "$out" 'OK    course-service-ramiro runs with MULTI_ORG_MODE=on')"

out="$( (export FAKE_AUTHZ_MODE=off; run "$literal") )"; rc=$?
check "authz mode off: exit 1" "1" "$rc"
check "authz mode off: names the correction" "1" "$(contains "$out" 'FAIL  course-service-ramiro runs AUTHZ_MODE=off; set AUTHZ_MODE=on')"
unset FAKE_AUTHZ_MODE

out="$( (export FAKE_MULTI_ORG_MODE=off; run "$literal") )"; rc=$?
check "multi-org mode off: exit 1" "1" "$rc"
check "multi-org mode off: names the correction" "1" "$(contains "$out" 'FAIL  course-service-ramiro runs MULTI_ORG_MODE=off; set MULTI_ORG_MODE=on')"
out="$( (export FAKE_MULTI_ORG_MODE=__unset__; run "$literal") )"; rc=$?
check "multi-org mode unset: exit 1" "1" "$rc"
check "multi-org mode unset: names the correction" "1" "$(contains "$out" 'FAIL  course-service-ramiro runs MULTI_ORG_MODE=unset; set MULTI_ORG_MODE=on')"
unset FAKE_MULTI_ORG_MODE

# (b) The real case: a hostname-derived id on our own IP, hint declared, is a valid variant.
fqdn="$(app "$(instance "$IP" "$ID_FQDN" ramiro)")"
out="$(run "$fqdn" "$ID_FQDN")"; rc=$?
check "(b) FQDN id: exit 0" "0" "$rc"
check "(b) FQDN id: Eureka hint OK by IP" "1" "$(contains "$out" "OK    Eureka shows hint=ramiro on $IP (instance id $ID_FQDN)")"
check "(b) FQDN id: gateway route OK against the real id" "1" "$(contains "$out" "OK    the gateway routes hint ramiro to $ID_FQDN")"

# (c) An instance on our IP that does not declare the hint: FAIL with the next action.
out="$(run "$(app "$(instance "$IP" "$ID_FQDN")")" "$ID_FQDN")"; rc=$?
check "(c) no hint on our IP: exit 1" "1" "$rc"
check "(c) no hint on our IP: FAIL, naming the instance and the IP" "1" "$(contains "$out" "FAIL  Eureka instance $ID_FQDN on IP $IP does not declare hint=ramiro")"
check "(c) no hint on our IP: names the restart action" "1" "$(contains "$out" './up.sh mesh')"

# (d) The hint lives only on an instance of another IP, even under the literal id: our IP must decide.
other="$(app "$(instance 100.87.200.50 "$ID_LITERAL" ramiro)$(instance "$IP" "$ID_FQDN")")"
out="$(run "$other" "$ID_FQDN")"; rc=$?
check "(d) hint only on another IP: exit 1" "1" "$rc"
check "(d) hint only on another IP: FAIL on our IP" "1" "$(contains "$out" "FAIL  Eureka instance $ID_FQDN on IP $IP does not declare hint=ramiro")"

# (e) X-Tpi-Served-By returns the real registered id: success, not a warning.
out="$(run "$fqdn" "$ID_FQDN")"; rc=$?
check "(e) served by the real id: exit 0" "0" "$rc"
check "(e) served by the real id: OK" "1" "$(contains "$out" "OK    the gateway routes hint ramiro to $ID_FQDN")"
check "(e) served by the real id: no warning" "0" "$(contains "$out" 'was served by')"

# (f) Another instance answers: a warning that names both ids.
out="$(run "$fqdn" "$ID_STABLE")"; rc=$?
check "(f) another instance answers: exit 0" "0" "$rc"
check "(f) another instance answers: warning with both ids" "1" "$(contains "$out" "WARN  hint ramiro was served by '$ID_STABLE', not by $ID_FQDN")"

# (g) Variant in mesh, default mode: it uses its own broker, and verify checks it is healthy.
out="$(run "$fqdn" "$ID_FQDN")"; rc=$?
check "(g) isolated: exit 0" "0" "$rc"
check "(g) isolated: the broker is healthy" "1" "$(contains "$out" "OK    course-service-ramiro-kafka-1 healthy")"
check "(g) isolated: no shared warning" "0" "$(contains "$out" 'Kafka compartido')"

# (h) The broker is not healthy: FAIL with the next action.
out="$( (export FAKE_KAFKA_HEALTH=starting; run "$fqdn" "$ID_FQDN") )"; rc=$?
check "(h) broker unhealthy: exit 1" "1" "$rc"
check "(h) broker unhealthy: FAIL names the container" "1" "$(contains "$out" 'FAIL  course-service-ramiro-kafka-1 is starting')"
check "(h) broker unhealthy: names the next action" "1" "$(contains "$out" './up.sh mesh')"

# (i) KAFKA_MODE=shared: a non-fatal warning about the group suffix, no broker check.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nAPP_VARIANT=ramiro\nKAFKA_MODE=shared\n' > "$work/team/.env"
out="$(run "$fqdn" "$ID_FQDN")"; rc=$?
check "(i) shared: exit 0" "0" "$rc"
check "(i) shared: warns about the group suffix" "1" "$(contains "$out" 'WARN  Kafka compartido')"

# (j) Parity: without a variant the variant and Kafka sections do not run.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\n' > "$work/team/.env"
out="$(run "$literal")"; rc=$?
check "(j) no variant: exit 0" "0" "$rc"
check "(j) no variant: no variant section" "0" "$(contains "$out" '== variant ==')"
check "(j) no variant: no kafka section" "0" "$(contains "$out" '== kafka ==')"
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nAPP_VARIANT=ramiro\n' > "$work/team/.env"

# (k) Extras: the instance's own cache and mail sink are healthy.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nAPP_VARIANT=ramiro\nEXTRAS=redis,mail\n' > "$work/team/.env"
out="$(run "$fqdn" "$ID_FQDN")"; rc=$?
check "(k) extras: exit 0" "0" "$rc"
check "(k) extras: the cache is healthy" "1" "$(contains "$out" 'OK    course-service-ramiro-redis-1 healthy')"
check "(k) extras: the mail sink is healthy" "1" "$(contains "$out" 'OK    course-service-ramiro-mailpit-1 healthy')"

# (l) The mail sink is not healthy: FAIL with the next action.
out="$( (export FAKE_MAIL_HEALTH=starting; run "$fqdn" "$ID_FQDN") )"; rc=$?
check "(l) mail sink unhealthy: exit 1" "1" "$rc"
check "(l) mail sink unhealthy: FAIL names the container" "1" "$(contains "$out" 'FAIL  course-service-ramiro-mailpit-1 is starting')"
check "(l) mail sink unhealthy: names the next action" "1" "$(contains "$out" './up.sh mesh')"

# (m) Parity: without EXTRAS the extras section does not run.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nAPP_VARIANT=ramiro\n' > "$work/team/.env"
out="$(run "$fqdn" "$ID_FQDN")"; rc=$?
check "(m) no extras: no extras section" "0" "$(contains "$out" '== extras ==')"

# (n) The route without a header goes to the stable instance: a 503 there is a warning for a variant, not a FAIL.
out="$( (export FAKE_GATEWAY_CODE=503; run "$fqdn" "$ID_FQDN") )"; rc=$?
check "(n) stable 503 with a variant: exit 0" "0" "$rc"
check "(n) stable 503 with a variant: warning" "1" "$(contains "$out" 'WARN  503 on the route without a header')"
check "(n) stable 503 with a variant: the variant route is still OK" "1" "$(contains "$out" "OK    the gateway routes hint ramiro to $ID_FQDN")"

# Routed requires proof that the agent actually loaded; a loaded agent with no active groups is a clear WARN.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nAPP_VARIANT=ramiro\nKAFKA_MODE=routed\n' > "$work/team/.env"
export FAKE_AGENT_LOGS=""
out="$(run "$fqdn" "$ID_FQDN")"; rc=$?
check "(o) routed agent missing: exit 1" "1" "$rc"
check "(o) routed agent missing: clear failure" "1" "$(contains "$out" 'FAIL  no se confirmó la carga del agente routed')"
export FAKE_AGENT_LOGS='[TPI-ROUTED] installed identity=ramiro hints=ramiro'
out="$(run "$fqdn" "$ID_FQDN")"; rc=$?
check "(p) routed loaded with no consumer group: exit 0" "0" "$rc"
check "(p) routed no activity: clear group warning" "1" "$(contains "$out" 'WARN  todavía no hay un grupo Kafka iniciado')"
export FAKE_AGENT_LOGS='[TPI-ROUTED] installed identity=ramiro hints=ramiro
[TPI-ROUTED] warning: routing disabled; variant records will be skipped'
out="$(run "$fqdn" "$ID_FQDN")"; rc=$?
check "(q) routed agent disabled: exit 1" "1" "$rc"
check "(q) routed agent disabled: failure says routing is disabled" "1" "$(contains "$out" 'FAIL  el agente cargó, pero desactivó el enrutamiento')"
unset FAKE_AGENT_LOGS

# A stable (no variant) next to another instance with no hint: the gateway would treat it as a stable replica.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\n' > "$work/team/.env"
SECOND=100.87.200.50
twin="$(app "$(instance "$IP" "$ID_STABLE")$(instance "$SECOND" course-service-1.tail767776.ts.net:course-service:8086)")"
out="$(run "$twin")"; rc=$?
check "(r) second unhinted instance: exit 1" "1" "$rc"
check "(r) second unhinted instance: FAIL names its IP" "1" "$(contains "$out" "FAIL  Eureka ya tiene otra instancia de COURSE-SERVICE sin hint ($SECOND )")"
check "(r) second unhinted instance: names APP_VARIANT" "1" "$(contains "$out" 'APP_VARIANT=<tu-nombre>')"
out="$( (export ALLOW_STABLE_REPLICA=1; run "$twin") )"; rc=$?
check "(s) replica allowed: exit 0" "0" "$rc"
check "(s) replica allowed: warning" "1" "$(contains "$out" 'WARN  hay otra instancia de COURSE-SERVICE sin hint')"
hinted_other="$(app "$(instance "$IP" "$ID_STABLE")$(instance "$SECOND" "$ID_LITERAL" ramiro)")"
out="$(run "$hinted_other")"; rc=$?
check "(t) a hinted variant next to the stable: exit 0" "0" "$rc"
check "(t) a hinted variant next to the stable: no failure" "0" "$(contains "$out" 'sin hint')"
# A variant never reports the stable's missing hint: that one is expected.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nAPP_VARIANT=ramiro\n' > "$work/team/.env"
out="$(run "$(app "$(instance "$IP" "$ID_FQDN" ramiro)$(instance "$SECOND" "$ID_STABLE")")" "$ID_FQDN")"; rc=$?
check "(u) a variant next to the unhinted stable: exit 0" "0" "$rc"
check "(u) a variant next to the unhinted stable: no failure" "0" "$(contains "$out" 'sin hint')"
# Tailscale renamed the node: another node already had that name.
out="$( (export FAKE_TAILNET_DNS=course-service-ramiro-1; run "$fqdn" "$ID_FQDN") )"; rc=$?
check "(v) tailnet name clash: exit 0" "0" "$rc"
check "(v) tailnet name clash: warning" "1" "$(contains "$out" "WARN  Tailscale nombró tu nodo 'course-service-ramiro-1'")"
out="$( (export FAKE_TAILNET_DNS=course-service-ramiro; run "$fqdn" "$ID_FQDN") )"
check "(v) the requested name: no warning" "0" "$(contains "$out" 'Tailscale nombró')"

exit "$fail"
