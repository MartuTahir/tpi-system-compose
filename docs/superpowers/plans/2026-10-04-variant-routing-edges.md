# Variant Routing, Platform Edge and Observability Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** At the platform edge nginx, validate `X-Tpi-Variant`, turn a routing cookie into that header, and offer `POST /api/__variant/<hints>` (with the custom header `X-Tpi-Variant-Set: 1`) that sets the cookie; keep variant metrics out of the stable Prometheus `job`; add a rollout pre-flight; document the dev-server header in the front repo.

**Architecture:** Every browser, local or on the server, already reaches the gateway through the platform edge (`nginx/`, port 3000) via `/api/`, and the front edges forward `/api/` and the `Cookie` header untouched. So the whole selector lives in the one versioned nginx that all traffic crosses: header validation, cookie-to-header, and the cookie endpoint under `/api/__variant/` (an origin-relative path, so the cookie is stored for whatever origin the browser used). The front edges (`local-front/`, the sv-tpi front) need **no change**. Prometheus gets two relabel rules, and a Python script checks Eureka before the flag is turned on.

**Tech Stack:** nginx 1.27, Docker (disposable containers for the tests), Prometheus 3.13 and the Steeltoe Eureka server for the relabel test, Python 3.12 `unittest`, bash.

**Spec:** `docs/superpowers/specs/2026-10-04-variant-routing-design.md`, revision 4 (sections 3.2, 6, 7). **This plan changes the spec's front-edge design** (the cookie endpoint moves from the front edges to the platform edge); the spec is at revision 4. Index: `2026-10-04-variant-routing-plans.md`.

## Global Constraints

- Platform repo `2026-P4-BE/tpi-system-compose`: branch `feature/variant-edges` off `develop`; PR to `develop`; no direct push to `develop` or `main`, no force-push. Front repo `2026-P4-FE/2026-PIV-TPI-FE` (Task 5 only): branch `feature/variant-proxy-doc` off `develop` (gitflow allows only `feature/` and `fix/` prefixes), its own `AGENTS.md` applies (Conventional Commits only, no AI attribution, never run `ng build`, `npm run verify` before pushing).
- Everything in **English** (code, comments, commit messages) except user-facing copy and the front repo's Spanish `PROXY.md`. No `Co-Authored-By`, no "Generated with", no session id or tool URL in any commit message or PR text; re-read the message before every commit.
- This repo is configuration, not code: keep YAML short, a compose or nginx comment is one line and only for a non-obvious rule; explanations go in `docs/`.
- Header grammar (identical to the gateway): 1 to 5 hints separated by a bare comma, each `[a-z0-9]` with inner hyphens, 1 to 24 characters, lower case. The nginx regex is exactly
  `^[a-z0-9]([a-z0-9-]{0,22}[a-z0-9])?(,[a-z0-9]([a-z0-9-]{0,22}[a-z0-9])?){0,4}$`.
- A request with no `X-Tpi-Variant` header and no `tpi_variant` cookie must reach the upstream with exactly the header set it has today.
- The routing cookie is `tpi_variant`, `HttpOnly`, `SameSite=Lax`, `Max-Age=3600`, no `Secure` (the edges speak HTTP inside the tailnet). Only a `POST` that carries the header `X-Tpi-Variant-Set: 1` may set it (a link or a form cannot add a custom header, and a cross-site fetch would need a CORS preflight this nginx never answers); when the browser sends `Sec-Fetch-Site` it must be `same-origin`. Browsers send `Sec-Fetch-Site` only to https and localhost, so on the plain-HTTP tailnet edge it is usually absent and must not be required.
- Tests use disposable containers named `tpivariant-*`, clean up after themselves, never touch other containers, and publish a port only on `127.0.0.1` with a random host port.

## Review Focus

1. An invalid or duplicated `X-Tpi-Variant` never reaches the upstream and is flagged with `X-Tpi-Variant-Ignored: invalid` (an empty one is simply not forwarded); an invalid cookie is ignored silently (Task 1).
2. No-header, no-cookie traffic reaches the upstream with the original header set, and a request carrying `Cookie: fu_at=...` still delivers that cookie upstream (Task 1).
3. The cookie can be set only by a `POST` that carries `X-Tpi-Variant-Set: 1` and, when the browser sends `Sec-Fetch-Site`, says `same-origin`: a link or form (no custom header), a `none`, cross-site or same-site request, a `GET` and a wrong header value are all refused with no `Set-Cookie`, while a browser on plain HTTP (no `Sec-Fetch-Site`) still works; `clear` follows the same rule (Task 1).
4. Odd paths under `/api/__variant/` (spaces, upper case, `..`) never set a cookie, and `/api/__variant/...` never reaches the gateway (Task 1).
5. An instance that declares any hint, valid or not, never lands in the stable Prometheus `job`, and a multi-hint instance gets one `variant` value (Task 3).
6. The pre-flight fails when any instance has a non-blank `hint`, and tolerates Eureka's single-object JSON shapes (Task 4).

