# Organization Git integration rollout

Breaking catalogue change for the Backoffice GitHub integration. It renames the
M2M scope and moves the person permission from the platform to the
organization. Nothing in this runbook was executed while preparing the change:
every step is owner-run during an authorized rollout window.

## Contract

| Kind | Before | After |
|---|---|---|
| M2M scope | `backoffice.git.global-repository.read` | `backoffice.git.organization-repository.read` |
| M2M audience | `backoffice-service` | `backoffice-service` (unchanged) |
| Person permission | `backoffice.git.write`, scope `platform`, `PLATFORM_SUPER_ADMIN` | `backoffice.git.write`, scope `organization`, `ADMIN` and `ORG_ADMIN` |
| Packs holding it | `PLATFORM_SUPER_ADMIN` | `ADMIN` and `ORG_ADMIN` |

The permission code does not change. `ORG_ADMIN` gets parity through
`BasePacks.linked` and the explicit pairs in Users migration
`V210__organization_git_permissions.sql`.

## Files changed in this repository

- `registry/services.yml`: `practical-challenge-service.needs` and
  `backoffice-service.offers` use the new scope; `backoffice.git.write` becomes
  `scope: organization` with `default_packs: [ADMIN]` and organization labels.
- `registry/generated/*` and `.env.example`: produced only by
  `scripts/render-registry.sh`; never hand-edited.
- `tests/test_registry_git_integration.py`: focused guard for the four points
  above.

Render and check locally:

```bash
scripts/render-registry.sh
scripts/render-registry.sh --check
```

## Preflight inventory (before the window)

Record the output of these queries and keep it with the window record. It is the
rollback baseline; do not rebuild it from live rows during an incident.

All clients, including soft-deleted rows, that hold either Git scope:

```sql
SELECT c.id, c.client_id, c.deleted_at, s.scope
FROM service_clients c
JOIN service_client_scopes s ON s.service_client_id = c.id
WHERE s.scope IN ('backoffice.git.global-repository.read',
                  'backoffice.git.organization-repository.read')
ORDER BY c.client_id, s.scope;
```

Active accounts that can manage Git today (platform pack or a direct grant),
including direct DENYs:

```sql
SELECT DISTINCT u.id, u.email, u.organization_id, p.pack_key, g.effect AS direct_effect
FROM users u
LEFT JOIN user_pack_assignments a ON a.user_id = u.id
LEFT JOIN permission_packs p ON p.id = a.pack_id AND p.deleted_at IS NULL
LEFT JOIN user_permission_grants g ON g.user_id = u.id
  AND g.permission_code = 'backoffice.git.write'
WHERE u.deleted_at IS NULL AND u.account_status = 'ACTIVE'
  AND (p.pack_key = 'PLATFORM_SUPER_ADMIN' OR g.permission_code IS NOT NULL)
ORDER BY u.organization_id IS NULL DESC, u.email;
```

Organizations with at least one active `ADMIN`/`ORG_ADMIN` account:

```sql
SELECT o.id, o.slug, COUNT(DISTINCT u.id) AS active_admin_accounts
FROM organizations o
JOIN users u ON u.organization_id = o.id
  AND u.deleted_at IS NULL AND u.account_status = 'ACTIVE'
JOIN user_pack_assignments a ON a.user_id = u.id
JOIN permission_packs p ON p.id = a.pack_id AND p.deleted_at IS NULL
WHERE o.status = 'ACTIVE' AND p.pack_key IN ('ADMIN', 'ORG_ADMIN')
GROUP BY o.id, o.slug
ORDER BY o.slug;
```

Stop before the window if any platform account in the second query lacks a
separate active organization account with `ADMIN`/`ORG_ADMIN` and no DENY on
`backoffice.git.write`, or if an organization that needs Git has no such
account. Create or fix those accounts first; do not add a platform bypass.

## Maintenance window and deploy order

This change has no feature flag. The old and new backends are not a stable
mixed state, so take one maintenance window, stop new Git traffic at the
gateway, and drain the Git requests/jobs already running in Backoffice and
Prácticos. Record the deployed image digests and a database snapshot before
changing anything.

Every client that still requests the old scope must be stopped or deployed with
the new scope before step 2. The grant recipe changes rows, not client
configuration.

1. Stop the Git consumers: Backoffice and Prácticos, plus the front route that
   opens Git management. Let in-flight requests finish; if a Git installation
   or sync job is running, let it finish or cancel it by the owner-approved
   cancellation procedure before stopping the service.
2. Deploy Users with V210 and the new `USERS_SCOPE_CATALOG` in one step. V210
   adds `backoffice.git.write` to the `ADMIN` and `ORG_ADMIN` system packs,
   removes it from `PLATFORM_SUPER_ADMIN`, and bumps `account_access_versions`
   once per affected holder. No Git consumer is running to see the interval
   where the old scope is no longer issuable and the new one is not granted yet.
3. Apply the M2M grant recipe below to every existing client that still holds
   the old scope, then run the holder query. It must list no old-scope rows.
4. Deploy Backoffice with the new resolver and scope checks.
5. Deploy Prácticos with the organization-aware consumer.
6. Deploy the front.
7. Verify with an organization `ADMIN` account and with a service token before
   reopening the route.

Record the effective service-token lifetime from the deployed Users
configuration. Before reopening, wait until every service token issued before
the change has expired, then obtain fresh service tokens that carry the new
scope. Restart every consumer that caches `backoffice.git.write`; do not treat a
computed maximum of the cache TTL and stale grace as proof that no old decision
remains, because the deployed values can differ.

Do not present a new backend with an old consumer as the target state. Repeat
the grant recipe after every client that still needs the scope is known; the
old scope disappears only when all of them migrated.

