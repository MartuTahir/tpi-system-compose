# Two deployment flows and one-file onboarding — design

Date: 2026-09-21 · Status: draft for review, third revision · Owner: Identity team

## 1. Problem

Integrating a micro into the platform today takes about six hand-offs across three channels.
The gateway skill report goes by chat. The allowlist, scope and client registration are run by hand on
the server. The client secret goes by DM. New scopes also need a code change and a redeploy of
`users-service`. Nothing records "micro X is integrated". And three composes (`COMPOSE DEFO`,
`tpi-compose`, `tpi-deploy`) have drifted apart: different network layouts, and Vault and Tailscale
each present in only some of them.

## 2. Goal

> Onboarding a micro = one issue, one reviewed PR, a few commands on the server. No image is
> rebuilt and no secret travels by chat.

| Flow | Who | Command |
|---|---|---|
| **A · Whole platform on one PC** | demos, defense, integration tests | `docker compose up` |
| **B · My micro against the shared server** | teams, day to day | `./up.sh mesh` in the team template |

The server runs the same base plus two overrides, selected by its `.env` (section 6).

Target repository: `2026-P4-BE/tpi-system-compose` (private). It replaces `tpi-deploy` once the
server runs from it.

Out of scope: the Kafka broker and the notifications micro, which Group 2 owns. Image publishing is
also out of scope: every repo in the org already publishes its own image (section 14).

## 3. Principles

- **One source of truth.** This repo starts from `COMPOSE DEFO`, which already has no `dev-mailbox`
  or `echo-service`. Everything else is an override of it or is generated from it. `COMPOSE DEFO`'s
  `.env` seeds local `.env` files (test environment) and is never committed: `.gitignore` covers it.
- **Nothing assumed.** The compose only declares what exists. No commented-out slots, no placeholder
  images. A micro exists when it is in the registry. The org has `tpi-accounting` and no
  `tpi-bank` or `tpi-inventory`, unlike `COMPOSE DEFO`. None of them gets an entry until it is onboarded.
- **Short YAML, long Markdown.** A compose comment is one line and only for a non-obvious rule.
  Explanations go in `docs/`.
- **Configuration, not code.** The allowlist, the scope catalog and the list of micros are data.

## 4. Repository layout

```
tpi-system-compose/
  docker-compose.yml          # base: whole platform, secrets from .env
  docker-compose.mesh.yml     # server override: Tailscale node, no published ports
  docker-compose.vault.yml    # server override: Vault Agents (needs mesh)
  .env.example                # flow A
  .env.server.example         # server
  registry/
    services.yml              # platform services + micros (the only file edited when onboarding)
    generated/                # output of render-registry.sh, committed
  scripts/
    render-registry.sh
    ci-verify.sh
    verify-onboarding.sh
    seed-service-client-v2.sh # ported from tpi-compose PR #10, takes --team
    vault-*.sh                # ported from tpi-compose PR #10
    lib/vault.sh              # sourced by the Vault scripts
  vault/                      # server, agents, policies, tls (from PR #10, minus dev-mailbox)
  team/                       # the template a team runs (section 8)
    db/mysql.yml  db/postgres.yml
  skills/                     # integrate-micro-gateway, levantar-micro (section 12)
  nginx/  monitoring/
  docs/
    flows.md  onboarding.md  mesh.md  observability.md  databases.md  kafka-contract.md  vault-*.md
  .github/
    ISSUE_TEMPLATE/onboarding.yml
    workflows/{branching-name-check,verify,onboarding}.yml
  config/                     # non-secret tunables per app, committed
```

## 5. The registry: `registry/services.yml`

Two blocks. `platform:` lists services that live in the base compose and still take part in the
allowlist and the scope catalog. `services:` lists the micros.

```yaml
platform:
  users-service:
    segment: users
    offers: [users.profile.read]
    account_exempt: /api/users/**   # activation, login and onboarding (DEC-23)
    # (no top-level `tailnet` field: Prometheus discovers remote micros through Eureka directly,
    # with no DNS suffix involved — see deviation 1)

services:
  course-service:                              # name it registers with in Eureka
    image: ghcr.io/2026-p4-be/tpi-course:1.0.0 # optional: who runs it in flow A (see below)
    segment: course                            # its URLs: /api/course/**
    port: 8090                                 # app port; port + 1 is reserved for management
    team: cursos                               # its Vault space: secret/tpi/cursos/
    database: postgres                         # mysql | postgres | none (detected from pom.xml)
    offers: [course.enrollment.read]           # scopes others ask for to call it
    needs:  [users.profile.read]               # scopes it asks for to call others
```

This example passes validation: `users.profile.read` is offered by a platform entry.

- `platform:` entries contribute to the allowlist and the catalog and are never emitted as services.
  `api-gateway` is not listed: the gateway refuses to route to itself.