---

### Task 1: Platform edge: validate the header, map the cookie, serve the cookie endpoint

**Files:**
- Modify: `nginx/default.conf.template`
- Modify: `nginx/proxy-common.inc`
- Create: `nginx/test/echo.js` (copy of `docs/superpowers/plans/assets/variant-routing/echo.js`)
- Create: `nginx/test/variant-edge.sh`

**Interfaces:**
- Produces: `$tpi_variant_out` (explicit valid header, else valid cookie, else empty) which `proxy-common.inc` sends as `X-Tpi-Variant`; `$tpi_variant_state` (`""` or `"invalid"`, from the header only) which becomes `X-Tpi-Variant-Ignored`; `POST /api/__variant/<hints>` and any-method `/api/__variant/clear` (both need `X-Tpi-Variant-Set: 1`), and the read-only `GET /api/__variant/status`.

- [ ] **Step 1: Write the failing test**

```bash
mkdir -p nginx/test && cp docs/superpowers/plans/assets/variant-routing/echo.js nginx/test/echo.js
```
Create `nginx/test/variant-edge.sh`:

```bash
#!/usr/bin/env bash
# Platform edge: X-Tpi-Variant validation, cookie to header, and the same-origin cookie endpoint.
# Needs Docker; run from anywhere, it cds to the repo root.
set -euo pipefail
cd "$(dirname "$0")/../.."

NET="tpivariant-edge-$$"
cleanup() { docker rm -f "$NET-echo" "$NET-edge" >/dev/null 2>&1 || true; docker network rm "$NET" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker network create "$NET" >/dev/null
docker run -d --name "$NET-echo" --network "$NET" \
  --network-alias api-gateway --network-alias webapp --network-alias grafana \
  -v "$PWD/nginx/test/echo.js:/echo/echo.js:ro" node:22-alpine node /echo/echo.js >/dev/null
docker run -d --name "$NET-edge" --network "$NET" -p 127.0.0.1::3000 -e WEBAPP_PORT=8080 \
  -v "$PWD/nginx/default.conf.template:/etc/nginx/templates/default.conf.template:ro" \
  -v "$PWD/nginx/proxy-common.inc:/etc/nginx/conf.d/proxy-common.inc:ro" nginx:1.27-alpine >/dev/null
BASE="http://127.0.0.1:$(docker port "$NET-edge" 3000/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 60); do curl -fs "$BASE/healthz" >/dev/null 2>&1 && break; sleep 0.5; done
curl -fs "$BASE/healthz" >/dev/null || { echo "FAIL edge did not start"; docker logs "$NET-edge" | tail -20; exit 1; }

fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
upstream_variant() { grep -i '^x-tpi-variant:' | sed 's/^[^:]*: *//' | tr -d '\r' | paste -sd'|' -; }
upstream_cookie() { grep -i '^cookie:' | sed 's/^[^:]*: *//' | tr -d '\r'; }
names() { cut -d: -f1 | sort | paste -sd, -; }
ignored_flag() { curl -s -o /dev/null -D - "$@" | grep -i '^x-tpi-variant-ignored:' | sed 's/^[^:]*: *//' | tr -d '\r'; }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
setcookie() { curl -s -o /dev/null -D - "$@" | grep -i '^set-cookie:' | sed 's/^[^:]*: *//' | tr -d '\r'; }
H24="$(printf 'a%.0s' $(seq 24))"; H25="$(printf 'a%.0s' $(seq 25))"

# Parity: nothing changes for traffic without header or cookie.
check "no header, no cookie: nothing reaches the upstream" "" "$(curl -s "$BASE/api/x" | upstream_variant)"
check "no header, no cookie: original header set" "Accept,Host,User-Agent,X-Forwarded-For,X-Forwarded-Host,X-Forwarded-Proto,X-Real-IP" \
  "$(curl -s "$BASE/api/x" | names)"
check "no header: not flagged" "" "$(ignored_flag "$BASE/api/x")"
check "the Cookie header still reaches the upstream" "fu_at=abc; theme=dark" "$(curl -s -H 'Cookie: fu_at=abc; theme=dark' "$BASE/api/x" | upstream_cookie)"

# The header.
for v in "ramiro" "a" "$H24" "ramiro,martina" "a,b,c,d,e"; do
  check "valid header [$v] passes intact" "$v" "$(curl -s -H "X-Tpi-Variant: $v" "$BASE/api/x" | upstream_variant)"
  check "valid header [$v] not flagged" "" "$(ignored_flag -H "X-Tpi-Variant: $v" "$BASE/api/x")"
done
check "valid header on /.well-known too" "ramiro" "$(curl -s -H 'X-Tpi-Variant: ramiro' "$BASE/.well-known/jwks.json" | upstream_variant)"
for v in "RAMIRO" "ramiro, qa" "ra miro" "$H25" "a,b,c,d,e,f" "-a" "a-" "a,,b" "a_b"; do
  check "invalid header [$v] dropped" "" "$(curl -s -H "X-Tpi-Variant: $v" "$BASE/api/x" | upstream_variant)"
  check "invalid header [$v] flagged" "invalid" "$(ignored_flag -H "X-Tpi-Variant: $v" "$BASE/api/x")"
done
check "two header lines dropped" "" "$(curl -s -H 'X-Tpi-Variant: ramiro' -H 'X-Tpi-Variant: martina' "$BASE/api/x" | upstream_variant)"
check "two header lines flagged" "invalid" "$(ignored_flag -H 'X-Tpi-Variant: ramiro' -H 'X-Tpi-Variant: martina' "$BASE/api/x")"

# The cookie.
check "cookie becomes the header" "ramiro" "$(curl -s -b 'tpi_variant=ramiro' "$BASE/api/x" | upstream_variant)"
check "multi-hint cookie" "ramiro,martina" "$(curl -s -b 'tpi_variant=ramiro,martina' "$BASE/api/x" | upstream_variant)"
check "invalid cookie is ignored" "" "$(curl -s -b 'tpi_variant=RAMIRO' "$BASE/api/x" | upstream_variant)"
check "invalid cookie is not flagged" "" "$(ignored_flag -b 'tpi_variant=RAMIRO' "$BASE/api/x")"
check "explicit header beats the cookie" "martina" "$(curl -s -b 'tpi_variant=ramiro' -H 'X-Tpi-Variant: martina' "$BASE/api/x" | upstream_variant)"
check "invalid header falls back to the cookie" "ramiro" "$(curl -s -b 'tpi_variant=ramiro' -H 'X-Tpi-Variant: BAD' "$BASE/api/x" | upstream_variant)"
check "invalid header with a cookie is still flagged" "invalid" "$(ignored_flag -b 'tpi_variant=ramiro' -H 'X-Tpi-Variant: BAD' "$BASE/api/x")"

# The cookie endpoint: POST with the custom header, answered by nginx itself. A browser on plain HTTP sends no Sec-Fetch-Site.
SET='X-Tpi-Variant-Set: 1'
COOKIE="tpi_variant=ramiro; Path=/; Max-Age=3600; HttpOnly; SameSite=Lax"
check "POST with the header and same-origin sets the cookie" "204 $COOKIE" \
  "$(code -X POST -H "$SET" -H 'Sec-Fetch-Site: same-origin' "$BASE/api/__variant/ramiro") $(setcookie -X POST -H "$SET" -H 'Sec-Fetch-Site: same-origin' "$BASE/api/__variant/ramiro")"
check "POST with the header and no Sec-Fetch-Site (plain-HTTP browser) sets the cookie" "204 $COOKIE" \
  "$(code -X POST -H "$SET" "$BASE/api/__variant/ramiro") $(setcookie -X POST -H "$SET" "$BASE/api/__variant/ramiro")"
for site in none cross-site same-site; do
  check "POST with the header but Sec-Fetch-Site $site refused, no cookie" "403 " \
    "$(code -X POST -H "$SET" -H "Sec-Fetch-Site: $site" "$BASE/api/__variant/ramiro") $(setcookie -X POST -H "$SET" -H "Sec-Fetch-Site: $site" "$BASE/api/__variant/ramiro")"
done
check "POST same-origin without the header refused (a form or a link)" "403 " \
  "$(code -X POST -H 'Sec-Fetch-Site: same-origin' "$BASE/api/__variant/ramiro") $(setcookie -X POST -H 'Sec-Fetch-Site: same-origin' "$BASE/api/__variant/ramiro")"
check "POST with nothing refused" "403 " "$(code -X POST "$BASE/api/__variant/ramiro") $(setcookie -X POST "$BASE/api/__variant/ramiro")"
check "the header value must be 1" "403 " "$(code -X POST -H 'X-Tpi-Variant-Set: 0' "$BASE/api/__variant/ramiro") $(setcookie -X POST -H 'X-Tpi-Variant-Set: 0' "$BASE/api/__variant/ramiro")"
check "GET on a valid name refused" "405" "$(code -H "$SET" "$BASE/api/__variant/ramiro")"
check "POST with a space" "404" "$(code -X POST -H "$SET" "$BASE/api/__variant/Ra%20Miro")"
check "POST with upper case" "404" "$(code -X POST -H "$SET" "$BASE/api/__variant/RAMIRO")"
check "POST with six hints" "404" "$(code -X POST -H "$SET" "$BASE/api/__variant/a,b,c,d,e,f")"
check "path traversal" "400" "$(code -X POST --path-as-is -H "$SET" "$BASE/api/__variant/../x")"
check "clear with the header removes the cookie" "204 tpi_variant=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax" \
  "$(code -H "$SET" "$BASE/api/__variant/clear") $(setcookie -H "$SET" "$BASE/api/__variant/clear")"
check "clear without the header is refused" "403 " "$(code "$BASE/api/__variant/clear") $(setcookie "$BASE/api/__variant/clear")"
check "clear from another site is refused" "403 " "$(code -H "$SET" -H 'Sec-Fetch-Site: cross-site' "$BASE/api/__variant/clear") $(setcookie -H "$SET" -H 'Sec-Fetch-Site: cross-site' "$BASE/api/__variant/clear")"
check "status shows the active value" "ramiro" "$(curl -s -b 'tpi_variant=ramiro' "$BASE/api/__variant/status" | tr -d '\n')"
check "status is empty without a cookie" "" "$(curl -s "$BASE/api/__variant/status" | tr -d '\n')"
check "the endpoint never reaches the upstream" "" "$(curl -s -X POST -H "$SET" "$BASE/api/__variant/ramiro" | head -c 100)"

exit "$fail"
```
```bash
chmod +x nginx/test/variant-edge.sh
```

