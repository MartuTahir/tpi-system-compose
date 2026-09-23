# Phase 0 — Platform Compose, Registry and Team Template Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build phase 0 of `tpi-system-compose`. That means: a base compose that starts the whole
platform on one PC with `docker compose up`, a server override, a registry of micros rendered into
the gateway/users configuration, a team template for running a micro locally or over the tailnet,
the onboarding issue-to-PR automation, the updated skills, and the docs.

**Architecture:** `registry/services.yml` is the single source of truth. A Python renderer validates
it and writes `registry/generated/` (`platform.env`, `micros.yml`, `clients.txt`) plus a generated
block in `.env.example`. Compose picks its layering from `COMPOSE_FILE` in `.env`: flow A loads base
+ `micros.yml`, and the server loads base + `docker-compose.mesh.yml`. Healthchecks use a static
busybox shared through a volume, because the org images are distroless.

**Tech Stack:** Docker Compose ≥ 2.24 (tested on v5.5.1), Python 3.12 + PyYAML 6.0.2 (stdlib
`unittest`), Bash, GitHub Actions, Tailscale `v1.102.3`, Prometheus `v3.13.3`, Grafana `13.0.9`.

**Spec:** `docs/superpowers/specs/2026-09-21-two-flows-design.md`, third revision. Read it before any
task. Where this plan and the spec differ, the plan says so explicitly (see "Deviations").

## Global Constraints

- Everything in English: code, comments, commit messages, PR text, docs (`AGENTS.md`). The only
  exception is `.github/workflows/branching-name-check.yml`, which stays byte-identical to the org
  copy.
- No tool attribution in commits or PRs: no `Co-Authored-By`, no `Claude-Session`, no "Generated
  with". Re-read every commit message before committing.
- **Do not commit or push unless Ramiro authorized it for this execution.** If not authorized, stop
  at each commit step and leave the files staged.
- Git flow: work on `feature/*` off `develop`, open the PR to `develop`, merge with a merge commit.
  The current branch is `feature/platform-scaffold`.
- A compose comment is one line and only for a non-obvious rule. Explanations go in `docs/`.
- Nothing assumed: no commented-out services, no placeholder images, no `:latest`. Pinned images:
  `nginx:1.27-alpine`, `steeltoeoss/eureka-server:4.1.1`, `mysql:8.4`, `redis:7.4-alpine`,
  `apache/kafka:4.1.0`, `prom/prometheus:v3.13.3`, `grafana/grafana:13.0.9`,
  `busybox:1.37-musl`, `tailscale/tailscale:v1.102.3`, `postgres:16-alpine`,
  `python:3.12-slim` (renderer fallback only).
- No published host port on a micro, a database or a management port. Base ports bind to
  `127.0.0.1` only. The server publishes nothing (`ports: !reset []`).
- Server compatibility: project `tpi-plataforma`, and volume names `mysql-data`, `redis-data`,
  `kafka-data`, `jwt-secrets`, `tailscale-state`, `tailscale-sock` must not change, so the
  existing server volumes are reused in phase 1.
- `container_name` = `serviceId` for every service and micro.
- Secrets never in git: `.env`, `.env.*` (except `*.example`), `secrets/`, `*.pem` are ignored.
- Out of scope for phase 0: the Vault override (phase 2), moving the server (phase 1), the
  `ScopeCatalog` change (separate plan, `2026-P4-BE/tpi-users`), and the FE issue.

## Deviations from the spec (update the spec in Task 13)

1. **Remote micros are scraped through Eureka service discovery, not `prometheus-targets.json`.**
   Prometheus on the server lives in the sidecar namespace, and that namespace has no MagicDNS, so
   `<serviceId>.<tailnet>` targets would not resolve. `eureka_sd_configs` gives each instance's
   current IP (`100.x`) and its `management.port` metadata directly. No DNS is needed, and IP
   changes are picked up without a render. The render stops producing `prometheus-targets.json`.
2. **The team `.env` has eight keys, not three.** Four come from `tpi-integration.yml`
   (`SERVICE_ID`, `SEGMENT`, `PORT`, `DATABASE`), one has a default (`BUILD_CONTEXT=../..`) and three
   are secrets the team enters (`TS_AUTHKEY` for mesh, `DB_PASSWORD`, `APP_CLIENT_SECRET`).
   `levantar-micro` fills the first five.
3. **The server sidecar keeps `TS_EXTRA_ARGS` empty,** as in `tpi-deploy`, which is proven. The
   tagged auth key already assigns `tag:plataforma`.
4. **`./up.sh mesh --vault` is deferred to phase 2** together with the Vault override.
5. **`segment` must equal the gateway's derivation of the serviceId**
   (`serviceId.lower().replace("-service", "")`, `GatewayRoutingProperties`). The gateway builds the
   route from the serviceId, not from the registry. A different segment would pass validation and
   answer 404. The field stays, because it shows the URL in the registry, but the render rejects any
   mismatch.
6. **On the server, Grafana requires `GRAFANA_ADMIN_PASSWORD`** (`:?` in `docker-compose.mesh.yml`).
   There is no `admin` default, because it is reachable from the tailnet through `/grafana/`.

## File Structure

```
.gitattributes                         # LF for scripts and YAML (Windows teams)
docker-compose.yml                     # base: platform services, platform networks, hc-tools
docker-compose.mesh.yml                # server: tailscale sidecar, serve, no ports
.env.example                           # flow A env + generated block
.env.server.example                    # server env
config/api-gateway.env                 # non-secret gateway tunables
config/users-service.env               # non-secret users tunables
nginx/default.conf.template            # edge routes (envsubst: WEBAPP_PORT)
nginx/proxy-common.inc                 # shared proxy headers
monitoring/prometheus.yml              # docker-labels job + eureka job + file_sd job
monitoring/targets/local/empty.json    # flow A: no static targets ([])
monitoring/targets/server/gateway.json # server: static gateway target
scripts/verify-onboarding.sh           # Identity's last server step
monitoring/grafana/provisioning/{datasources,dashboards}/*.yml
monitoring/grafana/dashboards/spring-boot.json
registry/services.yml                  # the register
registry/generated/{platform.env,micros.yml,clients.txt}
scripts/render_registry.py             # validator + renderer
scripts/render-registry.sh             # wrapper: local python or container
scripts/onboarding_from_issue.py       # issue body -> registry entry (Action)
scripts/ci-verify.sh                   # CI entry point (exists, extended)
scripts/smoke-flow-a.sh                # end-to-end check of flow A
tests/test_render_registry.py
tests/test_onboarding_from_issue.py
tests/fixtures/sample-services.yml
team/docker-compose.yml                # team local mode
team/docker-compose.mesh.yml           # team mesh override
team/db/mysql.yml  team/db/postgres.yml
team/.env.example  team/up.sh  team/verify.sh
.github/ISSUE_TEMPLATE/onboarding.yml
.github/workflows/verify.yml           # exists, extended
.github/workflows/onboarding.yml
skills/integrate-micro-gateway/**      # imported and edited
skills/levantar-micro/SKILL.md
docs/{flows,onboarding,mesh,observability,databases,kafka-contract}.md
```

---

### Task 1: Repository hygiene and CI runner

**Files:**
- Create: `.gitattributes`
- Modify: `scripts/ci-verify.sh`, `.github/workflows/verify.yml`
- Stage the existing scaffold (`AGENTS.md`, `CLAUDE.md`, `COMMANDS.md`, `.tpi/.tpi`, `.gitignore`,
  `.github/`, `README.md`, `docs/`, `scripts/`)

**Interfaces:**
- Produces: `scripts/ci-verify.sh`, which later tasks rely on. It fills empty values of an env template
  with `ci-placeholder` before `docker compose config`, and it runs `python3 -m unittest` when
  `tests/` exists.

- [ ] **Step 1: Create `.gitattributes`**

```gitattributes
* text=auto
*.sh text eol=lf
*.py text eol=lf
*.yml text eol=lf
*.yaml text eol=lf
*.env text eol=lf
*.example text eol=lf
*.template text eol=lf
*.inc text eol=lf
```

- [ ] **Step 2: Replace `scripts/ci-verify.sh` entirely**

```bash
#!/usr/bin/env bash
# Validates every compose layering, the registry render and the unit tests.
# Missing files are skipped, so the script stays green while the repo is built up.
set -euo pipefail
cd "$(dirname "$0")/.."

fail=0
checked=0
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# `${VAR:?}` rejects empty values, so empty template values become a placeholder for CI only.
filled_env() {
  sed -E 's/^([A-Z0-9_]+)=$/\1=ci-placeholder/' "$1" > "$tmp/$(basename "$1")"
  echo "$tmp/$(basename "$1")"
}

# One row per machine, as in section 6 of the design: <label> <env template> <COMPOSE_FILE>.
check() {
  local label="$1" env_file="$2" files="$3"
  for f in "$env_file" ${files//:/ }; do
    [ -f "$f" ] || { echo "SKIP  $label (missing $f)"; return 0; }
  done
  if COMPOSE_FILE="$files" docker compose --env-file "$(filled_env "$env_file")" config -q; then
    echo "OK    $label"
  else
    echo "FAIL  $label"; fail=1
  fi
  checked=$((checked + 1))
}

check "flow A" .env.example        "docker-compose.yml:registry/generated/micros.yml"
check "server" .env.server.example "docker-compose.yml:docker-compose.mesh.yml"

if [ -x scripts/render-registry.sh ] && [ -f registry/services.yml ]; then
  if scripts/render-registry.sh --check; then echo "OK    registry render"; else echo "FAIL  registry render"; fail=1; fi
  checked=$((checked + 1))
fi

if [ -d tests ]; then
  if ! python3 -c 'import yaml' 2>/dev/null; then
    echo "SKIP  unit tests (no PyYAML here: pip install pyyaml==6.0.2; CI always installs it)"
  elif python3 -m unittest discover -s tests -v; then echo "OK    unit tests"
  else echo "FAIL  unit tests"; fail=1; fi
  checked=$((checked + 1))
fi

[ "$checked" -gt 0 ] || echo "Nothing to verify yet."
exit "$fail"
```

- [ ] **Step 3: Make CI install PyYAML.** Replace the steps of `.github/workflows/verify.yml`:

```yaml
    steps:
      - uses: actions/checkout@v4

      - uses: actions/setup-python@v5
        with:
          python-version: '3.12'

      - name: Install PyYAML
        run: pip install pyyaml==6.0.2

      - name: Validate compose layerings, the registry and the unit tests
        run: ./scripts/ci-verify.sh
```

- [ ] **Step 4: Run it**

Run: `./scripts/ci-verify.sh`
Expected: `SKIP` lines for both layerings and `Nothing to verify yet.`, exit 0.

- [ ] **Step 5: Commit** (only if authorized)

```bash
git add -A
git commit -m "chore: scaffold the repository with the org git flow and a compose CI check"
```

---

### Task 2: Registry validation

**Files:**
- Create: `scripts/render_registry.py` (validation part), `tests/test_render_registry.py`,
  `tests/fixtures/sample-services.yml`

**Interfaces:**
- Produces: `validate(reg: dict) -> list[str]` (an empty list means valid), `env_prefix(segment: str) -> str`,
  and the constants `ENGINES`, `NAME`, `SCOPE`, `SERVICE_KEYS`, `PLATFORM_KEYS`.

- [ ] **Step 1: Write the fixture `tests/fixtures/sample-services.yml`**

```yaml
tailnet: tail767776.ts.net

platform:
  users-service:
    segment: users
    offers: [users.profile.read]
    account_exempt: /api/users/**

services:
  course-service:
    image: ghcr.io/2026-p4-be/tpi-course:1.0.0
    segment: course
    port: 8090
    team: cursos
    database: postgres
    offers: [course.enrollment.read]
    needs: [users.profile.read]
  market-service:
    segment: market
    port: 8092
    team: mercado
    database: mysql
    needs: [course.enrollment.read]
```

- [ ] **Step 2: Write the failing tests `tests/test_render_registry.py`**

```python
import copy
import sys
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

import render_registry as rr  # noqa: E402

SAMPLE = yaml.safe_load((ROOT / "tests/fixtures/sample-services.yml").read_text())


def sample():
    return copy.deepcopy(SAMPLE)


class ValidateTest(unittest.TestCase):
    def assertError(self, reg, fragment):
        errors = rr.validate(reg)
        self.assertTrue(any(fragment in e for e in errors), f"{fragment!r} not in {errors}")

    def test_sample_is_valid(self):
        self.assertEqual(rr.validate(sample()), [])

    def test_platform_only_scope_satisfies_needs(self):
        reg = sample()
        del reg["services"]["course-service"]["offers"]
        reg["services"].pop("market-service")
        self.assertEqual(rr.validate(reg), [])

    def test_scope_nobody_offers(self):
        reg = sample()
        reg["services"]["course-service"]["needs"] = ["billing.read"]
        self.assertError(reg, "needs 'billing.read', which nobody offers")

    def test_duplicate_management_port(self):
        reg = sample()
        reg["services"]["market-service"]["port"] = 8091
        self.assertError(reg, "port 8091 is already used by course-service")

    def test_duplicate_segment_across_blocks(self):
        reg = sample()
        reg["services"]["course-service"]["segment"] = "users"
        self.assertError(reg, "segment 'users' is already used by users-service")

    def test_unknown_key(self):
        reg = sample()
        reg["services"]["course-service"]["networks"] = ["tpi-data"]
        self.assertError(reg, "unknown keys ['networks']")

    def test_latest_image(self):
        reg = sample()
        reg["services"]["course-service"]["image"] = "ghcr.io/2026-p4-be/tpi-course:latest"
        self.assertError(reg, "never latest")

    def test_untagged_image(self):
        reg = sample()
        reg["services"]["course-service"]["image"] = "ghcr.io/2026-p4-be/tpi-course"
        self.assertError(reg, "never latest")

    def test_account_exempt_outside_own_segment(self):
        reg = sample()
        reg["services"]["course-service"]["account_exempt"] = "/api/users/onboarding"
        self.assertError(reg, "account_exempt must start with /api/course/")

    def test_missing_team(self):
        reg = sample()
        del reg["services"]["course-service"]["team"]
        self.assertError(reg, "team must match")

    def test_unknown_database(self):
        reg = sample()
        reg["services"]["course-service"]["database"] = "mongo"
        self.assertError(reg, "database must be one of")

    def test_reserved_name(self):
        reg = sample()
        reg["services"]["api-gateway"] = reg["services"].pop("market-service")
        self.assertError(reg, "api-gateway: invalid or reserved name")

    def test_missing_tailnet(self):
        reg = sample()
        del reg["tailnet"]
        self.assertError(reg, "tailnet must be set")

    def test_segment_must_match_gateway_derivation(self):
        reg = sample()
        reg["services"]["course-service"]["segment"] = "cursos"
        self.assertError(reg, "segment must be 'course': the gateway routes /api/course/**")

    def test_segment_derivation_is_a_global_replace(self):
        reg = sample()
        reg["services"]["self-service-portal-service"] = reg["services"].pop("market-service")
        reg["services"]["self-service-portal-service"]["segment"] = "self-portal"
        self.assertEqual(rr.validate(reg), [])

    def test_env_prefix(self):
        self.assertEqual(rr.env_prefix("engine-challenge"), "ENGINE_CHALLENGE")


if __name__ == "__main__":
    unittest.main()
```

