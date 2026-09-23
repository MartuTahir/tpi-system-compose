#!/usr/bin/env bash
# Starts flow A and checks the things the design promises. Read-only after `up`; prints no secret.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f .env ] || { echo "missing .env (copy .env.example and fill it)"; exit 1; }

ok()   { echo "OK    $1"; }
fail() { echo "FAIL  $1"; rc=1; }
rc=0

docker compose up -d --wait --wait-timeout 420 || fail "stack did not become healthy"

for s in users-service api-gateway nginx; do
  st="$(docker inspect -f '{{.State.Health.Status}}' "$s" 2>/dev/null || echo missing)"
  [ "$st" = healthy ] && ok "$s healthy" || fail "$s is $st"
done

code="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/.well-known/jwks.json)"
[ "$code" = 200 ] && ok "JWKS through nginx and the gateway" || fail "JWKS returned $code"

code="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/api/nope/public/x)"
[ "$code" = 404 ] && ok "unknown route answers 404" || fail "unknown route returned $code"

sleep 20   # docker SD refresh
targets="$(curl -s http://127.0.0.1:9090/api/v1/targets)"
for job in users-service api-gateway; do
  n="$(printf '%s' "$targets" | python3 -c "import json,sys; t=json.load(sys.stdin)['data']['activeTargets']; print(sum(1 for x in t if x['labels'].get('job')=='$job' and x['health']=='up'))")"
  [ "$n" = 1 ] && ok "prometheus: $job up once" || fail "prometheus: $job up $n times"
done

code="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/grafana/login)"
[ "$code" = 200 ] && ok "grafana through nginx /grafana/" || fail "grafana /grafana/ returned $code"

exit "$rc"