- [ ] **Step 2: Run it to see it fail**

Run: `bash nginx/test/variant-edge.sh; echo "exit=$?"`
Expected: many FAIL lines (the current edge forwards the header unvalidated and has no cookie logic or endpoint), `exit=1`. The harness itself must start (`ok   no header, no cookie: nothing reaches the upstream` is the first line).

- [ ] **Step 3: Implement the maps**

In `nginx/default.conf.template`, insert immediately before `upstream api_gateway {`:

```nginx
# X-Tpi-Variant grammar: 1 to 5 lower-case hints, 1 to 24 chars each. A bad header is dropped and flagged.
map $http_x_tpi_variant $tpi_variant_state {
    default "invalid";
    ""      "";
    "~^[a-z0-9]([a-z0-9-]{0,22}[a-z0-9])?(,[a-z0-9]([a-z0-9-]{0,22}[a-z0-9])?){0,4}$" "";
}

map $tpi_variant_state $tpi_variant_from_header {
    ""      $http_x_tpi_variant;
}

map $cookie_tpi_variant $tpi_variant_from_cookie {
    default "";
    "~^[a-z0-9]([a-z0-9-]{0,22}[a-z0-9])?(,[a-z0-9]([a-z0-9-]{0,22}[a-z0-9])?){0,4}$" $cookie_tpi_variant;
}

# An explicit valid header wins; otherwise the valid cookie; otherwise nothing is sent.
map $tpi_variant_from_header $tpi_variant_out {
    ""      $tpi_variant_from_cookie;
    default $tpi_variant_from_header;
}

# The cookie endpoint is for a script of the same origin. A cross-site fetch needs a CORS preflight this nginx
# never answers, and a link or a form cannot add a custom header: that is the guard, and it works over plain HTTP.
map $http_x_tpi_variant_set $tpi_variant_set_header {
    default 0;
    "1"     1;
}

# Browsers send Sec-Fetch-Site only to trustworthy origins (https, localhost): when present it must say same-origin.
map $http_sec_fetch_site $tpi_variant_site_ok {
    default     0;
    ""          1;
    same-origin 1;
}

map "$tpi_variant_set_header$tpi_variant_site_ok" $tpi_variant_set_allowed {
    default 0;
    "11"    1;
}

```

