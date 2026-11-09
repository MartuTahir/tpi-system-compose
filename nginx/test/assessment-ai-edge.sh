#!/usr/bin/env bash
# Exercise the IDE assistant path through the real edge: a slow first byte and an SSE stream must pass
# unbuffered, while an ordinary API path keeps the 30 s read timeout. Does not touch the running platform.
set -euo pipefail
cd "$(dirname "$0")/../.."
NET="tpiassessmentai-edge-$$"
WORK="$(mktemp -d ./.ci-tmp.assessmentai.XXXXXX)"
cleanup() {
  docker rm -f "$NET-echo" "$NET-edge" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT
cat > "$WORK/echo.js" <<'JS'
const http = require('node:http');
http.createServer((req, res) => {
  const delayMs = Number(req.headers['x-delay-ms'] || 0);
  if (req.headers.accept === 'text/event-stream') {
    res.writeHead(200, {'Content-Type': 'text/event-stream'});
    res.write('event: text_delta\ndata: {"text":"first"}\n\n');
    setTimeout(() => { res.end('event: end\ndata: {"finish_reason":"stop"}\n\n'); }, delayMs);
    return;
  }
  setTimeout(() => {
    res.setHeader('Content-Type', 'application/json');
    res.end(JSON.stringify({url: req.url, authorization: req.headers.authorization}));
  }, delayMs);
}).listen(8080, '0.0.0.0');
JS
docker network create "$NET" >/dev/null
docker run -d --name "$NET-echo" --network "$NET" \
  --network-alias api-gateway --network-alias webapp --network-alias grafana --network-alias garage \
  -v "$PWD/$WORK/echo.js:/echo.js:ro" node:22-alpine node /echo.js >/dev/null
docker run -d --name "$NET-edge" --network "$NET" -p 127.0.0.1::3000 \
  -e WEBAPP_PORT=8080 -e MESH_ADDRESS=mesh-fixture.invalid \
  -v "$PWD/nginx/default.conf.template:/etc/nginx/templates/default.conf.template:ro" \
  -v "$PWD/nginx/proxy-common.inc:/etc/nginx/conf.d/proxy-common.inc:ro" nginx:1.27-alpine >/dev/null
BASE="http://127.0.0.1:$(docker port "$NET-edge" 3000/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 60); do curl -fs "$BASE/healthz" >/dev/null 2>&1 && break; sleep 0.5; done
curl -fs "$BASE/healthz" >/dev/null
docker exec "$NET-edge" nginx -t
AI='/api/practical-challenge/assessment/sessions/6b0d6f0e-0000-4000-8000-000000000010/ai/completions'

body="$(curl -fsS -H 'Authorization: Bearer fixture' -H 'X-Delay-Ms: 33000' --data '{}' "$BASE$AI")"
python3 - "$body" "$AI" <<'PYTEST'
import json, sys
actual = json.loads(sys.argv[1])
assert actual == dict(url=sys.argv[2], authorization='Bearer fixture'), actual
PYTEST
echo "ok assistant path waits past the ordinary 30 s read timeout and keeps the Authorization header"

curl -fsS -N -H 'Accept: text/event-stream' -H 'X-Delay-Ms: 3000' --data '{}' "$BASE$AI" > "$WORK/stream" &
reader=$!
sleep 1.5
grep -q 'event: text_delta' "$WORK/stream" || { echo "FAIL assistant SSE is buffered: no first event after 1.5 s"; exit 1; }
wait "$reader"
grep -q 'event: end' "$WORK/stream" || { echo "FAIL assistant SSE lost its last event"; exit 1; }
echo "ok assistant SSE is relayed unbuffered"

code="$(curl -sS -o "$WORK/ignored" -w '%{http_code}' -H 'X-Delay-Ms: 33000' "$BASE/api/unrelated")"
[ "$code" = 504 ] || { echo "FAIL ordinary API read timeout: /api/unrelated returned $code"; exit 1; }
echo "ok ordinary API retains the 30 s read timeout"
