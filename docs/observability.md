# Observability

## Contract

The platform scrapes Prometheus metrics and prints the trace id in every log line
(`traceId`/`spanId`/`requestId`, propagated through `traceparent`). It does not export spans: no
OTLP collector today. A micro leaves `OTEL_EXPORTER_OTLP_ENDPOINT` empty. A collector plus a trace
backend in Grafana can come later as one more override, without changing any other file.

Logs are collected from stdout into Loki and kept for the last 24 hours, 72 for warnings and errors (see [Logs](#logs)). A micro writes
nothing special: it only has to keep the log line format below.

## How a micro opts in

Nothing to configure by hand. `integrate-micro-gateway` adds the actuator dependency, the management
port (`PORT + 1`), `micrometer-registry-prometheus`, `prometheus` in
`management.endpoints.web.exposure.include`, and `permitAll()` on `/actuator/prometheus`. The three
compose labels (`prometheus.scrape`, `prometheus.port`, `prometheus.path`) are written by the render
(`registry/generated/micros.yml`) or by the team template (`team/docker-compose.yml`) — a team never
writes them.

## How discovery works

`monitoring/prometheus.yml` has two real jobs:

- **`docker-labels`**: `docker_sd_configs` with `match_first_network: false` (the default `true` only
  sees the alphabetically first network of a multi-network container and drops every target). It
  keeps containers with `prometheus.scrape: "true"`, drops the platform-only networks
  (`tpi-data`, `tpi-front`, `tpi-edge`), and takes `job` from the container name.
- **`eureka`**: for remote micros. It reads Eureka directly, so it always has the current tailnet IP
  with no DNS involved. It needs the instance's `management.port` metadata
  (`eureka.instance.metadata-map.management.port`, already in the `integrate-micro-gateway` template)
  — without it there is nothing to scrape and no false `DOWN` target.

`container_name` = `serviceId` everywhere, so the Grafana `job` selector shows the same name whether
the micro runs locally or remotely.

**In the mesh, the management port is reachable by `tag:plataforma` on purpose**, so Prometheus can
scrape it over the tailnet. What protects it there is the ACL, not the Docker network — see
`docs/mesh.md`.

## Logs

```
container stdout -> Docker -> Alloy -> Loki -> Grafana (datasource "Loki")
```

- **Alloy** (`monitoring/alloy/platform.alloy`) tails every container of the machine it runs on through
  the Docker socket. One Alloy per Docker host, not per micro: it cannot read another machine's Docker.
- **Loki** (`monitoring/loki/loki.yml`) keeps the last 24 hours and enforces it with the compactor, on
  the `loki-data` volume. `INFO` lives 24 h; `WARN`, `ERROR` and lines without a level live 72 h (the
  default `retention_period: 72h`, with `INFO` overridden to `24h`), so an error from the day after a
  test is still there. `reject_old_samples_max_age` is `72h`: the longest retention, so a late
  `WARN` or `ERROR` is not rejected (an `INFO` between 24 and 72 h old is accepted and then removed by
  the compactor). 24 h is the shortest retention Loki allows. It is never published: only Grafana and
  Alloy reach it. The volume is created owned by the Loki user (uid 10001): no `chown` is needed.
- **Rotation**: every service logs with `json-file`, `10m` x 3 files. Alloy reads those files, so a
  container that is recreated keeps its history in Loki, not in `docker logs`. Without rotation,
  `docker logs` keeps everything since the container was created; with it, a noisy container keeps
  little (the gateway writes ~94 MB a day, so ~8 hours). Deploy Loki and Alloy **before** the rotation
  ([Rollout](#rollout)). On first start Alloy also reads what `docker logs` still holds, and Loki keeps
  only the last 72 h of it.

### Line format

A Spring micro prints `LEVEL [app,traceId,spanId,requestId]` (set `logging.pattern.level`).
Users adds `,organizationId`. Accounting prints `[traceId=.. spanId=.. requestId=..]` (Log4j2). Alloy
reads all three; a line that does not match is still stored, only without `level` and `traceId`.

### Labels

Only low-cardinality values are labels: `service` (the container name, as the Prometheus `job`),
`env` (`local`, `server` or `remote`) and `level`. `traceId`, `spanId`, `requestId` and
`organizationId` are structured metadata: filterable, never labels. A stack trace is one entry. A
`Bearer` token is replaced by `***` before it is stored.

### Querying

In Grafana, Explore, datasource Loki:

| To find | Query |
|---|---|
| A service | `{service="course-service"}` |
| Its errors | `{service="course-service", level="ERROR"}` |
| One request across services | `{env=~".+"} \| traceId="<32 hex>"` |
| By the id the gateway returned | `{env=~".+"} \| requestId="<X-Request-Id>"` |
| Errors per service | `sum by (service) (count_over_time({level="ERROR"}[5m]))` |

### Flow B

On the server, Alloy also listens on `:3500` and `tailscale serve` forwards that port. A remote micro
pushes its lines there and they are stored as `env="remote"` (or the `env` the sender names, see
[Second Docker host](#second-docker-host)); Loki itself is not on the tailnet. The ACL
must allow `tag:microservicio` to reach `tag:plataforma:3500`. Pushing from the team template is not
wired yet: until it is, only the platform's own containers (and the whole of flow A) are in Loki.

### Test

`bash monitoring/test/logs-pipeline.sh` runs the real Loki and Alloy configs against fake micros that
print each format, and checks labels, metadata, stack traces, token masking, the remote receiver and the
retention. It also runs `remote.alloy` against the receiver, as the second host does. It needs Docker.

### Second Docker host

`sv-tpi2` runs the other micros (`course-service`, `llm-service`, `accounting-service`,
`backoffice-service`, `community-service`, `market-service`, `sandbox-service`) from its own
directories, not from this compose, so the platform's Alloy cannot see them. An optional, standalone
Alloy there pushes their lines to the receiver of [Flow B](#flow-b). There is no Loki on that host.

| File | What |
|---|---|
| `docker-compose.logs-remote.yml` | One service, `alloy-logs`, project `tpi-logs`. **Not** in `COMPOSE_FILE`. |
| `monitoring/alloy/remote.alloy` | Tails the host's containers, labels `service` and `env`, joins stack traces, masks `Bearer`, pushes. Parsing and the `DEBUG`/`TRACE` drop stay in `platform.alloy`, once. |

| Variable | Default | Meaning |
|---|---|---|
| `LOGS_PUSH_URL` | required | `http://<platform tailnet name>:3500/loki/api/v1/push` |
| `LOGS_ENV` | `server2` | The `env` label of this host's lines |

Copy those two files to `sv-tpi2` (same relative paths) and start only that service:

```
LOGS_PUSH_URL=http://tpi-plataforma.tail767776.ts.net:3500/loki/api/v1/push \
  docker compose -p tpi-logs -f docker-compose.logs-remote.yml up -d
```

The names above match the Spring selector of `platform.alloy` (`.+-service.*`), so their lines get
`level` and `traceId`; bases, `mesh-*` and vault agents are collected untouched. In Grafana:
`{env="server2", service="course-service"}`. Requirements:

- On `sv-tpi`, `tailscale serve` forwards `:3500` to Alloy (the serve line in the mesh overrides).
- The Tailscale ACL lets the `sv-tpi2` node reach `tag:plataforma:3500`.
- The `alloy-logs` container must reach the tailnet. If `sv-tpi2` runs Tailscale on the host, use the
  node's tailnet IP in `LOGS_PUSH_URL` (a container may not resolve MagicDNS); if it only runs
  sidecars, attach `alloy-logs` to the sidecar's network namespace instead. Not checked from here.

Stop it with `docker compose -p tpi-logs -f docker-compose.logs-remote.yml down` (add `-v` to drop
its position file; it would then re-send what `docker logs` still holds, and Loki keeps 72 h of it).

## Rollout

Nothing here recreates a running container (only the one-shot `tailscale-serve`, in step b). Never run a global `docker compose up -d`; always name
the services and use `--no-deps`. Run from the platform checkout on `sv-tpi`.

**a. Loki and Alloy on `sv-tpi`** (additive: two new containers, two new volumes).

```
docker compose pull loki alloy
docker compose up -d --no-deps loki alloy
docker ps --filter name=loki --filter name=alloy      # both Up
docker exec grafana wget -qO- http://loki:3100/ready   # ready
docker compose restart grafana                         # reads the new Loki datasource (a restart, not a recreate)
```

Then in Grafana, Connections, Data sources, Loki, Test: it must say the data source is connected;
Explore `{service="api-gateway"}` shows lines.

**b. `sv-tpi2`** pushes. First publish `:3500` on the tailnet by re-running the one-shot that holds the
serve rules (`docker compose up -d --no-deps tailscale-serve`): it resets and re-adds all of them, so
`:80`, `:8761` and `:9092` blink for a second. Then follow [Second Docker host](#second-docker-host)
and check that `{env="server2"}` has lines in Explore.

**c. Rotation (optional, later).** The `logging: *logging` lines only apply to containers that are
created again, so they do nothing until each one is recreated. The ones that benefit are the noisy
ones: recreate the gateway alone (`docker compose up -d --no-deps api-gateway`) and look at the others
only if disk matters (`sv-tpi` has ~109 GB free; 94 MB a day is small). Do it one service at a time,
after step a has been running, so `docker logs` history is already in Loki.

**d. Rollback.**

| Step | Undo |
|---|---|
| a | `docker compose rm -sf loki alloy` (leaves every other container alone); `docker volume rm <project>_loki-data <project>_alloy-data` to drop the data; remove the serve line and re-run `tailscale-serve` |
| b | `docker compose -p tpi-logs -f docker-compose.logs-remote.yml down -v` on `sv-tpi2` |
| c | Recreate the service from the previous compose file; its `docker logs` start again from zero |

## Trust assumptions

`GATEWAY_TRUSTED_PROXIES` trusts `X-Forwarded-For` from any Docker bridge (`172.16.0.0/12`,
`192.168.0.0/16`). In flow A, a local micro container could in principle forge it and dodge the
per-IP rate limit — a development-only risk. On the server, micros arrive from `100.x`, which is not
in the trusted list, so their `X-Forwarded-For` is ignored.

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| Not in `/targets` | Missing `prometheus.scrape: "true"` label, or the container is on no network Prometheus shares |
| `DOWN`, 401 | Missing `permitAll()` on `/actuator/prometheus` |
| `DOWN`, 404 | Wrong `prometheus.path`, or `prometheus` missing from `exposure.include` |
| `DOWN`, connection refused | `prometheus.port` points at the app port instead of management |
| Remote micro never appears | Missing `management.port` in its Eureka metadata |
| Name looks wrong | `job` comes from the container name; without an explicit `container_name` Compose invents one |
| Running from an IDE | Not discovered: only Docker containers are seen |
| No logs of a service in Loki | The container runs on another machine (flow B) and nothing pushes its lines yet, or Alloy is down |
| Logs without `level` or `traceId` | The line does not follow the format above; the service name must also match `*-service`, `api-gateway` or `eureka` |
| Loki rejects lines (429) | A service is logging more than 4 MB/s; the limit is `ingestion_rate_mb` in `loki.yml` |

Grafana is served at `http://localhost:3000/grafana/` (flow A) or
`http://tpi-plataforma.tail767776.ts.net/grafana/` (server), never on its own port.
