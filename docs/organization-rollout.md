# Organization rollout configuration

`registry/services.yml` declares the route allowlist separately from the global gateway service registry. Its
`organizations` mapping contains an organization UUID and the services that organization may reach. The `tup` entry
uses the fixed ID `00000000-0000-4000-8000-000000000001` and `services: all`; the renderer expands that directive to
all currently registered services. Other organizations must list services explicitly. A service missing from an
organization's list is closed to it, and the gateway must treat an organization absent from the mapping as closed.
The renderer validates UUIDs and service names, and emits the compact JSON map as
`GATEWAY_ORGANIZATION_SERVICE_ALLOWLIST` in `registry/generated/platform.env`; Compose supplies that file to the
gateway. Keep `MULTI_ORG_MODE=off` until the gateway release enforces the organization map.
The map gates routes; event and job consumers must also validate `organization_id` as required by D-O2 before a
second organization is enabled.

`MULTI_ORG_MODE` defaults to `off` for Users and the gateway. It is separate from `AUTHZ_MODE`, which defaults to
`off` for Users and every micro that declares `users.authz.read`. Permission consumers also receive
`USERS_AUTHZ_BASE_URL` through the gateway, `AUTHZ_CACHE_TTL=PT60S`, and `AUTHZ_CACHE_STALE_GRACE=PT5M`. The stale
cache grace ends in denial. Move each service through `off`, `shadow`, then `on` only after its own migration is ready.

Compose stores only the route allowlist, not organization records or user assignments. Users owns the idempotent TUP
organization and initial-account seed (O13). This repo does not have or invoke the Users seed command, so keep
multi-organization mode off until the Users release supplies and runs that seed. The Users property
`users.organizations.course-origin-organization-id` is temporarily set by Compose to the fixed TUP ID while the
course-origin migration is in progress.

The `users.authz.read` scope is offered by Users. Consumers add it to `needs`; the renderer then includes the scope in
`clients.txt` and supplies the Users URL and authz cache settings. Vault client credentials and grants are provisioned
with `scripts/seed-service-client-v2.sh` from that generated row. The `users.events` and `users.events.DLT` topics are
reconciled by Compose. Under D-O5, consumers validate `organization_id`; network protection remains the accepted Kafka
protection for this delivery, without per-client ACLs.
