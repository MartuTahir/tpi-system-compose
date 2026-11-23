# Teacher Git launcher scripts at the edge

Status: **target contract; not implemented by Practical Challenge and not deployed yet.** The two
public routes below are the short form of the teacher local-Git flow. Practical Challenge owns
their implementation; this page owns what the nginx edge must do with them. Until the backend and
Gateway are released together, no environment serves these scripts.

## Routes

| Method | Route | Query |
| --- | --- | --- |
| `GET` | `/api/practical-challenge/public/teacher-git/clone.ps1` | `bootstrap_code=<one-use-code>` |
| `GET` | `/api/practical-challenge/public/teacher-git/clone.sh` | `bootstrap_code=<one-use-code>` |

They feed the short commands `irm '<script-url>' | iex` (Windows PowerShell 5.1/7) and
`curl -fsS '<script-url>' | bash` (macOS/Linux). Both scripts share the same one-use bootstrap and
five-minute window as the full inline commands. The `GET` only reads the bootstrap: it does not
consume or extend it, and it never returns the durable credential. The answer is UTF-8 plain text
with `Cache-Control: no-store` and `X-Content-Type-Options: nosniff`.

## What the edge does

`nginx/default.conf.template` (platform edge) and `team/front-nginx/default.conf` (local front)
each carry one location before `/api/`:

```nginx
location ~ "^/api(;[^/]*)?/practical-challenge(;[^/]*)?/public(;[^/]*)?/teacher-git(;[^/]*)?/clone\.(ps1|sh)(;[^/]*)?$" {
    proxy_pass http://api_gateway;                 # http://platform_edge in the local front
    include /etc/nginx/conf.d/proxy-common.inc;
    access_log off;
    error_log /dev/null;
    proxy_read_timeout 30s;
    proxy_send_timeout 30s;
}
```

- The original request target is forwarded unchanged, query included, so Practical Challenge reads
  the exact bootstrap. Status, body, content type, `no-store`, `nosniff` and request headers are
  preserved; the shared include still supplies the forwarding headers.
- Timeouts and body limits stay the ordinary `/api/` ones. No buffering, rewrite or redirect is
  introduced.
- The match is anchored to these two names. `clone.ps1/`, `clone.ps1.bak` and every other path keep
  the normal `/api/` behavior.
- Spring's MVC mapping accepts a semicolon matrix parameter (`;x=1`) on any segment, although the
  real HTTP entry point currently rejects such a request with `400` (that firewall is not widened
  here). The regex tolerates `;[^/]*` on each fixed segment and on the filename as conservative
  defence, so a mapping-level alias cannot leak the bootstrap if the firewall ever changes. Those
  fragments cannot cross a slash, so no unrelated route is matched; the test proves those aliases
  do not leak the bootstrap either. nginx already normalizes `%2E`, `%2F` and duplicate slashes
  before location matching, and the test covers them.

## Why the logs are disabled here and only here

The bootstrap is a query parameter, so the default access log records it inside `$request`, and an
upstream failure records the same request line in the error log even with `access_log off`. That is
a live one-use capability in logs, so both layers are dropped for exactly these two routes:

- `access_log off;` — same pattern the edge already uses for `/_s3/`, whose query carries a
  signature.
- `error_log /dev/null;` — nginx has no custom error-log format and `crit` still carries the request
  line (`no live upstreams ... request: "GET ..."`), so no severity is provably request-free. The
  accepted tradeoff is that these two routes lose their per-route nginx diagnostics; operators use
  upstream status and metrics instead. Every other path keeps its existing logs.

Limits outside this repository, not covered by the change:

- A TLS terminator or CDN in front (for example Cloudflare) can still log the full request URI.
  Its logging configuration must be reviewed separately; this page does not claim otherwise.
- Gateway and application logging are their own contracts. Today the Gateway logs the path without
  the query and Practical Challenge's request filter logs the URI without the query, but the edge
  test proves neither.
- The test proves nginx logging and transport with disposable fixtures. It does not prove a real
  deployment, TLS, a real desktop shell, Git Credential Manager or a real terminator.

## Verify

Needs Docker. Both tests are disposable and do not touch a running platform:

```sh
bash nginx/test/teacher-git-launcher-edge.sh   # new: two topologies, canary in the query
bash nginx/test/teacher-git-edge.sh            # existing: teacher Git transport/body limits
```

The launcher test starts each topology sequentially (nginx plus a socket-level echo, capped at
256 MiB / 0.5 CPU each), checks that path, query, method, status and headers cross the edge, forces
a deterministic `502` with an upstream socket destroy, and then reads the disposable container's
access and error streams. It fails if the harmless canary appears in either stream, and it proves
logging still works with a look-alike path.

The real Compose gate is `./scripts/ci-verify.sh` (layered `docker compose config -q`, registry
render, Python unit tests, shell template tests and the Docker suites). Neither teacher edge test is
wired into that script, so a complete candidate runs the three commands in sequence, one job at a
time, under the usual memory/CPU limits. Docker suites need PyYAML 6.0.2 importable; otherwise
`ci-verify.sh` skips part of the gate.

## Rollout

Merging is not deploying. Recreate the platform edge, and any local front that forwards the API,
with the new configuration before testing the two URLs. The backend routes, the Gateway allowlist
of `/api/*/public/**` and the Practical Challenge release must be deployed together.
