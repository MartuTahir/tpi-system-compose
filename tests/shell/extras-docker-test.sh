#!/usr/bin/env bash
# Starts the Redis and mail extras for real, in a discarded tpist-* project, and proves that the cache
# answers and that a message sent to the project's Mailpit lands in it. Needs a Docker daemon; ci-verify.sh
# skips it without one.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
project=tpist-extras-itest
work="$(mktemp -d)"
files="docker-compose.redis.yml:docker-compose.mail.yml:$work/base.yml"
cleanup() {
  cd "$REPO/team" && COMPOSE_FILE="$files" docker compose down -v --remove-orphans >/dev/null 2>&1
  rm -rf "$work"
}
trap cleanup EXIT

# Base of the test project: a stand-in app (the overlays only add their services, their environment and
# their dependencies) and the internal network both extras join.
cat > "$work/base.yml" <<YAML
name: $project
services:
  app:
    image: busybox:1.37-musl
    command: ["sleep", "600"]
networks:
  internal: {}
YAML

cd "$REPO/team"
COMPOSE_FILE="$files" docker compose config -q || { echo "FAIL the extras do not render"; exit 1; }
rendered="$(COMPOSE_FILE="$files" docker compose config)"
grep -q 'REDIS_HOST: redis' <<< "$rendered" || { echo "FAIL the overlay does not point the micro at its own cache"; exit 1; }
grep -q 'MAIL_HOST: mailpit' <<< "$rendered" || { echo "FAIL the overlay does not point the micro at its own mail sink"; exit 1; }
COMPOSE_FILE="$files" docker compose up -d --wait || { echo "FAIL the extras did not become healthy"; COMPOSE_FILE="$files" docker compose logs 2>&1 | tail -20; exit 1; }

pong="$(COMPOSE_FILE="$files" docker compose exec -T redis redis-cli ping 2>/dev/null)"
[ "$pong" = PONG ] || { echo "FAIL the cache did not answer PING ($pong)"; exit 1; }

# A message sent over SMTP reaches the project's Mailpit; no other sink is involved.
docker run --rm -i --network "${project}_internal" python:3.12-alpine python3 - <<'PY' || { echo "FAIL the message did not reach the project's Mailpit"; exit 1; }
import json, smtplib, urllib.request
from email.message import EmailMessage

msg = EmailMessage()
msg["From"] = "variant@tpist.test"
msg["To"] = "dev@tpist.test"
msg["Subject"] = "tpist-extras-itest"
msg.set_content("hello from the extras test")

with smtplib.SMTP("mailpit", 1025, timeout=20) as smtp:
    smtp.send_message(msg)
with urllib.request.urlopen("http://mailpit:8025/api/v1/messages?limit=20", timeout=20) as response:
    inbox = json.load(response)
assert any(m["Subject"] == "tpist-extras-itest" for m in inbox["messages"]), inbox
print("the message reached the project's Mailpit")
PY
echo "ok   the cache answers and a message reaches the project's own Mailpit"
exit 0