- [ ] **Step 4: Implement the include**

In `nginx/proxy-common.inc`, insert before `proxy_connect_timeout 5s;`:

```nginx
# Variant routing: send a validated hint only, and flag the response when the client sent a bad header.
proxy_set_header X-Tpi-Variant $tpi_variant_out;
add_header X-Tpi-Variant-Ignored $tpi_variant_state always;
```

- [ ] **Step 5: Implement the endpoint**

In `nginx/default.conf.template`, inside `server { ... }`, immediately before `location = /healthz`, insert:

```nginx
    # nginx resolves ".." before location matching, so raw traversal of the variant endpoint is rejected here.
    if ($request_uri ~ "^/api/__variant/.*\.\.") {
        return 400;
    }

    # Sets the routing cookie, answered here and never proxied: POST with the custom header only.
    location ~ "^/api/__variant/(?<variant_hints>[a-z0-9]([a-z0-9-]{0,22}[a-z0-9])?(,[a-z0-9]([a-z0-9-]{0,22}[a-z0-9])?){0,4})$" {
        # add_header at location level also decorates the refusals: blank it inside each refusing if.
        if ($request_method != POST) {
            add_header Set-Cookie "";
            return 405;
        }
        if ($tpi_variant_set_allowed = 0) {
            add_header Set-Cookie "";
            return 403;
        }
        add_header Set-Cookie "tpi_variant=$variant_hints; Path=/; Max-Age=3600; HttpOnly; SameSite=Lax" always;
        return 204;
    }

    location = /api/__variant/clear {
        if ($tpi_variant_set_allowed = 0) {
            add_header Set-Cookie "";
            return 403;
        }
        add_header Set-Cookie "tpi_variant=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax" always;
        return 204;
    }

    location = /api/__variant/status {
        default_type text/plain;
        return 200 "$tpi_variant_out\n";
    }

    location /api/__variant/ {
        return 404;
    }

```

