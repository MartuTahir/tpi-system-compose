# Backoffice GitHub installation M2M rollout

This is a platform rollout prerequisite for Backoffice issue #199. It does not
link a GitHub installation. An ADMIN completes that flow in the frontend by
opening `authorization_url`.

## Source evidence

- Before this change, `registry/services.yml` offered
  `practical-challenge.github.installation.verify` under
  `practical-challenge-service`, but Backoffice's four `needs` omitted it.
  `registry/generated/platform.env` already mapped that scope to audience
  `practical-challenge-service`; `registry/generated/clients.txt` omitted the
  grant for `backoffice-service`. The offer originated in
  [platform PR #250](https://github.com/2026-P4-BE/tpi-system-compose/pull/250).
- In [tpi-users at 5dbfd4f](https://github.com/2026-P4-BE/tpi-users/tree/5dbfd4f8a181092f1a004769ef6d7611fcb894bf),
  `ServiceClientService.issueServiceToken` authenticates the client, checks
  `allowedScopes` and `ScopeCatalog.isIssuable`, then requires the declared
  audience to equal `ScopeCatalog.audienceFor(scope)`. There is no separate
  per-client audience grant. `application.properties` binds the catalog from
  `USERS_SCOPE_CATALOG`; its built-in fallback does not include this GitHub scope.
- tpi-users migrations `V3__service_clients.sql` and
  `V3_1__service_client_scopes.sql` create the credential and scope tables;
  they do not seed Backoffice. The operational seed is this repository's
  `scripts/seed-service-client-v2.sh`, which inserts the scopes explicitly
  supplied as arguments. Rendering `clients.txt` does not execute that script
  or change an existing database grant.
- In Backoffice commit `2108efc5`, `application.properties` resolves the client
  ID as `${SERVICE_CLIENT_ID:${APP_CLIENT_ID:backoffice-service}}` and its secret
  as `${SERVICE_CLIENT_SECRET:${APP_CLIENT_SECRET:}}`. The credential is the
  Identity M2M secret for `backoffice-service`, not a GitHub App secret, private
  key, installation token or Vault AppRole secret ID.

Source inspection confirms the missing declared grant, not the current rows in
the deployed Identity database. Check those rows before choosing a path below.

## Platform change and Identity grant

Ship this repository's `fix/backoffice-github-installation-grant` change by PR to
`develop`, then through the platform's normal release. It adds the GitHub scope
to Backoffice's `needs` and regenerates `clients.txt`. No new offer, audience,
Backoffice code patch or tpi-users source PR is required.

Identity must check the deployed `USERS_SCOPE_CATALOG` contains exactly
`practical-challenge.github.installation.verify:practical-challenge-service`.
If missing, deploy the generated platform configuration and recreate
users-service to load it. The registry alone is not evidence of loaded runtime
configuration.

Inspect the existing client and its grants in Identity's MySQL:

```sql
SELECT c.id, c.client_id, s.scope
FROM service_clients c
LEFT JOIN service_client_scopes s ON s.service_client_id = c.id
WHERE c.client_id = 'backoffice-service' AND c.deleted_at IS NULL;
```

For an existing active client, Identity adds only the missing grant:

```sql
INSERT INTO service_client_scopes (service_client_id, scope)
SELECT c.id, 'practical-challenge.github.installation.verify'
FROM service_clients c
WHERE c.client_id = 'backoffice-service'
  AND c.deleted_at IS NULL
  AND NOT EXISTS (
    SELECT 1 FROM service_client_scopes s
    WHERE s.service_client_id = c.id
      AND s.scope = 'practical-challenge.github.installation.verify'
  );
```

Re-run the SELECT to confirm the grant. This preserves the client ID, credential,
existing scopes and token types. Do not re-seed an existing client merely to add
a scope: `seed-service-client-v2.sh` deletes/recreates it and rotates its secret;
token types must also be supplied again when re-seeding.

Only if the client does not exist, after the `grupo-06` AppRole and env secret
have been provisioned, Identity runs the initial seed from the platform host:

```bash
./scripts/seed-service-client-v2.sh --team grupo-06 backoffice-service \
  llm.golden-set.manage,llm.institutional-calibration.manage,course.teaching-membership.read,accounting.account.read,practical-challenge.github.installation.verify
```

## Credential delivery

The seed stores the BCrypt hash in Identity's `service_clients.secret_hash` and
the same clear credential in both:

- `secret/tpi/shared/clients/grupo-06`: `client_id=backoffice-service` and
  `client_secret` (readable by the team's AppRole).
- `secret/tpi/grupo-06/env`: `APP_CLIENT_SECRET` (patched with the team's
  AppRole; existing keys are preserved).

For an existing client, use its current issued credential. A scope-only grant
does not require rotation. If the existing credential cannot be recovered,
Identity must perform a coordinated rotation and update its consumer.

The intended Vault path is `secret/tpi/grupo-06/env`. Once
`.tpi/platform/.vault/{agent.hcl,role_id,secret_id,ca.pem}` exists and the env
secret includes the matching `DB_PASSWORD`, start from the micro repository:

```bash
.tpi/platform/up.sh mesh --vault
```

The Agent renders `/run/secrets/app.env`, imported through
`SPRING_CONFIG_IMPORT=optional:file:/run/secrets/app.env[.properties]`.
The platform Vault override resets the process environment's
`APP_CLIENT_SECRET` so an empty value cannot shadow the imported property.
Remove any stale or empty `SERVICE_CLIENT_SECRET` override too: Backoffice
explicitly gives that name precedence over `APP_CLIENT_SECRET`.

Without `--vault`, there is no Agent/import path supplying this credential.
If operating temporarily without Vault, the team's ignored
`.tpi/platform/.env` must contain the actual non-empty `APP_CLIENT_SECRET`
issued for the same Identity client; recreate the app to load it. An empty
value cannot authenticate, and preparing an AppRole alone changes nothing in
the running container. Never commit or print the credential.

## Verification before ADMIN installation

1. Confirm the active client has the new scope, the runtime catalog has its
   audience mapping, and the app resolves a non-empty M2M credential without
   exposing it in logs or terminal output.
2. Through the actual Gateway, request
   `POST /api/users/public/auth/token` with JSON fields
   `grant_type=client_credentials`, `client_id=backoffice-service`, its current
   secret, `scope=practical-challenge.github.installation.verify`, and
   `audience=practical-challenge-service`. Expect HTTP 200 and a service JWT
   for that subject, audience and scope. Keep tokens out of reports.
3. Confirm the deployed verifier route is
   `GET /api/practical-challenge/internal/github/app-installations/{id}`.
   A request with an operator-approved installation ID must pass authentication
   and authorization; distinguish provider/not-found failures from grant
   rejection. Token issuance alone does not prove the downstream call succeeds.
4. The ADMIN performs the real linking from the frontend. Do not initiate an
   installation, invoke its completion flow or insert ACTIVE rows by SQL as
   part of platform grant verification.

The reported 201 with `aulaquest-bot`'s authorization URL establishes the slug
step; it does not establish successful M2M verification during linking.
The reported empty integration/flow tables do not establish Identity's grant
state either. This change has not executed the Identity SQL/seed, read live
secrets, changed the deployment or tested token issuance against production.
