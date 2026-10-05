# Variant Routing, Team Template, Skills and Docs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a developer start a variant of an already onboarded micro with `APP_VARIANT=<hint>` using the `team/` template: unique container, volume, project, database and tailnet names, the Eureka `hint` metadata, a Kafka group suffix, and a `verify.sh` that proves the variant is registered and reachable. Update the two skills, the gateway defaults and the docs, and write the rollout runbook.

**Architecture:** One bash library (`team/variant-lib.sh`) validates `APP_VARIANT` and derives `INSTANCE` (`<SERVICE_ID>-<group>`), the Eureka hint list and the Kafka group suffix. The compose files use `${INSTANCE:-${SERVICE_ID}}` for every name, so with no variant nothing changes. A small overlay (`docker-compose.variant.yml`) is loaded only when a variant is set and adds the Eureka metadata and the group suffix as environment variables. Tests render the compose files with `docker compose config` (no daemon needed).

**Tech Stack:** bash, Docker Compose v2, Spring Boot relaxed binding (`EUREKA_INSTANCE_METADATAMAP_HINT`), Python 3.12 `unittest`.

**Spec:** `docs/superpowers/specs/2026-10-04-variant-routing-design.md`, revision 4 (sections 3.2, 4, 7). Index: `2026-10-04-variant-routing-plans.md`. Companion plans: `...-gateway.md`, `...-edges.md`.

## Global Constraints

- Repository `2026-P4-BE/tpi-system-compose`: branch `feature/variant-template` off `develop`; PR to `develop`; no direct push to `develop` or `main`, no force-push.
- Everything in **English**. No `Co-Authored-By`, no "Generated with", no session id or tool URL in any commit message or PR text; re-read the message before every commit.
- This repo is configuration: keep YAML short, a comment is one line and only for a non-obvious rule; explanations go in `docs/`.
- With `APP_VARIANT` empty the template must behave exactly as today: same names, same environment, same files.
- Names that must be unique per variant: Compose project (`name:`), `container_name` of the app, the mesh sidecar, the Vault Agent and the database, the database volume, `hostname`, `TS_HOSTNAME`, Eureka `instance-id` (`<SERVICE_ID>:<group>`).
- Header and hint grammar: 1 to 5 lower-case hints separated by commas, each `[a-z0-9]` with inner hyphens, 1 to 24 characters; `clear` and `status` are reserved. `INSTANCE` is at most 63 characters.
- A fresh clone has no git identity: run `git config user.name` and `git config user.email` locally before the first commit (any values in a disposable clone).
- `team/` is copied whole into other teams' repos by the `levantar-micro` skill (`cp -R /tmp/tsc/team/.`): tests therefore live outside it, in `tests/`.

## Review Focus

1. Two variants of the same micro on one host, started from different directories, must get different Compose projects, containers, volumes and tailnet names: neither replaces the other (Tasks 1 and 2).
2. A multi-hint `APP_VARIANT` without an explicit `APP_VARIANT_GROUP`, a group that is not one of the hints, upper case, spaces, `clear`, six hints, or an `INSTANCE` over 63 characters must stop `up.sh` before anything starts (Task 1).
3. With `APP_VARIANT` empty, the rendered compose output has no variant artefact (no hint, no suffix, no renamed container) (Task 2).
4. A variant's database host in `DB_URL` is the variant's own database, never the stable one (Task 3).
5. `verify.sh` reports a variant that registered without its hint, and a gateway that does not route the hint to this instance, with the next action for each (Task 4).
6. A variant that would join the stable Kafka consumer group fails at startup (Task 6).

---

### Task 0: Baseline render and proof of the environment-variable binding

**Files:**
- None committed. Scratch only.

