# Local Vault + Garage

A developer stack (for example `~/stack-onbranch`, project `tpi-onbranch`) can run the same secret
and object-storage pieces the server runs: Vault 2.1.1 with per-service AppRoles and Vault Agents,
and Garage v2.3.0 with one bucket set and one credential per service from `registry/storage.yml`.
The server-side guides are [vault-teams.md](vault-teams.md) and [storage.md](storage.md); this page
only covers what is different locally.

## Shape

| Piece | Where | Notes |
|---|---|---|
| `tpi-local-vault` | project `tpi-local-secrets`, `local/vault-garage/compose.yml` | Raft on volume `vault-data`, TLS, **not** dev mode. `127.0.0.1:8200`. 192 MiB limit |
| `tpi-local-vault-init` | same | `vault/server/init.sh` as the host user: initializes once, unseals after every restart. 48 MiB |
| `tpi-local-garage` | same | `garage/garage.toml`, volumes `garage-meta`/`garage-data`, S3 on `127.0.0.1:3900`, admin 3903 not published. 128 MiB |
| `vault-agent-<svc>` | the stack's own compose file | renders `secret/tpi/<service>/env` into `/run/secrets/app.env` on a tmpfs volume. 48 MiB each |

The project joins the stack network (`STACK_NETWORK`, default `tpi-onbranch_default`) with the
aliases `vault` and `garage`, the same names the server uses, so service config does not change
between environments. Its own project means recreating the stack never touches it.

Files that stay on the developer's disk, all under `$STACK_DIR/secrets` (mode 700, never in git):

