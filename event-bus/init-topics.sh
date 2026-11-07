#!/bin/bash
set -euo pipefail

BOOTSTRAP="${KAFKA_BOOTSTRAP:-event-bus:29092}"

# Official domain topics. Source of truth: 2026-P4-BE/tpi-notifications (event-bus/).
topics=(
  "courses.events"
  "courses.events.DLT"
  "challenges.events"
  "challenges.events.DLT"
  "llm.events"
  "llm.events.DLT"
  "chat.events"
  "chat.events.DLT"
  "notifications.events"
  "notifications.events.DLT"
  "market.events"
  "market.events.DLT"
  "sandbox.events"
  "sandbox.events.DLT"
  "users.events"
  "users.events.DLT"
  "identity.audit.events"
  "identity.audit.events.DLT"
  "administration.events"
  "administration.events.DLT"
  "accounting.events"
  "accounting.events.DLT"
  "roadmap.events"
  "roadmap.events.DLT"
  "community.events"
  "community.events.DLT"
  "privacy.events"
  "privacy.events.DLT"

  # Internal mail lanes. Fatal mail failures use the lowercase letterbox.
  "mail.events.retry.short"
  "mail.events.retry.standard"
  "mail.events.retry.quota"
  "mail.events.dlt"
)
echo "Waiting for Kafka at ${BOOTSTRAP}..."
existing=""
ready=false
for _ in $(seq 1 30); do
  if existing="$(/opt/kafka/bin/kafka-topics.sh --bootstrap-server "${BOOTSTRAP}" --list 2>/dev/null)"; then
    ready=true
    break
  fi
  sleep 2
done

if [[ "${ready}" != true ]]; then
  echo "Kafka not reachable at ${BOOTSTRAP}" >&2
  exit 1
fi

# Only topics missing from the listing spawn a JVM; the reconcile loop stays cheap.
created=0
for topic in "${topics[@]}"; do
  if grep -qxF "${topic}" <<<"${existing}"; then
    continue
  fi
  /opt/kafka/bin/kafka-topics.sh --create --if-not-exists \
    --bootstrap-server "${BOOTSTRAP}" \
    --topic "${topic}" \
    --partitions 3 \
    --replication-factor 1
  echo "Created topic ${topic}"
  created=$((created + 1))
done

echo "Event bus topics are ready (${created} created)."