## M2M grant recipe (owner-run, in place)

The catalogue change does not rewrite existing rows in
`service_client_scopes`. The Identity database is Users' MySQL 8.4 database
(`mysql:8.4` in `docker-compose.yml`, `DB_URL: jdbc:mysql://mysql:3306/users`),
not Backoffice's own `database: postgres`. `V3_1__service_client_scopes.sql`
declares `PRIMARY KEY (service_client_id, scope)`, so the insert below is
idempotent in MySQL. Do not translate it to PostgreSQL `ON CONFLICT`. The
rollback recipe uses the same MySQL statement for the same reason.

Run this recipe against each deployment's Identity database in the rollout
window:

```sql
INSERT IGNORE INTO service_client_scopes (service_client_id, scope)
SELECT service_client_id, 'backoffice.git.organization-repository.read'
FROM service_client_scopes
WHERE scope = 'backoffice.git.global-repository.read';

DELETE FROM service_client_scopes
WHERE scope = 'backoffice.git.global-repository.read';
```

It preserves the client row, `client_id`, `secret_hash`, token types and every
unrelated scope. It is safe to run twice. Do not use
`scripts/seed-service-client-v2.sh` for a scope-only change: it deletes and
recreates the client and rotates its secret.

Check every holder before and after; do not limit the check to the two known
clients. The first query must show the inventory you recorded, and the second
must return zero after the recipe:

```sql
SELECT c.id, c.client_id, c.deleted_at, s.scope
FROM service_clients c
JOIN service_client_scopes s ON s.service_client_id = c.id
WHERE s.scope IN ('backoffice.git.global-repository.read',
                  'backoffice.git.organization-repository.read')
ORDER BY c.client_id, s.scope;

SELECT COUNT(*) AS old_scope_holders
FROM service_clients c
JOIN service_client_scopes s ON s.service_client_id = c.id
WHERE s.scope = 'backoffice.git.global-repository.read';
```

## Person permissions and existing grants

- `PLATFORM_SUPER_ADMIN` loses `backoffice.git.write` by design. A platform
  operator must act through an organization `ADMIN`/`ORG_ADMIN` account. The
  preflight query lists the operators this affects; confirm each one has that
  organization account before the window, or stop. There is no platform-wide
  fallback or global active scope.
- A direct ALLOW of `backoffice.git.write` on a platform account stays in
  `user_permission_grants` but is inert: the effective calculation keeps only
  codes the catalogue declares for the account kind. The preflight query lists
  it; tell its owner before the window. Do not delete arbitrary grants as part
  of this change.
- A DENY of `backoffice.git.write` on an organization account was previously
  inert and becomes active now. It is respected: the account does not get the
  permission even though its pack holds it. The preflight query lists it; do
  not remove the denial.
- `FactoryPackSeeder` is additive and records seen pairs; changing
  `FactoryPack` alone cannot remove the code from `PLATFORM_SUPER_ADMIN`. V210
  owns that removal.

## Rollback

Before the window, take a database snapshot and record the deployed image
digests. The snapshot restores the `service_client_scopes` and
`user_permission_grants` rows, the permission-pack contents and the Flyway
state. It does not make the old scope issuable by itself: the previous Users
image and catalogue must be running too. If the rollout is aborted:

1. Stop the Git consumers and drain in-flight Git work: Backoffice, Prácticos
   and the front route, as in step 1 of the deploy order.
2. Stop Users and keep it stopped while restoring the pre-window Identity
   snapshot.
3. Start the previous Users image and catalogue only after the snapshot is
   restored. The old scope becomes issuable only then.
4. Restore the previous Backoffice, Prácticos and front images.
5. Verify the baseline, obtain fresh baseline service tokens and restart every
   cache before reopening the route.

If a snapshot cannot be restored, do not roll Users back under an applied V210:
keep V210 and deploy a forward fix, or restore the snapshot. If only the M2M
rows must be reversed, the bounded recipe below does that and nothing else; it
does not revert V210 or person grants. Fill the temporary table from the
recorded snapshot, never from the current rows, and set `had_old`/`had_new`
from the scope rows that client had before the window:

```sql
CREATE TEMPORARY TABLE rollback_git_scope_clients (
    service_client_id CHAR(36) NOT NULL,
    had_old BOOLEAN NOT NULL,
    had_new BOOLEAN NOT NULL,
    PRIMARY KEY (service_client_id)
);

-- One row per client from the pre-window holder query.
INSERT INTO rollback_git_scope_clients (service_client_id, had_old, had_new) VALUES
    ('<client-uuid-from-snapshot>', TRUE,  FALSE),
    ('<client-uuid-from-snapshot>', FALSE, TRUE);

INSERT IGNORE INTO service_client_scopes (service_client_id, scope)
SELECT service_client_id, 'backoffice.git.global-repository.read'
FROM rollback_git_scope_clients
WHERE had_old = TRUE;

DELETE s
FROM service_client_scopes s
JOIN rollback_git_scope_clients r ON r.service_client_id = s.service_client_id
WHERE s.scope = 'backoffice.git.organization-repository.read'
  AND r.had_new = FALSE;
```

This keeps a client that already had the new scope, and restores the old scope
only where it existed before. Never run the unbounded recipe: under incident
pressure it adds the old scope to every current new-scope holder and deletes
the new scope from clients that legitimately had it.

Do not hand-delete V210: Flyway history and the old pack contents are restored
from the snapshot, or the forward fix is deployed. Never rewrite an applied
migration.

## Not done here

No live database change or rollout SQL, deployment, Vault change or secret
operation was performed while preparing this runbook. The focused render and
registry checks were run locally; the rollout steps remain owner-run.
