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
| Environment names | `GATEWAY_URL` (`http://tpi-plataforma.tail767776.ts.net:8080` on the server), `SPRING_PROFILES_ACTIVE=prod` (the template default), `SERVER_PORT`, `MANAGEMENT_PORT`. `tpi-mcp` reads `GATEWAY_URL` (`mcp.gateway.base-url`); the old `GATEWAY_BASE_URL` is a deprecated fallback. **No `EUREKA_URL`**: the `prod` profile sets `eureka.client.enabled=false` (see "Eureka decision"). The template's `APP_CLIENT_ID` is unused: the MCP is no M2M client |

The registry entry has no `image`, like every other micro: flow A creates only the empty network
`tpi-mcp` and no container. Because the entry is `isolated: true`, that network holds **only the
gateway**: Eureka, Prometheus and the event bus are not attached to it (`scripts/render-registry.sh`,
`registry/generated/micros.yml`). Never attach the MCP container to `tpi-mcp` on the server: it
runs in mesh mode and reaches the gateway over the tailnet.

## Eureka decision

The MCP does **not** use Eureka in production. Eureka (`:8761`) and Kafka (`:9092`) have no authentication
and are served on the tailnet, so a compromised MCP that could reach them could register a fake instance
of any service (the gateway would send human traffic, cookies and `Authorization` to it) or publish
fake domain events (STAGE4 N-1). Therefore:

- `tpi-mcp` runs with profile `prod` (`eureka.client.enabled=false`): no registration, no registry fetch.
  Locally (no profile) it still registers, which is how the earlier stages ran.
- The gateway reaches it through a fixed address: `MCP_SERVICE_URL=http://mcp-service.tail767776.ts.net:8104`
  on the `api-gateway` (rendered into `registry/generated/platform.env` from `static_uri` in
  `registry/services.yml`). The route stays `lb://mcp-service`; for that service id the instance is the
  fixed URL and Eureka is not consulted. Blank = the gateway falls back to Eureka (do not use on the server).
- Prometheus scrapes it from `monitoring/targets/server/mcp-service.json` (the `eureka` job cannot see it).
- Trade-off: no health-based removal from the gateway pool (one instance, so none was possible anyway); the
  gateway's circuit breaker still opens on 5xx. A second MCP instance would need a list, not a URL.

## Gateway exposure

`scripts/render-registry.sh` changes `registry/generated/platform.env`:

- `GATEWAY_ALLOWLIST`: appends `mcp-service` (the variable holds service ids, not segments).
- `MCP_SERVICE_URL`: the fixed address of the MCP (`static_uri` of the registry entry; see "Eureka decision").
- `SPRING_APPLICATION_JSON`: `default-enabled-services` gains `"mcp"`.

Both reach the gateway only on `docker compose up -d` (it recreates `api-gateway` and `users-service`).
No nginx change: JSON-RPC over stateless HTTP fits the existing `/api/` location (30 s read, 2 MB body).
Add the `proxy_buffering off` location only if `tpi-mcp` ever streams for more than 30 s.

## Rate limits and the token exchange

Gateway (`tpi-api-gateway` `application.yml`, `expensive-routes`, both before `/api/users/public/auth/**`):

| Route | Key | Limit |
|---|---|---|
| `/api/users/public/auth/agent-tokens/exchange` | IP | 120/min (`RATE_LIMIT_AGENT_EXCHANGE_*`) |
| `/api/mcp/public/**` | IP | 300/min (`RATE_LIMIT_MCP_PUBLIC_*`) |

The exchange bucket is 120/min and not 10 on purpose: the MCP calls the exchange through the gateway from
its tailnet address, so the gateway sees **one source IP for all professors**. The real per-token brake is in
Users (5/min per PAT, answered 429 `too-many-attempts`).

The shared bucket was the denial-of-service finding G-1: an anonymous caller sending made-up
`tpi_agent_...` tokens spent the whole 120/min and no professor could exchange. `tpi-mcp` now defends itself
(no gateway change needed):

- **Rejection cache.** A token the exchange answers 401 (unknown, revoked, expired) is refused from memory for
  `MCP_REJECTION_TTL` (60 s), keyed by SHA-256 of the token and bounded (`MCP_REJECTION_CACHE_MAX`); a 429 for
  that token is remembered for its `Retry-After` (at most 60 s). The exchange is not asked again, so a revoked
  token does not burn the 5/min per-PAT limit either. 5xx and no-answer are never cached.
