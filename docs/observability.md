# Observability

## Contract

The platform scrapes Prometheus metrics and prints the trace id in every log line
(`traceId`/`spanId`/`requestId`, propagated through `traceparent`). It does not export spans: no
OTLP collector today. A micro leaves `OTEL_EXPORTER_OTLP_ENDPOINT` empty. A collector plus a trace
backend in Grafana can come later as one more override, without changing any other file.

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

Grafana is served at `http://localhost:3000/grafana/` (flow A) or
`http://tpi-plataforma.tail767776.ts.net/grafana/` (server), never on its own port.
