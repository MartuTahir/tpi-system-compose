# Tailscale mesh

The mesh is not a Docker network: it is a private L3 network (WireGuard) between nodes. A container
does not "speak Tailscale" on its own — it inherits the namespace of a sidecar that does, through
`network_mode: "service:<sidecar>"`.

## Port contract

| What | Port | Who uses it |
|---|---|---|
| Platform edge (nginx via `tailscale serve`) | **80** | people: `curl`, browser |
| api-gateway | **8080** | micros for R2 (token + calls) |
| Eureka | **8761** | micro registration |
| Garage S3 API (storage layer) | **3900** | browsers (presigned URLs), operators ([storage.md](storage.md)) |
| Micro app | `<PORT>` | the gateway routes to it over the tailnet |
| Micro management | `<PORT>+1` | healthcheck, Prometheus |

The edge takes the visitor's address from `CF-Connecting-IP` (set by Cloudflare, kept by `cloudflared`) and
passes it on as `X-Real-IP` and `X-Forwarded-For`, which the gateway's per-IP limits and users-service's
session location rely on. It trusts the header only from `172.25.0.1`, the gateway of the `tpi-edge` network
(where `cloudflared` connects from), which is pinned in `docker-compose.mesh.yml` for that reason. Any other
peer keeps its own address, so no other container can choose it. Design: `docs/superpowers/specs/2026-10-14-edge-real-client-ip-design.md`.

Everything above is addressed by **MagicDNS** (`tpi-plataforma.tail767776.ts.net`), never by IP. The
only IP ever fixed is, optionally, the micro's own.

## Hard rules

1. **The micro never publishes ports.** Without `ports:`, the gateway's `X-*` headers are
   trustworthy. Publishing breaks that trust.
2. **The micro carries no `networks:`, `dns:` or `extra_hosts:`** with
   `network_mode: "service:<sidecar>"`. The daemon rejects the last two (`conflicting options`) even
   though `docker compose config` accepts them.
3. **Sidecar in kernel mode** (`TS_USERSPACE=false`) + `/dev/net/tun` + `NET_ADMIN`/`NET_RAW` + state
   volume + its own healthcheck, and the micro with `depends_on: {condition: service_healthy}`
   (`service_started` lets the micro start before `tailscale0` exists).
4. **The sidecar sets `dns: [100.100.100.100]`.** The micro inherits Docker's embedded resolver,
   which answers local names (its database) and forwards everything else to MagicDNS. Verify both a
   Docker name and a MagicDNS FQDN before trusting it (`team/verify.sh`).
5. **Infrastructure by MagicDNS** (stable against ephemeral IPs). The platform's IP is never fixed in
   `.env`.
6. **Registration with no IP by environment**:
   `spring.cloud.inetutils.preferred-networks: ["100."]` + `prefer-ip-address: true` + fixed
   `instance-id`. **No CIDR support** (`100.64.0.0/10` matches nothing and Spring falls back to the
   `172.x` address → 503): each value is tried as a regex (`matches`) or a prefix (`startsWith`).
   Verified against `spring-cloud-commons` 5.0.3.
7. **JWKS goes through the gateway**, never through a service port exposed to the tailnet.
   **Forbidden**: any forward or publish of `users-service` (`:8082`) — it bypasses the gateway, and
   with a forged `X-User-Roles: ADMIN` any node on the tailnet acts as admin. Confirm the route first:
   `curl http://<TS_SERVER_HOST>:8080/.well-known/jwks.json`.
8. **Tagged ACLs are mandatory.** The default tailnet policy lets everything through: without an ACL,
   "no `ports:`" protects nothing — any laptop reaches `<micro-ip>:<PORT>` and can spoof headers.
   What is not in the ACL is denied. Auth keys are generated **with the tag**; existing nodes do not
   pick up a tag on their own — they must be re-authenticated.
9. **The gateway needs an outbound route to the tailnet** (shared namespace with its own sidecar).
   Without this: `503` even with the registration `UP`.
10. **Tagged auth key** (`tag:microservicio`), per environment, rotated when the test ends. Never in
    a repo. A tagged key makes the node governed by the ACL.
11. **Replicas**: each one needs its **own sidecar** (its own namespace and IP). `docker compose up
    --scale` does not work: replicas would share the sidecar's netns and collide on the port. And
    `instance-id` must be unique per instance (`APP_INSTANCE_ID`): two instances with the same id
    **overwrite each other in Eureka** even with different IPs. A variant (docs/variants.md) sets `APP_VARIANT`: the template derives a unique `INSTANCE` and `instance-id` from it.

## Anti-patterns

