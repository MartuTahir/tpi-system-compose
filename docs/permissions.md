# Permission catalogue

The registry declares two separate catalogues and a client policy. Keep them apart:

| Registry data | Key in `registry/services.yml` | Answers | Generated into |
|---|---|---|---|
| Service scopes | `offers` / `needs` | Which **service** may call which service | `USERS_SCOPE_CATALOG` in `platform.env` |
| Organization assertion | `organization_assert` | Which existing audience and scope pairs a client may request with an organization | Optional fourth field in `clients.txt` |
| Person permissions | `permissions` | Which **person** may do what | `registry/generated/permissions.json` |

A scope is requested by a service client. A permission is held by a person through packs, extras and denials, and is
checked by each service with the authz starter. No service can request a permission as a scope or the other way round.
Codes must be distinct across catalogues, too. If both catalogues describe the same concept, name them separately;
for example, `llm.calibrations.read` is a person permission and `llm.calibration.read` is a service scope, while
`course.enrollments.read` is a person permission and `course.enrollment.read` remains a service scope.

Three person codes intentionally keep a different name from their service scopes: `backoffice.parameter.read` is the
person permission while `backoffice.parameters.read` remains the service scope; `llm.calibrations.read` is the person
permission while `llm.calibration.read` remains the service scope; and `course.enrollments.read` is the person
permission while `course.enrollment.read` remains the service scope.

## Declaring permissions

Under the service that owns them, in the same pull request flow as the scopes (one PR per team, rebased before merge):

```yaml
services:
  course-service:
    segment: course
    permissions:
      - code: course.cohort.write
        label: "Curso: crear y editar"
        description: "Crear, editar, activar y archivar cursos"
        scope: organization
```

