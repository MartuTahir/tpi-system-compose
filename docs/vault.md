# Vault (phase 2)

The shared secret manager, owned by Identity. Optional: without it, `.env` on the server keeps
working exactly as before (`docker-compose.yml` + `docker-compose.mesh.yml`). Add
`docker-compose.vault.yml` to switch mysql, grafana and users-service to reading their secrets from
Vault instead.

See also: [secrets inventory](vault-secrets-inventory.md), [protection decision](dec-vault-secrets-protection.md), and [JWT signing-key rotation](vault-jwt-rotation.md).

## Namespace

| Path | Who reads it |
|---|---|
| `secret/tpi/identity/{db,jwt,bootstrap,grafana}` | Identity's own Agents, one policy per consumer |
| `secret/tpi/identity/storage-users` | users-service's Agent: its Garage credential ([storage.md](storage.md)) |
| `secret/tpi/identity/totp` | users-service's Agent: the key that encrypts TOTP secrets. Seeded once, never rotated |
| `secret/tpi/identity/privacy` | users-service's Agent: the seal key and the legajo pepper of the privacy rights flows. Seeded once, never rotated |
| `secret/tpi/shared/clients/<team>` | that team's AppRole (its primary client's secret, written by `seed-service-client-v2.sh`) |
| `secret/tpi/shared/clients/<team>/<clientId>` | Identity operators only (every client's secret, for recovery without rotating) |
| `secret/tpi/<team>/*` | that team, read and write |

Operators (`operator` policy) administer Vault but cannot read `secret/tpi/<team>/*` — including
Identity's own team namespace, if it registers one.

## Deploy the server (once)

Requires an auth key tagged `tag:vault` (from Tailscale, not reusable, not ephemeral) and Docker
Compose ≥ 2.24.

```bash
./vault/tls/gen-certs.sh tpi-vault.<tailnet>.ts.net
cp vault/server/tailscale.env.example vault/server/.env   # set TS_AUTHKEY
F="-f vault/server/docker-compose.yml -f vault/server/docker-compose.tailscale.yml"
docker compose $F up -d
BOOTSTRAP_OPERATORS="alice bob" docker compose $F exec -it -e BOOTSTRAP_OPERATORS vault-init sh /init/bootstrap.sh
./scripts/vault-seed-identity.sh
./scripts/vault-agent-creds.sh all
```

`secrets/vault/tls/ca.pem` is public — every consumer needs it to trust Vault. `ca-key.pem` never
leaves the server. Never `docker compose down -v` on either Vault project: it deletes the unseal key
(Vault becomes unrecoverable) or the Tailscale node state (the auth key gets spent again).

## Enable it on the platform

```bash
cp .env.server.example .env   # if not done already; then edit VAULT_ADDR
docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml up -d
```

### Changing an Agent template needs a recreate

`docker compose up -d` does not detect changes in the **content** of a bind-mounted file, and the
Agent reads its `.hcl` only at startup: after editing `vault/agent/*.hcl` (for example, the fields a
template reads), force the recreate or the Agent keeps rendering with the old template — and its
healthcheck (`test -s`) still passes, so the failure shows up later, in the consumer:

```bash
docker compose up -d --force-recreate vault-agent-users vault-agent-mysql vault-agent-grafana
```

Value rotations inside a KV path need nothing: the Agent polls and re-renders (the consumer still
reads the file at startup).


### Seed before redeploying the users Agent

`vault/agent/users.hcl` renders the privacy keys (`secret/tpi/identity/privacy`) and the Agent healthcheck
requires them: with the record missing, `vault-agent-users` stays unhealthy and `users-service` does not
start. So the deploy sequence is always:

```bash
./scripts/vault-seed-identity.sh                                   # 1. creates identity/privacy if absent
docker compose up -d --force-recreate vault-agent-users            # 2. new template, same record
docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml up -d users-service
```

The healthcheck log names the missing key. The keys are irreversible and never rotated; see
[privacy keys](privacy-keys.md).
Identity's three Agents (`vault-agent-users`, `vault-agent-mysql`, `vault-agent-grafana`) run inside
the platform's own Tailscale sidecar namespace and reach `https://tpi-vault:8200` by MagicDNS — that
is why this override needs the mesh override loaded first. Each renders its files to a `tmpfs`
volume owned by uid 100 / gid 1000 (the Vault image's runtime user): a plain named volume is
root-owned and the Agent cannot write into it.

**`users-service` needs the Config Tree import.** The image this repo's `.env.example` points at
(`ghcr.io/412061-ibazeta/tpi-users-service:20260922-6366971` or later) already has it — merged as
`421648-1W3-Sanchez-German-Manuel/users#26`. `2026-P4-BE/tpi-users`, the org migration target, does
not: that repo's own port is tracked separately, `tpi-users#15`, still open — needed only once phase
1 moves the platform off this personal image. Without the import, `DB_PASSWORD` is gone from
`users-service`'s environment and it has nowhere else to read the password from — it will not
start. `mysql` and `grafana` have no such dependency: their official images already read
`*_PASSWORD_FILE` / `*_FILE` env vars.

The real production server (`sv-tpi`) already runs on this: Vault moved there on 2026-09-22, all
three Agents healthy, `users-service`/`mysql`/`dev-mailbox` reading their secrets from it. That
migration used `tpi-deploy`, not this repo (phase 1 — moving the server to `tpi-system-compose` —
has not happened yet). See `~/Descargas/HANDOFF-vault-post-merge.md` for the full account: one
detail worth carrying over once phase 1 lands — the JWT signing key was **not** preserved during
that migration (a fresh pair was generated), which invalidated every open session on the platform.
Loading the old key into `secret/tpi/identity/jwt` before the first seed avoids that.

## Onboard a team

```bash
export VAULT_ADDR=https://tpi-vault:8200 VAULT_USER=<operator>
./scripts/vault-onboard-team.sh <team> [member ...]
```

Hand over, by a private channel: `VAULT_ADDR`, `role_id`, the wrapping token (10 minutes, one use),
`ca.pem`, and `secrets/vault/teams/<team>/agent.hcl`. The team's own client secret — if it calls
other micros — comes from `./scripts/seed-service-client-v2.sh --team <team> <serviceId> <scopes>`,
run as the last onboarding step (see `docs/onboarding.md`). Add `--token-type <type>` (repeatable) when
the client also needs a persisted token type, such as `assessment` for the exam app.

### Team side, one time

```bash
mkdir .vault && cd .vault            # add .vault/ to .gitignore now
printf %s '<role_id>' > role_id
VAULT_ADDR=<addr> VAULT_CACERT=./ca.pem vault unwrap -field=secret_id <wrapping token> > secret_id
```

Unwrap within 10 minutes — after that, or if someone unwraps it first, ask for a new one (that is
also how a `secret_id` is rotated).

### Storing values

Everything lives under `secret/tpi/<team>/`, read and write. Launch parameters and environment
variables go in one secret, `secret/tpi/<team>/env` — one key per variable, secrets and plain
configuration alike:

```bash
vault kv put   -mount=secret tpi/<team>/env SPRING_PROFILES_ACTIVE=prod API_KEY=...
vault kv patch -mount=secret tpi/<team>/env API_KEY=new-value     # change ONE key, not the whole secret
```

UI: `<VAULT_ADDR>/ui`, method **Username**, as `<team>-<member>`.

### Using them: no shell wrapper, no SDK

The Agent renders `secret/tpi/<team>/env` as `/run/secrets/app.env`, plain `KEY=value` lines. The
micro imports it directly as a Spring config source — `team/docker-compose.vault.yml` sets this env
var, no change needed in the micro's own `application.yml`:

```
SPRING_CONFIG_IMPORT=optional:file:/run/secrets/app.env[.properties]
```

Two things follow from a properties file, not a shell environment:
- Keys are read through `${KEY}` placeholders in `application.yml`, the same way `${DB_URL}` already
  is. A properties file is not the process environment: a key here does not also become an OS env
  var, and `SPRING_PROFILES_ACTIVE` in the file does not bind to `spring.profiles.active` on its own
  — store the canonical dotted name there if you want to set a Spring property directly.
- A backslash in a value must be doubled (`\\`), or the properties parser treats it as an escape.
  A `$` is safe as-is; only `${` is special, and only once Spring resolves the placeholder.

Run it with `team/up.sh mesh --vault` (needs `.vault/{role_id,secret_id,ca.pem}` and
`secrets/vault/teams/<team>/agent.hcl` copied into `.vault/agent.hcl`). `team/verify.sh mesh` then
checks the Agent is healthy and `app.env` reached the micro.

The Agent re-renders within about a minute of a change in Vault; a running process reads its
environment/config once at startup, so **restart the service** to pick up a new value. If Vault is
down, an already-running service keeps working (the file is already there); one that has to start
needs Vault reachable.

## Verified

2026-09-22, against a local Vault (not yet the real server): fresh init and auto-unseal, bootstrap
(exactly the 4 expected policies — no `identity-dev-mailbox`, dropped on purpose), identity secrets
seeded, AppRole credentials issued, and a real Vault Agent for each of `mysql`, `users-service`'s
full template (all four files, nested paths included) and a team (`vault-onboard-team.sh` end to
end: policy, AppRole, wrapping token, unwrap, write to `secret/tpi/<team>/env` including a value with
a literal `$`, Agent renders `app.env` with the value intact — no shell expansion). Found and fixed
during that run: the `tmpfs` ownership issue above, and a 3-file `!reset` conflict on
`GF_SECURITY_ADMIN_PASSWORD` (`docker-compose.mesh.yml` also sets it) — `!override` on the whole
`environment:` map instead of `!reset` on the single key.

Not run **from this repo**: `users-service` against this exact `docker-compose.vault.yml`, and the
whole thing through the mesh override with a real `tag:vault` auth key. Both are no longer blocked
— the Config Tree image exists and is already proven on the real server, just through `tpi-deploy`
instead of this repo (see above).

**Also run, 2026-09-22, closing the one piece the run above did not cover**: a team's own Vault
Agent (`vault-onboard-team.sh` end to end — policy, AppRole, wrapping token, unwrap) authenticating
and rendering `app.env` while sharing a sidecar's network namespace
(`network_mode: service:<sidecar>`, the same shape `team/docker-compose.vault.yml` uses for
`network_mode: service:mesh`), against the same local Vault as above. Real AppRole login
(`agent.auth.handler: authentication successful`), real render, value with a literal `$` intact,
readable from the sidecar's own mountpoint. The only thing this did not need was a real Tailscale
node: MagicDNS itself was already proven separately (`docs/mesh.md`, "Vault reachable from the
mesh"), so between the two, both halves of a team's Agent running under mesh mode are now verified
for real — just not simultaneously in one single run yet.

**2026-09-23 — the Vault server relaunched from this repo on the real server.** The old project
(`~/tpi-compose`) was stopped and `vault/server/` from this repo came up with the same project name
and volumes (`tpi-vault_vault-data`, `_vault-init-data`, `_tailscale-state`): Vault stayed
`initialized: true, sealed: false` (same unseal key) on the same node (`tpi-vault`,
`100.85.12.52`), and the three Identity Agents came up healthy on the first try once the platform's
sidecar got MagicDNS (`docs/mesh.md`, same date). `users-service` (org image `1.0.0`) starts with no
`DB_PASSWORD`/`ADMIN_BOOTSTRAP_PASSWORD` in its environment and reads `/run/secrets/config/*`
through the Config Tree; `mysql` reads its root password from `/run/secrets/db-password` and
`grafana` from `GF_SECURITY_ADMIN_PASSWORD__FILE`. JWKS serves the Vault `kid=dev` key.