- [ ] **Step 3: Run to verify it fails**

Run: `python3 -m unittest tests.test_render_registry -v`
Expected: `ModuleNotFoundError: No module named 'render_registry'`.

- [ ] **Step 4: Implement validation in `scripts/render_registry.py`**

```python
#!/usr/bin/env python3
"""Validate registry/services.yml and render the files derived from it.

Outputs: registry/generated/{platform.env,micros.yml,clients.txt} and the generated block of
.env.example.

  scripts/render_registry.py           render and write
  scripts/render_registry.py --check   render in memory, diff against the repo, write nothing
"""
from __future__ import annotations

import argparse
import difflib
import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
NAME = re.compile(r"^[a-z][a-z0-9-]*$")
SCOPE = re.compile(r"^[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*)+$")
RESERVED_NAMES = {"api-gateway", "eureka", "eureka-server"}
TOP_KEYS = {"tailnet", "platform", "services"}
PLATFORM_KEYS = {"segment", "offers", "account_exempt"}
SERVICE_KEYS = {"image", "segment", "port", "team", "database", "offers", "needs",
                "account_exempt", "metrics"}
ENGINES = {
    "mysql": {
        "template": "team/db/mysql.yml",
        "url": "jdbc:mysql://{seg}-db:3306/{seg}?connectionTimeZone=UTC&preserveInstants=true",
    },
    "postgres": {
        "template": "team/db/postgres.yml",
        "url": "jdbc:postgresql://{seg}-db:5432/{seg}",
    },
}


def env_prefix(segment: str) -> str:
    return segment.upper().replace("-", "_")


def _image_ok(ref) -> bool:
    if not isinstance(ref, str) or not ref or " " in ref:
        return False
    last = ref.rsplit("/", 1)[-1]
    if "@sha256:" in last:
        return True
    return ":" in last and last.rsplit(":", 1)[1] not in ("", "latest")


def validate(reg) -> list[str]:
    errors: list[str] = []
    if not isinstance(reg, dict):
        return ["the registry must be a mapping with tailnet, platform and services"]
    if set(reg) - TOP_KEYS:
        errors.append(f"unknown top-level keys: {sorted(set(reg) - TOP_KEYS)}")
    tailnet = reg.get("tailnet")
    if not isinstance(tailnet, str) or not tailnet.endswith(".ts.net"):
        errors.append("tailnet must be set, for example tail767776.ts.net")
    platform = reg.get("platform") or {}
    services = reg.get("services") or {}
    if not isinstance(platform, dict) or not isinstance(services, dict):
        return errors + ["platform and services must be mappings"]

    segments: dict[str, str] = {}
    offered: dict[str, str] = {}
    ports: dict[int, str] = {}

    def common(name, entry, allowed, is_service):
        if not isinstance(entry, dict):
            errors.append(f"{name}: entry must be a mapping")
            return
        if not NAME.match(name) or name in RESERVED_NAMES:
            errors.append(f"{name}: invalid or reserved name")
        if set(entry) - allowed:
            errors.append(f"{name}: unknown keys {sorted(set(entry) - allowed)}")
        seg = entry.get("segment")
        # The gateway derives the route from the serviceId (GatewayRoutingProperties): a global replace.
        derived = name.lower().replace("-service", "")
        if not isinstance(seg, str) or not NAME.match(seg):
            errors.append(f"{name}: segment must match {NAME.pattern}")
            seg = None
        else:
            # Two independent checks, so a wrong segment that also collides reports both.
            if seg != derived:
                errors.append(f"{name}: segment must be '{derived}': the gateway routes /api/{derived}/**")
            if seg in segments:
                errors.append(f"{name}: segment '{seg}' is already used by {segments[seg]}")
            else:
                segments[seg] = name
        offers = entry.get("offers") or []
        if not isinstance(offers, list):
            errors.append(f"{name}: offers must be a list")
            offers = []
        for scope in offers:
            if not isinstance(scope, str) or not SCOPE.match(scope):
                errors.append(f"{name}: invalid scope '{scope}'")
            elif scope in offered:
                errors.append(f"{name}: scope '{scope}' is already offered by {offered[scope]}")
            else:
                offered[scope] = name
        exempt = entry.get("account_exempt")
        if exempt is not None:
            prefix = f"/api/{seg}/" if (is_service and seg) else "/api/"
            if not isinstance(exempt, str) or not exempt.startswith(prefix):
                errors.append(f"{name}: account_exempt must start with {prefix}")

    for name, entry in platform.items():
        common(name, entry, PLATFORM_KEYS, is_service=False)

    for name, entry in services.items():
        common(name, entry, SERVICE_KEYS, is_service=True)
        if not isinstance(entry, dict):
            continue
        port = entry.get("port")
        if not isinstance(port, int) or isinstance(port, bool) or not 1024 <= port <= 65534:
            errors.append(f"{name}: port must be an integer between 1024 and 65534")
        else:
            for p in (port, port + 1):
                if p in ports:
                    errors.append(f"{name}: port {p} is already used by {ports[p]}")
                else:
                    ports[p] = name
        team = entry.get("team")
        if not isinstance(team, str) or not NAME.match(team):
            errors.append(f"{name}: team must match {NAME.pattern}")
        if entry.get("database", "none") not in ("none", *ENGINES):
            errors.append(f"{name}: database must be one of none, {', '.join(ENGINES)}")
        if "metrics" in entry and not isinstance(entry["metrics"], bool):
            errors.append(f"{name}: metrics must be true or false")
        if "image" in entry and not _image_ok(entry["image"]):
            errors.append(f"{name}: image must carry an explicit tag or digest, never latest")
        if not isinstance(entry.get("needs") or [], list):
            errors.append(f"{name}: needs must be a list")

    for name, entry in services.items():
        if isinstance(entry, dict) and isinstance(entry.get("needs"), list):
            for scope in entry["needs"]:
                if scope not in offered:
                    errors.append(f"{name}: needs '{scope}', which nobody offers")
    return errors
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `python3 -m unittest tests.test_render_registry -v`
Expected: all 16 tests `ok`.

- [ ] **Step 6: Commit** (only if authorized)

```bash
git add scripts/render_registry.py tests/
git commit -m "feat(registry): validate registry/services.yml"
```

---

### Task 3: Rendering, database templates and `--check`

**Files:**
- Modify: `scripts/render_registry.py` (append render + CLI)
- Create: `scripts/render-registry.sh`, `team/db/mysql.yml`, `team/db/postgres.yml`
- Modify: `tests/test_render_registry.py` (append `RenderTest`)

**Interfaces:**
- Consumes: `validate`, `env_prefix`, `ENGINES` from Task 2.
- Produces: `render(reg: dict, root: Path) -> dict[str, str]`, which maps repo-relative paths to file
  contents, plus the key `.env.example#block`. Also `outputs(reg, root) -> dict[str, str]`, where the
  block is already applied to `.env.example`, and `main(argv) -> int` (exit codes: 0 ok, 1 stale,
  2 invalid). The DB templates use the tokens `__SEGMENT__`, `__DB_NETWORK__` and
  `__PASSWORD_VAR__`, and Task 8 relies on those same tokens.

- [ ] **Step 1: Create `team/db/postgres.yml`**

```yaml
# Database template, shared by flow A (render-registry) and team/ (up.sh). Tokens: __SEGMENT__ __DB_NETWORK__ __PASSWORD_VAR__
services:
  __SEGMENT__-db:
    image: postgres:16-alpine
    container_name: __SEGMENT__-db
    restart: unless-stopped
    environment:
      POSTGRES_DB: __SEGMENT__
      POSTGRES_USER: __SEGMENT__
      POSTGRES_PASSWORD: ${__PASSWORD_VAR__:?missing __PASSWORD_VAR__ in .env}
    volumes: ["__SEGMENT__-db-data:/var/lib/postgresql/data"]
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U __SEGMENT__ -d __SEGMENT__"]
      interval: 5s
      timeout: 5s
      retries: 30
    networks: [__DB_NETWORK__]
    deploy: {resources: {limits: {memory: 256M}}}
volumes:
  __SEGMENT__-db-data: {}
```

- [ ] **Step 2: Create `team/db/mysql.yml`**

```yaml
# Database template, shared by flow A (render-registry) and team/ (up.sh). Tokens: __SEGMENT__ __DB_NETWORK__ __PASSWORD_VAR__
services:
  __SEGMENT__-db:
    image: mysql:8.4
    container_name: __SEGMENT__-db
    restart: unless-stopped
    environment:
      MYSQL_DATABASE: __SEGMENT__
      MYSQL_USER: __SEGMENT__
      MYSQL_PASSWORD: ${__PASSWORD_VAR__:?missing __PASSWORD_VAR__ in .env}
      MYSQL_RANDOM_ROOT_PASSWORD: "yes"
    command: >
      --character-set-server=utf8mb4 --collation-server=utf8mb4_0900_ai_ci
      --default-time-zone=+00:00 --performance-schema=OFF --innodb-buffer-pool-size=64M
    volumes: ["__SEGMENT__-db-data:/var/lib/mysql"]
    healthcheck:
      test: ["CMD-SHELL", "mysqladmin ping -h 127.0.0.1 -u__SEGMENT__ -p$$MYSQL_PASSWORD --silent"]
      interval: 5s
      timeout: 5s
      retries: 40
    networks: [__DB_NETWORK__]
    deploy: {resources: {limits: {memory: 512M}}}
volumes:
  __SEGMENT__-db-data: {}
```

- [ ] **Step 3: Append the failing render tests to `tests/test_render_registry.py`** (before the
  `if __name__` line)

```python
class RenderTest(unittest.TestCase):
    def setUp(self):
        self.out = rr.render(sample(), ROOT)
        self.micros = yaml.safe_load(self.out["registry/generated/micros.yml"])

    def test_platform_env(self):
        self.assertEqual(
            self.out["registry/generated/platform.env"].splitlines()[1:],
            [
                "GATEWAY_ALLOWLIST=users-service,course-service,market-service",
                "GATEWAY_ACCOUNT_EXEMPT=/api/users/**",
                "USERS_SCOPE_CATALOG=course.enrollment.read:course-service,"
                "users.profile.read:users-service",
            ],
        )

    def test_exempt_omitted_when_empty(self):
        reg = sample()
        del reg["platform"]["users-service"]["account_exempt"]
        env = rr.render(reg, ROOT)["registry/generated/platform.env"]
        self.assertNotIn("GATEWAY_ACCOUNT_EXEMPT", env)

    def test_micro_without_image_gets_network_but_no_service(self):
        self.assertIn("tpi-market", self.micros["networks"])
        self.assertNotIn("market-service", self.micros["services"])
        self.assertNotIn("market-db", self.micros["services"])
        self.assertIn("tpi-market", self.micros["services"]["api-gateway"]["networks"])

    def test_micro_with_postgres(self):
        svc = self.micros["services"]["course-service"]
        self.assertEqual(svc["container_name"], "course-service")
        self.assertEqual(svc["environment"]["DB_URL"], "jdbc:postgresql://course-db:5432/course")
        self.assertEqual(svc["environment"]["DB_USER"], "course")
        self.assertIn("tpi-course-db", svc["networks"])
        self.assertEqual(svc["labels"]["prometheus.port"], "8091")
        self.assertEqual(svc["healthcheck"]["test"][:3], ["CMD", "/hc/busybox", "wget"])
        self.assertNotIn("ports", svc)
        db = self.micros["services"]["course-db"]
        self.assertEqual(db["networks"], ["tpi-course-db"])
        self.assertIn("${COURSE_DB_PASSWORD:?", db["environment"]["POSTGRES_PASSWORD"])
        self.assertIn("course-db-data", self.micros["volumes"])

    def test_shared_services_join_every_micro_network(self):
        for shared in ("api-gateway", "eureka", "prometheus", "event-bus"):
            self.assertEqual(set(self.micros["services"][shared]["networks"]),
                             {"tpi-course", "tpi-market"})

    def test_metrics_false_drops_labels(self):
        reg = sample()
        reg["services"]["course-service"]["metrics"] = False
        micros = yaml.safe_load(rr.render(reg, ROOT)["registry/generated/micros.yml"])
        self.assertNotIn("labels", micros["services"]["course-service"])

    def test_clients_txt_carries_team(self):
        lines = self.out["registry/generated/clients.txt"].splitlines()[1:]
        self.assertEqual(lines, ["course-service cursos users.profile.read",
                                 "market-service mercado course.enrollment.read"])

    def test_env_block_lists_secrets_of_services_with_image(self):
        block = self.out[".env.example#block"]
        self.assertIn("COURSE_CLIENT_SECRET=", block)
        self.assertIn("COURSE_DB_PASSWORD=", block)
        self.assertNotIn("MARKET_", block)

    def test_platform_only_renders_empty_compose(self):
        reg = sample()
        reg["services"] = {}
        micros = rr.render(reg, ROOT)["registry/generated/micros.yml"]
        self.assertEqual(yaml.safe_load(micros), {})

    def test_apply_block_is_idempotent(self):
        block = self.out[".env.example#block"]
        once = rr.apply_block("A=1\n", block)
        self.assertEqual(rr.apply_block(once, block), once)


class CheckTest(unittest.TestCase):
    def test_check_detects_stale_and_write_fixes_it(self):
        import shutil
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(ROOT / "team" / "db", root / "team" / "db")
            (root / "registry").mkdir()
            shutil.copy(ROOT / "tests/fixtures/sample-services.yml", root / "registry/services.yml")
            (root / ".env.example").write_text("COMPOSE_PROJECT_NAME=tpi-compose\n")
            self.assertEqual(rr.main(["--check", "--root", str(root)]), 1)
            self.assertEqual(rr.main(["--root", str(root)]), 0)
            self.assertEqual(rr.main(["--check", "--root", str(root)]), 0)
```

- [ ] **Step 4: Run to verify they fail**

Run: `python3 -m unittest tests.test_render_registry -v`
Expected: `RenderTest` and `CheckTest` error with `AttributeError: module 'render_registry' has no attribute 'render'`.