- **Per caller allowance.** Each caller (the `X-Real-IP` nginx sets and the gateway forwards; the socket
  address when absent or malformed) has a token bucket in front of the exchange: burst `MCP_EXCHANGE_BURST`
  (20), sustained `MCP_EXCHANGES_PER_MINUTE` (30). Only cache misses spend it. Over the allowance the answer
  is 429 `caller_rate_limited`; the platform's own throttle is 429 `exchange_rate_limited`; a refused token is
  401 `agent_token_rejected` with `WWW-Authenticate: Bearer ... error="invalid_token"`.
- Check on the server (step 6): nginx must set `X-Real-IP` (`grep -n X-Real-IP /etc/nginx/...` in the nginx
  container) and the MCP must receive it: a request with a forged `X-Real-IP` from outside is overwritten by nginx.

## Network isolation

The MCP must reach **only the gateway, only on `:8080`**. Not Eureka, not Kafka, not Redis, not any database,
not Users or any other micro directly, not the gateway's management port, not Vault. Services trust `X-User-*`
without a signature and `GATEWAY_SHARED_SECRET` is not configured at runtime, so direct reach to a service
would bypass every guard, and Eureka/Kafka have no authentication (STAGE4 N-1). Until the checks below pass on
the real servers, the `X-Agent-Client-Id` guards are not a defence against a compromised MCP.

Layout (mesh template, no compose change needed):

| Layer | State | Enforced by |
|---|---|---|
| Docker | project `mcp-service`, one network `mcp-service_internal` holding only the sidecar; the app shares the sidecar's namespace; no `ports:`; never attached to `tpi-mcp` or any `tpi-*` network | `team/docker-compose.mesh.yml` (resets `platform`, `networks`, `expose`) |
| Docker names | `course-service`, `eureka`, `event-bus`, `redis`, `mysql`... do not resolve: other projects | no shared network |
| Tailnet | the sidecar carries `tag:mcp`; ACL: `tag:mcp` -> `tag:plataforma:8080` **only** (no `:8761`, no `:9092`); `tag:plataforma` -> `tag:mcp:8104,8105` | tailnet policy, admin console, **not verified** |
| LAN | `tpi-lan-edge` publishes `8084-8103` (and `9095` Kafka, `8080`) on `192.168.10.101/.102`; a container reaches the host LAN through the Docker bridge | host firewall `DOCKER-USER`, **not verified** |

ACL fragment (tailnet policy; keep the existing rules for the other tags, and create the sidecar's auth key
**with** `tag:mcp` so the node is born with it):

```json
"tagOwners": {"tag:mcp": ["autogroup:admin"]},
"acls": [
  {"action": "accept", "src": ["tag:mcp"],        "dst": ["tag:plataforma:8080"]},
  {"action": "accept", "src": ["tag:plataforma"], "dst": ["tag:mcp:8104,8105"]}
]
```

LAN fragment (host, once per server that runs the MCP; the subnet is the MCP bridge's; do not drop all LAN
traffic, Tailscale may use it for direct WireGuard paths):

```sh
SUBNET=$(docker network inspect mcp-service_internal -f '{{(index .IPAM.Config 0).Subnet}}')
sudo iptables -I DOCKER-USER -s "$SUBNET" -d 192.168.10.0/24 -p tcp -m multiport --dports 8080,8084:8103,9095 -j DROP
sudo iptables -S DOCKER-USER      # the rule must be there; persist it the way the host persists its other rules
```

### The network assumptions and how to verify each one (on the servers, with Ramiro's OK)

