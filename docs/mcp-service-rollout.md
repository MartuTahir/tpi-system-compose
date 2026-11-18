# mcp-service rollout

Server rollout of the professor MCP (`mcp-service`, repo `tpi-mcp`). Nothing here is applied by
merging: every step is run by an operator on the server after approval.

## What the MCP is, for the platform

| Item | Value |
|---|---|
| serviceId / segment | `mcp-service` / `mcp` (registry entry, team `identity`, no database, no `needs`, no `offers`) |
| Ports | app `8104`, management `8105` |
| Host | `sv-tpi2`, mesh mode (`team/up.sh mesh`), own Compose project and Tailscale sidecar `mcp-service-mesh` |
| Public route | `/api/mcp/public/**` (matches the existing `/api/*/public/**` public pattern; the MCP validates the PAT itself) |
| Secrets | none. The MCP holds no client secret and no `on_behalf_of`: it only forwards the agent JWT it obtains by exchanging the professor's PAT |
| Environment names | template: `GATEWAY_URL` (`http://<GATEWAY_HOST>:8080`), `EUREKA_URL`, `SERVER_PORT`, `MANAGEMENT_PORT`, `APP_CLIENT_ID`. `tpi-mcp` must bind `mcp.gateway.base-url` to `GATEWAY_URL` (or the operator sets `MCP_GATEWAY_BASE_URL`); `tpi-mcp` has no `application.properties` yet, so this is open |

The registry entry has no `image`, like every other micro: flow A creates only the empty network
`tpi-mcp` (shared with gateway, Eureka, Prometheus and event-bus) and no container.

## Gateway exposure

`scripts/render-registry.sh` changes `registry/generated/platform.env`:

- `GATEWAY_ALLOWLIST`: appends `mcp-service` (the variable holds service ids, not segments).
- `SPRING_APPLICATION_JSON`: `default-enabled-services` gains `"mcp"`.

Both reach the gateway only on `docker compose up -d` (it recreates `api-gateway` and `users-service`).
No nginx change: JSON-RPC over stateless HTTP fits the existing `/api/` location (30 s read, 2 MB body).
Add the `proxy_buffering off` location only if `tpi-mcp` ever streams for more than 30 s.

## Rate limits (gateway configuration; the code side is the gateway worker's)

Proposed `expensive-routes` entries in `tpi-api-gateway` `application.yml`, both **before**
`/api/users/public/auth/**` (the first match wins):

```yaml
- path: /api/users/public/auth/agent-tokens/exchange
  key: IP
  capacity: ${RATE_LIMIT_AGENT_EXCHANGE_CAPACITY:10}
  refill-per-minute: ${RATE_LIMIT_AGENT_EXCHANGE_REFILL:10}
- path: /api/mcp/public/**
  key: IP
  capacity: ${RATE_LIMIT_MCP_CAPACITY:120}
  refill-per-minute: ${RATE_LIMIT_MCP_REFILL:120}
```

Compose side: nothing is added to `config/api-gateway.env` until the gateway ships those names; the
two sets of variables above are the only knobs, set there if the defaults need tuning.