- [ ] **Step 5: Append render and CLI to `scripts/render_registry.py`**

```python
ENV_BEGIN = "# >>> generated by scripts/render-registry.sh from registry/services.yml, do not edit"
ENV_END = "# <<< end of generated block"
HEADER = "# Generated by scripts/render-registry.sh from registry/services.yml. Do not edit.\n"
SHARED = ("api-gateway", "eureka", "prometheus", "event-bus")


def _db_fragment(root: Path, engine: str, seg: str) -> dict:
    text = (root / ENGINES[engine]["template"]).read_text()
    text = (text.replace("__SEGMENT__", seg)
                .replace("__DB_NETWORK__", f"tpi-{seg}-db")
                .replace("__PASSWORD_VAR__", f"{env_prefix(seg)}_DB_PASSWORD"))
    return yaml.safe_load(text)


def _micro_service(name: str, e: dict) -> dict:
    seg, port = e["segment"], e["port"]
    prefix = env_prefix(seg)
    svc = {
        "image": e["image"],
        "container_name": name,
        "restart": "unless-stopped",
        "expose": [str(port), str(port + 1)],
        "environment": {
            "SERVER_PORT": str(port),
            "MANAGEMENT_PORT": str(port + 1),
            "EUREKA_URL": "http://eureka:8761/eureka/",
            "GATEWAY_URL": "http://api-gateway:8080",
            "JWKS_URL": "http://api-gateway:8080/.well-known/jwks.json",
            "KAFKA_SERVERS": "event-bus:29092",
            "APP_CLIENT_ID": name,
            "APP_CLIENT_SECRET": f"${{{prefix}_CLIENT_SECRET:-}}",
        },
        "volumes": ["hc:/hc:ro"],
        "depends_on": {
            "hc-tools": {"condition": "service_completed_successfully"},
            "eureka": {"condition": "service_healthy"},
        },
        "healthcheck": {
            "test": ["CMD", "/hc/busybox", "wget", "-q", "--spider",
                     f"http://127.0.0.1:{port + 1}/actuator/health/readiness"],
            "interval": "10s", "timeout": "5s", "retries": 30, "start_period": "60s",
        },
        "networks": {f"tpi-{seg}": {}},
        "deploy": {"resources": {"limits": {"memory": "768M"}}},
    }
    if e.get("metrics", True):
        svc["labels"] = {"prometheus.scrape": "true", "prometheus.port": str(port + 1),
                         "prometheus.path": "/actuator/prometheus"}
    engine = e.get("database", "none")
    if engine != "none":
        svc["environment"].update({
            "DB_URL": ENGINES[engine]["url"].format(seg=seg),
            "DB_USER": seg,
            "DB_PASSWORD": f"${{{prefix}_DB_PASSWORD:?missing {prefix}_DB_PASSWORD in .env}}",
        })
        svc["networks"][f"tpi-{seg}-db"] = {}
        svc["depends_on"][f"{seg}-db"] = {"condition": "service_healthy"}
    return svc


def render(reg: dict, root: Path = ROOT) -> dict[str, str]:
    platform = reg.get("platform") or {}
    services = reg.get("services") or {}
    entries = [*platform.items(), *services.items()]

    exempt = [e["account_exempt"] for _, e in entries if (e or {}).get("account_exempt")]
    catalog = sorted(f"{scope}:{name}" for name, e in entries for scope in (e or {}).get("offers") or [])
    env_lines = [f"GATEWAY_ALLOWLIST={','.join(name for name, _ in entries)}"]
    if exempt:
        env_lines.append(f"GATEWAY_ACCOUNT_EXEMPT={','.join(exempt)}")
    env_lines.append(f"USERS_SCOPE_CATALOG={','.join(catalog)}")

    compose: dict = {"services": {}, "networks": {}, "volumes": {}}
    secrets: list[str] = []
    for name, e in services.items():
        seg = e["segment"]
        net = f"tpi-{seg}"
        compose["networks"][net] = {"name": net}
        for shared in SHARED:
            compose["services"].setdefault(shared, {"networks": {}})["networks"][net] = {}
        if "image" not in e:
            continue
        compose["services"][name] = _micro_service(name, e)
        prefix = env_prefix(seg)
        if e.get("needs"):
            secrets.append(f"{prefix}_CLIENT_SECRET=")
        engine = e.get("database", "none")
        if engine != "none":
            compose["networks"][f"{net}-db"] = {"name": f"{net}-db"}
            fragment = _db_fragment(root, engine, seg)
            compose["services"].update(fragment.get("services", {}))
            compose["volumes"].update(fragment.get("volumes", {}))
            secrets.append(f"{prefix}_DB_PASSWORD=")
    compose = {k: v for k, v in compose.items() if v}
    micros = HEADER + (yaml.safe_dump(compose, sort_keys=False) if compose else "{}\n")

    clients = [f"{name} {e['team']} {','.join(e['needs'])}\n"
               for name, e in services.items() if e.get("needs")]
    return {
        "registry/generated/platform.env": HEADER + "\n".join(env_lines) + "\n",
        "registry/generated/micros.yml": micros,
        "registry/generated/clients.txt": HEADER + "".join(clients),
        ".env.example#block": "\n".join([ENV_BEGIN, *secrets, ENV_END]) + "\n",
    }


def apply_block(text: str, block: str) -> str:
    start = text.find(ENV_BEGIN)
    end = text.find(ENV_END)
    if start == -1 or end == -1:
        return text.rstrip("\n") + "\n\n" + block
    end = text.find("\n", end)
    end = len(text) if end == -1 else end + 1
    return text[:start] + block + text[end:]


def outputs(reg: dict, root: Path) -> dict[str, str]:
    files = render(reg, root)
    block = files.pop(".env.example#block")
    env_path = root / ".env.example"
    files[".env.example"] = apply_block(env_path.read_text() if env_path.exists() else "", block)
    return files


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="diff against the repo, write nothing")
    parser.add_argument("--root", type=Path, default=ROOT)
    args = parser.parse_args(argv)
    root = args.root
    reg = yaml.safe_load((root / "registry/services.yml").read_text())
    errors = validate(reg)
    if errors:
        print("registry/services.yml is invalid:", file=sys.stderr)
        for error in errors:
            print(f"  - {error}", file=sys.stderr)
        return 2
    files = outputs(reg, root)
    if args.check:
        stale = []
        for rel, content in files.items():
            path = root / rel
            current = path.read_text() if path.exists() else ""
            if current != content:
                stale.append(rel)
                sys.stdout.writelines(difflib.unified_diff(
                    current.splitlines(True), content.splitlines(True), f"a/{rel}", f"b/{rel}"))
        if stale:
            print(f"Out of date: {', '.join(stale)}. Run scripts/render-registry.sh and commit.",
                  file=sys.stderr)
            return 1
        print("registry/generated is up to date")
        return 0
    for rel, content in files.items():
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
    print("rendered: " + ", ".join(files))
    return 0


if __name__ == "__main__":
    sys.exit(main())
```

- [ ] **Step 6: Create `scripts/render-registry.sh`**

```bash
#!/usr/bin/env bash
# Runs scripts/render_registry.py with a local Python that has PyYAML, or in a container otherwise.
set -euo pipefail
cd "$(dirname "$0")/.."
if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
  exec python3 scripts/render_registry.py "$@"
fi
export MSYS_NO_PATHCONV=1
exec docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/work" -w /work python:3.12-slim \
  sh -c 'pip install -q --no-cache-dir --disable-pip-version-check --target /tmp/py pyyaml==6.0.2 \
         && PYTHONPATH=/tmp/py python scripts/render_registry.py "$@"' sh "$@"
```

Run: `chmod +x scripts/render-registry.sh scripts/render_registry.py`

- [ ] **Step 7: Run the tests to verify they pass**

Run: `python3 -m unittest discover -s tests -v`
Expected: all tests `ok`.

- [ ] **Step 8: Commit** (only if authorized)

```bash
git add scripts/ team/db/ tests/
git commit -m "feat(registry): render platform.env, micros.yml and clients.txt from the registry"
```

---

### Task 4: Base compose (flow A)

**Files:**
- Create: `docker-compose.yml`, `config/api-gateway.env`, `config/users-service.env`,
  `nginx/default.conf.template`, `nginx/proxy-common.inc`, `.env.example`, `registry/services.yml`
- Generate: `registry/generated/*` (via the renderer)

**Interfaces:**
- Consumes: `registry/generated/platform.env` and `micros.yml` (Task 3). The renderer adds networks to
  `api-gateway`, `eureka`, `prometheus` and `event-bus`, so those service names must not change.
- Produces: the service names `hc-tools`, `jwt-keys`, `nginx`, `webapp`, `eureka`, `mysql`, `redis`,
  `event-bus`, `users-service`, `api-gateway`, `prometheus`, `grafana`; the volume `hc`; and the
  networks `tpi-front`, `tpi-edge`, `tpi-data`, `tpi-users`, `tpi-monitoring`. Task 5 fills in the
  `prometheus` and `grafana` definitions, and Task 6 overrides by these names.

- [ ] **Step 1: Create `registry/services.yml`**

```yaml
# The register of the platform. Micros enter through onboarding PRs (docs/onboarding.md).
tailnet: tail767776.ts.net

platform:
  users-service:
    segment: users
    offers: [users.profile.read]
    account_exempt: /api/users/**

services: {}
```

- [ ] **Step 2: Create `config/api-gateway.env`**

```env
# Non-secret gateway tunables. Defaults for everything else: api-gateway application.yml.
# Docker hands out 192.168.x once the 172.16/12 pool runs out (many micro networks): trust both.
GATEWAY_TRUSTED_PROXIES=172.16.0.0/12,192.168.0.0/16,127.0.0.1/32
BULKHEAD_ENABLED=true
BULKHEAD_MAX_CONCURRENT=64
```

- [ ] **Step 3: Create `config/users-service.env`**

```env
# Non-secret users-service tunables. Defaults for everything else: users application.yml.
# No TLS in front of the platform (flow A and tailnet HTTP): Secure cookies would never be sent.
COOKIE_SECURE=false
REGISTRATION_ALLOWED_DOMAINS=frc.utn.edu.ar
TOPIC_COURSE_EVENTS=course-events
```

- [ ] **Step 4: Create `nginx/proxy-common.inc`**

```nginx
# Shared by every location that forwards: without X-Forwarded-For the per-IP rate limit collapses.
proxy_http_version 1.1;
proxy_set_header Connection "";
proxy_set_header Host              $host;
proxy_set_header X-Real-IP         $remote_addr;
proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header X-Forwarded-Host  $host;
proxy_connect_timeout 5s;
proxy_send_timeout    30s;
proxy_read_timeout    30s;
proxy_intercept_errors off;
```

- [ ] **Step 5: Create `nginx/default.conf.template`** (the nginx image runs envsubst only over
  variables defined in its environment, so `$host` and friends are untouched)

```nginx
upstream api_gateway {
    server api-gateway:8080;
    keepalive 32;
}

server {
    listen 3000;
    server_name _;
    client_max_body_size 2m;

    location = /healthz {
        access_log off;
        default_type text/plain;
        return 200 "ok\n";
    }

    location /api/ {
        proxy_pass http://api_gateway;
        include /etc/nginx/conf.d/proxy-common.inc;
    }

    location = /api {
        proxy_pass http://api_gateway;
        include /etc/nginx/conf.d/proxy-common.inc;
    }

    location /.well-known/ {
        proxy_pass http://api_gateway;
        include /etc/nginx/conf.d/proxy-common.inc;
    }

    location /grafana/ {
        proxy_pass http://grafana:3000;
        include /etc/nginx/conf.d/proxy-common.inc;
    }

    location / {
        proxy_pass http://webapp:${WEBAPP_PORT};
        include /etc/nginx/conf.d/proxy-common.inc;
    }
}
```

- [ ] **Step 6: Create `docker-compose.yml`**

