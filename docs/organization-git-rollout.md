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
| Person permission | `backoffice.git.write`, scope `platform`, `PLATFORM_SUPER_ADMIN` | `backoffice.git.write`, scope `organization`, `ADMIN` |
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

## Deploy order

The old and new backends are not a stable mixed state. Deploy the set in this
order inside one rollout window:

1. Merge this catalogue change and recreate `users-service` so it loads the new
   `USERS_SCOPE_CATALOG`. At this point the old scope is no longer issuable and
   the new one is not granted yet.
2. Deploy Users with V210. It adds `backoffice.git.write` to the `ADMIN` and
   `ORG_ADMIN` system packs, removes it from `PLATFORM_SUPER_ADMIN`, and bumps
   `account_access_versions` once per affected holder.
3. Apply the M2M grant recipe below to every existing client that still holds
   the old scope.
4. Deploy Backoffice with the new resolver and scope checks.
5. Deploy Prácticos with the organization-aware consumer.
6. Deploy the front.

Do not present a new backend with an old consumer as the target state. Repeat
the grant recipe after every client that still needs the scope is known; the
old scope disappears only when all of them migrated.

## M2M grant recipe (owner-run, in place)

The catalogue change does not rewrite existing rows in
`service_client_scopes`. Run this idempotent recipe against each deployment's
Identity database in the rollout window:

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

To check before and after:

```sql
SELECT c.id, c.client_id, s.scope
FROM service_clients c
LEFT JOIN service_client_scopes s ON s.service_client_id = c.id
WHERE c.deleted_at IS NULL AND c.client_id IN ('backoffice-service', 'practical-challenge-service');
```

## Person permissions and existing grants

- `PLATFORM_SUPER_ADMIN` loses `backoffice.git.write` by design. A platform
  operator must act through an organization `ADMIN`/`ORG_ADMIN` account.
- A direct ALLOW of `backoffice.git.write` on a platform account stays in
  `user_permission_grants` but is inert: the effective calculation keeps only
  codes the catalogue declares for the account kind. Do not delete arbitrary
  grants as part of this change.
- A DENY of `backoffice.git.write` on an organization account was previously
  inert and becomes active now. It is respected: the account does not get the
  permission even though its pack holds it. Do not remove the denial.
- `FactoryPackSeeder` is additive and records seen pairs; changing
  `FactoryPack` alone cannot remove the code from `PLATFORM_SUPER_ADMIN`. V210
  owns that removal.

## Rollback

Before the window, back up the Identity database (or the affected tables) and
record the deployed image digests. If the rollout is aborted:

1. Stop consumers that request the new scope.
2. Restore the previous Users image and catalogue, which makes the old scope
   issuable again.
3. Reverse the recipe only where the new scope must disappear:

   ```sql
   INSERT IGNORE INTO service_client_scopes (service_client_id, scope)
   SELECT service_client_id, 'backoffice.git.global-repository.read'
   FROM service_client_scopes
   WHERE scope = 'backoffice.git.organization-repository.read';

   DELETE FROM service_client_scopes
   WHERE scope = 'backoffice.git.organization-repository.read';
   ```

   This also rewrites rows for clients that legitimately held the new scope
   before the window; scope the statements to the clients listed in the backup.
4. Roll Users back to the previous image. Do not hand-delete V210: Flyway
   history and the old pack contents are restored from the backup, or the
   forward fix is deployed. Never rewrite an applied migration.

## Not done here

No render, test, database change, deployment, client recreation, secret
rotation, Setup URL change or Vault change was executed while preparing this
runbook.
