# Kafka contract (Group 2)

Group 2 owns the broker and the notifications micro
(`2026-P4-BE/tpi-notifications`). Its `event-bus/` folder is the source of truth for the broker
configuration and the topic list; this repo mirrors it (`event-bus/init-topics.sh`, the `event-bus`
and `kafka-init` services in `docker-compose.yml`). The deliberate differences are listed at the end.

- Broker name `event-bus` (`apache/kafka:4.1.0` today).
- Same-host Docker clients use `event-bus:29092`.
- Local host clients use `localhost:9094`.
- Mesh clients use `tpi-plataforma.tail767776.ts.net:9092` through the existing platform Tailscale node.
- The broker has no authentication. For this delivery D-O5 accepts the existing network protection and does not add producer or consumer ACLs.
- The server keeps `COMPOSE_PROFILES=kafka` until Group 2 runs a replacement broker.

## Startup

`users-service` does not start when its Kafka bootstrap host does not resolve at all
(`ConfigException: No resolvable bootstrap urls given in bootstrap.servers`). A broker that is down but
resolvable does not stop the service.

## Topics

Kafka auto topic creation is disabled. The `kafka-init` service reconciles the shared topics every
`RECONCILE_INTERVAL_SECONDS` seconds with 3 partitions and replication factor 1, from the
source-of-truth list:

