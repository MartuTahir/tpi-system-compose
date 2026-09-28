# The notifications micro on the server

Group 2's micro (`2026-P4-BE/tpi-notifications`, module `notificaciones/`) runs on the platform host,
like the users-service, instead of on a team PC over the mesh. It is registered under `platform:` in
`registry/services.yml`, so the gateway routes `/api/notifications/**` to it through Eureka.

`docker-compose.notifications.yml` adds, on top of the server layers:

| Service | Network | Why |
|---|---|---|
| `notifications-service` | `tpi-users`, `tpi-notifications` | reaches Kafka, Eureka and Mailpit; the gateway reaches it |
| `notifications-db` | `tpi-notifications` | its own Postgres, Flyway migrates it |
| `notifications-redis` | `tpi-notifications` | its own cache: the platform's redis holds the users' sessions |
| `mailpit` | `tpi-users` | test mailbox; the tailscale container needs a shared network to serve its UI |

It runs the `kafka` Spring profile: that is the one Group 2 runs and tests.

## Mailpit

Nothing leaves the server: every mail the micro sends lands in Mailpit. Its UI is served on tailnet
`:8025` (`http://tpi-plataforma.tail767776.ts.net:8025`). The ACL grants members only `:80` on
`tag:plataforma`, so only admins reach it — the mailbox holds 2FA codes and reset links.

## The image

Until Group 2 publishes to ghcr, the image is built on the server from a pinned commit plus the
platform fixes (a local branch, never pushed):

```bash
git clone git@github.com:2026-P4-BE/tpi-notifications.git ~/tpi-notifications
cd ~/tpi-notifications && git switch -c server/platform-build <commit> && git am <platform-fixes.patch>
cd notificaciones && docker build -t tpi-notifications:<commit>-platform .
```

Then set `NOTIFICATIONS_IMAGE` in `.env` to that tag. When a ghcr tag exists, it replaces the local
one and the clone can go.

## Deploy

1. Append `:docker-compose.notifications.yml` to `COMPOSE_FILE` in `.env`, set `NOTIFICATIONS_IMAGE`
   and `NOTIFICATIONS_DB_PASSWORD`.
2. `docker compose up -d` — `platform.env` changed, so it also recreates api-gateway and users-service.
3. `docker compose up -d --force-recreate --no-deps tailscale-serve` to publish the Mailpit UI.
4. `./scripts/verify-onboarding.sh notifications-service notifications`.
