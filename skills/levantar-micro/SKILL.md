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
kept. Portable across Git Bash, Linux and macOS (git ≥ 2.25). No GNU `tar` flags.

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
and released is expected. `verify.sh` warns when `VERSION` is behind `main`: repeat Step 1 before
debugging.

## Rules

- Never add `ports:`, `networks:`, `dns:` or `extra_hosts:` to the micro service.
- Never forward or publish `:8082` or any platform port. JWKS goes through the gateway.
- Every tailnet name is a full FQDN (`tpi-plataforma.tail767776.ts.net`).
- Detail and anti-patterns: `tpi-system-compose/docs/mesh.md`.