```yaml
# Whole platform on one PC. Layering and profiles come from COMPOSE_FILE / COMPOSE_PROFILES in .env.
services:

  # Distroless images have no shell or wget: healthchecks run this static busybox from a volume.
  hc-tools:
    image: busybox:1.37-musl
    command: ["cp", "/bin/busybox", "/hc/busybox"]
    volumes: ["hc:/hc"]
    network_mode: none
    restart: "no"

  jwt-keys:
    image: mysql:8.4
    environment:
      KID: ${JWT_ACTIVE_KID:-dev}
    entrypoint: ["sh", "-ec"]
    command:
      - |
        mkdir -p /keys/jwks
        [ -f /keys/jwt-private.pem ] || openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out /keys/jwt-private.pem
        [ -f "/keys/jwks/$$KID.pem" ] || openssl rsa -in /keys/jwt-private.pem -pubout -out "/keys/jwks/$$KID.pem"
        chmod 555 /keys /keys/jwks
        chmod 444 /keys/jwt-private.pem /keys/jwks/*.pem
    volumes: ["jwt-secrets:/keys"]
    network_mode: none
    restart: "no"

  nginx:
    image: nginx:1.27-alpine
    container_name: nginx
    ports: ["127.0.0.1:3000:3000"]
    environment:
      WEBAPP_PORT: ${WEBAPP_PORT:-80}
    volumes:
      - ./nginx/default.conf.template:/etc/nginx/templates/default.conf.template:ro
      - ./nginx/proxy-common.inc:/etc/nginx/conf.d/proxy-common.inc:ro
    healthcheck:
      test: ["CMD-SHELL", "wget -qO- --timeout=3 http://127.0.0.1:3000/healthz >/dev/null"]
      interval: 15s
      timeout: 5s
      retries: 5
    depends_on:
      api-gateway: {condition: service_healthy}
      webapp: {condition: service_healthy}
      grafana: {condition: service_started}
    networks: [tpi-edge, tpi-front, tpi-monitoring]
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 64M}}}

  webapp:
    image: ${WEBAPP_IMAGE:?missing WEBAPP_IMAGE in .env}
    container_name: webapp
    healthcheck:
      test: ["CMD-SHELL", "wget -qO- --timeout=3 http://127.0.0.1:${WEBAPP_PORT:-80}/ >/dev/null"]
      interval: 15s
      timeout: 5s
      retries: 5
    networks: [tpi-front]
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 64M}}}

  eureka:
    image: steeltoeoss/eureka-server:4.1.1
    container_name: eureka
    ports: ["127.0.0.1:8761:8761"]
    healthcheck:
      test: ["CMD-SHELL", "wget -qO- --timeout=3 http://127.0.0.1:8761/actuator/health | grep -q UP"]
      interval: 10s
      timeout: 5s
      retries: 30
      start_period: 30s
    networks: [tpi-users]
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 384M}}}

  mysql:
    image: mysql:8.4
    container_name: mysql
    environment:
      MYSQL_DATABASE: users
      MYSQL_ROOT_PASSWORD: ${MYSQL_ROOT_PASSWORD:?missing MYSQL_ROOT_PASSWORD in .env}
    command: >
      --character-set-server=utf8mb4 --collation-server=utf8mb4_0900_ai_ci --default-time-zone=+00:00
    volumes: ["mysql-data:/var/lib/mysql"]
    healthcheck:
      test: ["CMD-SHELL", "mysqladmin ping -h 127.0.0.1 -uroot -p$$MYSQL_ROOT_PASSWORD --silent"]
      interval: 5s
      timeout: 5s
      retries: 30
      start_period: 20s
    networks: [tpi-data]
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 1G}}}

  redis:
    image: redis:7.4-alpine
    container_name: redis
    command: ["redis-server", "--appendonly", "yes"]   # sessions have no TTL: without AOF a restart logs everyone out
    volumes: ["redis-data:/data"]
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
      interval: 5s
      timeout: 3s
      retries: 30
    networks: [tpi-data]
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 256M}}}

  # Group 2's broker contract (docs/kafka-contract.md). The server drops this profile once they run their own.
  event-bus:
    image: apache/kafka:4.1.0
    container_name: event-bus
    profiles: [kafka]
    environment:
      KAFKA_NODE_ID: 1
      KAFKA_PROCESS_ROLES: broker,controller
      KAFKA_CONTROLLER_QUORUM_VOTERS: 1@event-bus:9093
      KAFKA_LISTENERS: PLAINTEXT://:29092,CONTROLLER://:9093
      KAFKA_ADVERTISED_LISTENERS: PLAINTEXT://event-bus:29092
      KAFKA_LISTENER_SECURITY_PROTOCOL_MAP: PLAINTEXT:PLAINTEXT,CONTROLLER:PLAINTEXT
      KAFKA_INTER_BROKER_LISTENER_NAME: PLAINTEXT
      KAFKA_CONTROLLER_LISTENER_NAMES: CONTROLLER
      KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR: 1
      KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR: 1
      KAFKA_TRANSACTION_STATE_LOG_MIN_ISR: 1
      KAFKA_GROUP_INITIAL_REBALANCE_DELAY_MS: 0
      KAFKA_AUTO_CREATE_TOPICS_ENABLE: "true"
      KAFKA_HEAP_OPTS: "-Xmx512m -Xms256m"
    volumes: ["kafka-data:/var/lib/kafka/data"]
    healthcheck:
      test: ["CMD-SHELL", "/opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:29092 --list >/dev/null 2>&1"]
      interval: 10s
      timeout: 10s
      retries: 30
      start_period: 30s
    networks: [tpi-users]
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 1G}}}

  users-service:
    image: ${USERS_IMAGE:?missing USERS_IMAGE in .env}
    container_name: users-service
    labels:
      prometheus.scrape: "true"
      prometheus.port: "8083"
      prometheus.path: "/actuator/prometheus"
    expose: ["8082", "8083"]   # never ports: the X-* headers are only trustworthy behind the gateway
    env_file:
      - path: config/users-service.env
        required: false
      - path: registry/generated/platform.env
        required: true
    environment:
      DB_URL: "jdbc:mysql://mysql:3306/users?connectionTimeZone=UTC&preserveInstants=true"
      DB_USER: root
      DB_PASSWORD: ${MYSQL_ROOT_PASSWORD}
      REDIS_HOST: redis
      REDIS_PORT: "6379"
      KAFKA_SERVERS: event-bus:29092
      EUREKA_URL: http://eureka:8761/eureka/
      JWT_PRIVATE_KEY_PATH: /run/secrets/jwt-private.pem
      JWT_PUBLIC_KEYS_DIR: /run/secrets/jwks
      JWT_ACTIVE_KID: ${JWT_ACTIVE_KID:-dev}
      USERS_FRONT_URL: ${USERS_FRONT_URL:?missing USERS_FRONT_URL in .env}
      ADMIN_BOOTSTRAP_EMAIL: ${ADMIN_BOOTSTRAP_EMAIL:-admin@frc.utn.edu.ar}
      ADMIN_BOOTSTRAP_PASSWORD: ${ADMIN_BOOTSTRAP_PASSWORD:-}
      ADMIN_BREAKGLASS_SECRET_HASH: ${ADMIN_BREAKGLASS_SECRET_HASH:-}
      GITHUB_CLIENT_SECRET: ${GITHUB_CLIENT_SECRET:-}
    volumes: ["jwt-secrets:/run/secrets:ro", "hc:/hc:ro"]
    depends_on:
      hc-tools: {condition: service_completed_successfully}
      jwt-keys: {condition: service_completed_successfully}
      mysql: {condition: service_healthy}
      redis: {condition: service_healthy}
      eureka: {condition: service_healthy}
      event-bus: {condition: service_healthy, required: false}
    healthcheck:
      test: ["CMD", "/hc/busybox", "wget", "-q", "--spider", "http://127.0.0.1:8083/actuator/health/readiness"]
      interval: 10s
      timeout: 5s
      retries: 30
      start_period: 60s
    networks: [tpi-users, tpi-data]
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 768M}}}

  api-gateway:
    image: ${GATEWAY_IMAGE:?missing GATEWAY_IMAGE in .env}
    container_name: api-gateway
    labels:
      prometheus.scrape: "true"
      prometheus.port: "8081"
      prometheus.path: "/actuator/prometheus"
    expose: ["8080", "8081"]
    env_file:
      - path: config/api-gateway.env
        required: false
      - path: registry/generated/platform.env
        required: true
    environment:
      JWKS_URI: http://users-service:8082/.well-known/jwks.json
      REDIS_HOST: redis
      REDIS_PORT: "6379"
      EUREKA_URL: http://eureka:8761/eureka/
    volumes: ["hc:/hc:ro"]
    depends_on:
      hc-tools: {condition: service_completed_successfully}
      users-service: {condition: service_healthy}
      redis: {condition: service_healthy}
      eureka: {condition: service_healthy}
    healthcheck:
      test: ["CMD", "/hc/busybox", "wget", "-q", "--spider", "http://127.0.0.1:8081/actuator/health/readiness"]
      interval: 10s
      timeout: 5s
      retries: 30
      start_period: 45s
    networks: [tpi-edge, tpi-data, tpi-users]
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 768M}}}

  prometheus:
    image: prom/prometheus:v3.13.3
    container_name: prometheus
    user: root   # reads /var/run/docker.sock for label discovery
    ports: ["127.0.0.1:9090:9090"]
    volumes:
      - ./monitoring/prometheus.yml:/etc/prometheus/prometheus.yml:ro
      - ./monitoring/targets/local:/etc/prometheus/targets:ro
      - /var/run/docker.sock:/var/run/docker.sock:ro
    networks: [tpi-monitoring, tpi-users]
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 256M}}}

  grafana:
    image: grafana/grafana:13.0.9
    container_name: grafana
    ports: ["127.0.0.1:3001:3000"]
    environment:
      GF_SECURITY_ADMIN_USER: admin
      GF_SECURITY_ADMIN_PASSWORD: ${GRAFANA_ADMIN_PASSWORD:-admin}
      GF_SERVER_ROOT_URL: "%(protocol)s://%(domain)s:%(http_port)s/grafana/"
      GF_SERVER_SERVE_FROM_SUB_PATH: "true"
    volumes:
      - grafana-data:/var/lib/grafana
      - ./monitoring/grafana/provisioning:/etc/grafana/provisioning:ro
      - ./monitoring/grafana/dashboards:/var/lib/grafana/dashboards:ro
    depends_on: [prometheus]
    networks: [tpi-monitoring]
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 256M}}}

networks:
  tpi-front: {}
  tpi-edge: {}
  tpi-data: {}
  tpi-users: {}
  tpi-monitoring: {}

volumes:
  hc: {}
  jwt-secrets: {}
  mysql-data: {}
  redis-data: {}
  kafka-data: {}
  grafana-data: {}
```

- [ ] **Step 7: Create `.env.example`** (the generated block is appended in Step 8)

```env
# Flow A: whole platform on one PC. Copy to .env and fill in. .env never goes to git.
COMPOSE_FILE=docker-compose.yml:registry/generated/micros.yml
COMPOSE_PROJECT_NAME=tpi-compose
COMPOSE_PROFILES=kafka

# Images. Org images once users and gateway are released; personal images until then.
USERS_IMAGE=ghcr.io/412061-ibazeta/tpi-users-service:20260920-3025e3f
GATEWAY_IMAGE=ghcr.io/412061-ibazeta/tpi-api-gateway:20260920-3025e3f
WEBAPP_IMAGE=ghcr.io/412061-ibazeta/tpi-webapp:20260920-3025e3f
# Port the webapp image listens on: 4200 for tpi-webapp, 80 for the FE team's image.
WEBAPP_PORT=4200

# Secrets.
MYSQL_ROOT_PASSWORD=
ADMIN_BOOTSTRAP_PASSWORD=
ADMIN_BREAKGLASS_SECRET_HASH=
GITHUB_CLIENT_SECRET=
GRAFANA_ADMIN_PASSWORD=admin

JWT_ACTIVE_KID=dev
USERS_FRONT_URL=http://localhost:3000
ADMIN_BOOTSTRAP_EMAIL=admin@frc.utn.edu.ar
```

- [ ] **Step 8: Render and validate**

Run:
```bash
scripts/render-registry.sh
cat registry/generated/platform.env
./scripts/ci-verify.sh
```
Expected: `platform.env` contains `GATEWAY_ALLOWLIST=users-service`,
`GATEWAY_ACCOUNT_EXEMPT=/api/users/**` and `USERS_SCOPE_CATALOG=users.profile.read:users-service`.
`.env.example` ends with the empty generated block. `ci-verify.sh` prints `OK flow A`,
`SKIP server`, `OK registry render` and `OK unit tests`.

- [ ] **Step 9: Assert no host port escapes `127.0.0.1`**

Run: `docker compose --env-file <(sed -E 's/=$/=x/' .env.example) config --format json | python3 -c "import json,sys; c=json.load(sys.stdin); print([ (n,p.get('host_ip')) for n,s in c['services'].items() for p in s.get('ports',[]) ])"`
Expected: every entry has `'127.0.0.1'`.

- [ ] **Step 10: Commit** (only if authorized)

```bash
git add docker-compose.yml config/ nginx/ .env.example registry/
git commit -m "feat(compose): base compose for the whole platform on one PC"
```

---

### Task 5: Observability (label discovery, Eureka discovery, Grafana)

**Files:**
- Create: `monitoring/prometheus.yml`, `monitoring/targets/local/empty.json`,
  `monitoring/targets/server/gateway.json`,
  `monitoring/grafana/provisioning/datasources/prometheus.yml`,
  `monitoring/grafana/provisioning/dashboards/dashboard.yml`,
  `monitoring/grafana/dashboards/spring-boot.json` (copied from `COMPOSE DEFO`)

**Interfaces:**
- Consumes: the `prometheus.*` labels written by Tasks 3 and 4.
- Produces: the `/etc/prometheus/targets/*.json` file-SD directory. The base mounts
  `monitoring/targets/local` there, and Task 6 replaces it with `monitoring/targets/server` (Compose
  merges volumes by target path). The glob always matches a file, so Prometheus logs no error on
  every refresh.

- [ ] **Step 1: Create `monitoring/prometheus.yml`**

```yaml
global:
  scrape_interval: 15s

scrape_configs:
  # Local containers opt in with prometheus.scrape/port/path labels (docs/observability.md).
  - job_name: docker-labels
    docker_sd_configs:
      - host: unix:///var/run/docker.sock
        match_first_network: false   # default true sees only the alphabetically first network and drops targets
    relabel_configs:
      - source_labels: [__meta_docker_container_label_prometheus_scrape]
        regex: "true"
        action: keep
      - source_labels: [__meta_docker_network_name]
        regex: "(.+_)?tpi-(data|front|edge)"
        action: drop
      - source_labels: [__meta_docker_container_name]
        regex: "/(.+)"
        target_label: job
      - source_labels: [__meta_docker_container_name, __meta_docker_container_label_prometheus_port]
        regex: "/(.+);(.+)"
        replacement: "$1:$2"
        target_label: __address__
      - source_labels: [__meta_docker_container_label_prometheus_path]
        regex: "(.+)"
        target_label: __metrics_path__

  # Remote micros (tailnet 100.x) straight from Eureka: current IP plus the management.port metadata.
  - job_name: eureka
    metrics_path: /actuator/prometheus
    eureka_sd_configs:
      - server: http://eureka:8761/eureka
    relabel_configs:
      - source_labels: [__meta_eureka_app_instance_ip_addr]
        regex: "100\\..+"
        action: keep
      - source_labels: [__meta_eureka_app_name]
        regex: "API-GATEWAY"
        action: drop
      # No management.port metadata (e.g. not Spring, or metrics: false): nothing to scrape, no DOWN target.
      - source_labels: [__meta_eureka_app_instance_metadata_management_port]
        regex: ".+"
        action: keep
      - source_labels: [__meta_eureka_app_instance_ip_addr, __meta_eureka_app_instance_metadata_management_port]
        regex: "(.+);(.+)"
        replacement: "$1:$2"
        target_label: __address__
      - source_labels: [__meta_eureka_app_name]
        target_label: job
        action: lowercase

  # Static targets mounted by an override (server: the gateway shares the sidecar namespace).
  - job_name: files
    file_sd_configs:
      - files: ["/etc/prometheus/targets/*.json"]
```

- [ ] **Step 2: Create `monitoring/targets/local/empty.json` with the content `[]`, and
  `monitoring/targets/server/gateway.json`:**

```json
[
  {"targets": ["127.0.0.1:8081"], "labels": {"job": "api-gateway", "__metrics_path__": "/actuator/prometheus"}}
]
```

- [ ] **Step 3: Copy Grafana provisioning and dashboard from `COMPOSE DEFO`**

```bash
DEFO="<path to the extracted COMPOSE DEFO>"
mkdir -p monitoring/grafana/provisioning/datasources monitoring/grafana/provisioning/dashboards monitoring/grafana/dashboards
cp "$DEFO/monitoring/grafana/provisioning/datasources/prometheus.yml" monitoring/grafana/provisioning/datasources/
cp "$DEFO/monitoring/grafana/provisioning/dashboards/dashboard.yml"   monitoring/grafana/provisioning/dashboards/
cp "$DEFO/monitoring/grafana/dashboards/spring-boot.json"             monitoring/grafana/dashboards/
```

The datasource keeps `url: http://prometheus:9090`. In flow A that resolves to the container, and on
the server to the sidecar alias.

