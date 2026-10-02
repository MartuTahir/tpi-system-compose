# Verification of the integrated micro

## Blocking grep (before compiling)

With ripgrep (or `grep -rnE`):

```
rg -n '@\w+Mapping\((value\s*=\s*|path\s*=\s*)?"/api/' src/main
```

Covers mappings with a direct path and with an explicit attribute (`value` or
`path`). Every match is ❌: the mappings use placeholders like `${app.api.…}`,
never the literal with the `/api/` prefix.

Also: `app.api.public-path` ends in `/public` and `private-path` is its parent
prefix; `SecurityConfig` references `publicPath` via `@Value`, not a literal.

## Compilation

`mvn -q compile` (ideally: `mvn test`).

## Round trip against users-service

`scripts/test-round-trip.sh` with `GATEWAY`, `SEG`, `CLIENT_ID`, `CLIENT_SECRET`
(diagnostic paths overridable with `WHOAMI_PATH`/`INTERNAL_PATH`; defaults
`whoami`/`internal`):

| # | Step | Expected |
|---|---|---|
| 1 | `GET /api/<seg>/public/ping` without a token + a spoofed `X-User-Roles: ADMIN` header | 200, role NOT propagated |
| 2 | Person login → `GET /api/<seg>/whoami` (access token in the `fu_at` cookie, not `Authorization`) | 200 with `X-User-Id` |
| 3 | `POST /api/users/public/auth/token` `{client_credentials, scope, audience:<SERVICE_ID>}` | `access_token` |
| 4 | `GET /api/<seg>/…/internal` with that token | 200 |
| 5 | Same token against another target (`/api/echo/internal`) | 403 `invalid-audience` |
| 6 | `GET /api/<seg>/jwks-status` with any valid token | 200 `{"result":"ok","keys":N,"kids":[...]}` (rev 11) |

Each step prints its `X-Request-Id` (the only correlation id the gateway returns
in the response; `traceparent` travels downstream and is seen in the micro's
logs, not in the response). Script prerequisites: micro registered in Eureka, in
the gateway allowlist (if step 1 gives 404: request the registration); for step 3,
the scope present in `ScopeCatalog.java` (PR to users-service) and the client
registered on the server with
`tpi-system-compose/scripts/seed-service-client-v2.sh --team <team> <clientId> <scopes>`
(if step 3 gives 400: ask for both).

Trap for step 2 (person login): the gateway caches session state for 3 seconds, so
wait ~4 s after `/auth/2fa/verify` before calling `whoami`; used before that, the
new session id is not yet the one the cache holds. Same after logout. In dev there
is no mail server: the 2FA code is read from the development mailbox (`/dev/`, see
`tpi-compose/dev-mailbox`).