- `image` absent means the micro runs from a team compose (section 8) or remotely. The render still
  gives it its network, allowlist entry and catalog entries, but emits no service.
- `image` follows `ghcr.io/2026-p4-be/<repo>:<version>` once the repo is on `main`. Until then any
  image works, including a personal one. The name is taken as written, typos included.
- `segment` must equal `serviceId.lower().replace("-service", "")` (a global replace, matching
  `GatewayRoutingProperties`). The gateway derives the route from the serviceId, not from the
  registry, so a mismatched segment would pass a naive check and answer 404. The field stays because
  it shows the URL at a glance; the render rejects any mismatch.
- Optional `account_exempt` (both blocks). A prefix that accounts without full access may still reach.
  `users-service` carries `/api/users/**`, the gateway's own default. A micro only sets it when it has
  its own onboarding. The render emits `GATEWAY_ACCOUNT_EXEMPT` as the list of all prefixes, and omits
  the variable if the list is empty, so the gateway default stays.
- Optional `metrics: false`: no Prometheus labels or targets for it. `port + 1` stays reserved but is
  not required to exist.

`render-registry.sh` validates the file. Names, segments and ports must be unique, and so must
`port + 1`. Every scope in `needs` must be in some `offers`. `team` must be set for every micro. A micro
cannot reach `mysql` or `tpi-data` by construction: the schema has no network or database-host field,
and the render builds `DB_URL` itself. Then it writes `registry/generated/`:

| Output | Content | Used by |
|---|---|---|
| `platform.env` | `GATEWAY_ALLOWLIST` (platform + micros), `GATEWAY_ACCOUNT_EXEMPT` (all `account_exempt`), `USERS_SCOPE_CATALOG` (all `offers`, `scope:serviceId`) | `env_file:` of `api-gateway` and `users-service` |
| `micros.yml` | network `tpi-<segment>` with explicit `name:`, gateway/eureka/prometheus in it; the micro service and its database when `image` is set | flow A |
| `clients.txt` | `<serviceId> <team> <scope,scope>` per client, optionally followed by `organization_assert=<compact JSON>` | `seed-service-client-v2.sh` and the Users organization assertion loader |

No file is generated for remote micros' Prometheus targets: they are discovered directly through
Eureka, with no DNS suffix involved (deviation 1).

Generated files are committed, so every onboarding PR shows its effect as a diff. A change in
`platform.env` recreates `api-gateway` and `users-service` on the next `docker compose up -d`: Compose
hashes the `env_file` content (checked on Compose v5.5.1).

`render-registry.sh --check` renders into a temporary directory and diffs against the committed
`generated/`. It fails on any difference and writes nothing.

## 6. Composes: base plus overrides

Compose reads `COMPOSE_FILE`, `COMPOSE_PROJECT_NAME` and `COMPOSE_PROFILES` from `.env`, so each
machine types plain `docker compose up`. Requires Compose ≥ 2.24 (`!reset`).

| Machine | `COMPOSE_FILE` | `COMPOSE_PROFILES` | Env template |
|---|---|---|---|
| PC, flow A | `docker-compose.yml:registry/generated/micros.yml` | `kafka` | `.env.example` |
| Server | `docker-compose.yml:docker-compose.mesh.yml` | `kafka` until Group 2 runs their broker | `.env.server.example` |
| Server with Vault | `docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml` | same | `.env.server.example` |

The server does not load `micros.yml`: its micros are remote.

**Who defines each network.** The base defines the platform networks, and the render only defines
micro networks:
- `tpi-front` (nginx, webapp), `tpi-edge` (nginx, gateway), `tpi-data` (mysql, redis, users-service,
  gateway), `tpi-monitoring` (prometheus, grafana).
- `tpi-users` (users-service, gateway, eureka, prometheus), for the platform entry. The render never
  emits a network for `platform:` entries.
- In flow A, `micros.yml` adds `tpi-<segment>` per micro and puts gateway, eureka and prometheus in it.

So base + mesh resolves every network without `micros.yml`. Server project name: `tpi-plataforma`,
the current one, so the existing volumes are kept.

### 6.1 Base (`docker-compose.yml`)

nginx, webapp, eureka, mysql, redis, users-service, api-gateway, prometheus, grafana, and the Kafka
broker per Group 2's contract (`event-bus`, profile `kafka`, section 10). Secrets come from `.env`.
Images pinned, including `eureka` (today `:latest`).

**Published ports bind to `127.0.0.1`**: nginx `3000`, eureka `8761` (for a micro run from the IDE),
prometheus `9090`, grafana `3001`. Flow A needs nothing more, since the browser and the IDE are on the
same PC.

