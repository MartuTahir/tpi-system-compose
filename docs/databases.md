# Micro databases

Teams choose MySQL or Postgres, and both get the same treatment. A third engine is a PR to
`team/db/*.yml`, not an ad hoc service.

- **One template per engine**, `team/db/{mysql,postgres}.yml`. `render-registry.sh` reads the same
  files for flow A. A database is never defined twice.
- **Pinned majors**: `mysql:8.4`, `postgres:16-alpine`. A Postgres major upgrade on an existing
  volume refuses to start without a dump and restore.
- **Same contract for the micro**: database = user = `<segment>`. It gets `DB_URL`, `DB_USER` and
  `DB_PASSWORD`, never root.
- **The micro reads it with no change in its code**: the render (flow A) and the team template
  (mesh) set `SPRING_PROFILES_ACTIVE=prod` and `SPRING_DATASOURCE_URL/USERNAME/PASSWORD` next to
  `DB_URL/DB_USER/DB_PASSWORD`. The org's micros default to the `dev` profile (H2 in memory) and
  read `SPRING_DATASOURCE_*` under `prod`: without these they started on H2 and ignored the
  database the platform created.
- **Passwords**: flow A reads `<SEGMENT>_DB_PASSWORD` from `.env`. With Vault, the team stores
  `DB_PASSWORD` in `secret/tpi/<team>/env`.
- **Minimum privilege, never root**: the platform's own `users-service` connects as `users_service`,
  never root. `mysql-user-init` revokes everything first (`REVOKE ALL PRIVILEGES, GRANT OPTION`) and
  then grants only the DDL/DML privileges Flyway and the app need
  (`SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, REFERENCES, TRIGGER, CREATE TEMPORARY TABLES`; the last one is needed by the users migrations V176..V209, which stage data in temporary tables) on `users.*` —
  so the minimum applies even on volumes where the old `ALL PRIVILEGES` was already granted. The
  micro's default datasource user is `users_service`
  (`spring.datasource.username=${DB_USER:users_service}`), so a missing `DB_USER` fails as
  `users_service`, never as root.
- **MySQL applies `MYSQL_ROOT_PASSWORD` / `MYSQL_PASSWORD` only when it creates the volume.**
  Changing it later in `.env` does nothing until the volume is recreated.
- **Audit triggers need `--log-bin-trust-function-creators=1`**: MySQL 8.4 logs to the binary log by
  default and the micro's user has no `SUPER`, so `CREATE TRIGGER` fails with error 1419 and Flyway
  stops. The template and the platform `mysql` service already start MySQL with the flag.
- **Memory**: MySQL runs with `--performance-schema=OFF` and a small buffer pool, limit 512M.
  Postgres gets 256M. Without this, a handful of MySQL micros can exhaust one PC in flow A.
- **Network**: in flow A, `tpi-<segment>-db` holds only the micro and its database — no gateway, no
  Prometheus, no other micro. In `team/`, the database sits on a Docker network the sidecar also
  joins, **never inside the sidecar's namespace** — there it would listen on the micro's tailnet IP,
  reachable by the `plataforma → microservicio ip:["*"]` grant.
- **No `ports:` on any database.**
- **`tpi-data` is the platform's only.** A micro has no way to point at it: the registry schema has
  no such field, and the render builds `DB_URL` itself.
- **Schema is the team's.** The platform hands over an empty database; migrations (Flyway,
  engine-specific SQL) belong to the micro. The micro ships them and the team template applies them
  before the app starts: with `MIGRATIONS=auto` (the default), `team/up.sh` runs a one-shot
  `flyway/flyway` container when the micro has `src/main/resources/db/migration/V*__*.sql` and does
  not embed Flyway (no `flyway` in its `pom.xml`/`build.gradle*`). `MIGRATIONS=off` disables it,
  `on` forces it, and `MIGRATIONS_DIR` points at another folder. `verify.sh` fails when
  `flyway_schema_history` is missing or has a failed row, and warns when the micro ships migrations
  but the database has no tables.
