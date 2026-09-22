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
