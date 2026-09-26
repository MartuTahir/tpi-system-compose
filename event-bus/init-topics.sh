#!/bin/bash
set -euo pipefail

BOOTSTRAP="${KAFKA_BOOTSTRAP:-event-bus:29092}"

topics=(
  # Existing platform events.
  "course-events"
  "user-events"
  "notification-events"

  # Product domains.
  "courses.events"
  "courses.events.DLT"
  "challenges.events"
  "challenges.events.DLT"

  # Notifications and LLMs.
  "system.events"
  "system.events.DLT"
  "system.moderation.events"
  "system.moderation.events.DLT"
  "mail.events"
  "mail.events.dlt"
  "mail.events.retry.short"
  "mail.events.retry.standard"
  "mail.events.retry.quota"
  "chat-events"
  "mail-events"
  "moderation-events"

  # Marketplace.
  "market.events"
  "market.events.DLT"

  # Sandbox.
  "sandbox.events"
  "sandbox.events.DLT"

  # Security and audit.
  "identity.audit.events"
  "identity.audit.events.DLT"

  # Backoffice / Administration.
  "administration.events"
  "administration.events.DLT"
)

echo "Waiting for Kafka at ${BOOTSTRAP}..."
for _ in $(seq 1 30); do
  if /opt/kafka/bin/kafka-topics.sh --bootstrap-server "${BOOTSTRAP}" --list >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

for topic in "${topics[@]}"; do
  /opt/kafka/bin/kafka-topics.sh --create --if-not-exists \
    --bootstrap-server "${BOOTSTRAP}" \
    --topic "${topic}" \
    --partitions 3 \
    --replication-factor 1
  echo "Ensured topic ${topic}"
done

echo "Event bus topics are ready."