| Field | Rule |
|---|---|
| `code` | `service.entity.action`: three lowercase parts, no wildcard. The first part is the service's `segment`. Actions are `read` and `write`; a third action only where two roles differ today |
| `reason` | Mandatory for a third action (anything but `read` or `write`): why two roles differ today. Optional otherwise, never empty. The pull request review still decides whether it is justified |
| `label`, `description` | Spanish, shown where an organization builds its packs |
| `label_en`, `description_en` | Optional English texts; never blank when present. Rendered to `permissions.i18n.json`, not to `permissions.json` |
| `scope` | `organization` (valid on resources of the account's own organization) or `platform` (assignable only to accounts without organization) |
| `default_packs` | Optional list of the Users system packs a **new** code is seeded into: `STUDENT`, `PROFESSOR`, `GESTOR`, `ADMIN` for `organization` codes (`ADMIN` also covers `ORG_ADMIN`), `PLATFORM_SUPER_ADMIN` for `platform` codes. Rendered sorted into `permissions.json` |

## What the renderer rejects

- Unknown keys, a code that is not three parts, a wildcard, uppercase.
- A code whose first part is not the declaring service's segment.
- The `platform` space for anyone but `users-service`; no service may register the segment `platform`.
- A duplicated code, a missing label or description, a `scope` outside the two above.
- A third action without a non-empty `reason`.
- A `default_packs` that is empty, not a list, repeats a pack, or names a pack that cannot hold the code's scope.
- A code with the **same text as any scope in any `offers`**, so logs and docs never mix the two catalogues.

## Output

`registry/generated/permissions.json` holds `revision` (SHA-256 of the sorted content) and the sorted `permissions`
with their `service`. It is deterministic, so `scripts/render-registry.sh --check` keeps it in sync like the other
generated files. The current generated catalogue contains 170 person permissions.

`registry/generated/permissions.i18n.json` holds the `revision` of the catalogue it translates and, per code, the
`label_en` and `description_en` that exist. It is apart on purpose: Users rejects any key outside its fixed set in
`permissions.json` and recomputes the revision from those keys, so the English texts must not enter that file until Users
accepts them.

## How Users receives it

`docker-compose.yml` bind-mounts the generated file read-only into `users-service` at `/etc/tpi/permissions.json` and sets
`USERS_PERMISSIONS_CATALOG_PATH` to that path. The mount is on the base file, so the mesh, Vault, notifications and
storage layers all keep it. A new permission reaches Users with a redeploy (`docker compose up -d users-service`):
Users reads the file at startup. `scripts/verify-onboarding.sh` fails if the running container does not see the current
file, or if Users or the onboarded permission consumer does not run with `AUTHZ_MODE=on`.

Users reads the file once at startup and verifies its revision; a missing or invalid file stops the application, so Users
never becomes ready with a catalogue it cannot trust (`docs/runbooks/permission-catalogue.md` in `tpi-users`). Compose only
delivers the artifact.

## Default packs

At startup Users adds each `(pack, code)` pair of `default_packs` to the system pack **once**: it records the pair in
`permission_catalog_seen_codes` and never adds it again, so a code a platform administrator removed from a base pack
stays removed. Adding a section therefore needs no Users migration: declare the codes with their `default_packs`,
render, and redeploy Compose and Users. Users must run a version that accepts `default_packs` before it reads a
catalogue that carries them; an older Users rejects the key and does not start.

## Order of a rollout

1. Catalogue: declare `permissions` in `registry/services.yml` and render (`scripts/render-registry.sh`).
2. Users: redeploy `users-service`; it reads `permissions.json` at startup and does not become ready if the file is invalid.
3. Credentials: the service that enforces permissions lists `users.authz.read` in `needs`; seed its client.
4. Starter: include a compatible authz starter in the service image; Compose supplies `AUTHZ_MODE=on`.
5. Consumers and frontend last.

The authz starter's organization guard is separate from `AUTHZ_MODE`. Setting the mode to `on` does not enable services
that have not been migrated for another organization.

## The scope that reads permissions

Users offers `users.authz.read`. A service that enforces person permissions lists it in `needs` in the same pull
request that declares its `permissions`; the client grant is then seeded from `registry/generated/clients.txt` like any
other scope. It lets a service ask Users for the effective permissions of a person
(`/api/users/internal/authz/users/{id}/permissions`, through the gateway, with a service token whose audience is Users).
Account sessions, cookies and assessment tokens are rejected there. Users itself does not list it: it reads its own data.

A service that lists `users.authz.read` in `needs` also receives `USERS_AUTHZ_BASE_URL` in its generated environment: the
gateway route of Users (`http://api-gateway:8080/api/users`). The authz starter appends `/internal/authz/users/{id}/permissions`
to it, so the service sets `authz.users-base-url=${USERS_AUTHZ_BASE_URL}`. The renderer also sets
`AUTHZ_CATALOG_PATH=/etc/tpi/permissions.json` and mounts `registry/generated/permissions.json` read-only at that path
for each running consumer. This is separate from `USERS_PERMISSIONS_CATALOG_PATH`, which configures Users itself.

The renderer writes every service client to `registry/generated/clients.txt`. Each row starts with
`<client_id> <team> <scope,scope>`, which is the input for manual client seeding. If the client has
`organization_assert`, the row has a fourth field:
`organization_assert=<compact-json-object>`. That field is policy metadata, not a service scope, and must not be
passed as an argument to `scripts/seed-service-client-v2.sh`.

The registry form is:

```yaml
organization_assert:
  audiences:
    course-service: [course.enrollment.read, course.parameters.read]
  platform_cross_org: true
```

`audiences` is a mapping from the service ID used as the token audience to the exact scopes the client may request
with an organization. Every audience must exist, and every listed scope must appear in that client's `needs` and in
that audience's `offers`. Wildcards are rejected. `platform_cross_org` is optional and may only be present as
`true`; omit it for ordinary organization context. If `organization_assert` is absent, Users must not issue an
organization claim for that client. The compact JSON value preserves this object under the field of the same name, so
the Users worker can parse it without interpreting a scope string.

Every scope in `needs` must be either covered by `organization_assert` or listed in `organization_exempt`. An exempt
scope must appear in `needs`, cannot repeat, and cannot also be asserted; the renderer fails otherwise. Exemptions cover
calls that never travel with an organization, such as the orgless `/internal/authz/**` route or the assessment-session
scopes. They are listed and justified in
[Organization rollout configuration](organization-rollout.md#organization-assertion-policy). `organization_exempt` is
not written to `clients.txt`: it documents why a need is not asserted and grants nothing at runtime.

Today, Users loads `USERS_SCOPE_CATALOG` from `registry/generated/platform.env` at runtime and reads person permissions
from `registry/generated/permissions.json`. Client IDs and scope grants are listed in `clients.txt` for the existing
manual seed procedure; the registry does not provision credentials or grants. When a consumer adds `users.authz.read`
to `needs`, use the first three fields of its generated row with
`scripts/seed-service-client-v2.sh --team <team> <service-id> <scope-list>`. The script writes the generated client
secret to Vault and the scope grant to Users; do not put the secret in this repository.

The platform `users-service` also receives `AUTHZ_CATALOG_PATH=/etc/tpi/permissions.json` and mounts the same
read-only catalogue. Its `AUTHZ_MODE` defaults to `on` and must remain `on` in the platform `.env`.
The notifications server overlay also enables `AUTHZ_MODE=on` and `MULTI_ORG_MODE=on`, points
`USERS_AUTHZ_BASE_URL` at the gateway's Users route, and mounts the catalogue read-only for `notifications-service`.

The compose files and generated micro definitions default to `AUTHZ_MODE=on`. A service image without the compatible
authz starter does not gain permission enforcement from this environment variable; deploy a matching image before
relying on those checks. Authz consumers receive `AUTHZ_CACHE_TTL=PT60S` and
`AUTHZ_CACHE_STALE_GRACE=PT5M`; when Users is unavailable, the starter may use a cached result for the grace period,
then denies. `MULTI_ORG_MODE` defaults to `on` in platform and team Compose and is supplied to Users and generated
permission consumers. Users and Gateway do not read this flag; organization-aware micro images receive it from Compose.
Deploy those images with their organization migration and boundary checks ready. Cache invalidation from `users.events`
stays off (`AUTHZ_KAFKA_ENABLED=false`); when enabled,
each replica needs its own consumer group through `INSTANCE_ID` (default `<service>-1`, override per replica with
`<SEGMENT>_INSTANCE_ID`).
