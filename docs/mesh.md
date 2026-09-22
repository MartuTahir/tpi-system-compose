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
| Micro app | `<PORT>` | the gateway routes to it over the tailnet |
| Micro management | `<PORT>+1` | healthcheck, Prometheus |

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
    **overwrite each other in Eureka** even with different IPs.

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
| A placeholder `.env.example` value as `TS_AUTHKEY` | `invalid key: API key does not exist` |
| Committing `.env`, an auth key or a `clientSecret` | Credentials in the repo |
| Hitting `/actuator/health` on the app port | `404`: health lives on management (`PORT+1`) |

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
| Direct connection to the micro **works** from another node | No ACL applied |

## ACL notes

- `plataforma → microservicio ip:["*"]` stays as is. The only `tag:plataforma` node is the server.
  Prometheus needs each micro's management port, and ports differ per micro, so a per-port rule
  would mean editing the ACL on every onboarding.
- `tag:tpi` has no owners and no grants. If no machine carries it, delete it.
- No `microservicio → microservicio` rule, unchanged: a micro reaches another only through the
  gateway or Kafka.

## Verified

Pending: a real-sidecar run of the MagicDNS forward and the Eureka-based Prometheus discovery
(needs a `tag:microservicio` auth key). Record the date, Docker Engine, Compose and Tailscale
versions here once it runs.