- [ ] **Step 4: Validate the Prometheus config**

Run: `docker run --rm -v "$PWD/monitoring:/m:ro" --entrypoint promtool prom/prometheus:v3.13.3 check config /m/prometheus.yml`
Expected: `SUCCESS: /m/prometheus.yml is valid prometheus config file syntax`.

- [ ] **Step 5: Validate the compose**

Run: `./scripts/ci-verify.sh`
Expected: `OK flow A`.

- [ ] **Step 6: Commit** (only if authorized)

```bash
git add monitoring/
git commit -m "feat(observability): discover targets by labels and by Eureka"
```

---

### Task 6: Server override

**Files:**
- Create: `docker-compose.mesh.yml`, `.env.server.example`

**Interfaces:**
- Consumes: the service names and networks from Task 4, and `monitoring/targets/server/` from
  Task 5.
- Produces: the server layering that phase 1 deploys.

- [ ] **Step 1: Create `docker-compose.mesh.yml`**

```yaml
# Server: the tailnet is the only way in. Load after docker-compose.yml (see .env.server.example).
services:
  tailscale:
    image: tailscale/tailscale:v1.102.3
    container_name: tailscale
    hostname: ${TS_HOSTNAME:-tpi-plataforma}
    environment:
      TS_AUTHKEY: ${TS_AUTHKEY:?missing TS_AUTHKEY in .env}
      TS_HOSTNAME: ${TS_HOSTNAME:-tpi-plataforma}
      TS_STATE_DIR: /var/lib/tailscale
      TS_USERSPACE: "false"
      TS_SOCKET: /var/run/tailscale/tailscaled.sock
      TS_EXTRA_ARGS: ${TS_EXTRA_ARGS:-}
    volumes:
      - tailscale-state:/var/lib/tailscale
      - tailscale-sock:/var/run/tailscale
      - /dev/net/tun:/dev/net/tun
    cap_add: [NET_ADMIN, NET_RAW]
    healthcheck:
      test: ["CMD-SHELL", "tailscale --socket=/var/run/tailscale/tailscaled.sock status --json | grep -q '\"BackendState\": \"Running\"'"]
      interval: 5s
      timeout: 3s
      retries: 60
      start_period: 20s
    networks:
      tpi-edge: {aliases: [api-gateway]}
      tpi-users: {aliases: [api-gateway]}
      tpi-data: {}
      tpi-monitoring: {aliases: [prometheus]}
    restart: unless-stopped
    deploy: {resources: {limits: {memory: 128M}}}

  # One-shot: tailnet :80 -> nginx, :8761 -> eureka. Nothing else (never :8082).
  tailscale-serve:
    image: tailscale/tailscale:v1.102.3
    entrypoint: ["/bin/sh", "-c"]
    command:
      - |
        set -e
        S=--socket=/var/run/tailscale/tailscaled.sock
        tailscale $$S serve reset
        tailscale $$S serve --bg --http=80 http://nginx:3000
        tailscale $$S serve --bg --tcp=8761 tcp://eureka:8761
        tailscale $$S serve status
    volumes: ["tailscale-sock:/var/run/tailscale"]
    depends_on:
      tailscale: {condition: service_healthy}
      nginx: {condition: service_healthy}
      eureka: {condition: service_healthy}
    network_mode: none
    restart: "no"

  api-gateway:
    network_mode: service:tailscale
    networks: !reset null
    labels: !reset {}   # scraped as a static target: docker SD cannot address a shared namespace
    depends_on:
      tailscale: {condition: service_healthy}

  prometheus:
    network_mode: service:tailscale
    networks: !reset null
    ports: !reset []
    volumes:
      - ./monitoring/targets/server:/etc/prometheus/targets:ro
    depends_on:
      tailscale: {condition: service_healthy}

  nginx:
    ports: !reset []
  eureka:
    ports: !reset []
  grafana:
    ports: !reset []
    environment:
      GF_SECURITY_ADMIN_PASSWORD: ${GRAFANA_ADMIN_PASSWORD:?set GRAFANA_ADMIN_PASSWORD in .env}   # reachable from the tailnet via /grafana/

volumes:
  tailscale-state: {}
  tailscale-sock: {}
```

- [ ] **Step 2: Create `.env.server.example`**

```env
# Server (phase 1). Copy to .env on the server. .env never goes to git.
COMPOSE_FILE=docker-compose.yml:docker-compose.mesh.yml
COMPOSE_PROJECT_NAME=tpi-plataforma
COMPOSE_PROFILES=kafka

USERS_IMAGE=ghcr.io/412061-ibazeta/tpi-users-service:20260920-3025e3f
GATEWAY_IMAGE=ghcr.io/412061-ibazeta/tpi-api-gateway:20260920-3025e3f
WEBAPP_IMAGE=ghcr.io/412061-ibazeta/tpi-webapp:20260920-3025e3f
WEBAPP_PORT=4200

# Tagged auth key (tag:plataforma). Given privately, never in a group, issue or commit.
TS_AUTHKEY=
TS_HOSTNAME=tpi-plataforma

MYSQL_ROOT_PASSWORD=
ADMIN_BOOTSTRAP_PASSWORD=
ADMIN_BREAKGLASS_SECRET_HASH=
GITHUB_CLIENT_SECRET=
GRAFANA_ADMIN_PASSWORD=

JWT_ACTIVE_KID=dev
USERS_FRONT_URL=http://tpi-plataforma.tail767776.ts.net
ADMIN_BOOTSTRAP_EMAIL=admin@frc.utn.edu.ar
```

- [ ] **Step 3: Validate and assert no published port**

Run:
```bash
./scripts/ci-verify.sh
docker compose --env-file <(sed -E 's/=$/=x/' .env.server.example) config --format json \
  | python3 -c "import json,sys; c=json.load(sys.stdin); bad=[n for n,s in c['services'].items() if s.get('ports')]; print('published:', bad); sys.exit(1 if bad else 0)"
```
Expected: `OK flow A`, `OK server`, then `published: []` and exit 0.

- [ ] **Step 4: Commit** (only if authorized)

```bash
git add docker-compose.mesh.yml .env.server.example
git commit -m "feat(compose): server override with the tailnet as the only way in"
```

---

### Task 7: Flow A end-to-end smoke test

**Files:**
- Create: `scripts/smoke-flow-a.sh`

**Interfaces:**
- Consumes: the whole flow A stack. Needs `docker login ghcr.io` (token with `read:packages`) and a
  local `.env` built from `.env.example`, with the values from `COMPOSE DEFO`'s `.env` (Ramiro
  authorized their use: test environment).

- [ ] **Step 1: Create `scripts/smoke-flow-a.sh`**

```bash
#!/usr/bin/env bash
# Starts flow A and checks the things the design promises. Read-only after `up`; prints no secret.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f .env ] || { echo "missing .env (copy .env.example and fill it)"; exit 1; }

ok()   { echo "OK    $1"; }
fail() { echo "FAIL  $1"; rc=1; }
rc=0

docker compose up -d --wait --wait-timeout 420 || fail "stack did not become healthy"

for s in users-service api-gateway nginx; do
  st="$(docker inspect -f '{{.State.Health.Status}}' "$s" 2>/dev/null || echo missing)"
  [ "$st" = healthy ] && ok "$s healthy" || fail "$s is $st"
done

code="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/.well-known/jwks.json)"
[ "$code" = 200 ] && ok "JWKS through nginx and the gateway" || fail "JWKS returned $code"

code="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/api/nope/public/x)"
[ "$code" = 404 ] && ok "unknown route answers 404" || fail "unknown route returned $code"

sleep 20   # docker SD refresh
targets="$(curl -s http://127.0.0.1:9090/api/v1/targets)"
for job in users-service api-gateway; do
  n="$(printf '%s' "$targets" | python3 -c "import json,sys; t=json.load(sys.stdin)['data']['activeTargets']; print(sum(1 for x in t if x['labels'].get('job')=='$job' and x['health']=='up'))")"
  [ "$n" = 1 ] && ok "prometheus: $job up once" || fail "prometheus: $job up $n times"
done

code="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/grafana/login)"
[ "$code" = 200 ] && ok "grafana through nginx /grafana/" || fail "grafana /grafana/ returned $code"

exit "$rc"
```

Run: `chmod +x scripts/smoke-flow-a.sh`

- [ ] **Step 2: Build a local `.env`** from `.env.example`, filling in `MYSQL_ROOT_PASSWORD`,
  `ADMIN_BOOTSTRAP_PASSWORD` and `ADMIN_BREAKGLASS_SECRET_HASH` from `COMPOSE DEFO/.env` (strip
  CRLF: `tr -d '\r'`). Do not commit it: `git status` must not list `.env`.

- [ ] **Step 3: Run the smoke test**

Run: `docker login ghcr.io && ./scripts/smoke-flow-a.sh`
Expected: every line `OK`, exit 0. If `users-service` is unhealthy, check `docker logs users-service`
for the JWT key path first (the keys must be readable: Task 4 sets `444`).

- [ ] **Step 4: Tear down**

Run: `docker compose down` (no `-v`, so the data volumes are kept)

- [ ] **Step 5: Commit** (only if authorized)

```bash
git add scripts/smoke-flow-a.sh
git commit -m "test(compose): smoke test for flow A"
```

---

### Task 8: Team template (local and mesh)

**Files:**
- Create: `team/docker-compose.yml`, `team/docker-compose.mesh.yml`, `team/.env.example`,
  `team/up.sh`, `team/.gitignore`

**Interfaces:**
- Consumes: the DB template tokens from Task 3, and the flow A network `tpi-<segment>` created by the
  render (explicit `name:`).
- Produces: the container names `${SERVICE_ID}` (micro) and `${SERVICE_ID}-mesh` (sidecar), and the
  generated DB file `team/.generated/db.yml`. Task 9 relies on these names.

- [ ] **Step 1: Create `team/.env.example`**

```env
# Filled by the levantar-micro skill from tpi-integration.yml. Copy to .env. .env never goes to git.
SERVICE_ID=course-service
SEGMENT=course
PORT=8090
# mysql | postgres | none
DATABASE=postgres
# Local build of the micro (path to the folder with its Dockerfile, relative to this file).
BUILD_CONTEXT=../..
# Mesh only: reusable auth key with tag:microservicio.
TS_AUTHKEY=
DB_PASSWORD=
APP_CLIENT_SECRET=
```

- [ ] **Step 2: Create `team/docker-compose.yml`** (local mode: joins the flow A network)

```yaml
# Team template, local mode: the micro joins network tpi-<segment> of a flow-A platform on this PC.
name: ${SERVICE_ID:?set SERVICE_ID in .env}
services:
  hc-tools:
    image: busybox:1.37-musl
    command: ["cp", "/bin/busybox", "/hc/busybox"]
    volumes: ["hc:/hc"]
    network_mode: none
    restart: "no"

  app:
    build: {context: "${BUILD_CONTEXT:-../..}", dockerfile: Dockerfile}
    container_name: ${SERVICE_ID}
    labels:
      prometheus.scrape: "true"
      prometheus.port: "${MGMT_PORT:?run through up.sh}"
      prometheus.path: "/actuator/prometheus"
    expose: ["${PORT:?set PORT in .env}", "${MGMT_PORT}"]   # never ports: only the gateway talks to the micro
    environment:
      SERVER_PORT: ${PORT}
      MANAGEMENT_PORT: ${MGMT_PORT}
      EUREKA_URL: http://${EUREKA_HOST:-eureka}:8761/eureka/
      GATEWAY_URL: http://${GATEWAY_HOST:-api-gateway}:8080
      JWKS_URL: http://${GATEWAY_HOST:-api-gateway}:8080/.well-known/jwks.json
      KAFKA_SERVERS: ${KAFKA_SERVERS:-event-bus:29092}
      APP_CLIENT_ID: ${SERVICE_ID}
      APP_CLIENT_SECRET: ${APP_CLIENT_SECRET:-}
      APP_INSTANCE_ID: ${APP_INSTANCE_ID:-}
    volumes: ["hc:/hc:ro"]
    depends_on:
      hc-tools: {condition: service_completed_successfully}
    healthcheck:
      test: ["CMD", "/hc/busybox", "wget", "-q", "--spider", "http://127.0.0.1:${MGMT_PORT}/actuator/health/readiness"]
      interval: 10s
      timeout: 5s
      retries: 30
      start_period: 60s
    networks: [platform, internal]
    restart: unless-stopped

networks:
  platform:
    name: tpi-${SEGMENT:?set SEGMENT in .env}
    external: true
  internal: {}

volumes:
  hc: {}
```

- [ ] **Step 3: Create `team/docker-compose.mesh.yml`**

```yaml
# Team template, mesh mode: the micro lives in a Tailscale sidecar's namespace and joins the server.
services:
  mesh:
    image: tailscale/tailscale:v1.102.3
    container_name: ${SERVICE_ID}-mesh
    hostname: ${SERVICE_ID}
    environment:
      TS_AUTHKEY: ${TS_AUTHKEY:?missing TS_AUTHKEY in .env}
      TS_HOSTNAME: ${SERVICE_ID}
      TS_STATE_DIR: /var/lib/tailscale
      TS_USERSPACE: "false"
    volumes:
      - mesh-state:/var/lib/tailscale
      - /dev/net/tun:/dev/net/tun
    cap_add: [NET_ADMIN, NET_RAW]
    dns: [100.100.100.100]   # the micro inherits this resolver: Docker names locally, the rest via MagicDNS
    healthcheck:
      test: ["CMD-SHELL", "tailscale status --json | grep -q '\"BackendState\": \"Running\"'"]
      interval: 5s
      timeout: 3s
      retries: 60
      start_period: 20s
    networks: [internal]
    restart: unless-stopped

  app:
    network_mode: service:mesh
    networks: !reset null
    labels: !reset {}
    depends_on:
      mesh: {condition: service_healthy}

networks:
  platform: !reset null

volumes:
  mesh-state: {}
```

- [ ] **Step 4: Create `team/up.sh`**

