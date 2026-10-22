# Organization rollout configuration

`registry/services.yml` declares the route allowlist separately from the global gateway service registry. Its
`organizations` mapping contains an organization UUID and the services that organization may reach. The `tup` entry
uses the fixed ID `00000000-0000-4000-8000-000000000001` and `services: all`; the renderer maps that to the Gateway
property `gateway.organizations.enabled-services.tup: ["*"]`, which enables every allowlisted public path segment.
Other organizations must list services explicitly; the renderer translates service IDs to their public path segments.
A service missing from an organization's list is closed to it, and an organization absent from the matrix is closed.
The renderer validates UUIDs and service names, writes the property through Spring Boot's `SPRING_APPLICATION_JSON`,
and sets the documented `GATEWAY_TUP_ORGANIZATION_ID` variable from the registry. Compose supplies the generated
environment file to Gateway. Keep `MULTI_ORG_MODE=off` until the rollout is approved.
The map gates routes; event and job consumers must also validate `organization_id` as required by D-O2 before a
second organization is enabled. Users writes each organization's live state to Redis as
`organization:{uuid}:status=ACTIVE|SUSPENDED` without an expiry; Gateway reads that key and denies requests when the
state is unavailable or suspended.

`MULTI_ORG_MODE` defaults to `off` for Users. Gateway has no `MULTI_ORG_MODE` switch: its organization status and
service gates always use the generated matrix, with TUP explicitly open to the global route allowlist. This is
separate from `AUTHZ_MODE`, which defaults to `off` for Users and every micro that declares `users.authz.read`.
Permission consumers also receive
`USERS_AUTHZ_BASE_URL` through the gateway, `AUTHZ_CACHE_TTL=PT60S`, and `AUTHZ_CACHE_STALE_GRACE=PT5M`. The stale
cache grace ends in denial. The renderer mounts `registry/generated/permissions.json` read-only at
`/etc/tpi/permissions.json` and sets `AUTHZ_CATALOG_PATH` to that path for each consumer. Move each service through
`off`, `shadow`, then `on` only after its own migration is ready.

Compose stores only the route matrix, not organization records or user assignments. Users' Flyway migration
`V106__organizations_and_user_scope.sql` idempotently seeds the TUP organization with the fixed UUID. Set
`TUP_ADMIN_BOOTSTRAP_EMAIL` and provide `TUP_ADMIN_BOOTSTRAP_PASSWORD` through a secret manager environment variable to
create the first TUP administrator; the example files leave both empty. The account seed runs on Users startup and
does not assign permission packs. The Users property `users.organizations.course-origin-organization-id` is
temporarily set by Compose through `COURSE_ORIGIN_ORGANIZATION_ID` to the same TUP UUID while course-origin migration
is in progress. Keep multi-organization mode off until the migration, seed, and downstream consumers are ready.

The `users.authz.read` scope is offered by Users. Consumers add it to `needs`; the renderer then includes the scope in
`clients.txt` and supplies the Users URL and authz cache settings. After a consumer is registered, run
`scripts/seed-service-client-v2.sh --team <team> <service-id> users.authz.read` to write its random credential to Vault
and its grant to Users. The registry has no current consumer of this scope, so this seed is not run here. Compose
reconciles `users.events` and `users.events.DLT`; consumers own retry and dead-letter handling. Under D-O5, consumers
validate `organization_id`; network protection remains the accepted Kafka protection for this delivery, without
per-client ACLs.