| # | Assumption | Verify (exact command) | Expected |
|---|---|---|---|
| 1 | No micro, no Eureka, no Kafka, no Redis, no database, no Vault is reachable from the MCP, by Docker name, MagicDNS, tailnet name or LAN | `docker exec -i mcp-service-mesh sh -s < scripts/verify-mcp-isolation.sh` (on `sv-tpi2`) | the gateway answers; every other probe `OK ... unreachable`; last line `RESULT  isolated`, exit 0 |
| 2 | `tag:mcp` may reach `tag:plataforma:8080` only | read the policy in the admin console; then from the sidecar: `docker exec mcp-service-mesh sh -c 'for p in 8080 8761 9092 6379 3306 5432 8082 8081; do nc -w3 -z tpi-plataforma.tail767776.ts.net $p && echo "$p OPEN" \|\| echo "$p closed"; done'` | only `8080 OPEN` |
| 3 | The LAN edge ports are dropped from the MCP bridge | `sudo iptables -S DOCKER-USER`; then from the sidecar `nc -w3 -z 192.168.10.102 8090 && echo OPEN \|\| echo closed` (and `.101`, ports `8086`, `8096`, `9095`) | the DROP rule is listed; every probe `closed` |
| 4 | The MCP publishes no port and lives only in `mcp-service_internal`, next to nothing but its sidecar | `sh scripts/verify-mcp-isolation.sh --host` | `OK` on single network, no neighbours, no published ports |
| 5 | The MCP is not on the flow A network `tpi-mcp` | `docker network inspect tpi-mcp -f '{{range .Containers}}{{println .Name}}{{end}}'` on `sv-tpi` and `sv-tpi2` | lists `api-gateway` (sv-tpi) at most; never `mcp-service` or `eureka`/`event-bus` |
| 6 | Bidirectional: nothing but the gateway (and Prometheus on `:8105`) reaches the MCP | from another sidecar, e.g. `docker exec course-service-mesh nc -w3 -z mcp-service.tail767776.ts.net 8104 && echo OPEN \|\| echo closed` (on `sv-tpi2`) | `closed` (the gateway still gets `200` through `MCP_SERVICE_URL`) |
| 7 | nginx sends `/api/mcp/public/**` through `/api/` (30 s, 2 MB), sets `X-Real-IP` and does not log `Authorization` | `docker exec nginx sh -c 'grep -rn -E "log_format\|X-Real-IP\|client_max_body_size" /etc/nginx'` on `sv-tpi` | `X-Real-IP $remote_addr`, no `$http_authorization` in any `log_format` |
| 8 | Services are reachable from nothing but the gateway (pre-existing: they trust unsigned `X-User-*`) | same as 1 from any other `tag:microservicio` sidecar towards another micro's ports | timeout; if it is reachable, the guards by header do not defend against that caller |

Assumptions 1 to 4 block step 6 (the MCP). The script is exercised in this repo's pipeline only against fakes;
it was also run against a local stack that reproduces the layout (own network, a mesh stand-in that carries
only `:8080` towards the gateway and `:8104` towards the MCP, Eureka off): see `reports11/FIX-A-local.md`.

## Engine: turning authz on (P6 owns the runtime)

The code is P3a's. The live Engine has `APP_CLIENT_ID` but no `AUTHZ_*` and no secret. Values, checked
against `tpi-engine-challenge` `origin/develop` `application.properties` and the Course and Theoretical
configuration:

| Variable | Value | Note |
|---|---|---|
| `AUTHZ_MODE` | `shadow` first, then `on` | set it **explicitly**; `application-prod.properties` must not default to `on` (STAGE4 D-2: an Engine with `on` and no packs breaks humans too). `shadow` logs denials without enforcing |
| `MULTI_ORG_MODE` | `on` | as every consumer |
| `USERS_AUTHZ_BASE_URL` | `http://api-gateway:8080/api/users` on the platform host network; `http://tpi-plataforma.tail767776.ts.net:8080/api/users` if the Engine runs as a mesh micro | the starter appends `/internal/authz/...` |
| `AUTHZ_CATALOG_PATH` | `/etc/tpi/permissions.json` | bind-mount `registry/generated/permissions.json` read-only; it already holds the `engine-challenge.*` codes |
| `APP_CLIENT_SECRET` | from Vault `secret/tpi/shared/clients/g09`, field `client_secret` (reference only) | the client already lists `users.authz.read` in `needs`; whether the grant is seeded in Users is **not verified** |
| `USERS_TOKEN_URL` | not needed: defaults to `${GATEWAY_URL}/api/users/public/auth/token` and `GATEWAY_URL` is set | set it only if `GATEWAY_URL` differs |
| `AUTHZ_KAFKA_ENABLED`, `AUTHZ_CACHE_TTL`, `AUTHZ_CACHE_STALE_GRACE` | `false`, `PT60S`, `PT5M` | platform defaults |

Precondition for `on` (D-2): read-only query in Users (`user_pack_assignments`): every active PROFESSOR and GESTOR
of each organization must hold a pack with `engine-challenge.challenge.write`; otherwise humans lose Engine
(create, publish, student attempts). Run one period in `shadow`, read the denials, then switch.

How the Engine is launched on `sv-tpi` is server-local and was not inspected here, so the exact file
that receives these is **not verified**: use the same one that gives Course its `USERS_AUTHZ_BASE_URL`.
The starter fails to boot if the mode is not `off` and the URL or the token provider is missing: that
is the first thing to read in the Engine logs.

## Vault and observability

- Vault: the MCP needs no policy, AppRole or agent. The only secret change is the Engine's
  `APP_CLIENT_SECRET` delivery, which already exists in Vault for team `g09`.
- Prometheus: the MCP is not in Eureka, so the `eureka` job does not see it. The static target
  `monitoring/targets/server/mcp-service.json` scrapes `mcp-service.tail767776.ts.net:8105`
  `/actuator/prometheus` (ACL: `tag:plataforma` -> `tag:mcp:8104,8105`).

