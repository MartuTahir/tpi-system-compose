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

Keep `AUTHZ_MODE=on`, the default supplied by the team compose. This setting only enables permission checks in an image
that includes a compatible authz starter; deploy a matching image before relying on those checks.

Keep `MULTI_ORG_MODE=on`, the default supplied by the team compose. Services that do not read this variable ignore it.

Optional: `APP_VARIANT` (and `APP_VARIANT_GROUP` when it lists several hints) to run a **variant**: your own version
of an already onboarded micro next to the stable one, selected by the caller. Leave it empty for the normal micro.

## Step 3: Pick the mode and start

- `local`: a flow-A platform runs on this PC. In its clone of tpi-system-compose, the micro's entry
  must exist **without `image`** (then `scripts/render-registry.sh && docker compose up -d`).
  `up.sh local` stops with the exact edit if not.
- `mesh`: the shared server.

    .tpi/platform/up.sh <local|mesh>

`up.sh` applies the micro's migrations to the empty database before the app starts when the micro
ships `src/main/resources/db/migration` and does not embed Flyway: `MIGRATIONS=auto` (default),
`on` forces it, `off` disables it, `MIGRATIONS_DIR` points at another folder (docs/databases.md).
`verify.sh` checks the schema it produced.

## Step 4: Verify

    .tpi/platform/verify.sh <local|mesh>

Every FAIL line names its next action. `404` on the public route before the onboarding PR is merged
and released is expected. `verify.sh` warns when `VERSION` is behind `main`: repeat Step 1 before
debugging.

## Variant (optional)

Plug and play — suggested name, the micro, the local front (its edge also carries the shared Garage) and the
verification in one skill: `skills/levantar-segunda-instancia/SKILL.md`. The steps below are the manual version.

A variant needs no onboarding: the micro is already in the registry. Set `APP_VARIANT=<hint>` in `.env`, then
`up.sh mesh` and `verify.sh mesh` as usual. The template gives the variant its own project, containers, volumes,
database and tailnet name, registers it with `metadata.hint`, and exports `APP_VARIANT_GROUP_SUFFIX` (for example
`.ramiro`) for your Kafka group.

- The gateway routes the hint when variant routing is on and the instance declares it: with
  `GATEWAY_VARIANTS_HINTS=*` no name has to be added anywhere (docs/variants.md).
- Kafka: make your group id end with the suffix, for example
  `spring.kafka.consumer.group-id: course-service${APP_VARIANT_GROUP_SUFFIX:}`, or the variant steals the stable
  instance's messages. Use `auto.offset.reset=latest`. Point any side effect (mail, shared writes) at a sandbox or switch it off.
- The variant is reached only by requests that carry your hint (`X-Tpi-Variant`, or the cookie set with
  `POST /api/__variant/<hint>`). Details and tear-down: `tpi-system-compose/docs/variants.md`.
- Use your own hint; two people with the same hint overwrite each other's registration.
- The guard class only sees `spring.kafka.consumer.group-id`: a group set in `@KafkaListener(groupId = ...)` is not checked, so
  put the suffix there too.

## Rules

- Never add `ports:`, `networks:`, `dns:` or `extra_hosts:` to the micro service.
- Never forward or publish `:8082` or any platform port. JWKS goes through the gateway.
- Every tailnet name is a full FQDN (`tpi-plataforma.tail767776.ts.net`).
- Detail and anti-patterns: `tpi-system-compose/docs/mesh.md`.
- A variant must not reuse another person's hint, and must never join the stable Kafka group.