| Do NOT | What it causes |
|---|---|
| Forward or publish `users-service` (`:8082`) to the tailnet | Bypasses the gateway: users' API exposed + `X-User-Roles` spoofing |
| Tailnet with no ACL (everything open) | Any node reaches the micro directly: "no `ports:`" is not enough |
| `extra_hosts:` / `dns:` with `network_mode: service:` at the top level of a base compose the override does not touch | `conflicting options: ... and the network mode` (the daemon rejects it) |
| `TS_USERSPACE=true` (default) | No `tailscale0`: sharing the namespace gives no connectivity |
| Registering with only a short `hostName`, no DNS at the gateway | `503` with registration `UP` |
| Testing ingress from the micro's own namespace | Never crosses the tailnet/ACL: always `OK` (false positive) |
| Testing ingress from an offline node | `HTTP 000` that looks like a broken link |
| Publishing `ports:` on the micro | `X-*` headers become spoofable |
| Running the app outside the compose "to test" | `Port <PORT> already in use` |
| `docker restart` a sidecar whose consumers share its namespace (the micro, the gateway, the Vault Agents) | the consumers stay in the **old** network namespace and the sidecar comes up in a new one, so the shared ports stop answering (a Vault that only answers on its own `127.0.0.1` is the symptom). Recreate them **together**: `docker compose up -d --force-recreate <sidecar> <consumers>` |
| A placeholder `.env.example` value as `TS_AUTHKEY` | `invalid key: API key does not exist` |
| Committing `.env`, an auth key or a `clientSecret` | Credentials in the repo |
| Hitting `/actuator/health` on the app port | `404`: health lives on management (`PORT+1`) |

## Variants

Two variants of one micro on one host need different Compose projects, containers, volumes and tailnet hostnames,
or the second `up` silently **replaces** the first (same project name) and the tailnet appends a numeric suffix to a
repeated hostname. The template derives all of them from `APP_VARIANT` (`docs/variants.md`).

## Symptom → cause

| See | Think |
|---|---|
| `404 route-not-found` | `serviceId` missing from `GATEWAY_ALLOWLIST`, or the gateway has not restarted |
| `503 + Retry-After` with registration `UP` | Network: the gateway has no outbound route, the ACL blocks it, or the announced IP is stale |
| `503` right after a restart | Eureka/load-balancer caches. Wait 30–60 s |
| `401` | Missing identity, or a superseded/closed session — look at `type` |
| `403 invalid-audience` | Service token issued for another destination |
| `NXDOMAIN` | Missing `dns: [100.100.100.100]` on the sidecar |
| `invalid key: API key does not exist` | Invalid or already-used auth key |
| Sidecar logs `404: node not found`, no tailnet IP | The node was removed from the tailnet and the saved state is dead: `tailscale logout`, remove the sidecar and its `mesh-state` volume, `up.sh mesh` again |
| Direct connection to the micro **works** from another node | No ACL applied |

## ACL notes

- `plataforma → microservicio ip:["*"]` stays as is. The only `tag:plataforma` node is the server.
  Prometheus needs each micro's management port, and ports differ per micro, so a per-port rule
  would mean editing the ACL on every onboarding.
- `tag:tpi` has no owners and no grants. If no machine carries it, delete it.
- No `microservicio → microservicio` rule, unchanged: a micro reaches another only through the
  gateway or Kafka.

## Verified

2026-09-22, against the real production server (`tpi-plataforma`, tailnet IP `100.127.171.113`),
with a real `tag:microservicio` auth key. Docker Engine 29.8.1, Compose v5.5.1, Tailscale v1.102.3.

- A sidecar joined the tailnet with `tag:microservicio` and `BackendState: Running`.
- MagicDNS resolved `tpi-plataforma.tail767776.ts.net` to the server's real IP.
- The ACL let `:8761` (Eureka) and `:8080` (gateway, `/.well-known/jwks.json` → 200) through, and
  blocked `:22` (timeout, not "connection refused" — the packet is dropped, not the port closed).
- `team/`'s mesh mode, with a stand-in image behind the real sidecar and a Postgres database
  (`team/db/postgres.yml`): the micro's `dns: [100.100.100.100]` resolved **both** the platform's
  MagicDNS FQDN and the database's Docker-local name from the same `/etc/resolv.conf`
  (`nameserver 127.0.0.11`, `ExtServers: [100.100.100.100]`) — confirming rule 4.
- The `eureka` Prometheus job, run against the real production Eureka: correctly dropped
  `API-GATEWAY` (excluded by name, scraped as a static target instead), and correctly dropped
  `USERS-SERVICE` and `ECHO-SERVICE` (both announce Docker-internal IPs, not `100.x` — already
  covered by the `docker-labels` job). No false target, no error. Not covered: an *active* target,
  since no remote (`100.x`) micro with `/actuator/prometheus` exists yet.
- **Found and fixed a real bug in this run** (not caught by static `docker compose config`): the
  daemon rejects `expose:` together with `network_mode: service:`/`container:`. The micro's `expose:`
  from the base compose survived both mesh overrides and failed container creation with
  `conflicting options`. Both `docker-compose.mesh.yml` (root) and `team/docker-compose.mesh.yml` now
  reset it.

**Later the same day**, three more gaps closed for real:

- **The server core, all together.** `docker-compose.yml` + `docker-compose.mesh.yml`, with the real
  `tailscale` service replaced by a stand-in that shares its namespace (no real Tailscale, so this
  runs with no auth key and cannot collide with the real `tpi-plataforma` node): every service
  reached `healthy` (nginx, eureka, mysql, redis, users-service, api-gateway, prometheus, grafana,
  the `tailscale-serve` one-shot), a real HTTP request through nginx → api-gateway → users-service
  answered correctly (JWKS 200, an unknown route 404), and Prometheus measured both `users-service`
  (docker labels) and `api-gateway` (the static file target) with no duplicate.
- **A real Spring micro through `team/up.sh mesh`**, against the real production server: built from
  the current `integrate-micro-gateway` templates (not a stand-in this time), it came up healthy,
  registered in Eureka over the tailnet, `verify.sh mesh` passed every check (tailnet IP, MagicDNS,
  registration, `:8082`/`:8081` closed, JWKS through the gateway), and the one `WARN` was the
  expected one — `404`, since this throwaway micro was never actually onboarded.
  **Found and fixed a second real bug** of the same class as the `expose:` one: the daemon also
  rejects `hostname:` together with `network_mode: service:`. `team/docker-compose.yml` sets
  `hostname` on the micro (needed for Eureka registration by name in local mode), and the mesh
  override did not reset it.
- **Vault reachable from the mesh.** With the real Vault now on the tailnet (`tpi-vault`, `tag:vault`),
  the same micro's sidecar resolved `tpi-vault.tail767776.ts.net` by MagicDNS and reached
  `:8200` (`vault status` → `initialized: true, sealed: false`, the real Vault). `:22` and `:8201`
  both timed out, as the ACL declares. This is the same `network_mode: service:mesh` a team's own
  Vault Agent (`team/docker-compose.vault.yml`) shares, so this proves the transport half of that
  path for real; the Agent's own auth+render mechanics were already proven in `docs/vault.md`, in
  isolation.

**Same day, closing the last two open items**: a standalone Prometheus, sharing the same
sidecar's namespace (`network_mode: container:<sidecar>`) and pointed at the real Eureka over the
tailnet (`http://tpi-plataforma.tail767776.ts.net:8761/eureka`, the same `eureka` job as
`monitoring/prometheus.yml`), scraped `ping-service` as an **active** target —
`http://100.109.87.109:8091/actuator/prometheus`, `health: up` — closing the item left open above
("no remote micro with `/actuator/prometheus` exists yet"). Separately, the round-trip script
(`skills/integrate-micro-gateway/scripts/test-round-trip.sh`) ran for real against a freshly
onboarded local registry entry (`ping-service`, throwaway, unpushed — `docs/onboarding.md`'s "local
mode"): step 1 (anti-spoofing) passed, and step 3 (service token) failed with the exact, already
known reason — `tpi-users`'s ScopeCatalog is closed and does not read `USERS_SCOPE_CATALOG`; the
token issuer's own error names the two scopes it can issue today (`users.profile.read`,
`market.catalog.read`), neither of which is `ping.ping.read`. This is `tpi-users#14`, not a defect
in the script or in this repo — now confirmed with a real error instead of assumed.

**2026-09-23 — the platform core moved to this repo on the real server** (`release/1.0.0`, org
images `ghcr.io/2026-p4-be/tpi-users:1.0.0` and `tpi-api-gateway:1.0.0`). The old `tpi-deploy` stack
and the old Vault project were stopped (`docker compose stop`, nothing removed) and the core came up
from this repo — base + mesh + Vault — reusing the project name `tpi-plataforma` and its volumes
(`mysql-data`, `jwt-secrets`, `tailscale-state`), so the data, the JWT keys and the tailnet node
(`tpi-plataforma`, `100.127.171.113`) were preserved. All healthy: eureka, mysql, redis, event-bus,
users-service, api-gateway, nginx, webapp, prometheus, grafana and the three Vault Agents; JWKS
through the gateway; `API-GATEWAY` and `USERS-SERVICE` in Eureka; Prometheus scraping
`users-service` (docker labels) and `api-gateway` (static target) with no duplicates; `401` on a
wrong-password login and `404` on an unknown route through nginx; `verify-onboarding.sh users-service
users` green on every `platform.env` value (its `/public/ping` check is a micro convention and does
not apply to users-service).

Two real bugs found in this run, both fixed here:

- **The platform sidecar had no `dns:`.** The Vault Agents (which share its namespace) could not
  resolve `tpi-vault`: Docker's embedded resolver forwarded to the host, and the host is not on the
  tailnet. The old `tpi-deploy` mounted a `resolv.conf` into each Agent — the anti-pattern this repo
  retired. `docker-compose.mesh.yml` now sets `dns: [100.100.100.100]`, the same rule the team
  template follows (fixed in `05589bb`).
- **`users-service` does not start without a resolvable broker** (`ConfigException: No resolvable
  bootstrap urls given in bootstrap.servers`, raised while starting the Kafka listener registry).
  The server runs `COMPOSE_PROFILES=kafka` — this repo's `event-bus` — until Group 2's broker is up,
  as the design's table says (see `docs/kafka-contract.md`).
