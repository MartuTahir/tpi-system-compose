# Organization rollout configuration

`registry/services.yml` declares the route allowlist separately from the global gateway service registry. Its
`default_organization_services` list names the services active organizations can reach when they have no UUID-specific
entry. The renderer translates those service IDs into explicit public path segments in the Gateway property
`gateway.organizations.default-enabled-services`; it never emits a wildcard for this default. Keep the list bounded to
services registered in the compose registry. An organization created from `/platform` can use this default as soon as
it is active, without adding an organization UUID to Compose or recreating the Gateway.

The optional `organizations` mapping adds UUID-specific route overrides. Every entry has an explicit UUID and service
list; an empty list disables all service segments for that organization. There is no `all` value or special TUP entry.
The current default list already names the registered services, so the registry does not need a development-organization
override. Users alone seeds the TUP organization; the registry and generated files contain no TUP UUID. The Flyway
`dev_organization_id` placeholder is supplied as
`spring.flyway.placeholders.dev_organization_id=${DEV_ORGANIZATION_ID}` by service development configuration; this
renderer neither sets nor substitutes that value. No route matrix currently depends on `DEV_ORGANIZATION_ID`; the
explicit default list covers all registered services. If a future development override is needed, extend the renderer
to accept this placeholder rather than adding a literal UUID. The renderer validates explicit UUIDs and service names
and writes the properties through Spring Boot's `SPRING_APPLICATION_JSON`. Compose supplies the generated environment
file to Gateway. `MULTI_ORG_MODE=on` is supplied by platform and team Compose defaults; Gateway does not read this flag.
The map gates routes; event and job consumers must also validate `organization_id`. Users writes each organization's
live state to Redis as `organization:{uuid}:status=ACTIVE|SUSPENDED` without an expiry; Gateway denies requests when the
state is unavailable or suspended.

`MULTI_ORG_MODE` defaults to `on` for Users, generated micros, and micros started from the team template. Users and
Gateway do not read this flag; organization-aware micros receive it from Compose. Gateway has no `MULTI_ORG_MODE`
switch: its organization status and service gates always use the generated matrix and the explicit default service
list. This is separate from `AUTHZ_MODE`, which defaults to `on` for Users, generated permission
consumers, and micros started from the team template.
Permission consumers also receive
`USERS_AUTHZ_BASE_URL` through the gateway, `AUTHZ_CACHE_TTL=PT60S`, and `AUTHZ_CACHE_STALE_GRACE=PT5M`. The stale
cache grace ends in denial. The renderer mounts `registry/generated/permissions.json` read-only at
`/etc/tpi/permissions.json` and sets `AUTHZ_CATALOG_PATH` to that path for each consumer. Keep `AUTHZ_MODE=on` in every
environment. The setting only enables checks in images that include the compatible authz starter; it does not add the
starter to an image. Deploy a matching image before relying on permission enforcement.

Compose stores only the route matrix, not organization records or user assignments. Users' Flyway migration
`V106__organizations_and_user_scope.sql` idempotently seeds the TUP organization. Set
`TUP_ADMIN_BOOTSTRAP_EMAIL` and provide `TUP_ADMIN_BOOTSTRAP_PASSWORD` through a secret manager environment variable to
create the first TUP administrator; the example files leave both empty. The account seed runs on Users startup and
does not assign permission packs. Compose sets no default organization for Users: every service call, roster
response and Courses event must carry its organization, and Users rejects one that does not. Deploy organization-aware
micro images with their migration and organization-boundary checks ready; Compose supplies `MULTI_ORG_MODE=on` in every
environment.

The `users.authz.read` scope is offered by Users. Consumers add it to `needs`; the renderer then includes the scope in
`clients.txt` and supplies the Users URL and authz cache settings. This scope is for the orgless `/internal/authz/**`
route and is not part of `organization_assert`. The registry contains consumers, but this declaration does not
provision runtime credentials or grants. After a consumer is registered, run
`scripts/seed-service-client-v2.sh --team <team> <service-id> users.authz.read` to write its random credential to Vault
and its grant to Users. Seed each declared consumer before it uses this scope. Compose reconciles `users.events` and
`users.events.DLT`; consumers own retry and dead-letter handling. Under D-O5, consumers
validate `organization_id`; network protection remains the accepted Kafka protection for this delivery, without
per-client ACLs.
