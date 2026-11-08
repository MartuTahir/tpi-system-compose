# Privacy keys

`PRIVACY_SEAL_KEY` seals the identity of an erased account (AES-GCM) and `PRIVACY_LEGAJO_PEPPER` keys the
HMAC of a retired student number. **Both are irreversible**: once an identity is sealed or a legajo
retired, changing or losing a key makes those records unreadable or unverifiable. Neither may be empty.

## Format

32 random bytes, base64 (44 characters). Generate them with the helper, never by hand:

```bash
scripts/privacy-keys.sh generate          # prints both lines; append them to the server .env
scripts/privacy-keys.sh check .env        # fails unless both are set, base64 and >= 32 bytes
```

Keep a copy in the same custody as the Vault backups.

## Without Vault (flow A, local)

The base compose does not pass the keys, so an older users image is unaffected. A users image with the
privacy flows is started with the opt-in overlay, which stops compose on an empty key instead of
letting the service run with one:

```bash
COMPOSE_FILE=docker-compose.yml:docker-compose.privacy.yml:registry/generated/micros.yml
docker compose -f docker-compose.yml -f docker-compose.privacy.yml config >/dev/null   # fails on an empty key
docker compose up -d users-service
```

**It is easy to skip, so check it.** `scripts/privacy-keys.sh guard` renders the compose project you
would start and fails unless `users-service` gets both keys (from this overlay) or waits on
`vault-agent-users` (the Vault path). Run it before every `up` of a users image with the privacy flows;
the service itself also refuses to start in production without the keys.

```bash
scripts/privacy-keys.sh guard             # same COMPOSE_FILE / -f flags as the up: pass them after `guard`
```

## With Vault (server)

The keys live in `secret/tpi/identity/privacy` (`seal_key`, `legajo_pepper`) and `vault-agent-users`
renders them to `/run/secrets/config/privacy-seal-key` and `privacy-legajo-pepper`. They are part of the
Agent healthcheck: a missing record or a value that is not base64 of exactly 32 bytes keeps the Agent unhealthy, and
`users-service` does not start. Do not load `docker-compose.privacy.yml` here.

**Order matters.** Seed the record before the Agent is redeployed with the new template:

```bash
./scripts/vault-seed-identity.sh                       # creates identity/privacy once, never overwrites
docker compose up -d --force-recreate vault-agent-users
docker inspect --format '{{json .State.Health.Log}}' vault-agent-users   # the message names the missing key
```
