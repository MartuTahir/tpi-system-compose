---
name: integrate-micro-gateway
description: "Integrate a Spring Boot MVC microservice with the Topic 01 API Gateway (Eureka, app.api.* routes, propagated identity, tracing, micro-to-micro with JWT) through an interactive flow with a round-trip verification against users-service."
version: 15.0.0
author: Kron
license: MIT
platforms: [linux, macos, windows]
metadata:
  hermes:
    tags: [TPI, Spring, Gateway, Eureka, Java, Microservice, OpenCode]
    related_skills: [tpi-wiki-to-orca, orca-orchestrator]
---

# Integrate a microservice with the API Gateway

Integrates a Spring Boot MVC microservice with the Topic 01 api-gateway (Eureka, `app.api.*` routes, propagated identity, tracing, micro-to-micro with JWT) through an interactive flow and a round-trip verification against users-service.

Document and snapshot: `references/spec-integration-micro-gateway.md` and `references/SPEC.md` (a bundled snapshot so the skill can travel on its own). Precedence rule (identical in both files): **the highest rev on the `Version:` line wins, whichever file it is**; the lower-rev one is refreshed from the higher one, in whichever direction applies. No `Version:` line means rev 0. Never assume the direction from the filename. What follows is the executable procedure.

> Scope: **MVC stack only** (`spring-boot-starter-web`). If the `pom.xml` carries
> `spring-boot-starter-webflux`, stop and warn: the reactive filters
> (`WebFilter` + Reactor context, no `MDC`) are not covered.
>
> **Code language**: the templates generate code in **English**
> (identifiers, diagnostic endpoints `whoami`/`internal`, response keys and
> comments). If the project writes code in Spanish, rename **before committing**
> (not after) and run the verification with
> `WHOAMI_PATH=quien-soy INTERNAL_PATH=interno`. Committing in the other language
> and fixing it afterwards on the same branch leaves a broken commit + a fix
> commit: review noise and dirty history (they must be squashed before the push).

## Step 1 — Detect (without asking)

Inspect the target repo and note down:

1. `pom.xml` → `spring-boot-starter-web` (continue) or `spring-boot-starter-webflux`
   (stop)? Is `spring-cloud-starter-netflix-eureka-client` present?
2. `*Application.java` class → base package (destination for filters/config).
3. `src/main/resources/application.yml` → do `spring.application.name`,
   `server.port`, the `eureka` block, the `app.api` block and
   `logging.pattern.level` exist? Respect what is present; only add what is
   missing.
4. `src/main/**/*.java` → `@RequestMapping`/`@*Mapping` with a literal `"/api/`.
   Note file:line (it is ❌ unless it is migrated to `${app.api.*}`).

## Step 2 — Ask (only what was not detected)

Use the question tool. Everything with a default; Enter is enough. See the
interactive variables table in the spec (§2): `serviceId`/segment (warn: without
an embedded `-service`, the derivation uses a global `replace()`), ports
(management = app+1), `GATEWAY_URL`, `EUREKA_URL`, networks (does it have its own
DB?), own onboarding (an `ACCOUNT_EXEMPT`?), `clientId`/secret, scopes (if they
are not in `ScopeCatalog`, they must be registered — do not move on).
Show the resolved values before writing.

## Step 3 — Generate

Copy from `references/` replacing `<SERVICE_ID>`, `<SEGMENT>`, `<SCOPE>`
(catalog scope, e.g. `cursos.ping.read`), `<BASE_PACKAGE>`, `<APP_PORT>`,
`<MGMT_PORT>`:

| Template | Destination |
|---|---|
| `application.yml` | merge into `src/main/resources/application.yml` |
| `IdentityHeaders.java` | `<package>/config/` (if it does not exist) |
| `GatewayIdentityFilter.java` | `<package>/config/` |
| `SecurityConfig.java` | `<package>/config/` |
| `RequestLogFilter.java` | `<package>/web/` (or `shared/web/`) |
| `HttpClientConfig.java` | `<package>/config/` |
| `VariantGroupGuard.java` | `<package>/config/` (only needed when the micro consumes Kafka) |
| `UsersClient.java` | `<package>/web/` (adapt and rename) |
| `JwksRefreshJob.java` | `<package>/job/` (requires `@EnableScheduling` on `*Application`) |
| `JwksStatusController.java` | `<package>/web/` |
| `GatewayDiagnosticsController.java` | `<package>/web/` (adapt and rename) |
| `pom-snippet.xml` | `pom.xml` (Eureka + actuator + micrometer-registry-prometheus + `-parameters`) |

Hard rules: the compose comes from the `tpi-system-compose` team template (`levantar-micro`); never
publish `ports:`. `fetch-registry: false`, no JWT validation in the micro, mappings only with
`${app.api.*}`, micro-to-micro only through `GATEWAY_URL`, `audience` = the catalog target, never
log tokens.

## Step 4 — Verify

1. Blocking grep in `src/main`: `@*Mapping("/api/` literal → every match ❌.
2. `public-path` ends in `/public`, `private-path` is its parent prefix.
3. `SecurityConfig` uses `@Value`, not a literal.
4. `mvn -q compile` (or `mvn test`).
5. `scripts/test-round-trip.sh` (criteria in `references/verification.md`).
   The diagnostic endpoints are passed as variables because the micro may name
   them differently: `WHOAMI_PATH` (default `whoami`) and `INTERNAL_PATH`
   (default `internal`) — e.g. for a micro with Spanish names:
   `WHOAMI_PATH=quien-soy INTERNAL_PATH=interno`. The script receives the person
   token in `LOGIN_TOKEN` (the value of the `fu_at` cookie after
   `/auth/2fa/verify`; it is sent in that cookie, not in `Authorization`) and
   requests the service token itself; it never prints them.

## Step 5 — Report

Emit `tpi-integration.yml` and open the onboarding issue as per `references/report.md`. Never
message the Identity team with the values: the issue is the channel. Client registration uses
`scripts/seed-service-client-v2.sh --team <team>` on the server, run from the onboarding PR body.
Error guide: `404` → missing allowlist · `503+Retry-After` → no instances ·
`401` → identity or session (`session-superseded/closed`, look at the `type`) ·
`403 invalid-audience` → `aud`≠target.