**Interfaces:**
- Produces: `/tmp/team-baseline.yml` (the render of today's template, compared with at the end in Task 8) and the evidence that `EUREKA_INSTANCE_METADATAMAP_HINT` binds to `eureka.instance.metadata-map.hint`.

- [ ] **Step 1: Branch and render the baseline**

```bash
git checkout develop && git pull --ff-only && git checkout -b feature/variant-template
cd team
( export COMPOSE_PATH_SEPARATOR=: SERVICE_ID=course-service SEGMENT=course PORT=8090 MGMT_PORT=8091 TS_AUTHKEY=x DB_PASSWORD=x VAULT_ADDR=https://tpi-vault:8200
  sed -e "s/__SEGMENT__/course/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/postgres.yml > .baseline-db.yml
  COMPOSE_FILE="docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:.baseline-db.yml" docker compose config > /tmp/team-baseline.yml )
rm -f .baseline-db.yml; cd ..
grep -c "course-service" /tmp/team-baseline.yml
```
Expected: a non-zero count.

- [ ] **Step 2: Prove the relaxed binding with Spring Boot's own `Binder`** (the template relies on it for micros whose `application.yml` has no `hint` key)

```bash
mkdir -p /tmp/binding-proof/src/test/java/proof && cd /tmp/binding-proof
cat > pom.xml <<'EOF'
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-parent</artifactId><version>4.1.1</version></parent>
  <groupId>proof</groupId><artifactId>binding-proof</artifactId><version>0</version>
  <properties><java.version>21</java.version></properties>
  <dependencies>
    <dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter</artifactId></dependency>
    <dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-test</artifactId><scope>test</scope></dependency>
  </dependencies>
</project>
EOF
cat > src/test/java/proof/BindingTest.java <<'EOF'
package proof;

import org.junit.jupiter.api.Test;
import org.springframework.boot.context.properties.bind.Bindable;
import org.springframework.boot.context.properties.bind.Binder;
import org.springframework.core.env.MapPropertySource;
import org.springframework.core.env.StandardEnvironment;
import org.springframework.core.env.SystemEnvironmentPropertySource;

import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;

class BindingTest {

    private static Map<String, String> bound(String envName, String envValue) {
        StandardEnvironment env = new StandardEnvironment();
        env.getPropertySources().remove(StandardEnvironment.SYSTEM_ENVIRONMENT_PROPERTY_SOURCE_NAME);
        env.getPropertySources().addFirst(new SystemEnvironmentPropertySource(
                StandardEnvironment.SYSTEM_ENVIRONMENT_PROPERTY_SOURCE_NAME, Map.of(envName, envValue)));
        env.getPropertySources().addLast(new MapPropertySource("yml",
                Map.of("eureka.instance.metadata-map.management.port", "8091")));
        return Binder.get(env).bind("eureka.instance.metadata-map", Bindable.mapOf(String.class, String.class))
                .orElse(Map.of());
    }

    @Test
    void the_env_var_adds_a_hint_next_to_the_yml_entries() {
        assertThat(bound("EUREKA_INSTANCE_METADATAMAP_HINT", "qa,martina"))
                .containsEntry("hint", "qa,martina")
                .containsEntry("management.port", "8091");
    }

    @Test
    void the_underscore_between_metadata_and_map_does_not_bind() {
        System.out.println("METADATA_MAP form binds to: " + bound("EUREKA_INSTANCE_METADATA_MAP_HINT", "x"));
    }
}
EOF
docker run --rm -v "$PWD":/work -v tpivariant-m2:/root/.m2 -w /work maven:3.9-eclipse-temurin-21 mvn -B test 2>&1 | tail -25
cd - >/dev/null    # back to the repository root
```
Expected: `Tests run: 2, Failures: 0`, and the printed line for the second test shows the map WITHOUT a `hint` entry. If the first test fails, STOP: the template cannot use `EUREKA_INSTANCE_METADATAMAP_HINT`; report the printed map and use the form that binds in `docker-compose.variant.yml` (Task 2) and in the tests.

- [ ] **Step 3: No commit.**

---

### Task 1: The variant library (`team/variant-lib.sh`)

**Files:**
- Create: `team/variant-lib.sh`
- Create: `tests/shell/variant-lib-test.sh`

**Interfaces:**
- Produces (sourced by `up.sh`, `verify.sh` and the tests):
  `variant_valid_hint <hint>` (rc 0/1);
  `variant_resolve` (needs `SERVICE_ID`; reads `APP_VARIANT`, `APP_VARIANT_GROUP`, `APP_INSTANCE_ID`; exports `INSTANCE`, `APP_VARIANT_HINTS`, `APP_VARIANT_GROUP_SUFFIX`, and when a variant is set also `APP_VARIANT`, `APP_VARIANT_GROUP`, `APP_INSTANCE_ID`; returns 1 with a message on stderr when invalid);
  `variant_db_host <segment>` (prints the database host name);
  `variant_rename_db <file> <segment> <instance>` (rewrites a generated database compose file);
  `variant_hint_registered <eureka_xml> <csv> [instance_id]` (rc 0 when `<hint>csv</hint>` is in the XML, inside the `<instance>` whose `<instanceId>` is `instance_id` when one is given).

- [ ] **Step 1: Write the failing test**

```bash
mkdir -p tests/shell
```
Create `tests/shell/variant-lib-test.sh`:

```bash
#!/usr/bin/env bash
# Unit tests for team/variant-lib.sh. No Docker needed.
set -u
cd "$(dirname "$0")/../.."
. team/variant-lib.sh
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }

# resolve KEY=VALUE...: prints "INSTANCE|HINTS|SUFFIX|INSTANCE_ID" or "ERR".
resolve() {
  ( SERVICE_ID=course-service; unset APP_VARIANT APP_VARIANT_GROUP APP_INSTANCE_ID
    for kv in "$@"; do export "$kv"; done
    variant_resolve 2>/dev/null || { echo ERR; exit 0; }
    echo "$INSTANCE|$APP_VARIANT_HINTS|$APP_VARIANT_GROUP_SUFFIX|${APP_INSTANCE_ID:-}" )
}

check "no variant changes nothing" "course-service|||" "$(resolve)"
check "empty variant is no variant" "course-service|||" "$(resolve APP_VARIANT=)"
check "one hint" "course-service-ramiro|ramiro|.ramiro|course-service:ramiro" "$(resolve APP_VARIANT=ramiro)"
check "an explicit instance id is kept" "course-service-ramiro|ramiro|.ramiro|custom" "$(resolve APP_VARIANT=ramiro APP_INSTANCE_ID=custom)"
check "several hints need a group" "ERR" "$(resolve APP_VARIANT=ramiro,martina)"
check "several hints with a group" "course-service-martina|ramiro,martina|.martina|course-service:martina" \
  "$(resolve APP_VARIANT=ramiro,martina APP_VARIANT_GROUP=martina)"
check "the group must be one of the hints" "ERR" "$(resolve APP_VARIANT=ramiro,martina APP_VARIANT_GROUP=qa)"
check "upper case" "ERR" "$(resolve APP_VARIANT=Ramiro)"
check "space after the comma" "ERR" "$(resolve 'APP_VARIANT=ramiro, martina' APP_VARIANT_GROUP=ramiro)"
check "reserved word clear" "ERR" "$(resolve APP_VARIANT=clear)"
check "reserved word status" "ERR" "$(resolve APP_VARIANT=status)"
check "six hints" "ERR" "$(resolve APP_VARIANT=a,b,c,d,e,f APP_VARIANT_GROUP=a)"
check "25 characters" "ERR" "$(resolve APP_VARIANT=aaaaaaaaaaaaaaaaaaaaaaaaa)"
check "24 characters" "course-service-aaaaaaaaaaaaaaaaaaaaaaaa|aaaaaaaaaaaaaaaaaaaaaaaa|.aaaaaaaaaaaaaaaaaaaaaaaa|course-service:aaaaaaaaaaaaaaaaaaaaaaaa" \
  "$(resolve APP_VARIANT=aaaaaaaaaaaaaaaaaaaaaaaa)"
check "instance name over 63 characters" "ERR" "$(resolve SERVICE_ID=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb APP_VARIANT=aaaaaaaaaaaaaaaaaaaaaaaa)"

# Names derived from the instance.
check "db host without a variant" "course-db" "$( SERVICE_ID=course-service; unset APP_VARIANT; variant_resolve; variant_db_host course )"
check "db host of a variant" "course-service-ramiro-db" "$( SERVICE_ID=course-service; APP_VARIANT=ramiro; variant_resolve; variant_db_host course )"

tmp="$(mktemp)"; trap 'rm -f "$tmp" "$tmp.new"' EXIT
printf 'services:\n  course-db:\n    container_name: course-db\n    environment:\n      POSTGRES_DB: course\n    volumes: ["course-db-data:/var/lib/postgresql/data"]\nvolumes:\n  course-db-data: {}\n' > "$tmp"
variant_rename_db "$tmp" course course-service-ramiro
check "rename: service" "1" "$(grep -c '^  course-service-ramiro-db:$' "$tmp")"
check "rename: container" "1" "$(grep -c 'container_name: course-service-ramiro-db$' "$tmp")"
check "rename: volume" "2" "$(grep -c 'course-service-ramiro-db-data' "$tmp")"
check "rename leaves the database name alone" "1" "$(grep -c 'POSTGRES_DB: course$' "$tmp")"

xml='<instance><metadata><management.port>8091</management.port><hint>qa,martina</hint></metadata></instance>'
variant_hint_registered "$xml" "qa,martina"; check "hint registered" "0" "$?"
variant_hint_registered "$xml" "qa"; check "a different hint is not registered" "1" "$?"
variant_hint_registered '<instance><metadata><management.port>8091</management.port></metadata></instance>' "qa"; check "no hint at all" "1" "$?"
two='<instance><instanceId>c:ramiro</instanceId><metadata><hint>ramiro</hint></metadata></instance><instance><instanceId>c:martina</instanceId><metadata><hint>martina</hint></metadata></instance>'
variant_hint_registered "$two" "ramiro" "c:ramiro"; check "the hint is on its own instance" "0" "$?"
variant_hint_registered "$two" "ramiro" "c:martina"; check "the same hint on another instance does not count" "1" "$?"

exit "$fail"
```
```bash
chmod +x tests/shell/variant-lib-test.sh
```

- [ ] **Step 2: Run it to see it fail**

Run: `bash tests/shell/variant-lib-test.sh; echo "exit=$?"`
Expected: `team/variant-lib.sh: No such file or directory`, nonzero exit.

- [ ] **Step 3: Implement**

Create `team/variant-lib.sh`:

```bash
#!/usr/bin/env bash
# Sourced by up.sh and verify.sh: turns APP_VARIANT into the names a variant must not share with the stable
# micro or with another variant. Grammar: 1 to 5 lower-case hints, comma separated, 1 to 24 characters each.

VARIANT_HINT_RE='[a-z0-9]([a-z0-9-]{0,22}[a-z0-9])?'
VARIANT_LIST_RE="^${VARIANT_HINT_RE}(,${VARIANT_HINT_RE}){0,4}\$"

variant_die() { echo "APP_VARIANT: $*" >&2; return 1; }

# variant_valid_hint <hint>: the grammar plus the two words the cookie endpoint owns.
variant_valid_hint() {
  [[ "$1" =~ ^${VARIANT_HINT_RE}$ ]] || return 1
  case "$1" in clear|status) return 1 ;; esac
  return 0
}

# variant_resolve: needs SERVICE_ID. Exports INSTANCE, APP_VARIANT_HINTS and APP_VARIANT_GROUP_SUFFIX
# (empty without a variant) and, with a variant, APP_VARIANT, APP_VARIANT_GROUP and APP_INSTANCE_ID.
variant_resolve() {
  APP_VARIANT="${APP_VARIANT:-}"
  if [ -z "$APP_VARIANT" ]; then
    INSTANCE="$SERVICE_ID"; APP_VARIANT_HINTS=""; APP_VARIANT_GROUP_SUFFIX=""
    export INSTANCE APP_VARIANT_HINTS APP_VARIANT_GROUP_SUFFIX
    return 0
  fi
  [[ "$APP_VARIANT" =~ $VARIANT_LIST_RE ]] \
    || { variant_die "'$APP_VARIANT' must be 1 to 5 lower-case hints separated by commas, no spaces (a-z, 0-9, inner hyphens, 1 to 24 characters each)"; return 1; }
  local -a hints
  local hint group
  IFS=, read -ra hints <<< "$APP_VARIANT"
  for hint in "${hints[@]}"; do
    variant_valid_hint "$hint" || { variant_die "'$hint' is not allowed ('clear' and 'status' are reserved)"; return 1; }
  done
  group="${APP_VARIANT_GROUP:-}"
  if [ -z "$group" ]; then
    [ "${#hints[@]}" -eq 1 ] \
      || { variant_die "several hints need APP_VARIANT_GROUP: the single hint that names the Kafka group and the containers"; return 1; }
    group="${hints[0]}"
  fi
  case ",$APP_VARIANT," in
    *",$group,"*) ;;
    *) variant_die "APP_VARIANT_GROUP '$group' must be one of the hints in APP_VARIANT"; return 1 ;;
  esac
  INSTANCE="$SERVICE_ID-$group"
  [ "${#INSTANCE}" -le 63 ] || { variant_die "$INSTANCE is longer than 63 characters (container and tailnet names)"; return 1; }
  APP_VARIANT_GROUP="$group"
  APP_VARIANT_HINTS="$APP_VARIANT"
  APP_VARIANT_GROUP_SUFFIX=".$group"
  APP_INSTANCE_ID="${APP_INSTANCE_ID:-$SERVICE_ID:$group}"
  export APP_VARIANT APP_VARIANT_GROUP APP_VARIANT_HINTS APP_VARIANT_GROUP_SUFFIX INSTANCE APP_INSTANCE_ID
}

# variant_db_host <segment>: the database host this instance must use.
variant_db_host() {
  if [ "${INSTANCE:-$SERVICE_ID}" = "$SERVICE_ID" ]; then echo "$1-db"; else echo "$INSTANCE-db"; fi
}

# variant_rename_db <file> <segment> <instance>: gives a generated database file its own service,
# container and volume names; the database and user names (the segment) stay.
variant_rename_db() {
  sed -e "s/$2-db/$3-db/g" "$1" > "$1.new" && mv "$1.new" "$1"
}

# variant_hint_registered <eureka_xml> <csv> [instance_id]: succeeds when an instance (the one with that instanceId,
# if given) shows exactly that hint metadata.
variant_hint_registered() {
  local block
  block="$(printf '%s' "$1" | tr -d '\n' | sed 's#</instance>#</instance>\n#g')"
  if [ -n "${3:-}" ]; then block="$(grep -F "<instanceId>$3</instanceId>" <<< "$block")"; fi
  grep -q -F "<hint>$2</hint>" <<< "$block"
}
```
```bash
chmod +x team/variant-lib.sh
```

- [ ] **Step 4: Run to see it pass**

Run: `bash tests/shell/variant-lib-test.sh; echo "exit=$?"`
Expected: every line `ok`, `exit=0`.

- [ ] **Step 5: Commit**

```bash
git add team/variant-lib.sh tests/shell/variant-lib-test.sh
git commit -m "feat(team): add the variant library that derives unique names from APP_VARIANT"
```

---

### Task 2: Compose names and the variant overlay

**Files:**
- Modify: `team/docker-compose.yml` (lines 2, 13 and 14)
- Modify: `team/docker-compose.mesh.yml` (lines 5, 6 and 9)
- Modify: `team/docker-compose.vault.yml` (line 9)
- Create: `team/docker-compose.variant.yml`
- Create: `tests/shell/variant-template-test.sh`
- Modify: `scripts/ci-verify.sh`

**Interfaces:**
- Consumes: Task 1's exports and `variant_rename_db`.
- Produces: with `INSTANCE` unset every name falls back to `SERVICE_ID` (so running `docker compose` by hand and the CI render keep working); with a variant the compose project and every name carry the instance.

- [ ] **Step 1: Write the failing test**

Create `tests/shell/variant-template-test.sh`:

```bash
#!/usr/bin/env bash
# Renders the team template with and without a variant (docker compose config, no daemon) and checks the names.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO/team"
. ./variant-lib.sh
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected [$2] got [$3]"; fail=1; fi; }
has() { grep -c -F -x -e "$2" <<< "$1"; }
contains() { grep -c -F -e "$2" <<< "$1"; }

render() { # KEY=VALUE...: prints the merged config for mesh + vault + database
  ( export COMPOSE_PATH_SEPARATOR=:
    export SERVICE_ID=course-service SEGMENT=course PORT=8090 MGMT_PORT=8091 TS_AUTHKEY=x DB_PASSWORD=x VAULT_ADDR=https://tpi-vault:8200
    unset APP_VARIANT APP_VARIANT_GROUP APP_INSTANCE_ID INSTANCE
    for kv in "$@"; do export "$kv"; done
    variant_resolve || exit 1
    dbfile="$(mktemp ./.db-test.XXXXXX)"; trap 'rm -f "$dbfile" "$dbfile.new"' EXIT
    sed -e "s/__SEGMENT__/$SEGMENT/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/postgres.yml > "$dbfile"
    files="docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml"
    if [ -n "${APP_VARIANT:-}" ]; then
      files="$files:docker-compose.variant.yml"
      variant_rename_db "$dbfile" "$SEGMENT" "$INSTANCE"
    fi
    COMPOSE_FILE="$files:$dbfile" docker compose config )
}

plain="$(render)" || { echo "FAIL the plain render failed"; exit 1; }
check "plain: project" "1" "$(has "$plain" 'name: course-service')"
check "plain: sidecar" "1" "$(contains "$plain" 'container_name: course-service-mesh')"
check "plain: vault agent" "1" "$(contains "$plain" 'container_name: course-service-vault-agent')"
check "plain: database" "1" "$(contains "$plain" 'container_name: course-db')"
check "plain: tailnet hostname" "1" "$(contains "$plain" 'TS_HOSTNAME: course-service')"
check "plain: no hint metadata" "0" "$(contains "$plain" 'EUREKA_INSTANCE_METADATAMAP_HINT')"
check "plain: no group suffix" "0" "$(contains "$plain" 'APP_VARIANT_GROUP_SUFFIX')"

variant="$(render APP_VARIANT=ramiro)" || { echo "FAIL the variant render failed"; exit 1; }
check "variant: project" "1" "$(has "$variant" 'name: course-service-ramiro')"
check "variant: sidecar" "1" "$(contains "$variant" 'container_name: course-service-ramiro-mesh')"
check "variant: app container" "1" "$(has "$variant" '    container_name: course-service-ramiro')"
check "variant: vault agent" "1" "$(contains "$variant" 'container_name: course-service-ramiro-vault-agent')"
check "variant: database container" "1" "$(contains "$variant" 'container_name: course-service-ramiro-db')"
check "variant: tailnet hostname" "1" "$(contains "$variant" 'TS_HOSTNAME: course-service-ramiro')"
check "variant: eureka hint" "1" "$(contains "$variant" 'EUREKA_INSTANCE_METADATAMAP_HINT: ramiro')"
check "variant: group suffix" "1" "$(contains "$variant" 'APP_VARIANT_GROUP_SUFFIX: .ramiro')"
check "variant: instance id" "1" "$(contains "$variant" 'APP_INSTANCE_ID: course-service:ramiro')"
check "variant: no stable names left" "0" "$(contains "$variant" 'container_name: course-db')"

two="$(render APP_VARIANT=ramiro,martina APP_VARIANT_GROUP=martina)" || { echo "FAIL the multi-hint render failed"; exit 1; }
check "multi-hint: hints in Eureka" "1" "$(contains "$two" 'EUREKA_INSTANCE_METADATAMAP_HINT: ramiro,martina')"
check "multi-hint: names use the group" "1" "$(has "$two" 'name: course-service-martina')"

exit "$fail"
```
```bash
chmod +x tests/shell/variant-template-test.sh
```

- [ ] **Step 2: Run it to see it fail**

Run: `bash tests/shell/variant-template-test.sh; echo "exit=$?"`
Expected: the plain checks `ok`, then `FAIL the variant render failed` because the overlay file does not exist (the `variant:` checks do not run), `exit=1`.

- [ ] **Step 3: Change the names**

In `team/docker-compose.yml`:
- line 2: `name: ${SERVICE_ID:?set SERVICE_ID in .env}` becomes
  `name: ${INSTANCE:-${SERVICE_ID:?set SERVICE_ID in .env}}`
- line 13: `container_name: ${SERVICE_ID}` becomes `container_name: ${INSTANCE:-${SERVICE_ID}}`
- line 14: `hostname: ${SERVICE_ID}` becomes `hostname: ${INSTANCE:-${SERVICE_ID}}`

In `team/docker-compose.mesh.yml`:
- `container_name: ${SERVICE_ID}-mesh` becomes `container_name: ${INSTANCE:-${SERVICE_ID}}-mesh`
- `hostname: ${SERVICE_ID}` (the sidecar's) becomes `hostname: ${INSTANCE:-${SERVICE_ID}}`
- `TS_HOSTNAME: ${SERVICE_ID}` becomes `TS_HOSTNAME: ${INSTANCE:-${SERVICE_ID}}`

In `team/docker-compose.vault.yml`:
- `container_name: ${SERVICE_ID}-vault-agent` becomes `container_name: ${INSTANCE:-${SERVICE_ID}}-vault-agent`

Leave `APP_CLIENT_ID: ${SERVICE_ID}` (the service client is the stable one) and `DB_USER: ${SEGMENT}` as they are.

- [ ] **Step 4: Create the overlay**

`team/docker-compose.variant.yml`:

```yaml
# Team template, variant overlay: up.sh loads it only when APP_VARIANT is set.
services:
  app:
    environment:
      EUREKA_INSTANCE_METADATAMAP_HINT: ${APP_VARIANT_HINTS:?run through up.sh}
      APP_VARIANT_GROUP_SUFFIX: ${APP_VARIANT_GROUP_SUFFIX:?run through up.sh}
```
(`EUREKA_INSTANCE_METADATAMAP_HINT` is the form proved in Task 0 step 2; use the form that test showed binding.)

- [ ] **Step 5: Run to see it pass**

Run: `bash tests/shell/variant-template-test.sh; echo "exit=$?"`
Expected: every line `ok`, `exit=0`. Also run the existing CI render: `./scripts/ci-verify.sh` must still print `OK    team template` (it sets no `INSTANCE`, so the names fall back to `SERVICE_ID`).

- [ ] **Step 6: Run the tests from `ci-verify.sh`**

Insert into `scripts/ci-verify.sh` immediately BEFORE the line `if [ -f team/docker-compose.yml ]; then` (the `team template` check), not at the end of the file: the edges plan appends its own block before the final `exit "$fail"`, and different insertion points keep the two PRs from conflicting:

```bash
if bash tests/shell/variant-lib-test.sh >/dev/null && bash tests/shell/variant-template-test.sh >/dev/null; then
  echo "OK    variant template"
else
  echo "FAIL  variant template (run bash tests/shell/variant-lib-test.sh and variant-template-test.sh)"; fail=1
fi
checked=$((checked + 1))
```
Run `./scripts/ci-verify.sh; echo "exit=$?"` → `exit=0`.

- [ ] **Step 7: Commit**

```bash
git add team tests/shell scripts/ci-verify.sh
git commit -m "feat(team): derive every name from the instance and add the variant overlay"
```

---

### Task 3: `up.sh` resolves the variant

**Files:**
- Modify: `team/up.sh` (full replacement below)

**Interfaces:**
- Consumes: `variant_resolve`, `variant_db_host`, `variant_rename_db`.
- Produces: with a variant, `up.sh` stops before starting anything when `APP_VARIANT` is invalid, loads the overlay, renames the database, and points `DB_URL` at the variant's own database.

- [ ] **Step 1: Write the failing test**

Append to `tests/shell/variant-template-test.sh`, before `exit "$fail"`:

```bash
# up.sh must refuse an invalid variant before it touches Docker (no .env needed beyond the variables below).
cd "$REPO/team"
tmpenv="$(mktemp -d)"; cp -R . "$tmpenv/t"; cd "$tmpenv/t"
fakebin="$tmpenv/bin"; mkdir -p "$fakebin"
printf '#!/usr/bin/env bash\necho "$* | $COMPOSE_FILE" >> "${DOCKER_CALLS:?}"\nexit 0\n' > "$fakebin/docker"; chmod +x "$fakebin/docker"
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=none\nTS_AUTHKEY=x\nAPP_VARIANT=Ramiro\n' > .env
export DOCKER_CALLS="$tmpenv/docker-calls"; : > "$DOCKER_CALLS"
out="$(PATH="$fakebin:$PATH" ./up.sh mesh 2>&1)"; rc=$?
check "up.sh refuses an invalid variant" "1" "$([ "$rc" -ne 0 ] && echo 1 || echo 0)"
check "up.sh explains why" "1" "$(grep -c "APP_VARIANT" <<< "$out")"
check "up.sh does not reach Docker" "0" "$(wc -l < "$DOCKER_CALLS")"

# Parity: without a variant the script composes exactly the files it always did (the stub prints COMPOSE_FILE).
mkdir -p .vault; touch .vault/agent.hcl .vault/role_id .vault/secret_id .vault/ca.pem
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nTS_AUTHKEY=x\n' > .env
: > "$DOCKER_CALLS"; PATH="$fakebin:$PATH" ./up.sh mesh --vault >/dev/null 2>&1
check "plain mesh --vault composes the same files" "1" \
  "$(grep -c -F 'compose up -d --build | docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:.generated/db.yml' "$DOCKER_CALLS")"

# --down removes everything the variant started, not only the app service.
printf 'SERVICE_ID=course-service\nSEGMENT=course\nPORT=8090\nDATABASE=postgres\nTS_AUTHKEY=x\nAPP_VARIANT=ramiro\n' > .env
: > "$DOCKER_CALLS"; PATH="$fakebin:$PATH" ./up.sh mesh --down --volumes >/dev/null 2>&1
check "down removes the variant's services, orphans and volumes" "1" \
  "$(grep -c -F 'compose down --remove-orphans -v | docker-compose.yml:docker-compose.mesh.yml:docker-compose.variant.yml:.generated/db.yml' "$DOCKER_CALLS")"
cd "$REPO/team" && rm -rf "$tmpenv"
```
(The test copies `team/` to a temp folder so the real `.env` handling is untouched, and puts a fake `docker` first in the `PATH`: with the old script the stub is called and `up.sh` ends with rc 0, so a red check can only be red because the guard is missing, never by accident.)

- [ ] **Step 2: Run to see it fail**

Run: `bash tests/shell/variant-template-test.sh; echo "exit=$?"`
Expected: all three new checks FAIL (today `up.sh` ignores `APP_VARIANT`, calls the stub `docker`, ends with rc 0 and never mentions `APP_VARIANT`).

- [ ] **Step 3: Replace `team/up.sh`**

```bash
#!/usr/bin/env bash
# ./up.sh local | mesh [--vault]   Starts the micro against a flow-A platform on this PC, or
# against the server. --vault (mesh only) adds the team's own Vault Agent; needs .vault/ set up
# by vault-onboard-team.sh (see docs/vault-teams.md). APP_VARIANT=<hint> in .env starts a variant
# next to the stable micro (docs/variants.md). Add --down (and --volumes to drop the volumes) to remove the
# same containers: the micro, the sidecar, the Vault Agent and the database.
set -euo pipefail
cd "$(dirname "$0")"
MODE="${1:-}"
VAULT=0; DOWN=0; VOLUMES=""
USAGE="usage: ./up.sh local|mesh [--vault] [--down [--volumes]]"
for arg in "${@:2}"; do
  case "$arg" in --vault) VAULT=1 ;; --down) DOWN=1 ;; --volumes) VOLUMES="-v" ;; *) echo "$USAGE"; exit 2 ;; esac
done
case "$MODE" in local|mesh) ;; *) echo "$USAGE"; exit 2 ;; esac
[ "$VAULT" -eq 1 ] && [ "$MODE" != mesh ] && { echo "--vault only applies to mesh mode"; exit 2; }
[ -f .env ] || { echo "missing .env: copy .env.example (levantar-micro fills it)"; exit 1; }
set -a; . ./.env; set +a
. ./variant-lib.sh
variant_resolve || exit 2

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
  owner="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$INSTANCE" 2>/dev/null || true)"
  if [ -n "$owner" ] && [ "$owner" != "$INSTANCE" ]; then
    echo "container $INSTANCE belongs to project '$owner' (the platform runs your image)."
    echo "Remove the image line of your entry in the platform's registry/services.yml, render, and:"
    echo "  docker compose -p $owner rm -sf $SERVICE_ID"
    exit 1
  fi
  export EUREKA_HOST=eureka GATEWAY_HOST=api-gateway KAFKA_SERVERS=event-bus:29092
else
  files="$files:docker-compose.mesh.yml"
  export EUREKA_HOST="$TAILNET_HOST" GATEWAY_HOST="$TAILNET_HOST" KAFKA_SERVERS="$TAILNET_HOST:9092"
  if [ "$VAULT" -eq 1 ]; then
    for f in .vault/agent.hcl .vault/role_id .vault/secret_id .vault/ca.pem; do
      [ -f "$f" ] || { echo "missing $f: run vault-onboard-team.sh's setup steps first (docs/vault-teams.md)"; exit 1; }
    done
    files="$files:docker-compose.vault.yml"
  fi
fi
[ -n "$APP_VARIANT_HINTS" ] && files="$files:docker-compose.variant.yml"

if [ "${DATABASE:-none}" != none ]; then
  mkdir -p .generated
  sed -e "s/__SEGMENT__/$SEGMENT/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" \
    "db/$DATABASE.yml" > .generated/db.yml
  [ "$INSTANCE" = "$SERVICE_ID" ] || variant_rename_db .generated/db.yml "$SEGMENT" "$INSTANCE"
  files="$files:.generated/db.yml"
  DB_HOST="$(variant_db_host "$SEGMENT")"
  case "$DATABASE" in
    mysql)    export DB_URL="jdbc:mysql://$DB_HOST:3306/$SEGMENT?connectionTimeZone=UTC&preserveInstants=true" ;;
    postgres) export DB_URL="jdbc:postgresql://$DB_HOST:5432/$SEGMENT" ;;
    *) echo "DATABASE must be mysql, postgres or none"; exit 2 ;;
  esac
fi

# ":" is Linux/macOS's default already; native Windows defaults to ";" (":" collides with a drive
# letter). Force it so this script behaves the same in Git Bash too.
export COMPOSE_FILE="$files" COMPOSE_PATH_SEPARATOR=:
if [ "$DOWN" -eq 1 ]; then
  docker compose down --remove-orphans $VOLUMES
  exit 0
fi
docker compose up -d --build
suffix=""; [ "$VAULT" -eq 1 ] && suffix=", vault"
echo "started ($MODE$suffix). Next: ./verify.sh $MODE"
[ -n "$APP_VARIANT_HINTS" ] && echo "variant $APP_VARIANT_HINTS: instance $INSTANCE, Eureka id $APP_INSTANCE_ID, Kafka group suffix $APP_VARIANT_GROUP_SUFFIX (the hint must be on the gateway allowlist: docs/variants.md)"
if [ "$VAULT" -eq 0 ] && [ -z "${APP_CLIENT_SECRET:-}" ]; then
  echo "note: APP_CLIENT_SECRET is empty; if this micro calls other services, its service-token calls will fail (ask Identity for its client secret)"
fi
```

- [ ] **Step 4: Run to see it pass**

Run: `bash tests/shell/variant-template-test.sh; echo "exit=$?"` → every line `ok`.
Run: `bash -n team/up.sh && echo syntax-ok`.
The parity with the old script (the same `COMPOSE_FILE` for `mesh --vault` with `DATABASE=postgres`) and the `--down` behaviour are now checks inside `tests/shell/variant-template-test.sh` (the fake `docker` prints its arguments and `COMPOSE_FILE`): run it again and expect `ok plain mesh --vault composes the same files` and `ok down removes the variant's services, orphans and volumes`.

- [ ] **Step 5: Commit**

```bash
git add team/up.sh tests/shell/variant-template-test.sh
git commit -m "feat(team): up.sh resolves APP_VARIANT and gives the variant its own database"
```

---

### Task 4: `verify.sh` understands variants

**Files:**
- Modify: `team/verify.sh`

**Interfaces:**
- Consumes: `variant_resolve`, `variant_hint_registered`, `variant_db_host`.
- Produces: with `APP_VARIANT` empty the checks are the same as today (names from `SERVICE_ID`); with a variant it checks the instance's own names, that Eureka shows the hint, and that the gateway routes the hint to this instance.

- [ ] **Step 1: Write the failing test**

Append to `tests/shell/variant-template-test.sh`, before `exit "$fail"`:

```bash
# verify.sh must derive its names from the instance (static check: no daemon, it only reads the script).
cd "$REPO/team"
check "verify.sh sources the variant library" "1" "$(grep -c '^\. \./variant-lib.sh' verify.sh)"
check "verify.sh names the container from the instance" "1" "$(grep -c 'MICRO="\$INSTANCE"' verify.sh)"
check "verify.sh checks the database host of the instance" "1" "$(grep -c 'variant_db_host' verify.sh)"
check "verify.sh checks the Eureka hint" "1" "$(grep -c 'variant_hint_registered' verify.sh)"
```

- [ ] **Step 2: Run to see it fail**

Run: `bash tests/shell/variant-template-test.sh; echo "exit=$?"` → the four new checks FAIL.

- [ ] **Step 3: Implement**

In `team/verify.sh`:

(a) Replace the line `MICRO="$SERVICE_ID"; SIDECAR="$SERVICE_ID-mesh"; MGMT_PORT=$((PORT + 1))` by:

```bash
. ./variant-lib.sh
variant_resolve || exit 2
MICRO="$INSTANCE"; SIDECAR="$INSTANCE-mesh"; MGMT_PORT=$((PORT + 1))
```
(`APP_UPPER` keeps being derived from `SERVICE_ID`: the Eureka application name is the stable one.)

(b) Replace the database check block with:

```bash
if [ "${DATABASE:-none}" != none ]; then
  DB_HOST="$(variant_db_host "$SEGMENT")"
  bb nslookup "$DB_HOST" >/dev/null 2>&1 && ok "database $DB_HOST resolves" || fail "database $DB_HOST does not resolve"
fi
```

(c) In the Vault block replace every `$SERVICE_ID-vault-agent` by `$INSTANCE-vault-agent` (five occurrences: the two `docker inspect` arguments, the `ok` message, the `fail` message and the `docker logs` argument).

(d) After the `registry` block's closing `fi` (the one that ends with `warn "$APP_UPPER not in Eureka yet ..."`) add:

```bash
if [ -n "$APP_VARIANT_HINTS" ]; then
  echo "== variant =="
  if variant_hint_registered "$APPS" "$APP_VARIANT_HINTS" "$APP_INSTANCE_ID"; then ok "Eureka shows hint=$APP_VARIANT_HINTS on $APP_INSTANCE_ID"
  else fail "Eureka does not show hint=$APP_VARIANT_HINTS on $APP_INSTANCE_ID: the variant overlay was not loaded, the env var did not bind, or another instance took this id (restart with ./up.sh $MODE)"; fi
fi
```

(e) Before the final `exit "$rc"` add:

```bash
if [ -n "$APP_VARIANT_HINTS" ]; then
  served="$(bb wget -S -O /dev/null -T 10 --header "X-Tpi-Variant: $APP_VARIANT_HINTS" "http://$GATEWAY:8080/api/$SEGMENT/public/ping" 2>&1 | tr -d '\r' | grep -i 'x-tpi-served-by' | tail -1 | sed 's/^[^:]*: *//')"
  if [ "$served" = "$APP_INSTANCE_ID" ]; then ok "the gateway routes hint $APP_VARIANT_HINTS to $APP_INSTANCE_ID"
  elif [ -z "$served" ]; then warn "no X-Tpi-Served-By: the gateway variant flag is off, the hint is not on GATEWAY_VARIANTS_HINTS (ask Identity), or the caches need 30-60 s"
  else warn "hint $APP_VARIANT_HINTS was served by '$served', not by $APP_INSTANCE_ID (the hint is not on GATEWAY_VARIANTS_HINTS, or another instance declares it)"; fi
fi
```

- [ ] **Step 4: Run to see it pass**

Run: `bash tests/shell/variant-template-test.sh; echo "exit=$?"` → every line `ok`; `bash -n team/verify.sh && echo syntax-ok`.

- [ ] **Step 5: Commit**

```bash
git add team/verify.sh tests/shell/variant-template-test.sh
git commit -m "feat(team): verify.sh checks a variant's names, hint and routing"
```

---

### Task 5: `.env.example` and the `levantar-micro` skill

**Files:**
- Modify: `team/.env.example`
- Modify: `skills/levantar-micro/SKILL.md`

- [ ] **Step 1: Add to `team/.env.example`** (append at the end)

```
# Variant of an already onboarded micro (docs/variants.md). Empty = the stable micro.
# 1 to 5 hints, comma separated, lower case. The hint must be on the gateway allowlist (ask Identity).
APP_VARIANT=
# Only when APP_VARIANT has several hints: the single one that names the containers and the Kafka group.
APP_VARIANT_GROUP=
```

- [ ] **Step 2: Add to `skills/levantar-micro/SKILL.md`**: a bullet in Step 2 and a new section before `## Rules`

Under Step 2 ("Fill `.tpi/platform/.env`"), after the last paragraph, add:

```markdown
Optional: `APP_VARIANT` (and `APP_VARIANT_GROUP` when it lists several hints) to run a **variant**: your own version
of an already onboarded micro next to the stable one, selected by the caller. Leave it empty for the normal micro.
```
Before `## Rules` add:

```markdown
## Variant (optional)

A variant needs no onboarding: the micro is already in the registry. Set `APP_VARIANT=<hint>` in `.env`, then
`up.sh mesh` and `verify.sh mesh` as usual. The template gives the variant its own project, containers, volumes,
database and tailnet name, registers it with `metadata.hint`, and exports `APP_VARIANT_GROUP_SUFFIX` (for example
`.ramiro`) for your Kafka group.

- Ask Identity to add your hint to `GATEWAY_VARIANTS_HINTS`; until then the gateway ignores it.
- Kafka: make your group id end with the suffix, for example
  `spring.kafka.consumer.group-id: course-service${APP_VARIANT_GROUP_SUFFIX:}`, or the variant steals the stable
  instance's messages. Use `auto.offset.reset=latest`. Point any side effect (mail, shared writes) at a sandbox or switch it off.
- The variant is reached only by requests that carry your hint (`X-Tpi-Variant`, or the cookie set with
  `POST /api/__variant/<hint>`). Details and tear-down: `tpi-system-compose/docs/variants.md`.
- Use your own hint; two people with the same hint overwrite each other's registration.
- The guard class only sees `spring.kafka.consumer.group-id`: a group set in `@KafkaListener(groupId = ...)` is not checked, so
  put the suffix there too.
```
Add to `## Rules`: `- A variant must not reuse another person's hint, and must never join the stable Kafka group.`

- [ ] **Step 3: Check and commit**

Run: `grep -c "APP_VARIANT" team/.env.example skills/levantar-micro/SKILL.md` → both nonzero.
```bash
git add team/.env.example skills/levantar-micro/SKILL.md
git commit -m "docs(skills): document APP_VARIANT in the template env and in levantar-micro"
```

---

### Task 6: `integrate-micro-gateway` forwards the header and guards the Kafka group

**Files:**
- Modify: `skills/integrate-micro-gateway/references/HttpClientConfig.java`
- Create: `skills/integrate-micro-gateway/references/VariantGroupGuard.java`
- Modify: `skills/integrate-micro-gateway/references/header-contract.md`
- Modify: `skills/integrate-micro-gateway/SKILL.md`
- Create: `tests/test_variant_templates.py`

**Interfaces:**
- Produces: the micro template copies `X-Tpi-Variant` from the inbound request to outbound gateway calls (so a chain keeps its variant across hops), and a bean that fails startup when a variant would join a Kafka group without the variant suffix.

- [ ] **Step 1: Write the failing test**

```python
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REFS = ROOT / "skills" / "integrate-micro-gateway" / "references"


class VariantTemplatesTest(unittest.TestCase):
    def test_http_client_forwards_the_variant_header(self):
        text = (REFS / "HttpClientConfig.java").read_text()
        self.assertIn('copy(incoming, request, "X-Tpi-Variant");', text)

    def test_the_group_guard_exists_and_names_the_suffix(self):
        text = (REFS / "VariantGroupGuard.java").read_text()
        self.assertIn("APP_VARIANT_GROUP_SUFFIX", text)
        self.assertIn("spring.kafka.consumer.group-id", text)
        self.assertIn("IllegalStateException", text)

    def test_the_contract_mentions_the_header(self):
        self.assertIn("X-Tpi-Variant", (REFS / "header-contract.md").read_text())

    def test_the_skill_lists_the_guard(self):
        self.assertIn("VariantGroupGuard", (ROOT / "skills" / "integrate-micro-gateway" / "SKILL.md").read_text())


if __name__ == "__main__":
    unittest.main()
```

- [ ] **Step 2: Run to see it fail**

Run: `python3 -m unittest tests.test_variant_templates -v` → the 4 tests are red (3 failures and 1 error: `VariantGroupGuard.java` does not exist yet).

- [ ] **Step 3: Implement**

In `HttpClientConfig.java`, inside the interceptor, add one line after `copy(incoming, request, IdentityHeaders.REQUEST_ID);`:

```java
                        copy(incoming, request, "X-Tpi-Variant");
```
and extend the class comment with one sentence: `It also forwards X-Tpi-Variant, so a request that selected a backend variant keeps it across micro-to-micro hops.`

Create `VariantGroupGuard.java`:

```java
package <BASE_PACKAGE>.config;

import org.springframework.core.env.Environment;
import org.springframework.stereotype.Component;

/**
 * Fails the startup of a backend variant that would join the stable Kafka consumer group: with the same
 * group id, a variant steals messages from the stable instance. {@code up.sh} exports
 * {@code APP_VARIANT_GROUP_SUFFIX} (for example {@code .ramiro}) only for a variant; the consumer group
 * id must end with it.
 */
@Component
class VariantGroupGuard {

    VariantGroupGuard(Environment environment) {
        String suffix = environment.getProperty("APP_VARIANT_GROUP_SUFFIX", "");
        String group = environment.getProperty("spring.kafka.consumer.group-id");
        if (!suffix.isBlank() && group != null && !group.endsWith(suffix)) {
            throw new IllegalStateException("This is a variant (APP_VARIANT_GROUP_SUFFIX=" + suffix
                    + ") but spring.kafka.consumer.group-id='" + group + "' does not end with it: "
                    + "the variant would join the stable consumer group");
        }
    }
}
```

In `header-contract.md` add a short section:

```markdown
## `X-Tpi-Variant` (variant routing)

Not an identity header and not stripped by the gateway. A request that selected a backend variant carries it; the
micro forwards it unchanged on its outbound gateway calls (`HttpClientConfig`) so the next hop keeps the variant.
A micro that does not forward it only breaks the variant chain at that hop: the rest runs against stable.
```

In `SKILL.md` Step 3 ("Generate") add `VariantGroupGuard` to the list of files copied from `references/` with the note `(only needed when the micro consumes Kafka)`.

- [ ] **Step 4: Compile the guard once** (the reference has a placeholder package, so compile a scratch copy)

```bash
REPO_ROOT="$(git rev-parse --show-toplevel)"
mkdir -p /tmp/guard/src/main/java/demo && cd /tmp/guard
sed 's/<BASE_PACKAGE>/demo/' "$REPO_ROOT/skills/integrate-micro-gateway/references/VariantGroupGuard.java" > src/main/java/demo/VariantGroupGuard.java
cat > pom.xml <<'EOF'
<project xmlns="http://maven.apache.org/POM/4.0.0"><modelVersion>4.0.0</modelVersion>
  <parent><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-parent</artifactId><version>4.1.1</version></parent>
  <groupId>demo</groupId><artifactId>guard</artifactId><version>0</version><properties><java.version>21</java.version></properties>
  <dependencies><dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter</artifactId></dependency></dependencies>
</project>
EOF
docker run --rm -v "$PWD":/work -v tpivariant-m2:/root/.m2 -w /work maven:3.9-eclipse-temurin-21 mvn -B -q compile 2>&1 | tail -5
cd "$REPO_ROOT"
```
Expected: no output (compiles).

- [ ] **Step 5: Run to see the tests pass, then commit**

Run: `python3 -m unittest tests.test_variant_templates -v` → 4 tests OK; `python3 -m unittest discover -s tests` all green.
```bash
git add skills tests/test_variant_templates.py
git commit -m "feat(skills): forward X-Tpi-Variant and guard the Kafka group in the micro templates"
```

---

### Task 7: Gateway defaults, runbook and docs

**Files:**
- Modify: `config/api-gateway.env`
- Create: `docs/variants.md`
- Modify: `docs/mesh.md`, `docs/vault-teams.md`, `docs/onboarding.md`

- [ ] **Step 1: Gateway defaults** (append to `config/api-gateway.env`)

```
# Variant routing (docs/variants.md). Off by default; HINTS is the allowlist of hints (CSV).
GATEWAY_VARIANTS_ENABLED=false
GATEWAY_VARIANTS_HINTS=
```
Run `./scripts/ci-verify.sh` → all `OK`.

- [ ] **Step 2: Create `docs/variants.md`**

```markdown
# Variants: running your own version of a micro

A variant is your own version of an already onboarded micro, running next to the stable one. Only requests that
select it reach it; everyone else keeps hitting the stable instance. No onboarding, no registry entry.
Design: `docs/superpowers/specs/2026-10-04-variant-routing-design.md`.

## Start one

1. Ask Identity to add your hint to `GATEWAY_VARIANTS_HINTS` (see "For Identity"). Use your own hint: one or more
   lower-case words (`ramiro`), comma separated, up to 5.
2. In `.tpi/platform/.env` set `APP_VARIANT=<hint>` (and `APP_VARIANT_GROUP=<one of the hints>` if you list several).
3. `.tpi/platform/up.sh mesh` then `.tpi/platform/verify.sh mesh`. It checks the Eureka hint and that the gateway
   routes your hint to your instance.
4. Kafka: your group id must end with `${APP_VARIANT_GROUP_SUFFIX:}`; use `auto.offset.reset=latest`; send side
   effects (mail, shared writes) to a sandbox or switch them off. A variant that publishes feeds every consumer.

## Select it

- Dev server: add `"headers": {"X-Tpi-Variant": "<hint>"}` to the proxy rule (front repo `PROXY.md`).
- Browser behind the platform edge: from a page of the same origin, in the console,
  `fetch('/api/__variant/<hint>', {method: 'POST', headers: {'X-Tpi-Variant-Set': '1'}})` (a cookie for one hour);
  `fetch('/api/__variant/status')` shows it and `fetch('/api/__variant/clear', {headers: {'X-Tpi-Variant-Set': '1'}})`
  removes it. The custom header is the protection: a link, a form or another site cannot add it.
- Any client: the header `X-Tpi-Variant: <hint>[,<hint>...]`. The answer carries `X-Tpi-Served-By: <instance-id>`.

A chain keeps the hint across micros only if each micro forwards the header (the `integrate-micro-gateway` template does).
If no instance matches a hint at some hop, that hop is served by the stable instance.

## Tear down

Stop the variant with `.tpi/platform/up.sh <mode> [--vault] --down` (add `--volumes` to drop its database and its tailnet
state; use the same mode and `--vault` flag you started it with), then delete its Kafka group once the consumer is stopped: `kafka-consumer-groups.sh --delete --group <base>.<group>`. An abandoned group keeps
accumulating lag.

## Limits

- All the variants of one service share one variant-lane circuit breaker: a broken or paused variant can open the lane for
  another developer's variant of the same service. It never affects the stable traffic.
- A new variant becomes visible after the Eureka fetch and the gateway cache expire (30 to 60 s), and a killed variant that did
  not deregister keeps being selected until Eureka evicts it. Meanwhile a hinted request gets 503 or a connection error; it does
  **not** fall back to the stable instance.
- A variant that publishes to a shared Kafka topic feeds every consumer, and one that consumes sends the same mails and writes
  the same rows: use sandboxed resources or switch those effects off. A restarted variant resumes from its old offsets.

## For Identity: rollout (each step reversible)

0. Pre-flight, right before step 3: `python3 scripts/variants_preflight.py --eureka http://tpi-plataforma.tail767776.ts.net:8761/eureka`
   must print `OK`. With the flag on, an instance that already carries a hint stops being stable.
1. Release the gateway image with the flag off (`GATEWAY_VARIANTS_ENABLED=false`); check nothing changed.
2. Release the platform edge (header validation, cookie, `/api/__variant/`); with no header it is a no-op.
3. Capture a canary before: `for u in /api/users/public/ping /.well-known/jwks.json; do curl -s -o /dev/null -D - http://tpi-plataforma.tail767776.ts.net$u | grep -v -i -E '^(date|x-request-id):' ; done > before.txt`.
   Set `GATEWAY_VARIANTS_ENABLED=true` and `GATEWAY_VARIANTS_HINTS=` (empty) in `config/api-gateway.env`, release, run the
   same loop into `after.txt`, and `diff before.txt after.txt`: it must be empty. Metric names must not change, plus the new `.variant` ones.
4. Add a developer's hint to `GATEWAY_VARIANTS_HINTS`, release, and let that person start a variant (pilot with one micro that is not `users-service`).
5. Confirm in a real browser that `POST /api/__variant/<hint>` stores the cookie and the next `/api/` call is routed.
6. Prometheus relabel: `monitoring/prometheus.yml`; check `promtool check config` and the three labels with `monitoring/test/relabel-variant.sh`.

Rollback: set `GATEWAY_VARIANTS_ENABLED=false` and recreate the gateway; revert the nginx files; stop the variants.
`users-service` has no variant lane in v1.
```

- [ ] **Step 3: `docs/mesh.md`**: in rule 11 append one sentence; add a short section after "Anti-patterns"

Append to rule 11: ` A variant (docs/variants.md) sets \`APP_VARIANT\`: the template derives a unique \`INSTANCE\` and \`instance-id\` from it.`

Add before `## Symptom → cause`:

```markdown
## Variants

Two variants of one micro on one host need different Compose projects, containers, volumes and tailnet hostnames,
or the second `up` silently **replaces** the first (same project name) and the tailnet appends a numeric suffix to a
repeated hostname. The template derives all of them from `APP_VARIANT` (`docs/variants.md`).
```

- [ ] **Step 4: `docs/vault-teams.md`**: add a section before `## Gotchas`

```markdown
## Variants and credentials

A variant of your micro reuses the team's AppRole and `secret/tpi/<team>/env`: it needs no new onboarding. The
`secret_id` has no TTL and no use limit, so one copy works on every machine. **Re-running `vault-onboard-team.sh` does
not revoke the copies already handed out**: it creates a new `secret_id` and leaves the old ones valid until the role is
deleted. Ask Identity for a separate handover per machine so a lost copy can be traced, and treat `.vault/` on a
laptop that runs work-in-progress code as exposed. `DB_PASSWORD` must be in Vault and in `.env` with the same value.
```

- [ ] **Step 5: `docs/onboarding.md`**: add one paragraph after "What the team does"

```markdown
A **variant** of a micro that is already in the registry does not go through onboarding: see `docs/variants.md`.
```

- [ ] **Step 6: Check and commit**

Run: `./scripts/ci-verify.sh; echo "exit=$?"` → `exit=0`.
```bash
git add config/api-gateway.env docs
git commit -m "docs(variants): add the runbook, the gateway defaults and the mesh and vault notes"
```

---

### Task 8: Final verification and pull request

- [ ] **Step 1: Baseline parity** (the no-variant render must equal the one captured in Task 0)

```bash
cd team
( export COMPOSE_PATH_SEPARATOR=: SERVICE_ID=course-service SEGMENT=course PORT=8090 MGMT_PORT=8091 TS_AUTHKEY=x DB_PASSWORD=x VAULT_ADDR=https://tpi-vault:8200
  sed -e "s/__SEGMENT__/course/g" -e "s/__DB_NETWORK__/internal/g" -e "s/__PASSWORD_VAR__/DB_PASSWORD/g" db/postgres.yml > .after-db.yml
  COMPOSE_FILE="docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:.after-db.yml" docker compose config > /tmp/team-after.yml )
rm -f .after-db.yml; cd ..
diff /tmp/team-baseline.yml /tmp/team-after.yml && echo "IDENTICAL"
```
Expected: `IDENTICAL` (the `name:` line and every name equal today's, since `INSTANCE` is unset).

- [ ] **Step 2: Whole CI script and unit tests**

Run: `./scripts/ci-verify.sh; echo "exit=$?"` and `python3 -m unittest discover -s tests -v`
Expected: every line `OK`, `exit=0`, all tests green.

- [ ] **Step 3: Message hygiene**

Run: `git log --format='%B' develop..HEAD | grep -i -E 'claude|co-authored|generated|session|anthropic|https?://'` → no output.

- [ ] **Step 4: Open the PR only when the owner confirms**

```bash
git push -u origin feature/variant-template
gh pr create --base develop --title "feat: run a variant of a micro with APP_VARIANT" --body-file /tmp/template-pr-body.md
```
The body (English, no tool attribution) lists the baseline parity result, the binding proof of Task 0, the review findings addressed, and states that nothing here changes a micro that sets no `APP_VARIANT`.

---

## Self-review (completed by the author of this plan)

- **Spec coverage:** unique names and the project-name replacement (Tasks 1 and 2), Eureka hint and group suffix (Task 2), database isolation (Task 3), `verify.sh` (Task 4), skills and the Kafka guard (Tasks 5 and 6), gateway defaults, runbook, Vault rotation facts and the Retry-independent docs (Task 7), D3 explicit group (Task 1), pre-flight and canary (Task 7).
- **Not covered here, on purpose:** the template cannot force a micro's `spring.kafka.consumer.group-id`; the guard (Task 6) and the skill text are the only enforcement, and only for micros that adopt them. Per-person Vault handover and revocation by accessor are documented, not scripted.
- **Names:** `INSTANCE`, `APP_VARIANT_HINTS`, `APP_VARIANT_GROUP_SUFFIX`, `APP_INSTANCE_ID` and the five library functions are used with the same spelling in the library, the compose files, `up.sh`, `verify.sh`, the tests and the docs.
- **Placeholders:** none.
