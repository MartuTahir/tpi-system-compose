# Organization rollout configuration

`registry/services.yml` declares the route allowlist separately from the global gateway service registry. Its
`default_organization_services` list names the services active organizations can reach when they have no UUID-specific
entry. Every service registered under `platform` or `services` must appear in that list or in
`default_organization_excluded_services`; the renderer fails otherwise, so a new micro cannot be registered and stay
invisible to every organization by accident. Today the default list names all of them and no service is excluded. The
renderer translates those service IDs into explicit public path segments in the Gateway property
`gateway.organizations.default-enabled-services`; it never emits a wildcard for this default. Keep the list bounded to
services registered in the compose registry. An organization created from `/platform` can use this default as soon as
it is active, without adding an organization UUID to Compose or recreating the Gateway.

The optional `organizations` mapping adds UUID-specific route overrides. Every entry has an explicit UUID and service
list; an empty list disables all service segments for that organization. There is no `all` value or special TUP entry.
The current default list already names the registered services, so the registry does not need a development-organization
override. Users alone seeds the TUP organization; the registry and generated files contain no TUP UUID. No
`dev_organization_id` Flyway placeholder exists: nothing in this repository or in Users' configuration defines
`DEV_ORGANIZATION_ID`, and this renderer neither sets nor substitutes it. The explicit default list covers all
registered services. If a future development override is needed, extend the renderer to accept an explicit UUID rather
than adding a literal one to the registry. The renderer validates explicit UUIDs and service names and writes the
properties through Spring Boot's `SPRING_APPLICATION_JSON`. Compose supplies the generated environment file to
Gateway. `MULTI_ORG_MODE=on` is supplied by platform and team Compose defaults; Gateway does not read this flag.
The map gates routes; event and job consumers must also validate `organization_id`. Users writes each organization's
live state to Redis as `organization:{uuid}:status=ACTIVE|SUSPENDED` without an expiry; Gateway denies requests when the
state is unavailable or suspended.

## Organization assertion policy

`organization_assert` is the allowlist Users applies when a service client requests a token with an organization: every
requested scope must appear under the destination audience, and a missing scope rejects the whole request. The renderer
requires every scope in `needs` to be either covered by `organization_assert` or listed in `organization_exempt`, and
fails when a scope is in neither declaration. `organization_exempt` is policy metadata for this repository: it is not
written to `clients.txt`, so it never reaches Users and cannot grant anything at runtime. Each exemption is deliberate:

- `users.authz.read` in every consumer: it only opens the orgless `/api/users/internal/authz/**` route, which Gateway
  classifies `SERVICE_ORGLESS`.
- `practical-challenge-service` with `assessment.ingest`, `assessment.git`, `assessment.ai` and `assessment.submit`:
  these are assessment-session scopes, not client-credentials scopes; Users refuses them on the service-token endpoint
  and Gateway serves `/api/practical-challenge/assessment/**` as `SERVICE_ORGLESS`.
- `practical-challenge-service` and `engine-challenge-service` with `users.authz.on-behalf-of`: it is a grant marker
  stored in the client's allowed scopes to authorize `on_behalf_of`, never a scope sent in the token request. The
  Engine needs it so the delegated publication freeze carries the editor's `on_behalf_of` claim.
- `backoffice-service` with `llm.golden-set.manage` and `llm.rubric-template.manage`: the Backoffice calls both under
  `/api/llm/admin/**`, which Gateway classifies `PLATFORM` and reaches without an organization. The other LLM scope,
  `llm.model-assignment.manage`, stays asserted because `/api/llm/model-assignments` falls under the `SERVICE_TENANT`
  catch-all; the Backoffice must send the organization before it enables that T07 route.

Everything else stays declared in `organization_assert`. In particular `theoretical-challenge-service` asserts
`users.directory.by-ids` for `POST /api/users/by-ids?organization_id=`, `engine-challenge-service` asserts
`practical-challenge.ping.read`, `practical-challenge.challenge-copy.write`,
`practical-challenge.git-authoring-eligibility.read` and `practical-challenge.publication.freeze`, and
`sandbox-service` asserts `practical-challenge.ping.read` and `practical-challenge.workspace.read-token`, because they call tenant-scoped Practical routes with a
persisted organization.

## Modes and permission consumers

`MULTI_ORG_MODE` defaults to `on` for Users, generated micros, and micros started from the team template. Users and
Gateway do not read this flag; organization-aware micros receive it from Compose. Gateway has no `MULTI_ORG_MODE`
switch: its organization status and service gates always use the generated matrix and the explicit default service
list. This is separate from `AUTHZ_MODE`, which defaults to `on` for Users, generated permission consumers, and micros
started from the team template. Permission consumers also receive `USERS_AUTHZ_BASE_URL` through the gateway,
`AUTHZ_CACHE_TTL=PT60S`, and `AUTHZ_CACHE_STALE_GRACE=PT5M`. The stale cache grace ends in denial. The renderer mounts
`registry/generated/permissions.json` read-only at `/etc/tpi/permissions.json` and sets `AUTHZ_CATALOG_PATH` to that
path for each consumer. Keep `AUTHZ_MODE=on` in every environment. The setting only enables checks in images that
include the compatible authz starter; it does not add the starter to an image. Deploy a matching image before relying
on permission enforcement.

## Organization records

Compose stores only the route matrix, not organization records or user assignments. Users' Flyway migration
`V106__organizations_and_user_scope.sql` idempotently seeds the TUP organization. Set `TUP_ADMIN_BOOTSTRAP_EMAIL` and
provide `TUP_ADMIN_BOOTSTRAP_PASSWORD` through a secret manager environment variable to create the first TUP
administrator; the example files leave both empty. The account seed runs on Users startup and does not assign
permission packs. Compose sets no default organization for Users: every service call, roster response and Courses
event must carry its organization, and Users rejects one that does not. Deploy organization-aware micro images with
their migration and organization-boundary checks ready; Compose supplies `MULTI_ORG_MODE=on` in every environment.

The `users.authz.read` scope is offered by Users. Consumers add it to `needs`; the renderer then includes the scope in
`clients.txt` and supplies the Users URL and authz cache settings. This scope is for the orgless `/internal/authz/**`
route, so it is declared in `organization_exempt` and not in `organization_assert`. The registry contains consumers,
but this declaration does not provision runtime credentials or grants. After a consumer is registered, run
`scripts/seed-service-client-v2.sh --team <team> <service-id> users.authz.read` to write its random credential to Vault
and its grant to Users. Seed each declared consumer before it uses this scope. Compose reconciles `users.events` and
`users.events.DLT`; consumers own retry and dead-letter handling. Under D-O5, consumers validate `organization_id`;
network protection remains the accepted Kafka protection for this delivery, without per-client ACLs.