**Healthchecks work on distroless images.** Every BE image in the org is
`gcr.io/distroless/java21-debian12:nonroot`, with no shell and no `wget`. So the `CMD-SHELL wget …`
healthchecks of `COMPOSE DEFO` cannot run, and every `service_healthy` chain (nginx → gateway → users)
never starts. Instead:
- A one-shot `hc-tools` (`busybox:1.37-musl`, statically linked) copies `busybox` into a volume `hc`.
- Every Spring service mounts `hc:/hc:ro` and depends on `hc-tools: service_completed_successfully`.
- Healthcheck in exec form:
  `["CMD", "/hc/busybox", "wget", "-q", "--spider", "http://127.0.0.1:<port+1>/actuator/health/readiness"]`.
  Readiness answers 503 until the service is ready, and `wget` exits 1 on it.

Checked locally: `sh` does not exist in the image, and the volume's busybox runs as `nonroot`
(exit 0 on 200, exit 1 on 404). The same applies to `micros.yml` and `team/`. No team has to touch its
Dockerfile.

**App configuration.** Secrets go in `.env`. Non-secret tunables (rate limits, breaker, timeouts,
trusted proxies) go in committed `config/api-gateway.env` and `config/users-service.env`, loaded with
`env_file: {path: …, required: false}`. `COMPOSE DEFO` never passed 15 variables that the apps read
(for example `GATEWAY_TRUSTED_PROXIES`, `GATEWAY_ACCOUNT_EXEMPT`, `ADMIN_BREAKGLASS_SECRET_HASH`,
`GATEWAY_TIMEOUT`), so its `.env` values for them were silently ignored and the apps ran on defaults.

**webapp** comes from `2026-P4-FE/2026-PIV-TPI-FE`. Its `release.yml` publishes
`ghcr.io/2026-p4-fe/2026-piv-tpi-fe/frontend:v<version>` when a `release/*` PR merges into `main`.
`main` exists since 2026-09-21, with no tag or image yet. The container serves on `80` (not the
`4200` in `COMPOSE DEFO`) and has no `/healthz`, so the healthcheck probes `/`. Two problems on their
side go to the FE team as an issue:
- The image name uses `${{ github.repository }}` as is. Docker rejects uppercase, so the first release
  fails at `docker build`.
- Their `nginx.conf` has `proxy_pass http://api-gateway:8080/api/` with a literal host. nginx resolves
  it at startup, and the webapp only lives in `tpi-front`, so the container does not start. The block
  has to go: the edge nginx already routes `/api/`.

Until then, `WEBAPP_IMAGE` can point at a personal build.

**Prometheus discovers by labels.** `monitoring/prometheus.yml` has two jobs. Both are new: the
label-driven job was drafted in the observability handoff and is not in any repo.
- `docker-labels`: `docker_sd` with `match_first_network: false` (otherwise only the alphabetically
  first network is seen and targets are dropped). It keeps containers with
  `prometheus.scrape="true"`, takes `job` from the container name, sets `__address__` to
  `<container>:<prometheus.port>`, and uses `prometheus.path` if set. It drops targets on networks
  Prometheus is not on (`tpi-data`, `tpi-front`, `tpi-edge`). The ones left resolve to the same
  address and collapse.
- `eureka`: for remote micros, discovered directly through Eureka (deviation 1) — needs the
  instance's `management.port` metadata, or there is nothing to scrape and no false `DOWN` target.
- `files`: `file_sd` over `monitoring/targets/{local,server}/*.json`, for the gateway's static
  target on the server (section 6.2).

`container_name` = `serviceId` everywhere, so the Grafana `job` selector shows the same name local or
remote.

**Observability contract: metrics plus trace id in logs.** The platform scrapes Prometheus and
nothing else. `users-service` and `api-gateway` create traces (`micrometer-tracing-bridge-otel`), and
the trace id is logged and propagated through `traceparent`, but no span is exported. Micros leave
`OTEL_EXPORTER_OTLP_ENDPOINT` empty. A collector plus a trace backend can come later as one more
override.

### 6.2 Mesh override (`docker-compose.mesh.yml`)

This is a move of what runs on `tpi-plataforma` today (Tailscale `v1.102.3`, healthy):

- `tailscale` sidecar: kernel mode, state volume, `--advertise-tags=tag:plataforma`, healthcheck. It
  joins `tpi-edge`, `tpi-data`, `tpi-users` and `tpi-monitoring`, with alias `api-gateway` on
  `tpi-edge` and `tpi-users` and alias `prometheus` on `tpi-monitoring`. Everything that moves into its
  namespace (gateway, prometheus, Vault Agents) sees exactly those networks.
- `api-gateway`: `network_mode: service:tailscale`, `networks: !reset null`.
- `prometheus`: also in the sidecar namespace, to reach remote micros' management ports. It sees
  `users-service` through `tpi-users`. The gateway shares its namespace and has no network of its
  own, so it is scraped as a static target `127.0.0.1:8081` (`job=api-gateway`), from
  `monitoring/targets/server/gateway.json`. The base mounts `monitoring/targets/local/` (an empty
  `[]`) at the same container path, and the mesh override replaces it with `targets/server/`: Compose
  merges volumes by mount target, so there is exactly one `file_sd` source at a time, never both.
  Grafana reaches Prometheus through the sidecar's `prometheus` alias.