```bash
#!/usr/bin/env bash
# ./up.sh local | mesh   Starts the micro against a flow-A platform on this PC, or against the server.
set -euo pipefail
cd "$(dirname "$0")"
MODE="${1:-}"
case "$MODE" in local|mesh) ;; *) echo "usage: ./up.sh local|mesh"; exit 2 ;; esac
[ -f .env ] || { echo "missing .env: copy .env.example (levantar-micro fills it)"; exit 1; }
set -a; . ./.env; set +a

export MGMT_PORT=$((PORT + 1))
TAILNET_HOST="tpi-plataforma.tail767776.ts.net"
files="docker-compose.yml"

if [ "$MODE" = local ]; then
  if ! docker network inspect "tpi-$SEGMENT" >/dev/null 2>&1; then
    echo "network tpi-$SEGMENT does not exist. In your local clone of tpi-system-compose:"
    echo "  1. add your entry to registry/services.yml WITHOUT the image line"
    echo "  2. scripts/render-registry.sh && docker compose up -d"
    exit 1
  fi
  owner="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$SERVICE_ID" 2>/dev/null || true)"
  if [ -n "$owner" ] && [ "$owner" != "$SERVICE_ID" ]; then
    echo "container $SERVICE_ID belongs to project '$owner' (the platform runs your image)."
    echo "Remove the image line of your entry in the platform's registry/services.yml, render, and:"
    echo "  docker compose -p $owner rm -sf $SERVICE_ID"
    exit 1
  fi
  export EUREKA_HOST=eureka GATEWAY_HOST=api-gateway KAFKA_SERVERS=event-bus:29092
else
  files="$files:docker-compose.mesh.yml"
  export EUREKA_HOST="$TAILNET_HOST" GATEWAY_HOST="$TAILNET_HOST" KAFKA_SERVERS="event-bus.tail767776.ts.net:9092"
fi

if [ "${DATABASE:-none}" != none ]; then
  mkdir -p .generated
  sed -e "s/__SEGMENT__/$SEGMENT/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" \
    "db/$DATABASE.yml" > .generated/db.yml
  files="$files:.generated/db.yml"
  case "$DATABASE" in
    mysql)    export DB_URL="jdbc:mysql://$SEGMENT-db:3306/$SEGMENT?connectionTimeZone=UTC&preserveInstants=true" ;;
    postgres) export DB_URL="jdbc:postgresql://$SEGMENT-db:5432/$SEGMENT" ;;
    *) echo "DATABASE must be mysql, postgres or none"; exit 2 ;;
  esac
fi

export COMPOSE_FILE="$files"
docker compose up -d --build
echo "started ($MODE). Next: ./verify.sh $MODE"
```

Also add the DB variables to `app.environment` in `team/docker-compose.yml`. They stay empty when
there is no database:

```yaml
      DB_URL: ${DB_URL:-}
      DB_USER: ${SEGMENT}
      DB_PASSWORD: ${DB_PASSWORD:-}
```

- [ ] **Step 5: Create `team/.gitignore`**

```gitignore
.env
.generated/
```

- [ ] **Step 6: Validate both modes without starting anything**

Run:
```bash
cd team && cp .env.example .env && sed -i 's/^TS_AUTHKEY=$/TS_AUTHKEY=x/; s/^DB_PASSWORD=$/DB_PASSWORD=x/' .env
set -a; . ./.env; set +a; export MGMT_PORT=$((PORT+1))
mkdir -p .generated && sed -e "s/__SEGMENT__/course/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/postgres.yml > .generated/db.yml
COMPOSE_FILE=docker-compose.yml:.generated/db.yml docker compose config -q && echo LOCAL_OK
COMPOSE_FILE=docker-compose.yml:docker-compose.mesh.yml:.generated/db.yml docker compose config --format json \
  | python3 -c "import json,sys; c=json.load(sys.stdin); a=c['services']['app']; print('MESH_OK' if a['network_mode']=='service:mesh' and not a.get('networks') and 'platform' not in c.get('networks',{}) else 'MESH_BAD')"
rm -rf .env .generated; cd ..
```
Expected: `LOCAL_OK` and `MESH_OK`. Resetting a top-level external network with `!reset null` was
checked on Compose v5.5.1: the network disappears and the config stays valid.

- [ ] **Step 7: Add the team template check to CI.** Append to `scripts/ci-verify.sh`, before the
  final `[ "$checked" ...` line:

```bash
if [ -f team/docker-compose.yml ]; then
  (
    cd team
    export SERVICE_ID=ci-service SEGMENT=ci PORT=8090 MGMT_PORT=8091 TS_AUTHKEY=x DB_PASSWORD=x
    mkdir -p "$tmp/team" && sed -e "s/__SEGMENT__/ci/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/mysql.yml > "$tmp/team/db.yml"
    COMPOSE_FILE="docker-compose.yml:$tmp/team/db.yml" docker compose config -q
    COMPOSE_FILE="docker-compose.yml:docker-compose.mesh.yml:$tmp/team/db.yml" docker compose config -q
  ) && echo "OK    team template" || { echo "FAIL  team template"; fail=1; }
  checked=$((checked + 1))
fi
```

Run: `./scripts/ci-verify.sh`
Expected: `OK team template` among the other `OK` lines.

- [ ] **Step 8: Commit** (only if authorized)

```bash
git add team/ scripts/ci-verify.sh
git commit -m "feat(team): template to run a micro locally or over the tailnet"
```

---

### Task 9: `team/verify.sh`

**Files:**
- Create: `team/verify.sh` (port of the old skill's `verificar-mesh.sh`, adapted to distroless and
  to both modes)

**Interfaces:**
- Consumes: the container names `${SERVICE_ID}` and `${SERVICE_ID}-mesh`, `/hc/busybox` in the micro,
  and `.env` (Task 8).

- [ ] **Step 1: Create `team/verify.sh`**

```bash
#!/usr/bin/env bash
# ./verify.sh local | mesh   Read-only checks with the next action for each failure. Prints no secret.
set -u
cd "$(dirname "$0")"
MODE="${1:-}"
case "$MODE" in local|mesh) ;; *) echo "usage: ./verify.sh local|mesh"; exit 2 ;; esac
set -a; . ./.env; set +a
MICRO="$SERVICE_ID"; SIDECAR="$SERVICE_ID-mesh"; MGMT_PORT=$((PORT + 1))
APP_UPPER="$(printf '%s' "$SERVICE_ID" | tr '[:lower:]' '[:upper:]')"
if [ "$MODE" = mesh ]; then HOST="tpi-plataforma.tail767776.ts.net"; EUREKA="$HOST"; GATEWAY="$HOST"
else EUREKA=eureka; GATEWAY=api-gateway; fi

ok()   { echo "OK    $1"; }
fail() { echo "FAIL  $1"; rc=1; }
warn() { echo "WARN  $1"; }
skip() { echo "SKIP  $1"; }
rc=0
bb() { docker exec "$MICRO" /hc/busybox "$@"; }
# ANSWERED if an HTTP status line came back (any code), BLOCKED otherwise.
http() { bb wget -S -O /dev/null -T 6 "$1" 2>&1 | grep -q 'HTTP/' && echo ANSWERED || echo BLOCKED; }

echo "== template =="
if [ -f VERSION ]; then
  latest="$(git ls-remote https://github.com/2026-P4-BE/tpi-system-compose.git refs/heads/main 2>/dev/null | cut -f1)"
  if [ -z "$latest" ]; then skip "cannot reach GitHub to compare VERSION"
  elif [ "$latest" = "$(tr -d '[:space:]' < VERSION)" ]; then ok "template is current with main"
  else warn "template is behind main: repeat levantar-micro Step 1 before debugging"; fi
else skip "no VERSION file (template not installed by levantar-micro)"; fi

echo "== micro =="
st="$(docker inspect -f '{{.State.Health.Status}}' "$MICRO" 2>/dev/null || echo missing)"
[ "$st" = healthy ] && ok "$MICRO healthy" || fail "$MICRO is $st (docker logs $MICRO)"

if [ "$MODE" = mesh ]; then
  echo "== sidecar =="
  IP="$(docker exec "$SIDECAR" tailscale ip -4 2>/dev/null | head -1)"
  [ -n "$IP" ] && ok "tailnet IP $IP" || fail "no tailnet IP (TS_AUTHKEY valid and tagged tag:microservicio?)"
  bb nslookup "$HOST" >/dev/null 2>&1 && ok "MagicDNS resolves $HOST" || fail "MagicDNS does not resolve $HOST (sidecar dns: 100.100.100.100?)"
fi
if [ "${DATABASE:-none}" != none ]; then
  bb nslookup "$SEGMENT-db" >/dev/null 2>&1 && ok "database $SEGMENT-db resolves" || fail "database $SEGMENT-db does not resolve"
fi

echo "== registry =="
CONTROL=0
if [ "$(http "http://$EUREKA:8761/eureka/apps")" = ANSWERED ]; then CONTROL=1; ok "reaches Eureka (positive control)"
else fail "cannot reach Eureka: negatives below are SKIP"; fi
APPS="$(bb wget -qO- -T 8 "http://$EUREKA:8761/eureka/apps/$APP_UPPER" 2>/dev/null | tr -d '\n')"
if printf '%s' "$APPS" | grep -q '<ipAddr>'; then
  IPS="$(printf '%s' "$APPS" | grep -o '<ipAddr>[^<]*' | sed 's/<ipAddr>//')"
  PORTS="$(printf '%s' "$APPS" | grep -o '<port enabled="[^"]*">[^<]*' | sed 's/.*>//')"
  PAIRS="$(paste -d: <(printf '%s\n' "$IPS") <(printf '%s\n' "$PORTS"))"
  DUP="$(printf '%s\n' "$PAIRS" | sort | uniq -d)"
  if [ -n "$DUP" ]; then fail "duplicate ip:port in Eureka: $DUP (shared APP_INSTANCE_ID or orphan)"
  elif [ "$MODE" = mesh ] && ! printf '%s\n' "$IPS" | grep -qx "$IP"; then fail "Eureka does not announce the current IP $IP (preferred-networks \"100.\"?)"
  else ok "registered: $(printf '%s' "$PAIRS" | tr '\n' ' ')"; fi
else
  warn "$APP_UPPER not in Eureka yet (spring.application.name = $SERVICE_ID?)"
fi

echo "== closed to the micro (negatives) =="
if [ "$CONTROL" -ne 1 ]; then skip "no positive control"
elif [ "$MODE" = mesh ]; then
  [ "$(http "http://$HOST:8082/")" = BLOCKED ] && ok ":8082 closed" || fail "SECURITY: :8082 answers (users-service exposed past the gateway)"
  [ "$(http "http://$HOST:8081/actuator/health")" = BLOCKED ] && ok ":8081 closed" || fail "SECURITY: gateway management :8081 answers"
else skip "local mode: Docker networks isolate, the ACL does not apply"; fi

echo "== through the gateway =="
[ "$(http "http://$GATEWAY:8080/.well-known/jwks.json")" = ANSWERED ] && ok "JWKS through the gateway" || fail "JWKS does not answer through the gateway"
code="$(bb wget -S -O /dev/null -T 10 "http://$GATEWAY:8080/api/$SEGMENT/public/ping" 2>&1 | grep -o 'HTTP/[0-9.]* [0-9]*' | tail -1 | awk '{print $2}')"
case "$code" in
  200) ok "gateway routes /api/$SEGMENT/public/ping" ;;
  404) warn "404: $SERVICE_ID not in GATEWAY_ALLOWLIST yet (onboarding PR merged and deployed?)" ;;
  503) fail "503: gateway cannot reach the micro (ACL, stale IP in Eureka, or micro not ready)" ;;
  *)   warn "gateway answered '${code:-nothing}' for /api/$SEGMENT/public/ping (does that route exist?)" ;;
esac
exit "$rc"
```

Run: `chmod +x team/verify.sh team/up.sh`

- [ ] **Step 2: Syntax check**

Run: `bash -n team/verify.sh && bash -n team/up.sh && echo SYNTAX_OK`
Expected: `SYNTAX_OK`.

- [ ] **Step 3: Local-mode run against flow A.** Bring flow A up (Task 7). In the platform clone, add
  a throwaway entry without `image`:

```yaml
  ping-service:
    segment: ping
    port: 8086
    team: identity
```

Then run `scripts/render-registry.sh && docker compose up -d`, and start any Spring micro that
implements `/api/ping/public/ping` with `team/up.sh local` and `team/verify.sh local`.
Expected: `OK` for healthy, Eureka, registered, JWKS and gateway route. Revert the throwaway entry
afterwards (`git checkout registry/ .env.example`).

- [ ] **Step 4: Commit** (only if authorized)

```bash
git add team/verify.sh team/up.sh
git commit -m "feat(team): verify.sh with positive controls, Eureka IP and gateway checks"
```

---

### Task 10: Real-sidecar checks (MagicDNS forward and Eureka discovery)

**Files:** none new. This is a manual verification that closes the last "to confirm" of the spec.

**Interfaces:**
- Consumes: Task 8's mesh mode, a reusable auth key with `tag:microservicio` (ask Ramiro), and the
  current server (`tpi-plataforma`, still `tpi-deploy`).

- [ ] **Step 1: Start a micro in mesh mode** from a machine other than the server:
  `team/up.sh mesh` with a micro that has a database (`DATABASE=postgres`).

- [ ] **Step 2: Check the DNS forward from the namespace**

Run:
```bash
docker exec <SERVICE_ID> /hc/busybox nslookup tpi-plataforma.tail767776.ts.net
docker exec <SERVICE_ID> /hc/busybox nslookup <segment>-db
```
Expected: both resolve. If the first fails, apply the fallback from spec §7 (`resolv.conf` on MagicDNS
and a fixed `ipv4_address` for the database), then update `team/docker-compose.mesh.yml` and the spec.

- [ ] **Step 3: Check the server's volume names.** They must match the Global Constraints, or phase 1
  would create new volumes: a new JWT pair (every session closed) and a new tailnet node.

```bash
docker volume ls --filter label=com.docker.compose.project=tpi-plataforma --format '{{.Name}}'
```
Expected: `tpi-plataforma_mysql-data`, `_redis-data`, `_kafka-data`, `_jwt-secrets`,
`_tailscale-state` and `_tailscale-sock`. If a name differs, rename the volume in
`docker-compose.yml` / `docker-compose.mesh.yml` to match before phase 1, and note it in the spec.

- [ ] **Step 4: Check Eureka discovery for Prometheus.** On the server, run the eureka job
  standalone. The sidecar is named `tpi-plataforma-tailscale-1` under `tpi-deploy`, and `tailscale`
  after phase 1, so resolve it:

```bash
TS="$(docker ps --format '{{.Names}}' | grep -E '(^|-)tailscale(-1)?$' | head -1)"
[ -n "$TS" ] || { echo "no running tailscale container on this host"; exit 1; }
docker run -d --name prom-check --network "container:$TS" -v "$PWD/monitoring:/m:ro" \
  prom/prometheus:v3.13.3 --config.file=/m/prometheus.yml --web.listen-address=127.0.0.1:19090
sleep 40
docker exec prom-check wget -qO- 'http://127.0.0.1:19090/api/v1/targets?scrapePool=eureka'
docker rm -f prom-check
```
Expected: the micro appears with `__address__` `100.x:<port+1>` and `health: up`. If the
`management_port` label is missing, the micro's Eureka metadata lacks `management.port`. Then add
`eureka.instance.metadata-map.management.port: ${management.server.port}` to the
`integrate-micro-gateway` template (Task 12) and note it in the spec.

