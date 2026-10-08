#!/usr/bin/env bash
# Starts the isolated-Kafka overlay for real, in a discarded tpist-* project, and proves that a
# producer and a consumer talk through it. Needs a Docker daemon; ci-verify.sh skips it without one.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
project=tpist-kafka-itest
work="$(mktemp -d)"
files="docker-compose.kafka-isolated.yml:$work/base.yml"
cleanup() {
  cd "$REPO/team" && COMPOSE_FILE="$files" docker compose down -v --remove-orphans >/dev/null 2>&1
  rm -rf "$work"
}
trap cleanup EXIT

# Base of the test project: a stand-in app (the overlay only adds its environment and its dependency
# on the broker) and the internal network the overlay's broker joins.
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
COMPOSE_FILE="$files" docker compose config -q || { echo "FAIL the overlay does not render"; exit 1; }
COMPOSE_FILE="$files" docker compose config | grep -q 'KAFKA_SERVERS: kafka:9092' \
  || { echo "FAIL the overlay does not point the micro at the isolated broker"; exit 1; }
COMPOSE_FILE="$files" docker compose up -d --wait || { echo "FAIL the broker did not become healthy"; COMPOSE_FILE="$files" docker compose logs kafka 2>&1 | tail -20; exit 1; }

kafka() { COMPOSE_FILE="$files" docker compose exec -T kafka "$@"; }

# The producer creates the topic on first write (auto.create.topics.enable) with 3 partitions.
printf 'tpist-kafka-itest-hello\n' | kafka /opt/kafka/bin/kafka-console-producer.sh --bootstrap-server localhost:9092 --topic tpist-itest \
  >/dev/null 2>&1 || { echo "FAIL the producer could not write"; exit 1; }
got="$(kafka /opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server localhost:9092 --topic tpist-itest --from-beginning --max-messages 1 --timeout-ms 30000 2>/dev/null)"
[ "$got" = "tpist-kafka-itest-hello" ] || { echo "FAIL the consumer read [$got]"; exit 1; }

desc="$(kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --describe --topic tpist-itest)"
grep -q 'PartitionCount: 3' <<< "$desc" || { echo "FAIL the created topic does not have 3 partitions"; echo "$desc"; exit 1; }

echo "ok   the isolated broker starts, self-creates the topic and carries a message"
exit 0
