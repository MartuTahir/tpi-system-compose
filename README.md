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
[Kafka contract](docs/kafka-contract.md) · [Vault](docs/vault.md) ·
[async attempt provisioning](docs/async-attempt-provisioning.md).

## Privacy keys of users-service

A users image with the privacy rights flows needs `PRIVACY_SEAL_KEY` and `PRIVACY_LEGAJO_PEPPER`, and both
are irreversible once used. They are not in the base compose on purpose, so **this step is not optional**:
load `docker-compose.privacy.yml` (or the Vault overlay, where the Agent renders them) and run the guard
before every `up`:

```bash
scripts/privacy-keys.sh generate >> .env           # once; then keep a copy with the Vault backups
scripts/privacy-keys.sh guard                      # fails unless users-service gets both keys or waits on the Vault Agent
```

Details in [docs/privacy-keys.md](docs/privacy-keys.md).

## Kafka topics

Auto-create is off. `event-bus/init-topics.sh` creates the topics below with 3 partitions and
replication factor 1. Each domain topic has a dead-letter topic `{name}.DLT`. Broker listeners,
heap and the mesh hostname stay as documented in the [Kafka contract](docs/kafka-contract.md).

| Domain | Topic | Dead letter | What it carries |
| --- | --- | --- | --- |
| Courses (Tema 02) | `courses.events` | `courses.events.DLT` | Course create, archive and changes |
| Challenges (Tema 03) | `challenges.events` | `challenges.events.DLT` | Challenge results (`CHALLENGE_COMPLETED`) |
| LLM / AI (Tema 07) | `llm.events` | `llm.events.DLT` | Scores, moderation and model status |
| Chat (Tema 11) | `chat.events` | `chat.events.DLT` | Messages, channels and chat activity |
| Notifications (Tema 11) | `notifications.events` | `notifications.events.DLT` | In-app alerts and transactional mail requests (`EMAIL_2FA`, and the rest) |
| Market (Tema 09) | `market.events` | `market.events.DLT` | Market events and transactions |
| Sandbox (Tema 06) | `sandbox.events` | `sandbox.events.DLT` | Sandbox execution events |
| Users (Tema 01) | `users.events` | `users.events.DLT` | Users-service events |
| Identity audit (Tema 01) | `identity.audit.events` | `identity.audit.events.DLT` | Identity audit. Notifications consumes it, including password changes |
| Administration | `administration.events` | `administration.events.DLT` | Administration domain events |
| Accounting (Tema 08) | `accounting.events` | `accounting.events.DLT` | Coins, lives, holds and item inventory. Key: `studentId:courseId` |
| Roadmap | `roadmap.events` | `roadmap.events.DLT` | Roadmap domain events |

Other groups publish alerts and mail requests on `notifications.events`. Tema 11 uses these
internal lanes; the fatal mailbox is lowercase, not `.DLT`:

- `mail.events.retry.short`
- `mail.events.retry.standard`
- `mail.events.retry.quota`
- `mail.events.dlt`

The broker does not create `mail.events`, `mail-events` or a topic per `eventType`.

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