- **`ports: !reset []` on every service that publishes in the base.** The server publishes no host
  port. The only way in is the tailnet (checked: `!reset` drops `ports` and single `environment`
  keys, Compose v5.5.1).
- `tailscale-serve` one-shot: tailnet `:80 → nginx`, `:8761 → eureka`, nothing else (no `:8082`).
- Grafana is served by nginx at `/grafana/`, so it needs no extra ACL port. It requires
  `GRAFANA_ADMIN_PASSWORD` (`:?` in the override): no `admin` default, because it is reachable from
  the tailnet through that path.
- `TS_EXTRA_ARGS` stays empty, as in the current `tpi-deploy`, which is proven: the tagged auth key
  already assigns `tag:plataforma`.

### 6.3 Vault override (`docker-compose.vault.yml`)

This ports `tpi-deploy` `feature/vault` and the Vault part of `tpi-compose` PR #10, following
`HANDOFF-mover-vault-al-servidor.md`:

- Agents `vault-agent-users`, `vault-agent-mysql`, `vault-agent-grafana` sit in the `tailscale`
  namespace, and reach `https://tpi-vault:8200` by MagicDNS. That is why the override requires mesh.
- mysql → `MYSQL_ROOT_PASSWORD_FILE`. grafana → `GF_SECURITY_ADMIN_PASSWORD__FILE`. users-service →
  Config Tree (`/run/secrets/config/`). Its password variables are removed with
  `environment: {DB_PASSWORD: !reset null, ADMIN_BOOTSTRAP_PASSWORD: !reset null}`, because
  environment variables win over Config Tree.
- The Vault server is a separate project (`tpi-vault`) under `vault/server/`, with its own `tag:vault`
  sidecar.
- **Teams read Vault as a properties file, not through `load-env.sh`.** PR #10's team pattern starts
  the micro with `/bin/sh load-env.sh`, and distroless images have no shell. The Agent keeps rendering
  `secret/tpi/<team>/env` into `/run/secrets/app.env`, unchanged from PR #10: a template stanza has one
  static destination, so it cannot fan out a dynamic map into one file per key. The micro imports
  `spring.config.import: optional:file:/run/secrets/app.env[.properties]`. A plain `KEY=value` line
  parses as a property. Two rules, in `docs/vault-teams.md`:
  - Keys are read through `${KEY}` placeholders in `application.yml`. A properties file is not the
    environment: `SPRING_PROFILES_ACTIVE=prod` does not bind to `spring.profiles.active`. To set a Spring
    property directly, store the canonical name (`spring.profiles.active`).
  - A backslash in a value must be doubled.

  JVM options are not secrets: they go in the compose as `JAVA_TOOL_OPTIONS`, which the JVM reads on
  its own.

### 6.4 Micro databases

Teams choose MySQL or Postgres, and both get the same treatment. A third engine is a PR to the
templates.

- **One template per engine**, `team/db/{mysql,postgres}.yml`, used by `team/` and read by the render
  for flow A. A database is never defined twice.
- **Pinned majors:** `mysql:8.4`, `postgres:16-alpine`. A Postgres major upgrade on an existing volume
  does not start without a dump and restore.
- **Same contract for the micro:** database = user = `<segment>`. The micro gets `DB_URL`, `DB_USER`
  and `DB_PASSWORD`, never root.
- **Passwords:** flow A reads `<SEGMENT>_DB_PASSWORD` from `.env` (the render lists them in
  `.env.example`). With Vault, the team stores `DB_PASSWORD` in `secret/tpi/<team>/env`. The Agent
  template gets one fixed extra stanza that writes that single key to `/run/secrets/db/password`, in a
  volume the database container also mounts (`MYSQL_PASSWORD_FILE` / `POSTGRES_PASSWORD_FILE`). The
  micro reads the same key from `app.env`. MySQL gets `MYSQL_RANDOM_ROOT_PASSWORD=yes`, because the
  micro never uses root. MySQL applies the password only when it creates the volume.
- **Memory:** MySQL runs with `--performance-schema=OFF` and a small buffer pool, limit 512M. Postgres
  gets 256M.
- **Network:** in flow A, `tpi-<segment>-db` holds only the micro and its database. In `team/`, the
  database is on a network the sidecar joins, never inside the sidecar's namespace, where it would
  listen on the tailnet IP within reach of `plataforma → microservicio ip:["*"]`. No `ports:`.
- **Detected, not asked:** `integrate-micro-gateway` reads the JDBC driver in `pom.xml`.
- **Schema is the team's:** the platform hands over an empty database, and migrations belong to the
  micro.

