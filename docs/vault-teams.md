# Vault, team side

What your team gets, where your values live and how your micro reads them. The server side is in
`docs/vault.md`; this page is the part a team runs.

## What you get: one shared credential

`vault-onboard-team.sh <team>` creates:

- a **policy** `team-<team>`: read/write your namespace `secret/tpi/<team>/*`, and read the client
  secret Identity issues to you (`secret/tpi/shared/clients/<team>`);
- an **AppRole** (`role_id` + a response-wrapped `secret_id`): the team's single credential, shared
  by every member, used in the team's name. Identity hands it over once and never reads it;
- `agent.hcl`: the Vault Agent config your `up.sh mesh --vault` mounts.

There are no per-person accounts by default. If you want Vault UI logins, Identity can add them at
any time (`vault-onboard-team.sh <team> <member> ...`).

## Where your values live

Everything goes into **one secret**: `secret/tpi/<team>/env`, one key per line. The Agent renders it
as `/run/secrets/app.env`, and the micro imports it as a properties file — the template already sets
`SPRING_CONFIG_IMPORT=optional:file:/run/secrets/app.env[.properties]`, so nothing in the micro's own
`application.yml` changes.

- Secrets and plain configuration go together: `JAVA_TOOL_OPTIONS`, a topic name, an `API_KEY`.
- Keys are read through `${KEY}` placeholders in the micro's config. A properties file is not the
  process environment: `SPRING_PROFILES_ACTIVE` in the file does **not** bind to
  `spring.profiles.active` — store the canonical dotted name if you want to set a Spring property.
- A literal backslash in a value must be doubled (`\\`). A `$` is safe as-is.

To change a value, log in with your AppRole and **patch** the secret:

```bash
vault kv patch -mount=secret tpi/<team>/env KEY=value
```

`put` replaces the whole secret — use `patch`. (The same command works from the UI if Identity
created you an account.)

## What Identity seeds for you

- `TEAM=<team>`: the first entry, written at handover. The Agent **errors on a secret that does not
  exist** (Vault's docs: *"the templating engine will always error if a secret is missing"*), so the
  secret has to exist before the first `--vault` start; do not delete it.
- `APP_CLIENT_SECRET`: when your micro calls another one (your registry entry declares `needs`), the
  service client Identity registers lands in the same secret, so the micro reads it from `app.env`
  and no secret is copied by hand.
- `APP_CLIENT_SECRET_<CLIENT_ID>` (upper case, dashes to underscores, e.g. `APP_CLIENT_SECRET_SANDBOX_SERVICE`):
  the same credential under a per-client key. A team with two micros that call other services has two
  clients, and one `APP_CLIENT_SECRET` cannot hold both. `APP_CLIENT_SECRET` belongs to the team's
  first client (the one named in `secret/tpi/shared/clients/<team>`); any later client of the team
  only gets its own key, so the micro must read it, with the legacy key as fallback:
  `app.client-secret=${APP_CLIENT_SECRET_SANDBOX_SERVICE:${APP_CLIENT_SECRET:}}`. Identity's copy of every
  client is `secret/tpi/shared/clients/<team>/<clientId>`, which the operator can read; the team's AppRole cannot.

The handover script also gives the client secret to the consumer's `.env` for deployments that do not load
Vault Agent. A later reseed rotates Vault but cannot update that local file. `./verify.sh mesh` compares
`APP_CLIENT_SECRET` with `secret/tpi/shared/clients/<team>` through the team's AppRole and reports only
whether the SHA-256 hashes match; it never prints the secret or hash. Refresh a stale `.env` from the
latest private handover before deployment.

## Running with Vault

```bash
.tpi/platform/up.sh mesh --vault
.tpi/platform/verify.sh mesh
```

Needs `.vault/{agent.hcl,role_id,secret_id,ca.pem}`.

In this mode `team/docker-compose.vault.yml` **resets** the `APP_CLIENT_SECRET` and `DB_PASSWORD`
environment variables: an environment variable that is present but empty beats the imported file in
Spring, so with them set the empty value from `.env` would silently shadow whatever Vault rendered.
That means, in `--vault` mode, `DB_PASSWORD` must be in `secret/tpi/<team>/env` too — your database
container keeps reading it from `.env`, so store the same value in both places.

The same `DB_PASSWORD` also feeds `SPRING_DATASOURCE_PASSWORD` (what the micro reads as its
datasource password), so the value in `.env` and in Vault is all you need.

## Changing a value

1. `vault kv patch -mount=secret tpi/<team>/env KEY=value`.
2. The Agent re-renders `app.env` within about a minute (it polls: `static_secret_render_interval`).
3. **Restart the micro** (`.tpi/platform/up.sh mesh --vault`): a process reads its configuration once
   at startup.

Via the HTTP API (AppRole + `curl`, no CLI) a `PATCH` needs
`Content-Type: application/merge-patch+json`; without it Vault answers `415`.

If Vault is down, an already-running micro keeps working (the file is already rendered); one that has
to start needs Vault reachable.

## Variants and credentials

A variant of your micro reuses the team's AppRole and `secret/tpi/<team>/env`: it needs no new onboarding. The
`secret_id` has no TTL and no use limit, so one copy works on every machine. **Re-running `vault-onboard-team.sh` does
not revoke the copies already handed out**: it creates a new `secret_id` and leaves the old ones valid until the role is
deleted. Ask Identity for a separate handover per machine so a lost copy can be traced, and treat `.vault/` on a
laptop that runs work-in-progress code as exposed. `DB_PASSWORD` must be in Vault and in `.env` with the same value.

## Gotchas

- `.vault/` is gitignored by the template: never commit `role_id`, `secret_id`, `ca.pem` or
  `agent.hcl`.
- **A re-handover rewrites `agent.hcl`.** If you edited yours (for example, to uncomment a template),
  the edit is gone. The generated file already covers your `env` and the client secret, so instead of
  editing it, ask Identity to change the template in the repo.
- The Agent keeps the last rendered file when a render fails, so a broken template can look healthy
  for a while: `docker logs <SERVICE_ID>-vault-agent` is where the truth is.
- The Agent errors when the secret is missing, but a missing *key* is silent (`<no value>`) unless the
  template sets `error_on_missing_key`.
