# Gateway header contract (what your micro receives)

Already validated by the Gateway. `IdentityPropagationFilter` **first erases**
the 5 reserved inbound headers (anti-spoofing) and **then injects** the real set
from the JWT. Never copy an inbound value into an identity header.

| Header | When | Value |
|---|---|---|
| `X-Principal-Type` | with identity | `user` \| `service` |
| `X-User-Id` / `X-User-Roles` | `user` | UUID / `ADMIN,GESTOR,PROFESSOR,STUDENT` (names of the `Role` enum, in English: they travel verbatim. `GESTOR` is already registered in `Role.java`: users-service authorises with `hasAnyRole('ADMIN','GESTOR')`, so `hasRole('GESTOR')` is valid) |
| `X-Service-Id` / `X-Service-Scopes` | `service` | sub / `MS,<scope>...` (`MS`→`ROLE_MS`, the rest are bare authorities) |
| `traceparent` / `X-Request-Id` | always | W3C `00-{traceId32}-{spanId16}-{flags}` / UUID (the gateway returns it in the response) |

No headers → public route (does not authenticate, does not fail). `Authorization`
is forwarded intact (DEC-03); the micro does NOT validate it (DEC-08). It only
ever carries a **service** token: a **person** token travels in the `fu_at`
cookie, and one sent in the `Authorization` header is rejected with a 401 whose
`type` is `not-authenticated` (`person-via-header` is only the gateway's log
reason, not the response `type`).
`on_behalf_of`, if present, stays only in the gateway log. Never log tokens/bodies.

Authorization (yours, two layers): **layer 1** `@PreAuthorize` (role ↔ endpoint,
e.g. `hasRole('MS') and hasAuthority('<seg>.<scope>')`); **layer 2** the business
rule in the use case.

Validity: only inside the private network (no published `ports:`). With the port
published, a forged `X-User-Roles: ADMIN` enters without credentials.

## `X-Tpi-Variant` (variant routing)

Not an identity header and not stripped by the gateway. A request that selected a backend variant carries it; the
micro forwards it unchanged on its outbound gateway calls (`HttpClientConfig`) so the next hop keeps the variant.
A micro that does not forward it only breaks the variant chain at that hop: the rest runs against stable.