- [ ] **Step 5: Record the results** in `docs/mesh.md` (Task 13), in a "Verified" section with the date
  and the versions (Engine, Compose, Tailscale).

---

### Task 11: Onboarding issue form and Action

**Files:**
- Create: `.github/ISSUE_TEMPLATE/onboarding.yml`, `scripts/onboarding_from_issue.py`,
  `tests/test_onboarding_from_issue.py`, `.github/workflows/onboarding.yml`,
  `scripts/verify-onboarding.sh`

**Interfaces:**
- Consumes: `validate`, `render`/`main` from Tasks 2 and 3.
- Produces: `extract_entry(body: str) -> tuple[str, dict]` (serviceId, entry),
  `add_entry(registry_text: str, service_id: str, entry: dict) -> str`, and
  `pr_body(service_id: str, entry: dict, issue_number: int) -> str`.

- [ ] **Step 1: Create `.github/ISSUE_TEMPLATE/onboarding.yml`**

```yaml
name: Onboard a micro
description: Opened by the integrate-micro-gateway skill. Paste tpi-integration.yml as is.
title: "Onboard: <serviceId>"
labels: [onboarding]
body:
  - type: textarea
    id: entry
    attributes:
      label: tpi-integration.yml
      description: Exactly one registry entry, as written by integrate-micro-gateway.
      render: yaml
    validations:
      required: true
  - type: input
    id: members
    attributes:
      label: Team members for Vault (space-separated)
      description: Only for the first micro of the team.
```

- [ ] **Step 2: Write the failing tests `tests/test_onboarding_from_issue.py`**

```python
import sys
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

import onboarding_from_issue as ob  # noqa: E402

BODY = """### tpi-integration.yml

```yaml
course-service:
  segment: course
  port: 8090
  team: cursos
  database: postgres
  needs: [users.profile.read]
```

### Team members for Vault (space-separated)

ana beto
"""

REGISTRY = """tailnet: tail767776.ts.net

platform:
  users-service:
    segment: users
    offers: [users.profile.read]
    account_exempt: /api/users/**

services: {}
"""


class OnboardingTest(unittest.TestCase):
    def test_extract_entry(self):
        sid, entry = ob.extract_entry(BODY)
        self.assertEqual(sid, "course-service")
        self.assertEqual(entry["port"], 8090)

    def test_extract_rejects_two_entries(self):
        body = BODY.replace("```\n\n###", "other-service:\n  segment: other\n```\n\n###")
        with self.assertRaisesRegex(ValueError, "exactly one"):
            ob.extract_entry(body)

    def test_extract_rejects_missing_block(self):
        with self.assertRaisesRegex(ValueError, "no ```yaml block"):
            ob.extract_entry("hello")

    def test_extract_rejects_bad_id(self):
        body = BODY.replace("course-service:", "Course_Service:")
        with self.assertRaisesRegex(ValueError, "invalid serviceId"):
            ob.extract_entry(body)

    def test_add_entry_to_empty_services(self):
        sid, entry = ob.extract_entry(BODY)
        text = ob.add_entry(REGISTRY, sid, entry)
        reg = yaml.safe_load(text)
        self.assertEqual(reg["services"]["course-service"]["team"], "cursos")
        self.assertTrue(text.startswith("tailnet:"))

    def test_add_entry_rejects_existing(self):
        sid, entry = ob.extract_entry(BODY)
        once = ob.add_entry(REGISTRY, sid, entry)
        with self.assertRaisesRegex(ValueError, "already registered"):
            ob.add_entry(once, sid, entry)

    def test_members(self):
        self.assertEqual(ob.extract_members(BODY), ["ana", "beto"])

    def test_pr_body_lists_server_steps(self):
        sid, entry = ob.extract_entry(BODY)
        body = ob.pr_body(sid, entry, 12, ["ana", "beto"])
        self.assertIn("Closes #12", body)
        self.assertIn("./scripts/seed-service-client-v2.sh --team cursos course-service users.profile.read", body)
        self.assertIn("./scripts/vault-onboard-team.sh cursos ana beto", body)
        self.assertIn("docker compose up -d", body)
        self.assertIn("./scripts/verify-onboarding.sh course-service course", body)


if __name__ == "__main__":
    unittest.main()
```

- [ ] **Step 3: Run to verify it fails**

Run: `python3 -m unittest tests.test_onboarding_from_issue -v`
Expected: `ModuleNotFoundError: No module named 'onboarding_from_issue'`.

- [ ] **Step 4: Implement `scripts/onboarding_from_issue.py`**

```python
#!/usr/bin/env python3
"""Turn an onboarding issue into a registry entry. The issue body is data: parsed, never executed.

  ISSUE_BODY=... ISSUE_NUMBER=12 scripts/onboarding_from_issue.py
    -> updates registry/services.yml, prints the serviceId, writes the PR body to $PR_BODY_FILE
"""
from __future__ import annotations

import os
import re
import sys
from pathlib import Path

import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))
import render_registry as rr  # noqa: E402

BLOCK = re.compile(r"```yaml\s*\n(.*?)```", re.S)
MEMBERS = re.compile(r"### Team members for Vault[^\n]*\n+([^\n#]*)")
MEMBER = re.compile(r"^[a-z][a-z0-9-]*$")


def extract_entry(body: str) -> tuple[str, dict]:
    match = BLOCK.search(body or "")
    if not match:
        raise ValueError("no ```yaml block with the registry entry in the issue")
    data = yaml.safe_load(match.group(1))
    if not isinstance(data, dict) or len(data) != 1:
        raise ValueError("the block must contain exactly one entry: <serviceId>: {...}")
    (service_id, entry), = data.items()
    if not isinstance(service_id, str) or not rr.NAME.match(service_id):
        raise ValueError(f"invalid serviceId {service_id!r}")
    if not isinstance(entry, dict):
        raise ValueError("the entry must be a mapping")
    return service_id, entry


def extract_members(body: str) -> list[str]:
    match = MEMBERS.search(body or "")
    if not match:
        return []
    return [m for m in match.group(1).split() if MEMBER.match(m) and m != "_No"]


def add_entry(registry_text: str, service_id: str, entry: dict) -> str:
    reg = yaml.safe_load(registry_text)
    if service_id in (reg.get("services") or {}) or service_id in (reg.get("platform") or {}):
        raise ValueError(f"{service_id} is already registered")
    block = yaml.safe_dump({service_id: entry}, sort_keys=False)
    indented = "".join(f"  {line}\n" for line in block.splitlines())
    text = re.sub(r"^services:\s*\{\}\s*$", "services:", registry_text, flags=re.M)
    return text.rstrip("\n") + "\n" + indented


def pr_body(service_id: str, entry: dict, issue: int, members: list[str]) -> str:
    team = entry["team"]
    steps = ["git pull"]
    if entry.get("needs"):
        steps.append(f"./scripts/seed-service-client-v2.sh --team {team} {service_id} {','.join(entry['needs'])}")
    if members:
        steps.append(f"./scripts/vault-onboard-team.sh {team} {' '.join(members)}   # first micro of the team only")
    steps += ["docker compose up -d   # platform.env changed: recreates api-gateway and users-service",
              f"./scripts/verify-onboarding.sh {service_id} {entry['segment']}"]
    numbered = "\n".join(f"{i}. `{s}`" for i, s in enumerate(steps, 1))
    return (f"# Onboard {service_id}\n\nCloses #{issue}\n\n"
            f"## Description\nRegistry entry for `{service_id}` (team `{team}`) and the regenerated files.\n\n"
            f"## Server steps after the release that carries this PR\n{numbered}\n\n"
            "Until Vault is on the server, step 2 uses `--legacy-print` and the secret goes by a private channel.\n")


def main() -> int:
    body = os.environ.get("ISSUE_BODY", "")
    issue = int(os.environ["ISSUE_NUMBER"])
    path = rr.ROOT / "registry/services.yml"
    service_id, entry = extract_entry(body)
    text = add_entry(path.read_text(), service_id, entry)
    errors = rr.validate(yaml.safe_load(text))
    if errors:
        raise ValueError("invalid entry:\n" + "\n".join(f"- {e}" for e in errors))
    path.write_text(text)
    Path(os.environ["PR_BODY_FILE"]).write_text(pr_body(service_id, entry, issue, extract_members(body)))
    print(service_id)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ValueError as error:
        print(str(error), file=sys.stderr)
        sys.exit(2)
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `python3 -m unittest tests.test_onboarding_from_issue -v`
Expected: 8 tests `ok`.

- [ ] **Step 5b: Create `scripts/verify-onboarding.sh`** (the last server step of every onboarding PR)

```bash
#!/usr/bin/env bash
# ./scripts/verify-onboarding.sh <serviceId> <segment>   Identity's last server step. Read-only.
set -u
cd "$(dirname "$0")/.."
SID="${1:?usage: verify-onboarding.sh <serviceId> <segment>}"
SEG="${2:?usage: verify-onboarding.sh <serviceId> <segment>}"
UPPER="$(printf '%s' "$SID" | tr '[:lower:]' '[:upper:]')"
ok()   { echo "OK    $1"; }
fail() { echo "FAIL  $1"; rc=1; }
warn() { echo "WARN  $1"; }
rc=0
env_of() { docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null | sed -n "s/^$2=//p"; }

echo "== running config matches registry/generated/platform.env =="
while IFS='=' read -r key value; do
  case "$key" in ''|\#*) continue ;; esac
  for c in api-gateway users-service; do
    if [ "$(env_of "$c" "$key")" = "$value" ]; then ok "$c has the current $key"
    else fail "$c runs an old $key: docker compose up -d"; fi
  done
done < registry/generated/platform.env

echo "== Eureka =="
if docker exec eureka wget -qO- -T 5 "http://127.0.0.1:8761/eureka/apps/$UPPER" 2>/dev/null | grep -q '<status>UP</status>'; then
  ok "$UPPER registered and UP"
else
  warn "$UPPER not UP in Eureka: the team has not started it yet (levantar-micro), or it is failing"
fi

echo "== route through the gateway =="
code="$(docker exec nginx wget -S -O /dev/null -T 10 "http://api-gateway:8080/api/$SEG/public/ping" 2>&1 | grep -o 'HTTP/[0-9.]* [0-9]*' | tail -1 | awk '{print $2}')"
case "$code" in
  200) ok "/api/$SEG/public/ping answers 200" ;;
  404) fail "404: the gateway does not route $SID (allowlist not applied?)" ;;
  503) warn "503: routed, but no instance reachable (team not up yet, ACL, or stale IP)" ;;
  *)   warn "/api/$SEG/public/ping answered '${code:-nothing}' (does the micro expose that route?)" ;;
esac
exit "$rc"
```

Run: `chmod +x scripts/verify-onboarding.sh && bash -n scripts/verify-onboarding.sh && echo SYNTAX_OK`
Expected: `SYNTAX_OK`. With flow A up (Task 7), `./scripts/verify-onboarding.sh users-service users`
prints `OK` for every `platform.env` key and for Eureka.

- [ ] **Step 6: Create `.github/workflows/onboarding.yml`**

```yaml
name: Onboarding PR

on:
  issues:
    types: [opened, edited, labeled]

concurrency:
  group: onboarding-${{ github.event.issue.number }}
  cancel-in-progress: true

jobs:
  open-pr:
    if: contains(github.event.issue.labels.*.name, 'onboarding')
    runs-on: ubuntu-latest
    permissions:
      contents: write
      pull-requests: write
      issues: write
    steps:
      - uses: actions/checkout@v4
        with:
          ref: develop

      - uses: actions/setup-python@v5
        with:
          python-version: '3.12'

      - run: pip install pyyaml==6.0.2

      - name: Build the registry entry from the issue
        id: entry
        env:
          ISSUE_BODY: ${{ github.event.issue.body }}
          ISSUE_NUMBER: ${{ github.event.issue.number }}
          PR_BODY_FILE: ${{ runner.temp }}/pr-body.md
        run: |
          set -o pipefail
          if ! sid="$(python3 scripts/onboarding_from_issue.py 2> "$RUNNER_TEMP/error.txt")"; then
            echo "failed=true" >> "$GITHUB_OUTPUT"; exit 0
          fi
          python3 scripts/render_registry.py
          echo "sid=$sid" >> "$GITHUB_OUTPUT"

      - name: Report a rejected entry on the issue
        if: steps.entry.outputs.failed == 'true'
        env:
          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
        run: |
          { echo "The entry was rejected. Fix it by editing the issue:"; echo; echo '```'; cat "$RUNNER_TEMP/error.txt"; echo '```'; } > "$RUNNER_TEMP/comment.md"
          gh issue comment "${{ github.event.issue.number }}" --body-file "$RUNNER_TEMP/comment.md"
          exit 1

      - name: Verify, commit and open the PR
        env:
          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
          SID: ${{ steps.entry.outputs.sid }}
        run: |
          ./scripts/ci-verify.sh
          branch="feature/onboard-$SID"
          git config user.name "github-actions[bot]"
          git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
          git fetch origin "$branch" 2>/dev/null || true   # re-runs: gives --force-with-lease a tracking ref
          git switch -c "$branch"
          git add registry/ .env.example
          git commit -m "feat(registry): onboard $SID"
          git push --force-with-lease origin "$branch"
          gh pr view "$branch" >/dev/null 2>&1 \
            || gh pr create --base develop --head "$branch" --title "feat(registry): onboard $SID" --body-file "$RUNNER_TEMP/pr-body.md"
```

A PR opened with `GITHUB_TOKEN` does not trigger other workflows, so the job runs `ci-verify.sh`
itself. As a result, the PR shows no `verify` or `branching-name-check` checks, and branch protection
waits for them. `docs/onboarding.md` says so: Identity closes and reopens the PR (or pushes an empty
commit) to trigger them. Prerequisites that need an org or repo admin (record them in `docs/onboarding.md`): enable
"Allow GitHub Actions to create and approve pull requests", create the `onboarding` label, and make
`develop` the default branch. `issues` workflows only run from the default branch.

- [ ] **Step 7: Run the whole suite**

Run: `./scripts/ci-verify.sh`
Expected: all `OK`.

- [ ] **Step 8: Commit** (only if authorized)

```bash
git add .github/ scripts/onboarding_from_issue.py scripts/verify-onboarding.sh tests/
git commit -m "feat(onboarding): open the onboarding PR from the issue form"
```

---

### Task 12: Skills

**Files:**
- Create: `skills/integrate-micro-gateway/**` (imported from
  `TPI NO CODE/SKILLS/integrate-micro-gateway.zip`), `skills/levantar-micro/SKILL.md`
