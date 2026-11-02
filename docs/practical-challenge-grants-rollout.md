# Practical challenge client grants rollout

Scope-only grant change for `practical-challenge-service` and `sandbox-service`. It adds the four
assessment session scopes to Practical, and `practical-challenge.ping.read` and
`practical-challenge.workspace.read-token` to Sandbox. No client
credential, token type or unrelated scope is rotated or replaced. For the authoring scopes
(`course.cohorts.read`, `llm.generator.manage`, `users.authz.on-behalf-of`), follow
[Authoring M2M rollout](authoring-m2m-rollout.md); the in-place rule is the same.

## Registry release

Ship the reviewed registry release first. In `registry/services.yml`,
`practical-challenge-service` offers and needs `assessment.ingest`, `assessment.git`,
`assessment.ai` and `assessment.submit`, offers `practical-challenge.workspace.read-token`, and `sandbox-service` needs
`practical-challenge.ping.read` and `practical-challenge.workspace.read-token`. Rendering produces these rows in
`registry/generated/clients.txt`:

```
sandbox-service g08 users.authz.read,practical-challenge.ping.read,practical-challenge.workspace.read-token
practical-challenge-service g05 challenges.catalog.read,users.profile.read,sandbox.executions.use,llm.tutor.interact,llm.inference.invoke,course.cohorts.read,llm.generator.manage,practical-challenge.ai-evaluation.write,course.teaching-membership.read,users.assessment.issue,users.git-author.read,users.legajo.read,users.authz.read,users.authz.on-behalf-of,backoffice.git.organization-repository.read,assessment.ingest,assessment.git,assessment.ai,assessment.submit
```

The generated file does not provision or change a client. Deploy the generated
`USERS_SCOPE_CATALOG` and recreate `users-service` so the new scopes are issuable; the registry
release alone is not evidence of loaded runtime configuration. Keep every existing grant.

## New provisioning

Only run the seed when the client does not exist. `seed-service-client-v2.sh` deletes and recreates
an existing client, rotates its secret and replaces its scopes and token types. It is not a
migration.

For a new `practical-challenge-service` client, run from the platform host after the `g05` Vault
namespace and `.env` exist:

```bash
./scripts/seed-service-client-v2.sh --team g05 practical-challenge-service --token-type assessment \
  challenges.catalog.read users.profile.read sandbox.executions.use llm.tutor.interact \
  llm.inference.invoke course.cohorts.read llm.generator.manage \
  practical-challenge.ai-evaluation.write course.teaching-membership.read users.assessment.issue \
  users.git-author.read users.legajo.read users.authz.read users.authz.on-behalf-of \
  backoffice.git.organization-repository.read assessment.ingest assessment.git assessment.ai \
  assessment.submit
```

The scope list is the generated `clients.txt` row, not a hand-maintained subset. `--token-type
assessment` is mandatory: the seed writes `service_client_token_types` in the same transaction, and
any later re-seed must pass it again. It requires the Users migration that created that table (V93
and up). The script writes the new secret to Vault and the BCrypt hash to Users; never put the
secret in this repository.

A new `sandbox-service` client is seeded with its generated row:

```bash
./scripts/seed-service-client-v2.sh --team g08 sandbox-service \
  users.authz.read practical-challenge.ping.read practical-challenge.workspace.read-token
```

Sandbox does not need the assessment token type.

## Existing practical-challenge-service client

The Identity database is Users' MySQL 8.4 database, not Practical's `postgres`.
`V3_1__service_client_scopes.sql` declares `PRIMARY KEY (service_client_id, scope)`, so the insert
below is idempotent on MySQL. Do not translate it to PostgreSQL `ON CONFLICT`.

Record the baseline before changing anything:

```sql
SELECT c.id, c.client_id, c.deleted_at, s.scope
FROM service_clients c
LEFT JOIN service_client_scopes s ON s.service_client_id = c.id
WHERE c.client_id = 'practical-challenge-service'
ORDER BY s.scope;

SELECT t.token_type
FROM service_clients c
JOIN service_client_token_types t ON t.service_client_id = c.id
WHERE c.client_id = 'practical-challenge-service'
ORDER BY t.token_type;
```

Add only the missing assessment scopes:

```sql
INSERT IGNORE INTO service_client_scopes (service_client_id, scope)
SELECT c.id, new_scope.scope
FROM service_clients c
JOIN (
    SELECT 'assessment.ingest' AS scope
    UNION ALL SELECT 'assessment.git'
    UNION ALL SELECT 'assessment.ai'
    UNION ALL SELECT 'assessment.submit'
) AS new_scope
WHERE c.client_id = 'practical-challenge-service'
  AND c.deleted_at IS NULL;
```

Re-run the baseline queries. Expect the four `assessment.*` rows, with only the missing ones added
when the baseline already contains some, and the same client `id`, `client_id`, other scopes and
token types. The statement preserves `secret_hash`; it does not read or write Vault. Do not re-seed
the live client for this change.

## Existing sandbox-service client

Add the ping and workspace read-token scopes in place on the same database:

```sql
INSERT IGNORE INTO service_client_scopes (service_client_id, scope)
SELECT c.id, new_scope.scope
FROM service_clients c
JOIN (
    SELECT 'practical-challenge.ping.read' AS scope
    UNION ALL SELECT 'practical-challenge.workspace.read-token'
) AS new_scope
WHERE c.client_id = 'sandbox-service'
  AND c.deleted_at IS NULL;
```

Re-run the client scope query for `sandbox-service`; it must list
`practical-challenge.ping.read` and `practical-challenge.workspace.read-token` alongside its existing scopes and keep its credential and token
types unchanged.

## Verification

Request service tokens with the new scopes and their generated audience through the real Gateway.
Exercise the Practical assessment session exchange that needs `assessment.ingest`, `assessment.git`,
`assessment.ai` or `assessment.submit`, and the Sandbox route guarded by
`practical-challenge.ping.read`, and a Sandbox token request for `practical-challenge.workspace.read-token` against audience
`practical-challenge-service`. Expect success, and confirm missing or wrong scopes are rejected at
the responsible boundary. Token issuance alone does not prove the downstream call succeeds. Record
request IDs and statuses only; never publish tokens, secrets or session evidence.

## Rollback

Restore the pre-window snapshot, or delete only the scopes added here and only if the baseline
shows they were absent:

```sql
DELETE s
FROM service_client_scopes s
JOIN service_clients c ON c.id = s.service_client_id
WHERE c.client_id = 'practical-challenge-service'
  AND s.scope IN ('assessment.ingest', 'assessment.git', 'assessment.ai', 'assessment.submit');

DELETE s
FROM service_client_scopes s
JOIN service_clients c ON c.id = s.service_client_id
WHERE c.client_id = 'sandbox-service'
  AND s.scope IN ('practical-challenge.ping.read', 'practical-challenge.workspace.read-token');
```

Removing a scope row does not rotate the secret. If the scopes must stop being issuable, roll back
the generated catalogue and the Users image as well.

## Not done here

This runbook was documented, not executed: no live database, Vault, deployment or token operation
was performed.
