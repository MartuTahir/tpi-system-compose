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