- [ ] **Step 6: Run it to see it pass**

Run: `bash nginx/test/variant-edge.sh; echo "exit=$?"`
Expected: every line `ok`, `exit=0`. Notes: nginx trims a leading or trailing space of a header value before the map sees it, so only an internal space (`ra miro`) is an observable invalid case; `clear` and `status` are also valid hint names, so the two exact-match locations must stay (nginx prefers an exact match over a regex location); do not put `^~` on the `/api/__variant/` prefix, it would stop the regex location from ever matching; if "original header set" lists an extra `Connection` header, check that `proxy_set_header Connection ""` is still in the include.

- [ ] **Step 7: Commit**

```bash
git add nginx/default.conf.template nginx/proxy-common.inc nginx/test
git commit -m "feat(nginx): validate X-Tpi-Variant, map the routing cookie and serve its guarded endpoint"
```

---

### Task 2: Run the edge test in `ci-verify.sh`

**Files:**
- Modify: `scripts/ci-verify.sh` (before the final `exit "$fail"`)

- [ ] **Step 1: Add the block**

Insert immediately before `exit "$fail"`:

```bash
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 && [ -f nginx/test/variant-edge.sh ]; then
  if bash nginx/test/variant-edge.sh >/dev/null; then
    echo "OK    variant edge"
  else
    echo "FAIL  variant edge (run bash nginx/test/variant-edge.sh)"; fail=1
  fi
  checked=$((checked + 1))
fi
```

- [ ] **Step 2: Run the script**

Run: `./scripts/ci-verify.sh; echo "exit=$?"`
Expected: a line `OK    variant edge` and `exit=0`.

- [ ] **Step 3: Note the landing order**

The template plan also inserts a block before the final `exit "$fail"` of this file. Land this PR first; the template PR rebases and keeps both blocks.

- [ ] **Step 4: Commit**

```bash
git add scripts/ci-verify.sh
git commit -m "ci: run the variant edge test in ci-verify"
```

---

### Task 3: Keep variant metrics out of the stable `job`

**Files:**
- Modify: `monitoring/prometheus.yml` (the `eureka` job)
- Create: `monitoring/test/relabel-variant.sh`

**Interfaces:**
- Produces: for an Eureka instance with `metadata.hint`, the label `variant` (the first hint) and `job` renamed to `<app>-variant`; instances without a hint are untouched.

- [ ] **Step 1: Write the failing test**

Create `monitoring/test/relabel-variant.sh`:

