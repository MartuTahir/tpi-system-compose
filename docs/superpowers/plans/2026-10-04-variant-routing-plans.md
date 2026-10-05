# Variant Routing: implementation plans (index)

Spec: `docs/superpowers/specs/2026-10-04-variant-routing-design.md` (revision 4). The work spans three repos and three
independently shippable pieces, so it is split into three plans. Each one has its own tests, its own branch and its own PR.

| Plan | Repo | Branch | What it ships |
|---|---|---|---|
| `2026-10-04-variant-routing-gateway.md` | `2026-P4-BE/tpi-api-gateway` | `feature/variant-routing` | Supplier, route lanes, header grammar and sanitising filter, hint allowlist, lane breaker config, flag off by default |
| `2026-10-04-variant-routing-edges.md` | `2026-P4-BE/tpi-system-compose` (+ docs in `2026-P4-FE/2026-PIV-TPI-FE`) | `feature/variant-edges` | Platform edge nginx (header, cookie, `/api/__variant/`), Prometheus relabel, rollout pre-flight |
| `2026-10-04-variant-routing-team-template.md` | `2026-P4-BE/tpi-system-compose` | `feature/variant-template` | `APP_VARIANT` in the `team/` template, `verify.sh`, both skills, runbook and docs |

Assets used by the plans: `assets/variant-routing/gateway-variant-routing.patch` (the patch built and tested on 1.0.1) and
`assets/variant-routing/echo.js` (the header-echo upstream used by the nginx tests).

## Order and dependencies

The three plans do not depend on each other to be built and tested, only to be rolled out. Rollout follows spec section 7
and the runbook in `docs/variants.md` (created by the template plan):

1. Gateway PR merged and released with the flag **off**.
2. Edges PR merged and released (no-op without a header or cookie).
3. Flag on with an empty allowlist, after the pre-flight and a canary.
4. Template PR merged; pilot one variant of a micro that is not `users-service`.
5. Confirm the cookie flow in a real browser; then the Prometheus relabel.

## Deviations from the spec, and what stays manual

- The spec's visible banner is not built (Angular code in the front repo); `GET /api/__variant/status` and `X-Tpi-Served-By` replace it.
- The cookie endpoint is guarded by a custom header (`X-Tpi-Variant-Set: 1`) instead of `Sec-Fetch-Site` alone: browsers send
  `Sec-Fetch-Site` only to https and localhost, and the tailnet edge is plain HTTP. A present `Sec-Fetch-Site` that is not `same-origin` is still refused.
- The micro template cannot force a micro's Kafka group id: the guard class and the skill text are the only enforcement, and the
  guard only sees `spring.kafka.consumer.group-id`.
- **Producers and side effects of a variant, and resetting an inactive group on restart, are documented only** (runbook, skill text):
  no mechanism in v1 (no topic prefix, no producer switch).
- The Eureka `instance-id` is `<SERVICE_ID>:<group>` (the group is the single hint naming the containers and the Kafka group), and `status`
  is a reserved word next to `clear` (it is an exact location of the edge).
- There are two `docs/variants.md`: the operator guide in the gateway repo and the developer and rollout runbook in the platform repo.
- The gateway flag lives in the versioned `config/api-gateway.env`, so turning it on is a PR and a release, not a server edit.
- Per-person Vault handover and revocation by accessor are documented, not scripted.
- The sv-tpi front and `local-front/` need no change (reasoned, to confirm in a browser during the pilot). Nothing here touches `/home/sorias`.
- Open items recorded in the plans: logging the lane in the access log, a test that pins the supplier chain to the stock default, and the
  "two IPs under one hint" warning (dropped from D1).
- Both platform PRs add a block to `scripts/ci-verify.sh` at different points (the edges block before the final `exit`, the template block before the `team template` check), so they do not conflict. The docs of the template PR mention the edges scripts: merge the edges PR first.
- When the plans were implemented, the spec and these plan documents were committed with the template PR; the patch asset used by the gateway plan was applied in `tpi-api-gateway` and is not kept in this repository.

## How these plans were checked

Each plan was executed literally in disposable copies by separate workers, and an independent reviewer read all three against the spec.
Results: the template plan (9 tasks) and the edges plan (5 tasks) ran green end to end after mechanical corrections; the gateway plan ran
against the real `develop` and its corrections are folded in. The independent review (`.spike/review/r2.md`, 32 findings) and the executions
agreed on the Java binding constructor, the Checkstyle and PMD rules and the test-helper defaults; the review alone found the `Sec-Fetch-Site`
problem on plain HTTP, the tear-down that left the sidecar and database running, and the canary that could never pass. Failures found that way
are fixed in the plans, not worked around.
