# Observability

## Contract

The platform scrapes Prometheus metrics and prints the trace id in every log line
(`traceId`/`spanId`/`requestId`, propagated through `traceparent`). It does not export spans: no
OTLP collector today. A micro leaves `OTEL_EXPORTER_OTLP_ENDPOINT` empty. A collector plus a trace
backend in Grafana can come later as one more override, without changing any other file.

Logs are collected from stdout into Loki and kept for 30 days (see [Logs](#logs)). A micro writes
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
- **Loki** (`monitoring/loki/loki.yml`) keeps 30 days (`retention_period: 720h`, enforced by the
  compactor) on the `loki-data` volume. It is never published: only Grafana and Alloy reach it.
- **Rotation**: every service logs with `json-file`, `10m` x 3 files. Alloy reads those files, so a
  container that is recreated keeps its history in Loki, not in `docker logs`.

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
pushes its lines there and they are stored as `env="remote"`; Loki itself is not on the tailnet. The ACL
must allow `tag:microservicio` to reach `tag:plataforma:3500`. Pushing from the team template is not
wired yet: until it is, only the platform's own containers (and the whole of flow A) are in Loki.

### Test

`bash monitoring/test/logs-pipeline.sh` runs the real Loki and Alloy configs against fake micros that
print each format, and checks labels, metadata, stack traces, token masking, the remote receiver and the
30-day retention. It needs Docker.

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