## 7. DNS in the mesh (team side)

The sidecar gets `dns: [100.100.100.100]`. No `resolv.conf` is mounted. Checked locally
(Engine 29.8.1, Compose v5.5.1): a container with `network_mode: service:<sidecar>` gets Docker's
embedded resolver (`127.0.0.11`). It resolves Docker names (the database), and it forwards every other
name to the sidecar's `dns:` servers. With an unreachable upstream, external names fail and `db` still
resolves.

**Checked against the real server** (2026-09-22, real `tag:microservicio` key, tailnet IP
`100.127.171.113`, real MagicDNS): the forward reaches `100.100.100.100` from inside the namespace,
resolving both the platform's FQDN and the database's Docker-local name from the same
`/etc/resolv.conf`. The default search domain is empty, so every tailnet name is written as an FQDN
(`tpi-plataforma.tail767776.ts.net`). No fallback needed. Full results: `docs/mesh.md`.

The same run found a real bug independent of DNS: the daemon rejects `expose:` together with
`network_mode: service:`, and the micro's `expose:` (inherited from the base) had not been reset in
either mesh override. Fixed in both `docker-compose.mesh.yml` and `team/docker-compose.mesh.yml`.
`docker compose config` never caught it — it only merges YAML, and the daemon only rejects the
combination at container creation.

## 8. Team template: `team/`

What a team runs on its own machine. Eight keys, and no Tailscale knowledge. Four come from
`tpi-integration.yml` (`SERVICE_ID`, `SEGMENT`, `PORT`, `DATABASE`), one has a default
(`BUILD_CONTEXT=../..`), and three are secrets the team enters (`TS_AUTHKEY` for mesh,
`DB_PASSWORD`, `APP_CLIENT_SECRET`). `levantar-micro` fills the first five.

```env
SERVICE_ID=course-service
SEGMENT=course
PORT=8090
DATABASE=postgres
BUILD_CONTEXT=../..
TS_AUTHKEY=            # mesh only; reusable key with tag:microservicio
DB_PASSWORD=
APP_CLIENT_SECRET=
```

| Command | What happens |
|---|---|
| `./up.sh local` | joins network `tpi-<segment>` of a flow-A platform on the same PC |
| `./up.sh mesh` | adds the sidecar and points at `tpi-plataforma` over the tailnet |
| `./verify.sh <local\|mesh>` | green/red checks with the next action spelled out |

A team's Vault Agent in the sidecar namespace is deferred to phase 2, together with the Vault
override (section 6.3).

**Local mode needs the micro in the local registry.** In its local clone of `tpi-system-compose`
(throwaway, never pushed), the team makes sure its entry exists **without `image`**, runs
`./scripts/render-registry.sh` and then `docker compose up -d`. That creates `tpi-<segment>` with an
explicit name, so another Compose project can join it. It also puts the micro in the allowlist and puts
Prometheus on that network, so the labels are scraped. Without `image`, the platform emits no container
for that micro, so a later `docker compose up -d` never recreates it over the team's dev build.
`./up.sh local` checks this and stops with the exact edit if the entry is missing or still has an
`image`. The gateway needs no feature for any of this. Section 11 still holds: the shared registry only
changes through onboarding PRs.

One sidecar per micro (`TS_HOSTNAME=${SERVICE_ID}`), with `--advertise-tags=tag:microservicio`. The old
skill says `tag:micros`, and the tailnet ACL uses `tag:microservicio`. Built in, not configurable:
- `container_name` = `SERVICE_ID` and the `prometheus.*` labels;
- in the micro's `application.yml` (written by `integrate-micro-gateway`),
  `spring.cloud.inetutils.preferred-networks: ["100."]` — a Spring Cloud property, so Eureka gets the
  tailnet IP — and `eureka.instance.instance-id: ${APP_INSTANCE_ID:${spring.application.name}:${server.port}}`.
  A replica needs its own sidecar and its own `APP_INSTANCE_ID`, or the two overwrite each other in Eureka;
- the `/hc` healthcheck of 6.1;
- sidecar state volume, healthcheck + `service_healthy`, image `v1.102.3`;
- JWKS through `:8080/.well-known/jwks.json`;
- Kafka at `tpi-plataforma.tail767776.ts.net:9092` in mesh mode.

## 9. Scope catalog as configuration

`ScopeCatalog` becomes a `@ConfigurationProperties("users.scopes")` bean fed by
`USERS_SCOPE_CATALOG=scope:audience,...`. It has one consumer, `ServiceClientService`, and fails at
startup on a malformed or empty catalog. It is still closed and auditable, now declared in the
registry.

Until `users-service` supports it, the variable is ignored and the hardcoded catalog
(`users.profile.read`) keeps working. Compose work is not blocked by this change. It is only
required before the first micro that offers a scope of its own.

## 10. Kafka and notifications (Group 2)