```bash
#!/usr/bin/env bash
# Runs the real eureka job against a real Eureka server and checks the target labels. Needs Docker and PyYAML.
set -euo pipefail
cd "$(dirname "$0")/../.."

NET="tpivariant-prom-$$"
WORK="$(mktemp -d ./.prom-test.XXXXXX)"; ABS="$PWD/${WORK#./}"
cleanup() { docker rm -f "$NET-eureka" "$NET-prom" >/dev/null 2>&1 || true; docker network rm "$NET" >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT

# Keep only the eureka job of the real file and point it at the test Eureka.
python3 - "$WORK/prometheus.yml" "$NET-eureka" <<'PY'
import sys, yaml
cfg = yaml.safe_load(open("monitoring/prometheus.yml"))
jobs = [j for j in cfg["scrape_configs"] if j["job_name"] == "eureka"]
assert len(jobs) == 1, "the eureka job is missing"
jobs[0]["eureka_sd_configs"][0]["server"] = f"http://{sys.argv[2]}:8761/eureka"
jobs[0]["eureka_sd_configs"][0]["refresh_interval"] = "5s"
yaml.safe_dump({"global": {"scrape_interval": "5s"}, "scrape_configs": jobs}, open(sys.argv[1], "w"))
PY

docker network create "$NET" >/dev/null
docker run -d --name "$NET-eureka" --network "$NET" -p 127.0.0.1::8761 steeltoeoss/eureka-server:4.1.1 >/dev/null
EU="http://127.0.0.1:$(docker port "$NET-eureka" 8761/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 90); do curl -fs "$EU/actuator/health" 2>/dev/null | grep -q UP && break; sleep 1; done
curl -fs "$EU/actuator/health" | grep -q UP || { echo "FAIL Eureka did not start"; exit 1; }

register() { # app instanceId ip hint(optional)
  local meta="\"management.port\":\"8091\""
  [ -n "${4:-}" ] && meta="$meta,\"hint\":\"$4\""
  curl -fs -X POST -H 'Content-Type: application/json' "$EU/eureka/apps/$1" -d "{\"instance\":{\"instanceId\":\"$2\",\"hostName\":\"$2\",\"app\":\"$1\",\"ipAddr\":\"$3\",\"status\":\"UP\",\"port\":{\"\$\":8090,\"@enabled\":\"true\"},\"dataCenterInfo\":{\"@class\":\"com.netflix.appinfo.InstanceInfo\$DefaultDataCenterInfo\",\"name\":\"MyOwn\"},\"metadata\":{$meta}}}"
}
register X-SERVICE x-stable 100.64.0.1
register X-SERVICE x-ramiro 100.64.0.2 ramiro
register X-SERVICE x-multi  100.64.0.3 qa,martina
register X-SERVICE x-typo   100.64.0.4 Ramiro

docker run -d --name "$NET-prom" --network "$NET" -p 127.0.0.1::9090 -v "$ABS/prometheus.yml:/etc/prometheus/prometheus.yml:ro" prom/prometheus:v3.13.3 >/dev/null
PR="http://127.0.0.1:$(docker port "$NET-prom" 9090/tcp | head -1 | sed 's/.*://')"
for _ in $(seq 90); do
  n="$(curl -fs "$PR/api/v1/targets?state=active" 2>/dev/null | python3 -c 'import sys,json;print(len(json.load(sys.stdin)["data"]["activeTargets"]))' 2>/dev/null || echo 0)"
  [ "$n" -ge 4 ] && break; sleep 1
done

curl -fs "$PR/api/v1/targets?state=active" | python3 -c '
import sys, json
targets = json.load(sys.stdin)["data"]["activeTargets"]
by_ip = {t["discoveredLabels"]["__meta_eureka_app_instance_ip_addr"]: t["labels"] for t in targets}
expect = {
    "100.64.0.1": ("x-service", None),
    "100.64.0.2": ("x-service-variant", "ramiro"),
    "100.64.0.3": ("x-service-variant", "qa"),
    "100.64.0.4": ("x-service-variant", None),
}
bad = 0
for ip, (job, variant) in expect.items():
    got = by_ip.get(ip)
    if got is None:
        print(f"FAIL {ip} is not a target"); bad = 1; continue
    job_got = got.get("job")
    variant_got = got.get("variant")
    ok = job_got == job and variant_got == variant
    print(("ok   " if ok else "FAIL ") + f"{ip}: job={job_got} variant={variant_got} (expected job={job} variant={variant})")
    bad |= 0 if ok else 1
sys.exit(bad)
'
```
```bash
chmod +x monitoring/test/relabel-variant.sh
```

- [ ] **Step 2: Run it to see it fail**

Run: `bash monitoring/test/relabel-variant.sh; echo "exit=$?"`
Expected: FAIL for `100.64.0.2`, `100.64.0.3` and `100.64.0.4` (the job is still `x-service`), `exit=1`. If it fails earlier (`the eureka job is missing`, Eureka not starting, no targets), fix the harness first: the test must reach the label comparison.

- [ ] **Step 3: Implement**

In `monitoring/prometheus.yml`, in the `eureka` job, insert right after the existing rule that sets `target_label: job` with `action: lowercase`:

```yaml
      # An instance that declares a hint is a variant: first hint as a label, and out of the stable job.
      - source_labels: [__meta_eureka_app_instance_metadata_hint]
        regex: "([a-z0-9-]+)(,.*)?"
        replacement: "$1"
        target_label: variant
      - source_labels: [job, __meta_eureka_app_instance_metadata_hint]
        regex: "(.+);(.+)"
        replacement: "${1}-variant"
        target_label: job
```

- [ ] **Step 4: Run it to see it pass, and check the syntax**

Run: `bash monitoring/test/relabel-variant.sh; echo "exit=$?"` → four `ok` lines, `exit=0` (`x-typo` has a malformed hint: the gateway ignores it, and it must not count in the stable job either).
Run: `docker run --rm --entrypoint promtool -v "$PWD/monitoring:/m:ro" prom/prometheus:v3.13.3 check config /m/prometheus.yml`
Expected: `SUCCESS` (a warning about a missing target file is about the file service discovery, not the rules).

- [ ] **Step 5: Commit**

```bash
git add monitoring/prometheus.yml monitoring/test/relabel-variant.sh
git commit -m "feat(monitoring): label variant instances and keep them out of the stable job"
```

---

### Task 4: Rollout pre-flight (no instance may carry a hint yet)

**Files:**
- Create: `scripts/variants_preflight.py`
- Create: `tests/test_variants_preflight.py`

**Interfaces:**
- Produces: `hinted_instances(apps_json: dict) -> list[tuple[str, str, str]]` returning `(app, instance_id, hint)` for every instance that has a `hint` metadata key (blank hints included); `main(argv) -> int` (0 clean, 1 when a non-blank hint exists, 2 on a usage or fetch error). CLI: `python3 scripts/variants_preflight.py --eureka http://host:8761/eureka` or `--file apps.json`.

- [ ] **Step 1: Write the failing test**

