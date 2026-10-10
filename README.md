# TPI

Este proyecto es parte del Trabajo Práctico Integrador (TPI) realizado durante el año 2026, 
de la asignatura Programación IV y Metodología de Sistemas II de la carrera 
"Tecnicatura Universitaria en Programación" de la 
"Universidad Tecnológica Nacional - Facultad Regional Córdoba".

## tpi-system-compose

The docker compose of the whole platform, and the register of the micros that join it.

- **Flow A** — the whole platform on one PC: `docker compose up`.
- **Flow B** — a team runs its micro at home and joins the shared server through Tailscale (`team/`).

Design: [docs/superpowers/specs/2026-09-21-two-flows-design.md](docs/superpowers/specs/2026-09-21-two-flows-design.md).
Rules for contributors and agents: [AGENTS.md](AGENTS.md). Commands: [COMMANDS.md](COMMANDS.md).

Docs: [flows](docs/flows.md) · [onboarding](docs/onboarding.md) · [mesh](docs/mesh.md) ·
[observability](docs/observability.md) · [databases](docs/databases.md) ·
[Kafka contract](docs/kafka-contract.md) · [Vault](docs/vault.md).

## Kafka topics

Auto-create is off. `event-bus/init-topics.sh` creates the topics below with 3 partitions and
replication factor 1. Each domain topic has a dead-letter topic `{name}.DLT`. Broker listeners,
heap and the mesh hostname stay as documented in the [Kafka contract](docs/kafka-contract.md).

| Domain | Topic | Dead letter | `eventType` |
| --- | --- | --- | --- |
| Courses (Tema 02) | `courses.events` | `courses.events.DLT` | `COURSE_COHORT_CREATED`, `COURSE_COHORT_ACTIVATED`, `PROFESSOR_ASSIGNED` |
| Challenges (Tema 03) | `challenges.events` | `challenges.events.DLT` | `CHALLENGE_COMPLETED` |
| LLM / AI (Tema 07) | `llm.events` | `llm.events.DLT` | `SCORE_CALCULATED`, `SCORE_DEFERRED`, `MESSAGE_UNBLOCKED`, `CALIBRATION_SUSPENDED`, `AI_GOVERNANCE_ALERT` |
| Chat (Tema 11) | `chat.events` | `chat.events.DLT` | `CHAT_MESSAGE_SENT`, `CHAT_UNREAD_MESSAGES`, `MODERATION_DECISION_RESOLVED` |
| Notifications (Tema 11) | `notifications.events` | `notifications.events.DLT` | `ACADEMIC_DATA_EXPIRING`, `STUDENT_AT_HIGH_RISK`, `EXPORT_READY`, `MAIL_DELIVERY_RESULT`, `EMAIL_*` |
| Market (Tema 09) | `market.events` | `market.events.DLT` | `TRADE_ITEM_PUBLISHED`, `AUCTION_STARTED`, `AUCTION_CLOSED`, `AUCTION_CANCELLED` |
| Sandbox (Tema 06) | `sandbox.events` | `sandbox.events.DLT` | Sandbox execution facts. The notifications contract names no `eventType` |
| Users (Tema 01) | `users.events` | `users.events.DLT` | `PASSWORD_CHANGED`, `STUDENT_REGISTERED`, `PROFILE_COMPLETED`, `TOUR_COMPLETED`, `ACCOUNT_DEACTIVATED` |
| Identity audit (Tema 01) | `identity.audit.events` | `identity.audit.events.DLT` | Same account facts as `users.events`. Notifications consumes both in `social-notifications-group` |
| Administration | `administration.events` | `administration.events.DLT` | `GLOBAL_CONFIGURATION_CHANGED` |
| Accounting (Tema 08) | `accounting.events` | `accounting.events.DLT` | `BALANCE_CREDITED`, `BALANCE_DEBITED`, `MOVEMENT_REVERSED`, `LIFE_CREDITED`, `LIFE_DEBITED`, `HOLD_CREATED`, `HOLD_INCREASED`, `HOLD_CONFIRMED`, `HOLD_RELEASED`, `HOLD_REJECTED`, `HOLD_EXPIRED`, `ITEM_CREDITED`, `ITEM_CONSUMED`, `ITEM_EQUIP_RESULT`, `ITEM_UNEQUIP_RESULT`, `LIFE_HOLD_RELEASED`, `LIQUIDATION_REJECTED`, `LIQUIDATION_APPLIED`. Key: `studentId:courseId` |
| Roadmap | `roadmap.events` | `roadmap.events.DLT` | Roadmap domain facts. Notifications does not consume this topic |

Other groups publish alerts and mail requests on `notifications.events`. Tema 11 uses these
internal lanes; the fatal mailbox is lowercase, not `.DLT`:

- `mail.events.retry.short`
- `mail.events.retry.standard`
- `mail.events.retry.quota`
- `mail.events.dlt`

The broker does not create `mail.events`, `mail-events` or a topic per `eventType`.

`EMAIL_*` requests on `notifications.events`: `EMAIL_2FA`, `EMAIL_ACCOUNT_ACTIVATION`,
`EMAIL_RESET_PASSWORD`, `EMAIL_SECONDARY_EMAIL_CHANGE_CODE`, `EMAIL_GOOGLE_LINK_CODE`,
`EMAIL_SECONDARY_EMAIL_VERIFICATION`, `EMAIL_WHITELIST_REQUEST_PENDING`,
`EMAIL_WHITELIST_REQUEST_RESOLVED`, `EMAIL_BREAKGLASS_ALERT`, `EMAIL_WHITELIST_SUBMISSION`,
`EMAIL_WHITELIST_DECISION`, `EMAIL_WHITELIST_REGISTRATION_INVITATION`,
`EMAIL_COURSE_INVITATION_EXISTING`, `EMAIL_COURSE_INVITATION_NEW`, `EMAIL_COHORT_INVITATION_ALERT`,
`EMAIL_LOGIN_NOTICE`. Payloads are in the [Kafka contract](docs/kafka-contract.md).

## Producer

The `producer` field is mandatory and stable. A service sends the same value on every event.
The form is `tema-XX-service-name`.

| Part | What goes there |
| --- | --- |
| `tema-` | Fixed |
| `XX` | Tema number, two digits (`01`, `03`, `11`) |
| `service-name` | Service name, lowercase, hyphens |

Examples: `tema-01-users-service`, `tema-03-challenges-service`, `tema-11-social-notifications`,
`tema-11-chat`.

It is not the topic (`users.events`), not the `eventType`, not a Java class name, and not
`SCREAMING_SNAKE`.

When notifications assigns a mail quota to that producer, the `application.yml` key is the same
string, quoted and wrapped in brackets. Without the brackets, Spring splits the key on the hyphens:

```yaml
producers:
  "[tema-01-users-service]": 500
```