- Modify inside `skills/integrate-micro-gateway/`: `SKILL.md`, `references/application.yml`,
  `references/SecurityConfig.java`, `references/pom-snippet.xml`, `references/report.md`,
  `references/verification.md`, `references/SPEC.md`, `references/spec-integration-micro-gateway.md`
- Delete: `references/compose-snippet.yml`, `references/compose-networks.yml`

**Interfaces:**
- Produces: the `tpi-integration.yml` format, which is exactly one registry entry
  (`<serviceId>: {segment, port, team, database, offers?, needs?, account_exempt?, metrics?, image?}`).
  Task 11 parses that format.

- [ ] **Step 1: Import the skill**

```bash
unzip -q "/home/ramiro/dev/universidad/TPI NO CODE/SKILLS/integrate-micro-gateway.zip" -d skills/
git rm -q --cached -r skills/integrate-micro-gateway 2>/dev/null || true
rm skills/integrate-micro-gateway/references/compose-snippet.yml skills/integrate-micro-gateway/references/compose-networks.yml
```

- [ ] **Step 2: Edit `references/application.yml`.** Replace the `management.endpoints` exposure
  and the `eureka.instance` and `jwks-url` lines:

```yaml
  endpoints:
    web:
      exposure:
        include: health,info,prometheus
```
```yaml
  instance:
    prefer-ip-address: true
    # Replicas need their own APP_INSTANCE_ID, or they overwrite each other in Eureka.
    instance-id: ${APP_INSTANCE_ID:${spring.application.name}:${server.port}}
    metadata-map:
      management.port: ${management.server.port}   # Prometheus discovers remote micros through Eureka
spring:
  cloud:
    inetutils:
      preferred-networks: ["100."]   # Spring Cloud property: announce the tailnet IP when there is one (prefix, not CIDR)
```
```yaml
  jwks-url: ${JWKS_URL:http://api-gateway:8080/.well-known/jwks.json}
```

Merge the `spring.cloud` block into the existing top-level `spring:` key. Do not add a second one.

- [ ] **Step 3: Edit `references/SecurityConfig.java`.** After
  `.requestMatchers("/actuator/health/**").permitAll()`, add:

```java
                        .requestMatchers("/actuator/prometheus").permitAll()
```

- [ ] **Step 4: Edit `references/pom-snippet.xml`.** After the actuator dependency, add:

```xml
<dependency>
  <groupId>io.micrometer</groupId>
  <artifactId>micrometer-registry-prometheus</artifactId>
</dependency>
```

- [ ] **Step 5: Replace `references/report.md`** with the handoff by file:

```markdown
# Final step: tpi-integration.yml and the onboarding issue

## 1. Write `tpi-integration.yml` at the repo root (commit it)

Exactly one registry entry. `database` is detected from pom.xml: `mysql-connector-j` → `mysql`,
`org.postgresql:postgresql` → `postgres`, neither → `none`.

    <SERVICE_ID>:
      segment: <SEGMENT>
      port: <APP_PORT>
      team: <TEAM>
      database: <mysql|postgres|none>
      offers: [<scopes others ask for to call it>]     # omit if none
      needs: [<scopes it asks for to call others>]     # omit if none
      image: ghcr.io/2026-p4-be/<repo>:<version>        # only once the repo publishes from main

## 2. Open the onboarding issue

    gh issue create --repo 2026-P4-BE/tpi-system-compose --label onboarding \
      --title "Onboard: <SERVICE_ID>" \
      --body "$(printf '### tpi-integration.yml\n\n```yaml\n%s\n```\n\n### Team members for Vault (space-separated)\n\n%s\n' "$(cat tpi-integration.yml)" "<members or leave empty>")"

The Action answers on the issue: either a PR link or the validation errors. To fix an error, edit the
issue.

## 3. Short report (~100 words)

✅/❌ table: unique name and `/api/<seg>`, Eureka register without fetch, `expose` without `ports`,
routes via `app.api.*`, identity filter without JWT validation, `@PreAuthorize` + business rule,
tracing, round trip against users, `/actuator/prometheus` open, issue link.
Then: next step `levantar-micro`.
```

- [ ] **Step 6: Edit `SKILL.md`**
  - In the Step 3 table, delete the `compose-snippet.yml` row. Keep the `pom-snippet.xml` row, with the
    description "Eureka + actuator + micrometer-registry-prometheus + `-parameters`".
  - Replace the hard rule "no `ports:` (only `expose:`)" with: "the compose comes from the
    `tpi-system-compose` team template (`levantar-micro`); never publish `ports:`".
  - Replace the whole Step 5 with: "Emit `tpi-integration.yml` and open the onboarding issue as per
    `references/report.md`. Never message the Identity team with the values: the issue is the
    channel."
  - Replace every `scripts/seed-service-client.sh` with `scripts/seed-service-client-v2.sh --team <team>`.

- [ ] **Step 7: Edit both SPEC files.** In `references/SPEC.md` and
  `references/spec-integration-micro-gateway.md`:
  - Bump the `Version:` line by one rev in both.
  - Replace the `networks` variables-table row with: `| networks | — | Not asked: the team template
    of tpi-system-compose joins tpi-<segment> (local) or the tailnet (mesh) | team/ |`.
  - Delete the compose snippet section (the block with `networks: [tpi-platform]` and
    `external: true`) and put in its place: "The compose is not generated by this skill: see
    `levantar-micro` and `tpi-system-compose/team/`."

- [ ] **Step 8: Create `skills/levantar-micro/SKILL.md`**

```markdown
---
name: levantar-micro
description: Run a micro that already went through integrate-micro-gateway, either against a flow-A platform on this PC (local) or against the shared server over Tailscale (mesh), using the tpi-system-compose team template, and verify it end to end.
---

# Run a micro locally or on the mesh

Needs `tpi-integration.yml` at the micro's repo root (written by `integrate-micro-gateway`).

## Step 1: Get the template (pinned)

    rm -rf /tmp/tsc /tmp/tsc-env
    git clone --depth 1 --filter=blob:none --sparse https://github.com/2026-P4-BE/tpi-system-compose.git /tmp/tsc
    git -C /tmp/tsc sparse-checkout set team
    if [ -f .tpi/platform/.env ]; then cp .tpi/platform/.env /tmp/tsc-env; fi    # keep the team's secrets
    rm -rf .tpi/platform && mkdir -p .tpi/platform && cp -R /tmp/tsc/team/. .tpi/platform/
    if [ -f /tmp/tsc-env ]; then mv /tmp/tsc-env .tpi/platform/.env; fi
    git -C /tmp/tsc rev-parse HEAD > .tpi/platform/VERSION && rm -rf /tmp/tsc

Idempotent: a stale `/tmp/tsc` or a file removed upstream does not survive a re-run, and `.env` is
kept.

Portable across Git Bash, Linux and macOS (git ≥ 2.25). No GNU `tar` flags.

Commit `.tpi/platform/` except `.env` and `.generated/` (its `.gitignore` covers them).

## Step 2: Fill `.tpi/platform/.env`

From `tpi-integration.yml`: `SERVICE_ID`, `SEGMENT`, `PORT`, `DATABASE`. `BUILD_CONTEXT=../..`.
Ask only for: `TS_AUTHKEY` (mesh; reusable key with `tag:microservicio`, from Identity by a private
channel), `DB_PASSWORD` (the team picks it) and `APP_CLIENT_SECRET` (only if the micro calls others;
from Identity until Vault is on the server).

## Step 3: Pick the mode and start

- `local`: a flow-A platform runs on this PC. In its clone of tpi-system-compose, the micro's entry
  must exist **without `image`** (then `scripts/render-registry.sh && docker compose up -d`).
  `up.sh local` stops with the exact edit if not.
- `mesh`: the shared server.

    .tpi/platform/up.sh <local|mesh>

## Step 4: Verify

    .tpi/platform/verify.sh <local|mesh>

Every FAIL line names its next action. `404` on the public route before the onboarding PR is merged
and released is expected. `verify.sh` warns when `VERSION` is behind `main`: repeat Step 1 before debugging.

## Rules

- Never add `ports:`, `networks:`, `dns:` or `extra_hosts:` to the micro service.
- Never forward or publish `:8082` or any platform port. JWKS goes through the gateway.
- Every tailnet name is a full FQDN (`tpi-plataforma.tail767776.ts.net`).
- Detail and anti-patterns: `tpi-system-compose/docs/mesh.md`.
```

- [ ] **Step 9: Check that no stale reference is left**

Run: `grep -rn "tpi-platform\|seed-service-client.sh\|compose-snippet\|users-service:8082" skills/ || echo CLEAN`
Expected: `CLEAN`. The only allowed exception is the SPEC text explaining why `:8082` is
forbidden.

- [ ] **Step 10: Commit** (only if authorized)

```bash
git add skills/
git commit -m "feat(skills): versioned integrate-micro-gateway and new levantar-micro"
```

---

### Task 13: Docs and spec sync

**Files:**
- Create: `docs/flows.md`, `docs/onboarding.md`, `docs/mesh.md`, `docs/observability.md`,
  `docs/databases.md`, `docs/kafka-contract.md`
- Modify: `docs/superpowers/specs/2026-09-21-two-flows-design.md` (deviations 1–4), `COMMANDS.md`,
  `README.md`

Each doc is short, in English, with headings and lists, and holds only facts from the spec or from
this plan. Each one must contain the items below.

- [ ] **Step 1: `docs/flows.md`**. The two flows table. Flow A setup in 5 commands: clone,
  `cp .env.example .env`, fill the secrets, `docker login ghcr.io` (token `read:packages`),
  `docker compose up -d`. URLs: `http://localhost:3000`, `/grafana/`, `http://localhost:9090`,
  `http://localhost:8761`. The `COMPOSE_FILE` per machine table from spec §6. Compose ≥ 2.24.
  Never `docker compose down -v` on the server.

- [ ] **Step 2: `docs/onboarding.md`**. The flow diagram from spec §11. What the team does (skill →
  issue). What the Action does and its three admin prerequisites (Task 11). Identity's server steps.
  Branching (`feature/onboard-*` → `develop`, `hotfix/onboard-*` for urgent ones). Local-mode rule
  (entry without `image` in a throwaway clone).

- [ ] **Step 3: `docs/mesh.md`**. The port contract (`:80` edge, `:8080` gateway, `:8761` Eureka,
  app, app+1). Hard rules 1–11 of the old skill, updated: `tag:microservicio`, `/hc` healthcheck,
  `dns:` on the sidecar instead of `resolv.conf`. The anti-pattern table of the old skill's
  `no-hacer.md`, minus the `resolv.conf` rows. The symptom → cause table (404 / 503 / 401 / 403 /
  NXDOMAIN). The ACL notes from spec §13. The "Verified" section from Task 10.

- [ ] **Step 4: `docs/observability.md`**. The contract (metrics + trace id in logs, no OTLP). How a
  micro opts in (three labels, written by the render or the template). Eureka discovery for remote
  micros and its `management.port` metadata. The troubleshooting table of the old
  `integrar-con-observabilidad`, corrected per spec §12. Grafana at `/grafana/`. A "Trust
  assumptions" note: `GATEWAY_TRUSTED_PROXIES` trusts `X-Forwarded-For` from any Docker bridge
  (`172.16.0.0/12`, `192.168.0.0/16`). In flow A, a local micro container could forge it and dodge the
  per-IP rate limit (a development-only risk). On the server, micros arrive from `100.x`, which is not
  trusted, so their `X-Forwarded-For` is ignored.

- [ ] **Step 5: `docs/databases.md`**. Spec §6.4 as a checklist. MySQL applies its password only
  when it creates the volume. Postgres major upgrades need dump and restore. No `ports:`. Never
  inside the sidecar namespace.

- [ ] **Step 6: `docs/kafka-contract.md`**. Spec §10 verbatim as lists, plus the tailnet listener
  recommendation for Group 2's compose:

```yaml
    environment:
      KAFKA_LISTENERS: PLAINTEXT://:29092,CONTROLLER://:9093,TAILNET://:9092
      KAFKA_ADVERTISED_LISTENERS: PLAINTEXT://event-bus:29092,TAILNET://event-bus.tail767776.ts.net:9092
      KAFKA_LISTENER_SECURITY_PROTOCOL_MAP: PLAINTEXT:PLAINTEXT,CONTROLLER:PLAINTEXT,TAILNET:PLAINTEXT
```

- [ ] **Step 7: Sync the spec.** Apply deviations 1–6 of this plan. In §5, add the rule that
  `segment` equals `serviceId.lower().replace("-service", "")`. In §6.2, add the required
  `GRAFANA_ADMIN_PASSWORD`. In §5, drop the
  `prometheus-targets.json` row. In §6.1 and §6.2, the eureka job replaces the `registry` file_sd job.
  In §8, the eight `.env` keys as listed in deviation 2. In §6.2, `TS_EXTRA_ARGS` stays empty. In §8, `--vault` is phase 2.
  In §7, add the Task 10 result.

- [ ] **Step 8: Update `COMMANDS.md`** with `scripts/render-registry.sh`, `./scripts/ci-verify.sh`,
  `./scripts/smoke-flow-a.sh`, `./scripts/verify-onboarding.sh <serviceId> <segment>` and
  `team/up.sh` / `team/verify.sh`, one line each. Update `README.md`
  links to `docs/`.

- [ ] **Step 9: Final verification**

Run: `./scripts/ci-verify.sh && grep -rnE "TODO:|TBD" --exclude-dir=superpowers docs/ skills/ team/ scripts/ || echo NO_PLACEHOLDERS`
Expected: all `OK`, then `NO_PLACEHOLDERS`.

- [ ] **Step 10: Commit and open the PR** (only if authorized)

```bash
git add docs/ COMMANDS.md README.md
git commit -m "docs: flows, onboarding, mesh, observability, databases and the Kafka contract"
git push -u origin feature/platform-scaffold
gh pr create --base develop --title "feat: phase 0 of the platform compose" --body-file <(cat <<'EOF'
# Phase 0 of the platform compose

## Description
Base compose for the whole platform on one PC, server override, registry of micros rendered into the gateway and users configuration, team template (local and mesh), onboarding issue-to-PR automation, versioned skills and docs.

## Related Issue
Design: docs/superpowers/specs/2026-09-21-two-flows-design.md. Plan: docs/superpowers/plans/2026-09-22-phase-0-platform-compose.md.

## How Has This Been Tested?
./scripts/ci-verify.sh (compose layerings, registry render, unit tests, team template), ./scripts/smoke-flow-a.sh, and the real-sidecar checks of Task 10.
EOF
)
```

Re-read the PR body before creating it: no tool attribution.