```python
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

import variants_preflight as vp  # noqa: E402


def apps(*applications):
    return {"applications": {"application": list(applications)}}


def app(name, *instances):
    return {"name": name, "instance": list(instances) if len(instances) != 1 else instances[0]}


def inst(instance_id, **metadata):
    return {"instanceId": instance_id, "metadata": metadata}


class HintedInstancesTest(unittest.TestCase):
    def test_no_hints_means_nothing_to_report(self):
        data = apps(app("X-SERVICE", inst("x:1", **{"management.port": "8091"})))
        self.assertEqual(vp.hinted_instances(data), [])

    def test_reports_app_instance_and_hint(self):
        data = apps(app("X-SERVICE", inst("x:1"), inst("x:ramiro", hint="ramiro")))
        self.assertEqual(vp.hinted_instances(data), [("X-SERVICE", "x:ramiro", "ramiro")])

    def test_a_single_instance_is_an_object_not_a_list(self):
        data = {"applications": {"application": {"name": "Y", "instance": inst("y:1", hint="qa,martina")}}}
        self.assertEqual(vp.hinted_instances(data), [("Y", "y:1", "qa,martina")])

    def test_an_instance_without_metadata(self):
        data = apps(app("Z", {"instanceId": "z:1"}))
        self.assertEqual(vp.hinted_instances(data), [])

    def test_a_blank_hint_is_reported_with_an_empty_value(self):
        data = apps(app("X", inst("x:1", hint="")))
        self.assertEqual(vp.hinted_instances(data), [("X", "x:1", "")])


class MainTest(unittest.TestCase):
    def run_main(self, payload):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
            json.dump(payload, handle)
        return vp.main(["--file", handle.name])

    def test_exit_0_when_clean(self):
        self.assertEqual(self.run_main(apps(app("X", inst("x:1")))), 0)

    def test_exit_1_when_a_hint_exists(self):
        self.assertEqual(self.run_main(apps(app("X", inst("x:r", hint="ramiro")))), 1)

    def test_a_blank_hint_alone_does_not_fail(self):
        self.assertEqual(self.run_main(apps(app("X", inst("x:1", hint="")))), 0)

    def test_exit_2_without_arguments(self):
        self.assertEqual(vp.main([]), 2)


if __name__ == "__main__":
    unittest.main()
```

- [ ] **Step 2: Run it to see it fail**

Run: `python3 -m unittest tests.test_variants_preflight -v`
Expected: `ModuleNotFoundError: No module named 'variants_preflight'`.

- [ ] **Step 3: Implement**

```python
#!/usr/bin/env python3
"""Fails when any Eureka instance already declares a `hint` metadata key.

Run it before turning the gateway's variant flag on: with the flag on, an instance with a hint stops
being a stable instance. Usage:
    variants_preflight.py --eureka http://tpi-plataforma.tail767776.ts.net:8761/eureka
    variants_preflight.py --file apps.json
"""
import argparse
import json
import sys
import urllib.request


def _as_list(value):
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


def hinted_instances(apps_json):
    """Return (app, instance_id, hint) for every instance that has a `hint` metadata key."""
    found = []
    applications = (apps_json.get("applications") or {}).get("application")
    for application in _as_list(applications):
        for instance in _as_list(application.get("instance")):
            metadata = instance.get("metadata") or {}
            if "hint" in metadata:
                found.append((application.get("name"), instance.get("instanceId"), metadata["hint"]))
    return found


def _fetch(eureka_url):
    request = urllib.request.Request(eureka_url.rstrip("/") + "/apps", headers={"Accept": "application/json"})
    with urllib.request.urlopen(request, timeout=10) as response:
        return json.load(response)


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--eureka", help="Eureka base URL, for example http://host:8761/eureka")
    source.add_argument("--file", help="a saved /eureka/apps JSON response")
    try:
        args = parser.parse_args(argv)
    except SystemExit:
        return 2
    try:
        if args.file:
            with open(args.file, encoding="utf-8") as handle:
                data = json.load(handle)
        else:
            data = _fetch(args.eureka)
    except (OSError, ValueError) as error:
        print(f"cannot read the registry: {error}", file=sys.stderr)
        return 2

    found = hinted_instances(data)
    for app_name, instance_id, hint in found:
        print(f"{'HINT ' if hint.strip() else 'blank'} {app_name} {instance_id} hint={hint!r}")
    blocking = [item for item in found if item[2].strip()]
    if blocking:
        print(f"FAIL: {len(blocking)} instance(s) already carry a hint; do not enable the variant flag yet")
        return 1
    print(f"OK: no instance carries a hint ({len(found)} blank)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
```
```bash
chmod +x scripts/variants_preflight.py
```

- [ ] **Step 4: Run to see it pass**

Run: `python3 -m unittest tests.test_variants_preflight -v`
Expected: 9 tests, all OK. Then run the whole suite as CI does: `python3 -m unittest discover -s tests -v` (all green, nothing else changed).

- [ ] **Step 5: Commit**

