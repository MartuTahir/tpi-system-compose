# Kafka contract (Group 2)

Group 2 owns the broker and the notifications micro
(`2026-P4-BE/tpi-notifications`). Its `event-bus/` folder is the source of truth for the broker
configuration and the topic list; this repo mirrors it (`event-bus/init-topics.sh`, the `event-bus`
and `kafka-init` services in `docker-compose.yml`). The deliberate differences are listed at the end.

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
- `mail.events.retry.short`, `mail.events.retry.standard`, `mail.events.retry.quota`
- `mail.events.dlt`

Topics are only created, never deleted by the reconciler. On the server the legacy names that had no
consumers were removed by hand; `course-events` (the users-service) and `notification-events`,
`mail.events`, `mail-events` (the telegram 2FA notifier) stay until those consumers migrate.

After deploying a changed list, recreate `kafka-init`
(`docker compose up -d --force-recreate --no-deps kafka-init`): it bind-mounts the script and a
`git pull` replaces the inode, so the running loop keeps reading the old list otherwise.

## Events

Names below are the `eventType` values from `2026-P4-BE/tpi-notifications` `feature/fix`
(`docs/contratos-kafka.md`, `617ce28`). Payloads stay in that document. Routing is by `eventType`
on the domain topic. The envelope is `eventId`, `eventType`, `eventVersion` (`1`), `timestamp`,
`producer`, `payload`. `CHAT_UNREAD_MESSAGES` is the documented exception and omits `eventVersion`.

| Topic | `eventType` |
| --- | --- |
| `challenges.events` | `CHALLENGE_COMPLETED` |
| `llm.events` | `SCORE_CALCULATED`, `SCORE_DEFERRED`, `MESSAGE_UNBLOCKED`, `CALIBRATION_SUSPENDED`, `AI_GOVERNANCE_ALERT` |
| `chat.events` | `CHAT_MESSAGE_SENT`, `CHAT_UNREAD_MESSAGES`, `MODERATION_DECISION_RESOLVED` |
| `notifications.events` | `ACADEMIC_DATA_EXPIRING`, `STUDENT_AT_HIGH_RISK`, `EXPORT_READY`, `MAIL_DELIVERY_RESULT`, and the `EMAIL_*` requests below |
| `market.events` | `TRADE_ITEM_PUBLISHED`, `AUCTION_STARTED`, `AUCTION_CLOSED`, `AUCTION_CANCELLED` |
| `courses.events` | `COURSE_COHORT_CREATED`, `COURSE_COHORT_ACTIVATED`, `PROFESSOR_ASSIGNED` |
| `users.events`, `identity.audit.events` | `PASSWORD_CHANGED`, `STUDENT_REGISTERED`, `PROFILE_COMPLETED`, `TOUR_COMPLETED`, `ACCOUNT_DEACTIVATED` |
| `accounting.events` | `BALANCE_CREDITED`, `BALANCE_DEBITED`, `MOVEMENT_REVERSED`, `LIFE_CREDITED`, `LIFE_DEBITED`, `HOLD_CREATED`, `HOLD_INCREASED`, `HOLD_CONFIRMED`, `HOLD_RELEASED`, `HOLD_REJECTED`, `HOLD_EXPIRED`, `ITEM_CREDITED`, `ITEM_CONSUMED`, `ITEM_EQUIP_RESULT`, `ITEM_UNEQUIP_RESULT`, `LIFE_HOLD_RELEASED`, `LIQUIDATION_REJECTED`, `LIQUIDATION_APPLIED`. Commands sent to Accounting: `HOLD_*_REQUESTED`, `ITEM_EQUIP_REQUESTED`, `ITEM_UNEQUIP_REQUESTED`. Key: `studentId:courseId` |
| `roadmap.events` | Roadmap domain facts. The broker creates the topic. Notifications does not consume it. |
| `sandbox.events` | Sandbox execution facts. No `eventType` catalog in the notifications contract. |
| `administration.events` | `GLOBAL_CONFIGURATION_CHANGED` |

`EMAIL_*` on `notifications.events`: `EMAIL_2FA`, `EMAIL_ACCOUNT_ACTIVATION`, `EMAIL_RESET_PASSWORD`,
`EMAIL_SECONDARY_EMAIL_CHANGE_CODE`, `EMAIL_GOOGLE_LINK_CODE`, `EMAIL_SECONDARY_EMAIL_VERIFICATION`,
`EMAIL_WHITELIST_REQUEST_PENDING`, `EMAIL_WHITELIST_REQUEST_RESOLVED`, `EMAIL_BREAKGLASS_ALERT`,
`EMAIL_WHITELIST_SUBMISSION`, `EMAIL_WHITELIST_DECISION`, `EMAIL_WHITELIST_REGISTRATION_INVITATION`,
`EMAIL_COURSE_INVITATION_EXISTING`, `EMAIL_COURSE_INVITATION_NEW`, `EMAIL_COHORT_INVITATION_ALERT`,
`EMAIL_LOGIN_NOTICE`.

The broker does not create `accounting.holds.commands`, `accounting.holds.events`,
`inventory.items.commands`, `inventory.items.events`, `market.orders.events`, `mail.events` or
`system.events`. Mail retries use `mail.events.retry.short`, `mail.events.retry.standard`,
`mail.events.retry.quota`. The fatal mailbox is `mail.events.dlt`.

`producer` is mandatory and stable: `tema-XX-service-name` (two-digit tema number, lowercase,
hyphens). It is not the topic name, not the `eventType`, not a Java class, and not
`SCREAMING_SNAKE`. Examples: `tema-01-users-service`, `tema-03-challenges-service`,
`tema-11-social-notifications`, `tema-11-chat`.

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
- `administration.events` / `administration.events.DLT`: kept on the platform list. Group 2's
  `init-topics.sh` does not create them. The notifications service still declares them as `NewTopic`
  beans under the `kafka` profile (`AdministrationKafkaConfig`).
- `KAFKA_LOG_DIRS=/var/lib/kafka/data`: the image defaults `log.dirs` to `/tmp`, so a compose that
  mounts the data volume has to set it. Both composes set it.
- `profiles: [kafka]`: the server gates the broker until Group 2 runs a replacement.
- Exposure: both advertise `tpi-plataforma.tail767776.ts.net:9092` by default. The source compose
  still ships its own Tailscale sidecar (`profiles: [tailscale]`, network `tpi-event-bus`). The
  server publishes `:9092` through the platform Tailscale node, on network `tpi-users`.
