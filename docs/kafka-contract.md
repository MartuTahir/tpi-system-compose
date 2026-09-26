# Kafka contract (Group 2)

Group 2 owns the broker and the notifications micro
(`2026-P4-BE/tpi-notifications`). This is what the platform expects from it.

- Broker name `event-bus` (`apache/kafka:4.1.0` today).
- Same-host Docker clients use `event-bus:29092`.
- Local host clients use `localhost:9094`.
- Mesh clients use `tpi-plataforma.tail767776.ts.net:9092` through the existing platform Tailscale node.
- The broker has no authentication, so the ACL is its only protection.
- The server keeps `COMPOSE_PROFILES=kafka` until Group 2 runs a replacement broker.

## Startup

`users-service` does not start when its Kafka bootstrap host does not resolve at all
(`ConfigException: No resolvable bootstrap urls given in bootstrap.servers`). A broker that is down but
resolvable does not stop the service.

## Topics

Kafka auto topic creation is disabled. The `kafka-init` service reconciles the shared topics every
`RECONCILE_INTERVAL_SECONDS` seconds with 3 partitions and replication factor 1.

Current topics:

- `courses.events`, `courses.events.DLT`
- `course-events`, `user-events`, `notification-events`
- `challenges.events`, `challenges.events.DLT`
- `system.events`, `system.events.DLT`
- `system.moderation.events`, `system.moderation.events.DLT`
- `mail.events`, `mail.events.dlt`
- `mail.events.retry.short`, `mail.events.retry.standard`, `mail.events.retry.quota`
- `chat-events`, `mail-events`, `moderation-events`
- `market.events`, `market.events.DLT`
- `sandbox.events`, `sandbox.events.DLT`
- `identity.audit.events`, `identity.audit.events.DLT`
- `administration.events`, `administration.events.DLT`

## Listeners

```yaml
environment:
  KAFKA_LISTENERS: PLAINTEXT://:29092,PLAINTEXT_HOST://:9094,TAILNET://:9092,CONTROLLER://:9093
  KAFKA_ADVERTISED_LISTENERS: PLAINTEXT://event-bus:29092,PLAINTEXT_HOST://localhost:9094,TAILNET://${MESH_ADDRESS:-tpi-plataforma.tail767776.ts.net}:9092
  KAFKA_LISTENER_SECURITY_PROTOCOL_MAP: PLAINTEXT:PLAINTEXT,PLAINTEXT_HOST:PLAINTEXT,TAILNET:PLAINTEXT,CONTROLLER:PLAINTEXT
  KAFKA_AUTO_CREATE_TOPICS_ENABLE: "false"
```

The notifications micro is onboarded through the registry like any other micro.

Mesh smoke test from a tailnet client:

```sh
nc -vz tpi-plataforma.tail767776.ts.net 9092
```