Group 2 owns the broker and the notifications micro (`2w3412244PASTRAN/Chat-y-notificaciones-Grupo-2`,
likely moving to `2026-P4-BE/tpi-notifications`). `docs/kafka-contract.md` states what the platform
expects:

- Broker `event-bus` (`apache/kafka:4.1.0` today), topics per domain as in their
  `KAFKA_EVENT_STANDARD.md`.
- **Remote clients need a tailnet listener.** The platform serves Kafka through its existing Tailscale
  node and advertises `tpi-plataforma.tail767776.ts.net:9092`. The ACL already opens only `9092`.
- Same-host clients (users-service on the server) use `event-bus:29092` over an external network
  `tpi-kafka`.
- The platform keeps `COMPOSE_PROFILES=kafka` until Group 2 runs a replacement broker with a resolvable
  bootstrap host.
- No authentication on the broker, so the ACL is its only protection. Their compose publishes `5432`
  and `9092` on the host. Those should go.

The notifications micro is onboarded through the registry like any other.

## 11. Onboarding flow

```
team: integrate-micro-gateway ─► tpi-integration.yml ─► gh issue create (by the skill)
                                                                │
Action: parse + validate + render ─► PR feature/onboard-course-service → develop
                                                                │
Identity: review, merge ─► next release/* to main ─► run the steps in the PR body on the server
```

1. The skill writes `tpi-integration.yml` (exactly one registry block) and opens the issue with the
   onboarding template. The team never edits the shared registry (a local clone for `./up.sh local`
   is theirs to change and discard).
2. The Action parses the YAML block as data, validates it with the render's rules, and opens the PR
   with the entry and the regenerated files. On failure it comments on the issue. Permissions:
   `contents: write`, `pull-requests: write`, `issues: write`.
3. The PR body carries the server steps for that micro:

   ```
   1. git pull
   2. ./scripts/seed-service-client-v2.sh --team cursos course-service users.profile.read
   3. ./scripts/vault-onboard-team.sh cursos <members>    # first micro of the team only
   4. docker compose up -d                                 # platform.env changed: recreates gateway and users
   5. ./scripts/verify-onboarding.sh course-service
   ```

   `--team` makes the client secret land in `secret/tpi/shared/clients/<team>`, the path the team's
   policy can read. Today the script derives the path from the `clientId` (`course`), which does not
   match `team-cursos`. Before Vault is on the server, step 2 uses `--legacy-print` and the secret goes
   by a private channel, the only DM left.

The ACL needs no change per micro.

**Branching** follows the org flow. Onboarding PRs are `feature/onboard-<serviceId>` → `develop` and
reach the server with the next `release/*` → `main`. An onboarding that cannot wait goes as
`hotfix/onboard-<serviceId>` → `main`, and is merged back into `develop`.

**Workflows triggered by `issues` run from the default branch.** `onboarding.yml` only works once it
is on the default branch. Two ways, in order of preference:
- an admin sets `develop` as the default branch (as the FE repo does);
- or the first `release/*` to `main` ships early, with just the scaffold and the workflow.

## 12. Skills and template: where they live, how teams get them

Everything a team consumes is versioned in this repo, so one version covers compose, template and
skills:

- `team/` and `skills/` live here. A team gets them through the `levantar-micro` skill. The skill
  copies `team/` from `main` into the micro's repo under `.tpi/platform/`, with a `VERSION` file (the
  commit sha). `verify.sh` warns when that sha is behind `main`.
- Skills install from `skills/<name>` (documented in `docs/onboarding.md`). The repo is private, and
  org members can read it.

| Skill | Change |
|---|---|
| `integrate-micro-gateway` | moves into `skills/`. New last step: write `tpi-integration.yml` (engine detected from `pom.xml`) and open the issue. Its templates gain `micrometer-registry-prometheus`, `prometheus` in `exposure.include`, `permitAll` for `/actuator/prometheus`, `preferred-networks` and a fixed `instance-id`. It references `seed-service-client-v2.sh`, and drops `networks: [tpi-platform]` in favor of the template |
| `vincular-tailscale-mesh` | replaced by `levantar-micro`: copy `team/`, fill `.env`, run `up.sh` and `verify.sh`. Its sidecar template and Eureka settings go into `team/`. Its hard rules and its anti-pattern table go into `docs/mesh.md`. `scripts/verificar-mesh.sh` becomes the base of `verify.sh`: positive control before every negative, `ipAddr` in Eureka against the current IP, and ingress tested through the gateway. Replaced: the `resolv.conf` with two nameservers (case B, which depends on the libc resolver) gives way to section 7. `tag:micros` becomes `tag:microservicio`, and the `wget` healthcheck becomes `/hc` |
| `integrar-con-observabilidad` | folded into the two above. Its troubleshooting table goes to `docs/observability.md`, corrected: in the mesh the management port is reachable by `tag:plataforma` on purpose, and the ACL protects it, not the Docker network |