**Conflict to decide before the gateway change merges.** The MCP calls the exchange route through the
gateway from its own tailnet address (`100.x`, not in `GATEWAY_TRUSTED_PROXIES`), so the gateway sees
**one source IP for all professors**. An IP bucket of 10/min on the exchange then limits the whole
MCP, not each caller. Options: (a) raise the exchange bucket to about 120/min, keeping the real
brake in users (5/min per PAT, plus the MCP's JWT cache, at most one exchange per PAT per ~9.5 min);
(b) trust the MCP's address for `X-Forwarded-For` (not recommended: it widens the proxy trust list);
(c) a gateway code change to key by PAT. Recommendation: (a). Brute-forcing a 256-bit PAT is not a
risk the bucket addresses; it protects availability.

## Network isolation

The MCP must reach **only** the gateway (and Eureka for registration). Services trust `X-User-*`
without a signature and `GATEWAY_SHARED_SECRET` is not configured at runtime, so direct reach to a
service would bypass every guard. Until this is verified, the `X-Agent-Client-Id` guards are not a
defence against a compromised MCP.

Layout (mesh template, no compose change needed):

| Layer | State | Enforced by |
|---|---|---|
| Docker | the project `mcp-service` has one network (`mcp-service_internal`) holding only the sidecar; the app shares the sidecar's namespace; no `ports:` | `team/docker-compose.mesh.yml` (resets `platform`, `networks`, `expose`) |
| Docker names | `course-service`, `engine-challenge-service`... do not resolve: they live in other projects | no shared network |
| Tailnet | `tag:microservicio` has no rule towards another `tag:microservicio` (docs/mesh.md, ACL notes) | tailnet ACL, outside this repo, **not verified** |
| LAN | `tpi-lan-edge` publishes every micro port (`8084-8103`) on `192.168.10.101/.102`; a container reaches the host LAN through the Docker bridge | host firewall, outside this repo, **not verified** |

Recommended hardening (needs Ramiro's approval, not applied): a dedicated tag `tag:mcp` whose ACL
allows only `tag:plataforma:8080,8761`; and a `DOCKER-USER` rule dropping TCP from the MCP bridge
subnet to `192.168.10.0/24` ports `8084:8103`. Do not drop all LAN traffic: Tailscale may use the LAN
for direct WireGuard paths.

Verification: `scripts/verify-mcp-isolation.sh`.

- From the namespace: `docker exec -i mcp-service-mesh sh -s < scripts/verify-mcp-isolation.sh`
  expects the gateway to answer and `course-service:8086`, `theoretical-challenge-service:8088`,
  `engine-challenge-service:8096`, `practical-challenge-service:8094` (and their management ports) to
  fail by Docker name, MagicDNS name and both LAN hosts, plus users `:8082`, Kafka `:9092` and Vault
  `:8200`. Exit code 1 if anything is reachable.
- On the host: `sh scripts/verify-mcp-isolation.sh --host` checks the shared namespace, the single
  network and that no port is published.

The script was exercised locally against a fake gateway and a fake open port (pass and fail paths);
it has not run on a server. The bidirectional half (nothing but the gateway reaches the MCP) is the
`ports:`-free template plus the same ACL.

## Engine: turning authz on (P6 owns the runtime)

The code is P3a's. The live Engine has `APP_CLIENT_ID` but no `AUTHZ_*` and no secret. Values, checked
against `tpi-engine-challenge` `origin/develop` `application.properties` and the Course and Theoretical
configuration:

| Variable | Value | Note |
|---|---|---|
| `AUTHZ_MODE` | `on` | default in the repo is `off` |
| `MULTI_ORG_MODE` | `on` | as every consumer |
| `USERS_AUTHZ_BASE_URL` | `http://api-gateway:8080/api/users` on the platform host network; `http://tpi-plataforma.tail767776.ts.net:8080/api/users` if the Engine runs as a mesh micro | the starter appends `/internal/authz/...` |
| `AUTHZ_CATALOG_PATH` | `/etc/tpi/permissions.json` | bind-mount `registry/generated/permissions.json` read-only; it already holds the `engine-challenge.*` codes |
| `APP_CLIENT_SECRET` | from Vault `secret/tpi/shared/clients/g09`, field `client_secret` (reference only) | the client already lists `users.authz.read` in `needs`; whether the grant is seeded in Users is **not verified** |
| `USERS_TOKEN_URL` | not needed: defaults to `${GATEWAY_URL}/api/users/public/auth/token` and `GATEWAY_URL` is set | set it only if `GATEWAY_URL` differs |
| `AUTHZ_KAFKA_ENABLED`, `AUTHZ_CACHE_TTL`, `AUTHZ_CACHE_STALE_GRACE` | `false`, `PT60S`, `PT5M` | platform defaults |

How the Engine is launched on `sv-tpi` is server-local and was not inspected here, so the exact file
that receives these is **not verified**: use the same one that gives Course its `USERS_AUTHZ_BASE_URL`.
The starter fails to boot if the mode is not `off` and the URL or the token provider is missing: that
is the first thing to read in the Engine logs.

## Vault and observability

- Vault: the MCP needs no policy, AppRole or agent. The only secret change is the Engine's
  `APP_CLIENT_SECRET` delivery, which already exists in Vault for team `g09`.
- Prometheus: nothing to write. The `eureka` job scrapes `management.port=8105` from the Eureka
  metadata over the tailnet (`docs/observability.md`); `tpi-mcp` must expose `/actuator/prometheus`
  with `permitAll()` and the metadata key, as the template requires.

## Ordered rollout

Preconditions: images of users, gateway, course, theoretical, engine and mcp pinned by commit
(plan v2.1, point 13); a snapshot of the compose `.env` files and `docker ps` output on both hosts.
Ramiro approves the whole list before step 1.

1. **Users** (`sv-tpi`): deploy the PAT/exchange image, Flyway `V236`. Check: `docker logs users-service`
   shows the migration; `POST /api/users/public/auth/agent-tokens/exchange` with a bad PAT answers 401.
2. **Gateway** (`sv-tpi`): `git pull`, `./scripts/render-registry.sh --check`, `docker compose up -d`
   (new image with the agent filters, allowlist and rate-limit entries; new `GATEWAY_ALLOWLIST`).
   Check: `docker inspect api-gateway` has `mcp-service` in `GATEWAY_ALLOWLIST`; `/api/mcp/public/x`
   answers 503 (no instance yet), not 404.
3. **Course** (`sv-tpi2`) and 4. **Theoretical** (`sv-tpi`): images with the agent guards. Check: authz
   variables unchanged (`docker inspect`), a human professor still creates a draft cohort.
5. **Engine** (`sv-tpi`): set the variables above, `docker compose up -d --force-recreate` the Engine
   (and its sidecar consumers together if it shares a namespace). Check:
   `docker inspect engine-challenge-service --format '{{range .Config.Env}}{{println .}}{{end}}' | grep -E '^(AUTHZ_MODE|USERS_AUTHZ_BASE_URL|AUTHZ_CATALOG_PATH|MULTI_ORG_MODE)='`
   (names and non-secret values only, never print `APP_CLIENT_SECRET`); the logs show no
   `authz` startup error; a professor without `engine-challenge.challenge.write` gets 403.
6. **MCP** (`sv-tpi2`): `.tpi/platform/up.sh mesh` with a tagged auth key (`.env` filled by the
   operator, no secret in the repo). Check, in order: container healthy; `mcp-service` in Eureka;
   the isolation script in both modes (must end `RESULT  isolated`); `GET /actuator/prometheus` target
   up; exchange smoke: with a test professor's PAT,
   `curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $PAT" https://<host>/api/mcp/public/<mcp endpoint>`
   returns 200 on `initialize`, and with a wrong PAT returns 401 (the PAT is read from a file, never
   typed in a shell history); then one read tool and one revoked-PAT call (401).

**Do not open the route to users before step 6's isolation check passes.** If the script fails, stop
the MCP (`up.sh --down`) and fix the ACL or firewall first.

## Rollback

Reverse order, each step independent:

1. MCP: `up.sh --down` on `sv-tpi2` (the sidecar state volume can stay).
2. Engine: remove the added variables, recreate. Authz returns to `off`.
3. Course and Theoretical: previous pinned image.
4. Gateway: revert the registry commit, `render-registry.sh`, `docker compose up -d`; the previous
   image if the filters misbehave.
5. Users: previous image. `V236` is additive (new table, no backfill); leave it.

PATs already issued become inert once the exchange route is gone; revocation keys in Redis expire by TTL.