## Ordered rollout

Order rule (STAGE4 D-1): **services with the agent guards first, then Users, then the gateway, then the MCP.**
The guards are inert for humans (they act only on `X-Agent-Client-Id`), so deploying them early is safe; but once
Users issues tokens and the gateway accepts agent JWTs, an agent could reach a service that still has no guard
and publish or activate things. Reversing this order opens that window.

Preconditions: images of users, gateway, course, theoretical, engine and mcp pinned by commit (plan v2.1,
point 13); a snapshot of the compose `.env` files and `docker ps` output on both hosts; assumptions 1 to 4 above
prepared (ACL and `DOCKER-USER` rule written, not yet needed); Ramiro approves the whole list before step 0.

0. **Flyway version of Users (D-3), before anything.** `V236__agent_pat.sql` collides with
   `feature/privacy-erasure` (`V236__privacy_requests_support.sql`, up to V245). On the Users MySQL of the server:
   `docker exec mysql mysql -uroot -p users -e "SELECT installed_rank, version, description, checksum FROM flyway_schema_history ORDER BY installed_rank DESC LIMIT 15"`
   (read-only; the password from the operator's `.env`, never typed in history). Pick a version above the
   highest of develop, `feature/privacy-erasure` and the server (today `V246` or more) and rename the file
   (`git mv .../V236__agent_pat.sql .../V246__agent_pat.sql`) before the image is built; Flyway does not run
   out of order here (`application.properties`), and a changed checksum or a duplicate version stops Users from starting.
1. **Course** (`sv-tpi2`), 2. **Theoretical** (`sv-tpi`), 3. **Engine** (`sv-tpi`): images with the agent
   guards; Engine also gets its authz variables (section above, `shadow` then `on`). Practical has no guard
   and none of its routes accept writes from the agent. Check each: authz variables unchanged
   (`docker inspect`, names and non-secret values only), a human professor still creates a draft cohort, a visible
   section and a FILE content; Engine logs show no `authz` startup error.
4. **Users** (`sv-tpi`): the PAT/exchange image with the renumbered migration. Check: `docker logs users-service`
   shows the migration; `POST /api/users/public/auth/agent-tokens/exchange` with a bad PAT answers 401.
   (Alternative if the order above cannot be kept: ship Users with `users.agent.enabled=false`, no creation, no
   exchange, until step 6.)
5. **Gateway** (`sv-tpi`): `git pull`, `./scripts/render-registry.sh --check`, `docker compose up -d` (new
   image with the agent filters, allowlist and rate-limit entries; new `GATEWAY_ALLOWLIST` and
   `MCP_SERVICE_URL` from `platform.env`). Check: `docker inspect api-gateway` has `mcp-service` in
   `GATEWAY_ALLOWLIST` and `MCP_SERVICE_URL` set; `/api/mcp/public/x` answers 503 (the fixed instance does not
   answer yet), not 404.
6. **MCP** (`sv-tpi2`): `.tpi/platform/up.sh mesh` with a `tag:mcp` auth key (`.env` filled by the operator, no
   secret in the repo) and `GATEWAY_URL=http://tpi-plataforma.tail767776.ts.net:8080`. Check, in order:
   container healthy; **the isolation checks 1 to 6 above all pass** (script ends `RESULT  isolated`); no
   `eureka` in `docker logs mcp-service`; `GET /actuator/prometheus` target up; exchange smoke: with a test
   professor's PAT,
   `curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $PAT" https://<host>/api/mcp/public/<mcp endpoint>`
   returns 200 on `initialize`, and with a wrong PAT returns 401 twice (the second is answered from the
   rejection cache: the Users log shows one exchange); the PAT is read from a file, never typed in a shell
   history; then one read tool and one revoked-PAT call (401).

**Do not open the route to users before step 6's isolation check passes.** If the script fails, stop
the MCP (`up.sh --down`) and fix the ACL or firewall first.

## Rollback

Reverse order, each step independent:

1. MCP: `up.sh --down` on `sv-tpi2` (the sidecar state volume can stay).
2. Gateway: revert the registry commit, `render-registry.sh`, `docker compose up -d`; the previous image if
   the filters misbehave. **The gateway goes before the services**: with the new gateway and old services the
   agent guards are gone while agent JWTs are still accepted (the unsafe combination, D-1).
3. Users: previous image. The agent-PAT migration is additive (new table, no backfill); leave it.
4. Engine: set `AUTHZ_MODE` back to `off`, recreate. 5. Course and Theoretical: previous pinned image.

PATs already issued become inert once the exchange route is gone; revocation keys in Redis expire by TTL.