- `courses.events`, `courses.events.DLT`
- `challenges.events`, `challenges.events.DLT`
- `llm.events`, `llm.events.DLT`
- `chat.events`, `chat.events.DLT`
- `notifications.events`, `notifications.events.DLT`
- `market.events`, `market.events.DLT`
- `sandbox.events`, `sandbox.events.DLT`
- `users.events`, `users.events.DLT`
- `identity.audit.events`, `identity.audit.events.DLT`
- `administration.events`, `administration.events.DLT`
- `accounting.events`, `accounting.events.DLT`
- `roadmap.events`, `roadmap.events.DLT`
- `community.events`, `community.events.DLT`
- `privacy.events`, `privacy.events.DLT` (pending approval, see [Privacy events topic](#privacy-events-topic))
- `mail.events.retry.short`, `mail.events.retry.standard`, `mail.events.retry.quota`
- `mail.events.dlt`

Topics are only created, never deleted by the reconciler. On the server the legacy names that had no
consumers were removed by hand; `course-events` (the users-service) and `notification-events`,
`mail.events`, `mail-events` (the telegram 2FA notifier) stay until those consumers migrate.

After deploying a changed list, recreate `kafka-init`
(`docker compose up -d --force-recreate --no-deps kafka-init`): it bind-mounts the script and a
`git pull` replaces the inode, so the running loop keeps reading the old list otherwise.

## Privacy events topic

`privacy.events` and `privacy.events.DLT` carry the personal-data rights flows (access, rectification,
objection, erasure, retention holds, AI-transfer consent, retention templates, inactivity) that
`users-service` orchestrates under Law 25.326. They are provisioned like every other domain topic:
3 partitions, replication factor 1, no per-topic overrides.

- **Not compacted.** Every event is a step of a flow and must stay readable until its consumers
  have processed it. Retention is the broker default (no topic in this repo overrides it, the DLT
  included), so it is bounded like the others.
- Keys: `user_id`; `batch_id` for batches; `institution_id` for audit and templates; `service` for
  jobs and restores. Events never carry a name, email or student number.
- The standard envelope applies (`event_id`, `event_type`, `event_version`, `timestamp`, `producer`,
  `payload`, `organization_id`, also as a header). Platform accounts use `organization_id = null`.
- Producer: `users-service`, behind `users.privacy.events.publish-enabled`. With the switch off, openings
  stay pending and are emitted once it is turned on.

**Pending approval.** The broker is governed by Social and Notificaciones (Tema 11, the broker authority in the
`contratos-kafka` skill). The topics are declared here so the platform can be tested, and the team's approval
is still to be given; do not rely on them in production until it is.

### Rollback if the topics are rejected or renamed

Until Tema 11 approves, nothing may depend on the topics. If the team rejects them or asks for another
name, remove them in this order (Kafka only creates, never deletes, so this is manual):

1. Stop producers and consumers: keep `users.privacy.events.publish-enabled=false` (the default) and
   do not deploy a users release that listens to `privacy.events`.
2. Remove both names from `event-bus/init-topics.sh` and the lists in this file, merge, and recreate
   `kafka-init` so the reconciler stops recreating them.
3. Delete the topics from the broker:

   ```bash
   docker compose exec event-bus /opt/kafka/bin/kafka-topics.sh --bootstrap-server event-bus:29092 --delete --topic privacy.events
   docker compose exec event-bus /opt/kafka/bin/kafka-topics.sh --bootstrap-server event-bus:29092 --delete --topic privacy.events.DLT
   docker compose exec event-bus /opt/kafka/bin/kafka-topics.sh --bootstrap-server event-bus:29092 --list | grep privacy   # no output
   ```

4. Delete the consumer groups that read them (`kafka-consumer-groups.sh --delete --group <group>`).
5. For a rename, add the new name to `init-topics.sh` first, then repeat steps 1 to 4 for the old one.
   Events already published are lost with the topic: acceptable only while the publish switch has been off.

## Permission cache invalidation

Users publishes `PERMISSIONS_CHANGED` in the existing `users.events` envelope. The compose reconciler creates both
`users.events` and `users.events.DLT` with three partitions and replication factor one. Delivery is at least once, so
consumers must be idempotent: `scope=user` drops one user entry, while `pack`, `organization` and `all` clear the
service cache. Under D-O5, the event envelope carries `organization_id` and every consumer validates it; Kafka ACLs
are not part of this delivery. The P4k authz consumer must configure retries and dead-letter routing; this repository
only provisions the topic and DLT. The registry declares `users.authz.read` for permission consumers, but Compose keeps
`AUTHZ_KAFKA_ENABLED=false`, so no authz event consumer is enabled or verified here.

## Event index

The broker owns topics, not schemas or keys: Kafka cannot validate a key, so the key of each event
is a producer decision. This table records the events that already have an agreed contract; the
producing team's contract stays the source of truth.

| Topic | Event | Version | Key | Producer |
|---|---|---|---|---|
| `challenges.events` | `CHALLENGE_GRADE_RECTIFIED` | v1 | `attempt_id` | Theoretical (G04) and practical (G05) challenge services |
| `challenges.events` | `CHALLENGE_RESULT_RECTIFIED` | v1 | `id_user` | `tema-03-challenges-service` (Motor) |
| `llm.events` | `AUTHORING_CHANGESET_READY` | v1 | `request_id` | `tema-07-llm-service` |
| `llm.events` | `AUTHORING_CHANGESET_FAILED` | v1 | `request_id` | `tema-07-llm-service` |

- Both events use the existing `challenges.events` topic; `kafka-init` already creates it with its
  DLT, so no new topic is needed.
- The two events use different keys, so there is no ordering guarantee between a rectification and
  its result. Each stream is ordered by its own key; results for one student share `id_user`.
- Schemas: `Contrato-Accounting-Motor-rectificacion` v0.4, section 5.2, and Motor's
  `docs/reference/grade-rectification.md`.
- `PARAMETER_CATALOG_DECLARED` (key = owner, e.g. `T02_COURSES`) travels on each micro's domain topic. The Backoffice only reads it if its deployment sets `PARAMETERS_CATALOG_CONSUMER_ENABLED=true` (default `false`, so no `tema-12-backoffice-catalog-group` exists otherwise): set it in the Backoffice `.env`, and check that group exists after deploying.
- The two authoring events tell `practical-challenge-service` that a ChangeSet request is terminal, so it does not
  poll the status. They carry no ChangeSet: the consumer reads it once with the HTTP `GET`. The envelope holds
  `organization_id` and the header repeats it. Practical consumes them with its own group
  (`<its group>-authoring`) behind `AUTHORING_LLM_EVENTS_ENABLED` (off by default). The topic and its DLT already
  exist, so nothing else is provisioned. Contract: `tpi-llm` `docs/contracts/llm-service.asyncapi.yaml`.
- Accounting's optional answers (`LIQUIDATION_ADJUSTED`, `LIQUIDATION_ADJUSTMENT_REJECTED`) travel
  on `accounting.events` and are not indexed here until both sides publish a key and a schema.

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

## Differences from the source of truth

- `users.events` / `users.events.DLT`: platform addition for the users-service, now in the source
  repo too (its PR #40).
- `roadmap.events` / `roadmap.events.DLT`: platform addition. Group 2's list does not create it yet.
- `privacy.events` / `privacy.events.DLT`: platform addition for the privacy rights flows, pending Tema 11 approval.
- `KAFKA_LOG_DIRS=/var/lib/kafka/data`: the image defaults `log.dirs` to `/tmp`, so a compose that
  mounts the data volume has to set it (checked on the running broker); both composes do since the
  source's PR #40.
- `KAFKA_HEAP_OPTS` and the healthcheck margins: sized for the server, not for a laptop. Every
  healthcheck run starts a JVM, so it runs every 30 s (every 5 s during startup).
- Reconciler: `init-topics.sh` lists the topics once per cycle and only runs `--create` for the
  missing ones. The source script runs one `--create` (one JVM) per topic, which kept the server CPU
  busy with ~27 JVM starts per minute. Reported upstream: `tpi-notifications` #49.
- `profiles: [kafka]`: the server gates the broker until Group 2 runs a replacement.
- Exposure: the source compose runs its own Tailscale sidecar (`event-bus.tail767776.ts.net:9092`);
  the server publishes `:9092` through the platform Tailscale node (`tpi-plataforma...`) to the
  same broker.