## 13. ACL notes

- `plataforma → microservicio ip:["*"]` stays. The only `tag:plataforma` node is the server.
  Prometheus needs each micro's management port, and ports differ per micro.
- `tag:tpi` has no owners and no grants. If no machine carries it, delete it.
- No `microservicio → microservicio` rule, unchanged.

## 14. Phases, repos and order

Where each change lands:

| Change | Repo | Branch |
|---|---|---|
| compose, registry, template, skills, docs, workflows | `2026-P4-BE/tpi-system-compose` | `feature/*` → `develop` |
| `ScopeCatalog` to configuration | `2026-P4-BE/tpi-users` | issue [#14](https://github.com/2026-P4-BE/tpi-users/issues/14), open |
| Config Tree for passwords (content of old PR #26) | `2026-P4-BE/tpi-users` | issue [#15](https://github.com/2026-P4-BE/tpi-users/issues/15), **still open** — see note below |
| Vault server, agents, scripts (content of old PR #10) | `2026-P4-BE/tpi-system-compose` | `feature/vault-server` → `develop` |
| FE image name and `proxy_pass` | `2026-P4-FE/2026-PIV-TPI-FE` | issue to the FE team, not opened yet |

Old PRs #26 (`421648-1W3-Sanchez-German-Manuel/users`) and #10
(`421648-1W3-Sanchez-German-Manuel/tpi-compose`) were merged to their repos' `main` on 2026-09-22 —
that is the exact source `feature/vault-server` ported from. Their images
(`ghcr.io/412061-ibazeta/tpi-*:20260922-6366971`) already have Config Tree, and that build is what
the real production server runs Vault against today (see `docs/vault.md`). **Issue #15 stays open**
regardless: those are the pre-migration repos, kept alive as a personal-image source (phase 1's own
fallback, section above). `2026-P4-BE/tpi-users`, the actual org migration target, still does not
have Config Tree — confirmed by reading its `application.yml` directly. #15 is what ports it there,
needed once phase 1 switches off Ibazeta's images. #14 (`ScopeCatalog`) is untouched by any of this.

| Phase | Content | Depends on |
|---|---|---|
| 0 | base from `COMPOSE DEFO`, label-driven Prometheus, registry + render, `team/`, `skills/`, docs, CI, issue template + Action; the real-sidecar DNS check | `develop` in the repo |
| 1 | the server moves from `tpi-deploy` to this repo (base + mesh, same project and volumes), with observability | org migration of `tpi-users` and `tpi-api-gateway` finished and released to `main`, or personal images of both meanwhile (already the case: `20260922-6366971`) |
| 2 | Vault override and `vault/server/` — implemented and verified against a local Vault (`docs/vault.md`, "Verified"); also independently proven on the real production server, but through `tpi-deploy`, not this repo | none, for the personal-image path. `tpi-users#15` only once phase 1 moves off it |

Separate track: `ScopeCatalog` in `tpi-users` (`tpi-users#14`), needed before the first micro that
offers its own scope — already true today (`market.catalog.read` is a hand-added entry).

The org migration (`feature/migracion-parte-*`; the org `develop` has 37 source files against about 180 in
the old `users`) is the real dependency of phase 1, and it is sized by whoever runs it, not here.

### Images

Every BE repo in the org has the same `build-and-push.yml`. On every push to `main` it publishes
`ghcr.io/2026-p4-be/<repo>:<version>`, `:<short-sha>` and `:latest`, and posts to Discord. The
version comes from `pom.xml`, and the registry pins it. Before a repo reaches `main`, its entry can
point at a personal image. The packages are private: flow A needs `docker login ghcr.io` with
`read:packages`.

## 15. Testing

- CI (`verify.yml` → `scripts/ci-verify.sh`, on PRs to `develop`, `main`, `release/**`):
  `docker compose config -q` per row of the table in section 6, each with its env template, plus
  `render-registry.sh --check`. There is no `build-and-push.yml`, since this repo publishes no image.
- `render-registry.sh`: golden-file tests for a valid register, a duplicate port (also `port + 1`), a
  scope nobody offers, a platform-only scope, `GATEWAY_ACCOUNT_EXEMPT` containing `/api/users/**`,
  and a micro without `image` (network and allowlist, no service).
- Server layering: `docker compose config` resolves every network with no `micros.yml`.
- Prometheus, flow A: `/targets` shows `api-gateway`, `users-service` and a sample micro `UP` with
  `job` = `serviceId`, none twice.
- Server layering: `docker compose config` shows no `ports:` on any service.
- Distroless: `users-service` and `api-gateway` from org images reach `healthy` through `/hc`, and
  nginx starts after them.
- `tpi-users`: `ScopeCatalog` properties test (valid, malformed, empty).
- End to end, flow A: one sample micro in the registry, then `team/up.sh local` +
  `team/verify.sh local` and the round-trip script of `integrate-micro-gateway`.
- Team template: `./up.sh mesh` from a second machine against the server, then `verify.sh`. It checks
  that Eureka shows the current `100.x`, that JWKS goes through `:8080`, that `:8082` is closed, and
  that the database resolves by name.

**Status (phase 0 implementation):** run and passing — the CI layerings, all unit tests (34), the
flow A smoke test (`scripts/smoke-flow-a.sh`, including Prometheus and distroless healthchecks),
`verify-onboarding.sh` against a real `users-service`, and the team-template mesh mode against the
real production server (real `tag:microservicio` key: DNS forward, ACL, and the Eureka-based
Prometheus job against the real registry — see `docs/mesh.md`, "Verified"). That run also found and
fixed a real `expose:`/`network_mode` conflict in both mesh overrides.

Also run: a real Spring Boot micro (`ping-service`, built from the `integrate-micro-gateway`
templates verbatim, throwaway) through `team/up.sh local` and `team/verify.sh local` against a real
flow-A platform — full pipeline, all green: build, Eureka registration, JWKS canary through the
gateway, and `/api/ping/public/ping` routed end to end. That run found and fixed two more real bugs
in `team/docker-compose.yml`, both specific to local mode (§8):
- Joining two bridge networks (the platform's and the internal one for a database) leaves Spring's
  IP selection for `prefer-ip-address` nondeterministic; it could announce the internal-only IP,
  unreachable from the gateway. Local mode now registers by hostname instead.
- `APP_INSTANCE_ID: ${APP_INSTANCE_ID:-}` set the container's env var to an explicit empty string,
  which Spring's `${VAR:default}` placeholder treats as *present*, not absent — so it never fell
  back to `<name>:<port>` and `instance-id` resolved to `""`. The fallback is now resolved in
  Compose itself.

**Also run, 2026-09-22, closing the three gaps that were still open after the first round**
(base + mesh together, a real mesh micro, Vault reached through the mesh — see `docs/mesh.md`,
"Verified", second entry, for the full detail):
- The server core (base + mesh, every service) brought up together with a namespace-sharing
  stand-in for `tailscale` (no real auth key needed, no risk of colliding with the real
  `tpi-plataforma` node): all healthy, a real HTTP request routed end to end through nginx →
  api-gateway → users-service, Prometheus measuring both `users-service` and `api-gateway` (the
  static target) with no duplicate.
- A real Spring micro (not a stand-in this time) through `team/up.sh mesh` against the real
  production server: healthy, registered in Eureka over the tailnet, every `verify.sh mesh` check
  green, the expected `404` (never onboarded) through the gateway. Found and fixed a third bug of
  the same `expose:` class: the daemon also rejects `hostname:` together with `network_mode:
  service:`, and the mesh override was not resetting it either.
- With the real Vault now on the tailnet, the same micro's sidecar reached `tpi-vault:8200` by
  MagicDNS (`initialized: true, sealed: false`) and was blocked on `:22`/`:8201`, exactly as the ACL
  declares — proving, for real, the transport half of `team/docker-compose.vault.yml`'s own
  `network_mode: service:mesh`.

**Also run, same day, closing all three remaining items above:**
- An *active* Eureka-discovered Prometheus target on the real server: a standalone Prometheus
  sharing the mesh sidecar's namespace, pointed at the real Eureka over the tailnet, scraped
  `ping-service` — `health: up` (`docs/mesh.md`, "Same day, closing the last two open items").
- The round-trip script of `integrate-micro-gateway`, against a real, freshly onboarded local
  registry entry: step 1 passed, step 3 failed with the server's own error naming the two scopes
  it can issue today — confirming, with a real error instead of an assumption, that this is
  blocked on `tpi-users#14` (ScopeCatalog to config) and nothing else.
- A team's Vault Agent authenticating with a real AppRole and rendering `app.env` while sharing a
  sidecar's namespace (`network_mode: service:<sidecar>`, the same shape as `network_mode:
  service:mesh`) — no real Tailscale key needed for this half; MagicDNS itself was already proven
  separately (`docs/vault.md`, "Also run, 2026-09-22"). Both halves of a team's Agent under mesh
  mode are now verified for real, just not yet in one single combined run.

## 16. Open decisions

None left in the design. The third review closed the account-exempt prefix, the team Agent format,
the platform networks and the database password under Vault. During implementation, the unused
top-level `tailnet` field was dropped from the registry schema (deviation 1 made it dead weight).

To confirm in phase 0, with a fallback already written: the MagicDNS forward from the sidecar
namespace (section 7).

Pending outside the design: create `develop` in the repo (ideally as the default branch), and open the
FE issue.

`branching-name-check.yml` stays byte-identical to the org's copy, Spanish PR comments included. It is
a shared org file, and its comments are read by the team.