| Path | What |
|---|---|
| `vault/init/unseal.key`, `vault/init/root.token` | 600. The root token is kept on purpose (no operators to hand over to locally); every local script reads it from here and never prints it |
| `vault/tls/` | CA + server certificate (`vault/tls/gen-certs.sh` with `VAULT_TLS_DIR`) |
| `garage/garage.env` | 600. Garage's RPC secret and admin/metrics tokens |
| `vault/agents/<service>/` | `role_id`, `secret_id`, `agent.hcl`, 0640 for gid 1000 (the Agent's group) |

## Vault paths

Same convention as a team on the server, with the `serviceId` as the team:

| Path | Content | Read by |
|---|---|---|
| `secret/tpi/<service>/env` | `KEY=value` pairs under the names the service reads (`DB_PASSWORD`, `APP_CLIENT_SECRET`, `S3_ACCESS_KEY`...) | the service's Agent → `/run/secrets/app.env` |
| `secret/tpi/<service>/files` | one key per secret file (`github-app.pem`) | the Agent, one template per `--file` |
| `secret/tpi/<service>/compose-env` | a service directory's own `.env` (PC2 layout) | nobody yet: restore source |
| `secret/tpi/<stack>/dotenv` | a whole stack `.env` as imported | nobody: restore source |
| `secret/tpi/platform/garage-admin` | Garage `tpi-admin` credential (bucket owner flag: CORS, lifecycle) | operators only |

Policy `team-<service>` (`vault/policies/team.hcl.tpl`) and AppRole `<service>`: a service reads only
its own namespace.

## Start it

```bash
STACK_DIR=~/stack-onbranch ./local/vault-garage/setup.sh
```

Idempotent: TLS, Garage tokens and the init directory are created only when missing; then it brings
the project up, waits until vault-init has unsealed Vault, enables the audit log, KV v2 at `secret/`
and AppRole, loads `vault/policies/*.hcl`, and assigns the Garage layout (`GARAGE_CAPACITY`, default
`10G`) once. After a reboot the containers come back by themselves (`restart: unless-stopped`) and
vault-init unseals Vault again.

## Load a .env into Vault

`scripts/vault-load-env.sh` (prints key names and counts, never a value; same input twice writes
nothing):

```bash
# A service env file (the PC2 layout: names are already what the app reads):
scripts/vault-load-env.sh env market-service ~/tpi/env/market-service.env
# ...or from another host, streamed, without a copy on this disk:
ssh pc2 cat tpi/env/market-service.env | scripts/vault-load-env.sh env market-service -

# A stack compose file + its .env (the PC1 layout): takes each `KEY: ${VAR}` of the service's
# environment and stores it as KEY, the name the app reads. Secret-looking names only, unless --all.
scripts/vault-load-env.sh compose users-service ~/stack-onbranch/compose.yml users ~/stack-onbranch/.env

# A secret file:
ssh pc2 cat tpi/env/secrets/practical-github-app.pem \
  | scripts/vault-load-env.sh file practical-challenge-service github-app.pem -

# The whole stack .env, as a restore source:
scripts/vault-load-env.sh dotenv stack-onbranch ~/stack-onbranch/.env
```

Merges by default (keys not in the input stay); `--replace` makes the input the whole secret.
To change one value by hand, write a one-line file or pipe it: `printf 'KEY=%s\n' "$v" | scripts/vault-load-env.sh env <service> -`.

## Give a service its Agent

```bash
scripts/vault-local-onboard.sh course-service                       # policy, AppRole, agent.hcl
scripts/vault-local-onboard.sh practical-challenge-service --file github-app.pem
```

Then, in the stack's compose file (with a backup first):

```yaml
  vault-agent-courses:
    image: hashicorp/vault:2.1.1
    command: ["agent", "-config=/vault/config/agent.hcl"]
    environment: {VAULT_ADDR: "https://vault:8200", VAULT_CACERT: /vault/tls/ca.pem, GOMEMLIMIT: 24MiB}
    volumes:
      - ./secrets/vault/agents/course-service/agent.hcl:/vault/config/agent.hcl:ro
      - ./secrets/vault/agents/course-service:/vault/auth:ro
      - ./secrets/vault/tls/ca.pem:/vault/tls/ca.pem:ro
      - courses-secrets:/run/secrets
    healthcheck: {test: ["CMD-SHELL", "test -s /run/secrets/app.env"], interval: 5s, timeout: 3s, retries: 40}
    mem_limit: 48m
    restart: unless-stopped

  courses:
    depends_on:
      vault-agent-courses: {condition: service_healthy}
    environment:
      SPRING_CONFIG_IMPORT: file:/run/secrets/app.env[.properties]
    volumes:
      - courses-secrets:/run/secrets:ro

volumes:
  courses-secrets: {driver_opts: {type: tmpfs, device: tmpfs, o: "uid=100,gid=1000"}}
```

A service whose `application.properties` already imports a config tree (users-service:
`optional:configtree:/run/secrets/config/`) keeps it in the list:
`optional:configtree:/run/secrets/config/,file:/run/secrets/app.env[.properties]`.

**Switch one service at a time, in two phases:**

1. **Phase A** — add the Agent and the import, keep every secret variable in `environment:`. A
   process environment variable wins over an imported file, so the service still runs on the `.env`
   values, and only what is *not* in `environment:` (new keys, for example the Garage credential)
   comes from Vault. Check with `scripts/vault-export-check.sh` and smoke the service.
2. **Phase B** — remove the secret entries from `environment:`; they now come only from `app.env`.
   Recreate, smoke again. The `.env` keeps the values, so rollback is restoring the phase-A compose
   file and recreating.

`SPRING_*` keys: Spring maps `SPRING_DATASOURCE_PASSWORD` to `spring.datasource.password` only for a
process environment variable. The Agent template therefore also writes every `SPRING_*` key under its
property name (`spring.datasource.password=...`); without that, phase B fails with the database
refusing the password.

## Check what a service reads

```bash
scripts/vault-export-check.sh users-service \
  --compose ~/stack-onbranch/compose.yml users ~/stack-onbranch/.env \
  --agent tpi-onbranch-vault-agent-users-1
scripts/vault-export-check.sh practical-challenge-service \
  --env <(ssh pc2 cat tpi/env/practical-challenge-service.env) \
  --file github-app.pem <(ssh pc2 cat tpi/env/secrets/practical-github-app.pem)
```

Source → Vault and Vault → rendered `app.env`, key by key (`ok`, `MISSING`, `DIFFERS`), files by
sha256. Exit 1 on any mismatch. `S3_*` legitimately differ from an old `.env` once Garage issued
real keys.

## Garage: buckets, keys and data

```bash
scripts/garage-seed.sh provision                    # registry/storage.yml + keys into Vault + CORS
scripts/garage-seed.sh upload course-materials local/vault-garage/seed/course-materials
scripts/garage-seed.sh upload users-assets ./my-dir some/prefix
scripts/garage-seed.sh ls course-materials
```

`provision` runs `scripts/garage-provision.sh` against the local container (`GARAGE_CONTAINER`),
then stores each owner's credential as `S3_ACCESS_KEY`/`S3_SECRET_KEY` in `secret/tpi/<owner>/env`
(where the Agent picks it up) and `tpi-admin` in `secret/tpi/platform/garage-admin`, and sets CORS
for the local front (`CORS_ORIGINS`, default `http://localhost:4200,http://127.0.0.1:4200`) plus the
`pending/` expiry rule on `users-avatars`. `upload` uses the bucket owner's credential from Vault and
skips objects already there with the same content (MD5/ETag). The S3 calls run in a throwaway
`python:3.12-alpine` container (256 MiB) with boto3 cached in the `tpi-local-s3tools` volume.

Locally the browser reaches Garage directly at `http://127.0.0.1:3900`, so services sign for that
host: `S3_ENDPOINT=http://garage:3900` (server-side calls) and `S3_PUBLIC_ENDPOINT=http://127.0.0.1:3900`.

## Do not

- `docker compose -p tpi-local-secrets down -v`: `vault-data` is every secret, `garage-*` every object.
- Delete `secrets/vault/init/unseal.key`: Vault stays sealed forever.
- Copy the root token anywhere, or print any `kv get` without `-field` into a log.
- Point a PC2 service at this Vault before it listens on the tailnet address (`VAULT_BIND_ADDR`,
  a certificate with that IP in `VAULT_TLS_EXTRA_SANS`) — see the report's next steps.
