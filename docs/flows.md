# Flows

| Flow | Who | Command |
|---|---|---|
| **A · Whole platform on one PC** | demos, defense, integration tests | `docker compose up` |
| **B · My micro against the shared server** | teams, day to day | `./up.sh mesh` in `team/` |

The server runs the same base plus overrides, selected by its `.env`.

## Flow A, from zero

1. `git clone git@github.com:2026-P4-BE/tpi-system-compose.git && cd tpi-system-compose`
2. `cp .env.example .env` and fill in the secrets (`MYSQL_ROOT_PASSWORD` at least; the rest have
   working defaults for a local test).
3. `docker login ghcr.io` with a token that has `read:packages` (the images are private).
4. `docker compose up -d`

URLs: `http://localhost:3000` (front + API), `http://localhost:3000/grafana/`,
`http://localhost:9090` (Prometheus), `http://localhost:8761` (Eureka, for a micro run from an IDE).

Requires Docker Compose ≥ 2.24.

## `COMPOSE_FILE` per machine

| Machine | `COMPOSE_FILE` | `COMPOSE_PROFILES` | Env template |
|---|---|---|---|
| PC, flow A | `docker-compose.yml:registry/generated/micros.yml` | `kafka` | `.env.example` |
| Server | `docker-compose.yml:docker-compose.mesh.yml` | `kafka` until Group 2 runs their broker | `.env.server.example` |
| Server with Vault | `docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml` | same | `.env.server.example` |
| Server with notifications | the line above `:docker-compose.notifications.yml` ([notifications.md](notifications.md)) | same | `.env.server.example` |
| Server with storage | the line above `:docker-compose.storage.yml`, always last ([storage.md](storage.md)) | same | `.env.server.example` |

Each machine sets its layering once in `.env` and then just types `docker compose up`.

## Rules

- Never `docker compose down -v` on the server: it deletes the JWT keys (every session closes),
  the Tailscale node state (the tailnet IP changes) and `garage-meta`/`garage-data` (every stored
  file: Garage keeps a single copy).
- The server publishes no host port. The only way in is the tailnet.
- Images are pinned everywhere, never `:latest`.