```bash
git add scripts/variants_preflight.py tests/test_variants_preflight.py
git commit -m "feat(scripts): add the variant rollout pre-flight check"
```

---

### Task 5: Document the selector in the front repo

**Repo:** `2026-P4-FE/2026-PIV-TPI-FE` (separate; branch `docs/variant-proxy` off `develop`). Documentation only, no Angular code. Repo rules: Conventional Commits only, no AI attribution, never run `ng build`; its `AGENTS.md` asks agents to consult the cátedra skillhub before working here: a read-only skillhub `search_skills` for "proxy" is optional here (a documentation change depends on nothing it returns); do **not** propose or publish any skill.

**Files:**
- Modify: `PROXY.md` (append a section; the file is in Spanish)

- [ ] **Step 1: Verify the claim before documenting it** (the doc says the dev proxy can add a header)

The repo's `node_modules` needs a token for a private registry, so run it in a scratch folder outside the repo (`npm init -y && npm i http-proxy-middleware`, for example in a `node:22-alpine` container):

```bash
node -e "
const http=require('http');const {createProxyMiddleware}=require('http-proxy-middleware');
const up=http.createServer((q,r)=>{r.end(q.headers['x-tpi-variant']||'');}).listen(0,()=>{
  const proxy=createProxyMiddleware({target:'http://127.0.0.1:'+up.address().port,headers:{'X-Tpi-Variant':'ramiro'}});
  const edge=http.createServer(proxy).listen(0,()=>{
    http.get('http://127.0.0.1:'+edge.address().port+'/x',res=>{let b='';res.on('data',d=>b+=d);res.on('end',()=>{console.log('upstream saw:',b);process.exit(b==='ramiro'?0:1);});});
  });
});"
```
Expected: `upstream saw: ramiro`, exit 0. If it prints an empty string, the option name differs in the installed version: read `node_modules/http-proxy-middleware/README.md` for the header option and adapt the doc.

- [ ] **Step 2: Append to `PROXY.md`**

```markdown

---

## 🧪 Probar contra una variante de un backend

Para que tus requests vayan a **tu** versión de un microservicio (levantada junto a la estable) en vez de a la estable:

- **Con `npm run dev` (dev server):** agregá una entrada `headers` a la regla `/api` que apunta al Gateway (no a la regla que apunta a tu micro local, que no pasa por el Gateway y por eso no lee el header) en `proxy.conf.json` (cambio local, no se commitea):

  ```json
  "/api": {
    "target": "http://localhost:8080",
    "headers": { "X-Tpi-Variant": "tu-hint" }
  }
  ```

  `tu-hint` son de 1 a 5 identificadores en minúscula separados por coma (por ejemplo `ramiro` o `ramiro,martina`). Hay que reiniciar el dev server.

- **Con un front que pasa por el borde de la plataforma (local o servidor):** desde una página del mismo origen, en la consola del navegador:

  ```js
  const h = { 'X-Tpi-Variant-Set': '1' };
  fetch('/api/__variant/tu-hint', { method: 'POST', headers: h }); // activa (cookie por 1 hora)
  fetch('/api/__variant/status').then(r => r.text()); // muestra el hint activo
  fetch('/api/__variant/clear', { headers: h }); // lo saca
  ```

  Un link, un formulario o un `GET` no activan la variante, a propósito: el header `X-Tpi-Variant-Set` es la protección.

Sin header ni cookie, siempre te atiende la versión estable. El hint tiene que estar en la lista permitida del gateway.
```

- [ ] **Step 3: Format and check just this file**

Run (with the repo's `.prettierrc.json` as the working configuration): `npx prettier@3 --check PROXY.md`; if it reports changes, run `npx prettier@3 --write PROXY.md` and re-check.
Expected: `All matched files use Prettier code style!`. Do not run `ng build`.

- [ ] **Step 4: Commit**

```bash
git add PROXY.md
git commit -m "docs(proxy): explain how to target a backend variant"
```

---

## Self-review (completed by the author of this plan)

- **Spec coverage:** header validation, cookie to header, custom-header-guarded cookie endpoint (Task 1); Prometheus (Task 3); rollout step 0 (Task 4); dev-server header and browser usage docs (Task 5). **Deviation from spec revision 2, now revision 4:** the cookie endpoint and the cookie-to-header map moved from the front edges to the platform edge because the front repo is a static SPA server and the front edges are unversioned; the visible banner is dropped in favour of `GET /api/__variant/status` plus the `X-Tpi-Served-By` header (a banner is Angular code in the front repo and can follow separately).
- **Not covered:** the sv-tpi front and `local-front/` need no change (they forward `/api/` and `Cookie`), but this was reasoned from their config, not tested end to end; verify with a real browser against the sv-tpi front during the pilot.
- **Names:** `$tpi_variant_out`, `$tpi_variant_state` and `$tpi_variant_set_allowed` are used identically in the maps, the include, the endpoint and the test; cookie attributes in the test equal the ones in the config.
- **Placeholders:** none.
