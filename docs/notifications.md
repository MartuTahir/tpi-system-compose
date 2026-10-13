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

## Mail

The micro relays through **Brevo's SMTP** (`smtp-relay.brevo.com:587`, STARTTLS) so mails reach real
inboxes; `MAIL_USERNAME` and `MAIL_PASSWORD` come from the server `.env` (the From is
`plataformagamificada@proton.me`). Mailpit stays in the stack as the test mailbox for local/dev: to
revert, uncomment its pair in `docker-compose.notifications.yml` and recreate the service. Its UI is
served on tailnet `:8025` (`http://tpi-plataforma.tail767776.ts.net:8025`); the ACL grants members
only `:80` on `tag:plataforma`, so only admins reach it.

## The image

Until Group 2 publishes to ghcr, the image is built on the server from the `server/platform-build` branch of
`~/tpi-notifications`, which since 2026-10-07 is `develop` (the local platform patch is gone: develop carries
the public probe, Eureka, the `users.events` topic and the prometheus exposure):

```bash
cd ~/tpi-notifications && git fetch origin && git merge origin/develop
cd notificaciones && docker build -t tpi-notifications:$(git rev-parse --short HEAD)-platform .
```

Then set `NOTIFICATIONS_IMAGE` in `.env` to that tag and recreate only the micro
(`docker compose up -d --no-deps notifications-service`). A team can also run a variant of the micro from its
branch through the team template: `docs/variants.md`, "A variant of a platform service (notifications)". When a
ghcr tag exists, it replaces the local one and the clone can go.

## Deploy

1. Append `:docker-compose.notifications.yml` to `COMPOSE_FILE` in `.env`, set `NOTIFICATIONS_IMAGE`
   and `NOTIFICATIONS_DB_PASSWORD`. For the M2M client also set `NOTIFICATIONS_CLIENT_SECRET` (the
   `client_secret` of `secret/tpi/shared/clients/notifications`); without it the micro starts but cannot
   obtain service tokens (llm moderation falls back to PENDING).
2. `docker compose up -d` — `platform.env` changed, so it also recreates api-gateway and users-service.
3. `docker compose up -d --force-recreate --no-deps tailscale-serve` to publish the Mailpit UI.
4. `./scripts/verify-onboarding.sh notifications-service notifications`.
