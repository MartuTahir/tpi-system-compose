#!/usr/bin/env bash
# Exercise teacher Git uploads through the real edge without changing the running platform.
set -euo pipefail
cd "$(dirname "$0")/../.."
NET="tpiteachergit-edge-$$"
WORK="$(mktemp -d ./.ci-tmp.teachergit.XXXXXX)"
cleanup() {
  docker rm -f "$NET-echo" "$NET-edge" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT
cat > "$WORK/echo.js" <<'JS'
const http = require('node:http');
http.createServer((req, res) => {
  let bytes = 0;
  req.on('data', chunk => { bytes += chunk.length; });
  req.on('end', () => {
    res.setHeader('Content-Type', 'application/json');
    res.end(JSON.stringify({bytes, url: req.url, authorization: req.headers.authorization,
      protocol: req.headers['git-protocol']}));
  });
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
GIT='/api/practical-challenge/challenges/11111111-1111-1111-1111-111111111111/git-local/repository.git'
dd if=/dev/zero of="$WORK/pack" bs=1048576 count=3 2>/dev/null
for endpoint in git-upload-pack git-receive-pack; do
  for framing in length chunked; do
    args=()
    [ "$framing" != chunked ] || args=(-H 'Transfer-Encoding: chunked')
    curl -fsS "${args[@]}" -H 'Authorization: Basic fixture' -H 'Git-Protocol: version=2' \
      --data-binary "@$WORK/pack" "$BASE$GIT/$endpoint" > "$WORK/response"
    python3 - "$WORK/response" "$GIT/$endpoint" <<'PYTEST'
import json, sys
from pathlib import Path
actual = json.loads(Path(sys.argv[1]).read_text())
assert actual == dict(bytes=3*1024*1024, url=sys.argv[2],
                     authorization='Basic fixture', protocol='version=2'), actual
PYTEST
    echo "ok teacher $endpoint: 3 MiB $framing upload and headers preserved"
  done
done
for path in '/api/practical-challenge/git-local/bootstrap/exchange' \
  '/api/practical-challenge/challenges/11111111-1111-1111-1111-111111111111/git-local/authorizations' \
  '/api/unrelated'; do
  code="$(curl -sS -o /dev/null -w '%{http_code}' --data-binary "@$WORK/pack" "$BASE$path")"
  [ "$code" = 413 ] || { echo "FAIL ordinary API body limit: $path returned $code"; exit 1; }
  echo "ok ordinary API retains 2 MiB body limit: $path"
done
code="$(curl -sS -o /dev/null -w '%{http_code}' -X POST -H 'Content-Length: 52428801' \
  -H 'Expect: 100-continue' "$BASE$GIT/git-receive-pack")"
[ "$code" = 413 ] || { echo "FAIL teacher body ceiling: $code"; exit 1; }
echo 'ok teacher uploads above 50 MiB rejected'
