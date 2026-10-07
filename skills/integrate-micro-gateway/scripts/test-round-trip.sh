#!/bin/sh
# Round trip against users-service through the Gateway.
# Usage: GATEWAY=http://localhost:3000 SEG=cursos CLIENT_ID=cursos-service CLIENT_SECRET=xxx \
#        SCOPE=cursos.ping.read LOGIN_TOKEN=... sh test-round-trip.sh
# The micro's diagnostic endpoints are taken from variables: WHOAMI_PATH
# (default whoami) and INTERNAL_PATH (default internal). If the micro uses the
# Spanish names: WHOAMI_PATH=quien-soy INTERNAL_PATH=interno.
# LOGIN_TOKEN is the PERSON access token, i.e. the value of the `fu_at` cookie
# issued by /api/users/public/auth/2fa/verify. It is sent back in the `fu_at`
# cookie, NEVER in Authorization: the gateway rejects a person token in the
# header with a 401 whose type is not-authenticated (person-via-header is only
# the gateway's log reason). The SERVICE token does go in Authorization.
# NEVER prints tokens: neither the /token JSON nor the Authorization headers go to the log.
# Intermediate bodies live in a temporary directory (mktemp, umask 077)
# that is removed on exit, including on error (trap).
set -u
umask 077
TMPD="$(mktemp -d)" || { echo "FAIL: could not create temp"; exit 1; }
trap 'rm -rf "$TMPD"' EXIT INT TERM

# --- validation up top (not inside subshells: in dash the subshell dies and the
# --- script would continue with the wrong diagnosis).
SEG="${SEG:?missing SEG (segment, e.g. cursos)}"
CLIENT_ID="${CLIENT_ID:?missing CLIENT_ID}"
CLIENT_SECRET="${CLIENT_SECRET:?missing CLIENT_SECRET}"
GATEWAY="${GATEWAY:-http://localhost:3000}"
# The token must target the micro under test: aud = <SEG>-service and the catalog
# scope for that target. With values from another service, step 4 would always
# return 403 and step 5 would discriminate nothing.
AUD="${AUD:-$SEG-service}"
SCOPE="${SCOPE:-$SEG.ping.read}"
WHOAMI_PATH="${WHOAMI_PATH:-whoami}"
INTERNAL_PATH="${INTERNAL_PATH:-internal}"

rid() { grep -i "^X-Request-Id:" "$1" | tr -d '\r'; }
code() { grep -i "^HTTP/" "$1" | tail -1 | awk '{print $2}'; }

echo "== [1] public ping + anti-spoofing =="
curl -s -D "$TMPD/h1" -o "$TMPD/b1" "$GATEWAY/api/$SEG/public/ping" -H "X-User-Roles: ADMIN"
C1="$(code "$TMPD/h1")"; rid "$TMPD/h1"
# Status first: with 404 (missing allowlist) or 503 the body carries no ADMIN and a
# blind check would report "OK" on an infrastructure failure.
if [ "$C1" != "200" ]; then
  echo "FAIL: HTTP $C1 (missing allowlist registration? micro down?). The anti-spoof could not be evaluated."
# The ping body returns the received headers (key headersRecibidos or
# receivedHeaders depending on the micro): if the gateway erased the spoof, ADMIN
# appears nowhere in the body.
elif grep -q 'ADMIN' "$TMPD/b1"; then
  echo "FAIL: the spoofed role reached the micro (the gateway did not erase it)"
else
  echo "OK: spoofed role not propagated"
fi

if [ -n "${LOGIN_TOKEN:-}" ]; then
  echo "== [2] $WHOAMI_PATH with a person token =="
  curl -s -D "$TMPD/h2" -o "$TMPD/b2" "$GATEWAY/api/$SEG/$WHOAMI_PATH" \
    -H "Cookie: fu_at=$LOGIN_TOKEN"
  rid "$TMPD/h2"; head -c 400 "$TMPD/b2"; echo
else
  echo "== [2] skipped (no LOGIN_TOKEN) =="
fi

echo "== [3] service token (aud=$AUD scope=$SCOPE) =="
if ! curl -s -D "$TMPD/h3" -o "$TMPD/b3" -X POST "$GATEWAY/api/users/public/auth/token" \
  -H "Content-Type: application/json" \
  -d "{\"client_id\":\"$CLIENT_ID\",\"client_secret\":\"$CLIENT_SECRET\",\"grant_type\":\"client_credentials\",\"scope\":\"$SCOPE\",\"audience\":\"$AUD\"}"; then
  echo "FAIL: the POST to the issuer did not respond"; exit 1
fi
rid "$TMPD/h3"
TOKEN=$(sed -n 's/.*"access_token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$TMPD/b3")
if [ -z "$TOKEN" ]; then
  echo "FAIL: no access_token. Causes: scope outside ScopeCatalog, audience that does not match the scope, or clientId/secret not registered."
  sed 's/"access_token"[[:space:]]*:[[:space:]]*"[^"]*"/"access_token":"[HIDDEN]"/' "$TMPD/b3" | head -c 300; echo; exit 1
fi
echo "OK: token obtained (not shown)"

echo "== [4] $INTERNAL_PATH with a service token =="
CODE4=$(curl -s -D "$TMPD/h4" -o /dev/null -w "%{http_code}" "$GATEWAY/api/$SEG/$INTERNAL_PATH" \
  -H "Authorization: Bearer $TOKEN")
rid "$TMPD/h4"; echo "HTTP $CODE4 (expected 200)"

echo "== [5] cross aud (same token against echo) =="
CODE5=$(curl -s -D "$TMPD/h5" -o /dev/null -w "%{http_code}" "$GATEWAY/api/echo/$INTERNAL_PATH" \
  -H "Authorization: Bearer $TOKEN")
rid "$TMPD/h5"; echo "HTTP $CODE5 (expected 403: aud narrows to one target)"
