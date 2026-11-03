#!/usr/bin/env bash
# Runs the real Loki and Alloy configs against fake micros that print each log format of the platform.
# Needs Docker; run from anywhere, it cds to the repo root.
set -euo pipefail
cd "$(dirname "$0")/../.."
export MSYS_NO_PATHCONV=1

NET="tpilogs-$$"
cleanup() {
  docker ps -aq --filter "name=$NET-" | xargs -r docker rm -f >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT

LOKI_IMAGE="$(sed -n 's/^    image: \(grafana\/loki:.*\)$/\1/p' docker-compose.yml)"
ALLOY_IMAGE="$(sed -n 's/^    image: \(grafana\/alloy:.*\)$/\1/p' docker-compose.yml)"
[ -n "$LOKI_IMAGE" ] && [ -n "$ALLOY_IMAGE" ] || { echo "FAIL loki or alloy image not found in docker-compose.yml"; exit 1; }

# A micro that logs in the platform format, written by a one-line shell script.
fake() { # name, script
  docker run -d --name "$NET-$1" --network "$NET" alpine:3.20 sh -c "$2; sleep 600" >/dev/null
}

docker network create "$NET" >/dev/null

# Started before Alloy: Alloy must still pick its lines up.
fake users-service '
echo "10:15:02.120  INFO [users-service,4bf92f3577b34da6a3ce929d0e0e4736,00f067aa0ba902b7,req-1,org-9] AuthService - login ok Bearer abc.def.ghi"
echo "10:15:03.000 ERROR [users-service,aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa,bbbbbbbbbbbbbbbb,req-2,org-9] Outbox - boom"
echo "java.lang.IllegalStateException: boom"
echo "	at ar.edu.utn.Outbox.publish(Outbox.java:42)"
echo "10:15:04.000  INFO [users-service,,,,] Outbox - next line ends the stack trace"
echo "10:15:05.000 DEBUG [users-service,,,,] Outbox - noisy debug line"
echo "10:15:06.000 TRACE [users-service,,,,] Outbox - noisy trace line"'
fake nginx 'echo "2026/10/30 15:00:00 [notice] 1#1: start worker process 30"'

docker run -d --name "$NET-loki" --network "$NET" --network-alias loki -p 127.0.0.1::3100 \
  -v "$PWD/monitoring/loki/loki.yml:/etc/loki/loki.yml:ro" "$LOKI_IMAGE" -config.file=/etc/loki/loki.yml >/dev/null
LOKI="http://127.0.0.1:$(docker port "$NET-loki" 3100/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 120); do curl -fs "$LOKI/ready" >/dev/null 2>&1 && break; sleep 1; done
curl -fs "$LOKI/ready" >/dev/null || { echo "FAIL Loki did not start"; docker logs "$NET-loki" | tail -20; exit 1; }

docker run -d --name "$NET-alloy" --network "$NET" -p 127.0.0.1::3500 -e LOGS_ENV=test \
  -v "$PWD/monitoring/alloy/platform.alloy:/etc/alloy/config.alloy:ro" -v /var/run/docker.sock:/var/run/docker.sock:ro \
  "$ALLOY_IMAGE" run /etc/alloy/config.alloy --storage.path=/tmp/alloy --disable-reporting >/dev/null
ALLOY="http://127.0.0.1:$(docker port "$NET-alloy" 3500/tcp | head -1 | sed 's/.*://')"
sleep 5
docker ps -q --filter "name=$NET-alloy" | grep -q . || { echo "FAIL Alloy exited"; docker logs "$NET-alloy" | tail -20; exit 1; }

# Started after Alloy: discovery must find them.
fake course-service '
echo "2026-10-30T15:02:56.000-03:00  INFO [course-service,4bf92f3577b34da6a3ce929d0e0e4736,11f067aa0ba902b7,req-3] 1 --- [main] c.u.Enrollment : enrolled"'
fake accounting-service '
echo "2026-10-30T15:03:00.000-03:00 WARN  [traceId=4bf92f3577b34da6a3ce929d0e0e4736 spanId=22f067aa0ba902b7 requestId=req-4] [main] c.u.Account : low balance"'

# A remote micro (flow B) pushing to the receiver, as the Alloy of team/ does.
for _ in $(seq 30); do
  code="$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' "$ALLOY/loki/api/v1/push" \
    -d "{\"streams\":[{\"stream\":{\"service\":\"x-service\"},\"values\":[[\"$(date +%s)000000000\",\"10:00:00.000  WARN [x-service,,,req-9] remote hello\"]]}]}" || true)"
  [ "$code" = 204 ] && break; sleep 1
done

# A second Docker host (sv-tpi2): its Alloy tails its own containers and pushes to the receiver above.
# Started last so that the lines of the containers above are not pushed twice into the checks above.
REMOTE_IMAGE="$(sed -n 's/^    image: \(grafana\/alloy:[^ ]*\).*$/\1/p' docker-compose.logs-remote.yml)"
fake sv2-llm-service '
echo "10:20:00.000  WARN [llm-service,4bf92f3577b34da6a3ce929d0e0e4736,33f067aa0ba902b7,req-7] Rag - slow answer Bearer zzz.yyy.xxx"
echo "10:20:01.000 ERROR [llm-service,cccccccccccccccccccccccccccccccc,dddddddddddddddd,req-8] Rag - crash"
echo "java.lang.RuntimeException: crash"
echo "	at ar.edu.utn.Rag.answer(Rag.java:7)"
echo "10:20:02.000  INFO [llm-service,,,,] Rag - after the crash"'
docker run -d --name "$NET-alloy2" --network "$NET" -e LOGS_ENV=server2 -e "LOGS_PUSH_URL=http://$NET-alloy:3500/loki/api/v1/push" \
  -v "$PWD/monitoring/alloy/remote.alloy:/etc/alloy/config.alloy:ro" -v /var/run/docker.sock:/var/run/docker.sock:ro \
  "$REMOTE_IMAGE" run /etc/alloy/config.alloy --storage.path=/tmp/alloy --disable-reporting >/dev/null

fail=0
q() { curl -s -G "$LOKI/loki/api/v1/query_range" --data-urlencode "query=$1" --data-urlencode "limit=100" --data-urlencode "start=$(( $(date +%s) - 3600 ))000000000"; }
# Wait for a query to return something; the pipeline is asynchronous.
await() { for _ in $(seq 60); do q "$1" | grep -q '"values"' && return 0; sleep 1; done; return 1; }
check() { # label, query, grep -F pattern that must appear in the answer
  if await "$2" && q "$2" | grep -qF -- "$3"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi
}
absent() { # label, query, pattern that must NOT appear
  if await "$2" && ! q "$2" | grep -qF -- "$3"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi
}

check "a container started before Alloy is collected" '{service=~".+users-service"}' 'login ok'
check "a container started after Alloy is collected" '{service=~".+course-service"}' 'enrolled'
check "env comes from LOGS_ENV" '{service=~".+course-service", env="test"}' 'enrolled'
check "level is a label" '{service=~".+users-service", level="ERROR"}' 'boom'
check "level is read from the ISO format too" '{service=~".+course-service", level="INFO"}' 'enrolled'
check "level is read from accounting (Log4j2)" '{service=~".+accounting-service", level="WARN"}' 'low balance'
check "traceId is searchable (platform format)" '{service=~".+course-service"} | traceId="4bf92f3577b34da6a3ce929d0e0e4736"' 'enrolled'
check "traceId is searchable (accounting format)" '{service=~".+accounting-service"} | traceId="4bf92f3577b34da6a3ce929d0e0e4736"' 'low balance'
check "one traceId crosses services" '{service=~".+-service"} | traceId="4bf92f3577b34da6a3ce929d0e0e4736"' 'login ok'
check "requestId is searchable" '{service=~".+users-service"} | requestId="req-2"' 'boom'
check "organizationId is searchable" '{service=~".+users-service"} | organizationId="org-9"' 'login ok'
check "a stack trace is one entry" '{service=~".+users-service", level="ERROR"}' 'boom\njava.lang.IllegalStateException: boom\n'
absent "a token is never stored" '{service=~".+users-service"} | traceId="4bf92f3577b34da6a3ce929d0e0e4736"' 'abc.def.ghi'
absent "DEBUG is never stored" '{service=~".+users-service"}' 'noisy debug line'
absent "TRACE is never stored" '{service=~".+users-service"}' 'noisy trace line'
check "a token is replaced" '{service=~".+users-service"} | traceId="4bf92f3577b34da6a3ce929d0e0e4736"' 'Bearer ***'
check "a non-Spring container is collected untouched" '{service=~".+nginx"}' 'start worker process'
# An empty answer is the success here, so it cannot wait for results like the other checks.
sleep 5
if q '{service=~".+nginx", level=~".+"}' | grep -q '"values"'; then echo "FAIL a non-Spring container gets no level"; fail=1; else echo "ok   a non-Spring container gets no level"; fi
check "a pushed line is stored as env=remote" '{env="remote"}' 'remote hello'
check "a pushed line is parsed (level)" '{env="remote", level="WARN"}' 'remote hello'

[ "$REMOTE_IMAGE" = "$ALLOY_IMAGE" ] && echo "ok   the remote Alloy uses the same image as the platform's" || { echo "FAIL remote Alloy image differs ($REMOTE_IMAGE vs $ALLOY_IMAGE)"; fail=1; }
for svc in course-service llm-service accounting-service backoffice-service community-service market-service sandbox-service; do
  grep -Eqx '.+-service.*|api-gateway|eureka' <<<"$svc" || { echo "FAIL $svc does not match the Spring selector"; fail=1; }
done
check "a second host's container arrives through the receiver with its own env" '{service=~".+sv2-llm-service", env="server2"}' 'slow answer'
check "a second host's line is parsed by the receiver (level)" '{service=~".+sv2-llm-service", env="server2", level="WARN"}' 'slow answer'
check "a second host's traceId is searchable" '{service=~".+sv2-llm-service", env="server2"} | traceId="4bf92f3577b34da6a3ce929d0e0e4736"' 'slow answer'
check "a second host's stack trace is one entry" '{service=~".+sv2-llm-service", env="server2", level="ERROR"}' 'crash\njava.lang.RuntimeException: crash\n'
absent "a token never leaves the second host" '{service=~".+sv2-llm-service", env="server2"}' 'zzz.yyy.xxx'

config="$(curl -s "$LOKI/config")"
if grep -q 'retention_period: 3d' <<<"$config" && grep -q 'retention_enabled: true' <<<"$config" && grep -q 'reject_old_samples_max_age: 3d' <<<"$config"; then
  echo "ok   retention is 72 hours and the compactor enforces it"
else
  echo "FAIL retention is not 72 hours or the compactor does not enforce it"; fail=1
fi
if grep -q 'level="INFO"' <<<"$config" && grep -q 'period: 1d' <<<"$config"; then
  echo "ok   INFO is kept 24 hours"
else
  echo "FAIL INFO is not kept 24 hours"; fail=1
fi

[ "$fail" -eq 0 ] || { echo "--- alloy"; docker logs "$NET-alloy" 2>&1 | tail -20; }
exit "$fail"
