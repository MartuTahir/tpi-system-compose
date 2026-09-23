# Kafka contract (Group 2)

Group 2 owns the broker and the notifications micro
(`2w3412244PASTRAN/Chat-y-notificaciones-Grupo-2`, likely moving to `2026-P4-BE/tpi-notifications`).
This is what the platform expects from it.

- Broker name `event-bus` (`apache/kafka:4.1.0` today).
- Topics per domain, as in their `KAFKA_EVENT_STANDARD.md`.
- Same-host clients (`users-service` on the server) use the internal listener (`event-bus:29092`)
  over a shared network.
- The broker has no authentication, so the ACL is its only protection. Their compose today publishes
  `5432` and `9092` on the host — those should go.

## The platform needs a resolvable broker to start

`users-service` does not start when its `bootstrap.servers` does not resolve at all:
`ConfigException: No resolvable bootstrap urls given in bootstrap.servers`, raised while starting the
Kafka listener registry (checked on the real server, 2026-09-23). Until Group 2 runs their broker,
the server keeps `COMPOSE_PROFILES=kafka`, so this repo's `event-bus` is up. A broker that is down
but resolvable does not stop the service.

## Remote clients need a tailnet listener

Today the broker advertises `PLAINTEXT_HOST://localhost:9092`. A micro on another machine gets
`localhost` back in the metadata and cannot connect. On the server, their broker needs its own
`tag:kafka` sidecar and must advertise `event-bus.tail767776.ts.net:9092`. The ACL already opens
only `9092`.

```yaml
    environment:
      KAFKA_LISTENERS: PLAINTEXT://:29092,CONTROLLER://:9093,TAILNET://:9092
      KAFKA_ADVERTISED_LISTENERS: PLAINTEXT://event-bus:29092,TAILNET://event-bus.tail767776.ts.net:9092
      KAFKA_LISTENER_SECURITY_PROTOCOL_MAP: PLAINTEXT:PLAINTEXT,CONTROLLER:PLAINTEXT,TAILNET:PLAINTEXT
```

The notifications micro is onboarded through the registry like any other micro.
