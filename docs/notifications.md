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

It runs the `prod` Spring profile, which includes `kafka` (`spring.profiles.group.prod=kafka`). Under `prod`
the wellbeing module shows real data only (no simulated signals) and its ranking and lives jobs run, and the
micro refuses to start while a required variable is missing: besides the database, Kafka, Redis, mail, gateway
and chat encryption already in the compose, `.env` must set `NOTIFICATIONS_CLIENT_SECRET` and
`NOTIFICATIONS_ADMIN_USER_IDS` (the users UUIDs of the platform admins). A variant of the micro still runs
`kafka` (`docs/variants.md`).

## Mail

The micro relays through **Brevo's SMTP** (`smtp-relay.brevo.com:587`, STARTTLS) so mails reach real
inboxes; `MAIL_USERNAME` and `MAIL_PASSWORD` come from the server `.env` (the From is
`plataformagamificada@proton.me`). Mailpit stays in the stack as the test mailbox for local/dev: to
revert, uncomment its pair in `docker-compose.notifications.yml` and recreate the service. Its UI is
served on tailnet `:8025` (`http://tpi-plataforma.tail767776.ts.net:8025`); the ACL grants members
only `:80` on `tag:plataforma`, so only admins reach it.

## The image

Deploy the image published by the notifications deployment workflow, tagged `deploy-<sha12>`. The platform
host pulls this image; it does not build notifications from a source checkout. Set `NOTIFICATIONS_IMAGE` in
`.env` to the full image reference for the desired deployment, then pull and recreate only the micro:

```bash
docker compose pull notifications-service
docker compose up -d --no-deps notifications-service
```

A team can also run a variant of the micro from its branch through the team template:
`docs/variants.md`, "A variant of a platform service (notifications)".

## Deploy

1. Append `:docker-compose.notifications.yml` to `COMPOSE_FILE` in `.env`, set `NOTIFICATIONS_IMAGE`
   and `NOTIFICATIONS_DB_PASSWORD`. For the M2M client also set `NOTIFICATIONS_CLIENT_SECRET` (the
   `client_secret` of `secret/tpi/shared/clients/notifications`); without it the micro starts but cannot
   obtain service tokens (llm moderation falls back to PENDING).
2. `docker compose up -d` — `platform.env` changed, so it also recreates api-gateway and users-service.
3. `docker compose up -d --force-recreate --no-deps tailscale-serve` to publish the Mailpit UI.
4. `./scripts/verify-onboarding.sh notifications-service notifications`.

Reseeding `notifications-service` rotates the Vault credential but does not change the local `.env` mirror.
Update `NOTIFICATIONS_CLIENT_SECRET` from Vault before deploying the new image. The onboarding verifier compares
the local and Vault values by SHA-256 and reports only whether they match; it does not print either value or hash.

## Chat encryption and Discord

The chat agent stays disabled unless `CHAT_AGENT_ENABLED` is set in the server `.env` (default `false`).

Chat messages are stored encrypted (AES-256-GCM). The compose file requires two variables in the server `.env`
(never committed, one key per environment, never the development key from the repo):

```
CHAT_ENCRYPTION_KEYS=prod1:<openssl rand -base64 32>
CHAT_ENCRYPTION_ACTIVE_KEY=prod1
```

`CHAT_ENCRYPTION_BACKFILL_ENABLED` (default `true`) and `CHAT_ENCRYPTION_BACKFILL_BATCH_SIZE` (default `500`)
are optional. Keep a copy of every key outside the server: a lost key makes its messages unrecoverable, and
database backups are useless without it.

On the first start with the new image Flyway applies every migration after the one the database is on, among
them the one that widens `chat_message.content` and the one that drops `discord_webhook_url` (irreversible: teachers
lose any configured webhook). Wait for `Chat encryption backfill rewrote N messages` in the log before relying
on it. Rotation: add the new key, make it active, restart, wait for that line, and only then remove the old key.
Going back to an older image needs the messages decrypted first.

Discord (bot and OAuth) stays inactive while `DISCORD_BOT_TOKEN`, `DISCORD_CLIENT_ID`, `DISCORD_CLIENT_SECRET`,
`DISCORD_REDIRECT_URI` and `DISCORD_USER_REDIRECT_URI` are empty. When set, the bot token and client secret
belong in Vault, not in this repo.

## Chat audio

Campaign chat accepts audio attachments (`V112`): the database stores their metadata, the bytes live on
disk at `CHAT_AUDIO_STORAGE_PATH`. The compose mounts the named volume `notifications-chat-audio` at
`/var/lib/notifications/chat-audio`; without it the audio would be lost when the container is recreated.
The API caps a file at 16 MB (`CHAT_AUDIO_MAX_SIZE_BYTES`, default `16777216`) and the request at 17 MB;
both are Spring properties, so a different limit is an env override, not a compose change. The volume is
not part of the database backup: back it up separately if the audios matter.

A fresh named volume is root-owned and the micro runs as `app` (uid 100), so the one-shot
`notifications-audio-init` chowns it before the service starts. Without it the upload fails with
`Permission denied`; the service still answers, only the audio write breaks.
