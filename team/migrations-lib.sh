#!/usr/bin/env bash
# Sourced by up.sh and verify.sh: decides whether the team template applies the micro's Flyway
# migrations before the app starts. The rule and the switches are in docs/databases.md.

# migrations_dir: prints the folder to look at: MIGRATIONS_DIR when set (absolute, or relative to
# the micro's build context), else <build context>/src/main/resources/db/migration.
migrations_dir() {
  local override="${MIGRATIONS_DIR:-}" context="${BUILD_CONTEXT:-../..}"
  if [ -z "$override" ]; then
    printf '%s\n' "$context/src/main/resources/db/migration"
  else
    case "$override" in
      /*|[A-Za-z]:[\\/]*) printf '%s\n' "$override" ;;
      *) printf '%s\n' "$context/$override" ;;
    esac
  fi
}

# migrations_has_files <dir>: succeeds when Flyway would find a versioned migration (V*__*.sql, any
# depth; repeatable R__*.sql alone do not create a schema history).
migrations_has_files() {
  [ -d "$1" ] && [ -n "$(find "$1" -type f -name 'V*__*.sql' 2>/dev/null | head -1)" ]
}

# migrations_count <dir>: the number of versioned migrations under the folder.
migrations_count() {
  find "$1" -type f -name 'V*__*.sql' 2>/dev/null | wc -l | tr -d ' '
}

# migrations_embedded <build_context>: succeeds when the micro brings Flyway in its build (its own
# Flyway migrates at startup, so the template stays out of the way).
migrations_embedded() {
  local f
  for f in "$1/pom.xml" "$1/build.gradle" "$1/build.gradle.kts"; do
    if [ -f "$f" ] && grep -qi flyway "$f"; then return 0; fi
  done
  return 1
}

# migrations_resolve: reads MIGRATIONS (on|off|auto, default auto), MIGRATIONS_DIR and BUILD_CONTEXT
# and exports MIGRATIONS_STATUS plus the line the caller prints (MIGRATIONS_MESSAGE):
#   apply     the template runs Flyway first: MIGRATIONS_PATH and MIGRATIONS_FILES are set
#   embedded  the micro applies its own migrations
#   none      no migrations to apply (no folder, or no database)
#   off       MIGRATIONS=off
# Returns 1, with the reason, when the selection cannot be honoured.
migrations_resolve() {
  local want="${MIGRATIONS:-auto}" dir count
  MIGRATIONS_MESSAGE=""; export MIGRATIONS_MESSAGE
  case "$want" in on|off|auto) ;; *)
    MIGRATIONS_MESSAGE="MIGRATIONS must be on, off or auto (got '$want')"; return 1 ;;
  esac
  MIGRATIONS_STATUS=""; export MIGRATIONS_STATUS
  unset MIGRATIONS_PATH MIGRATIONS_FILES
  if [ "$want" = off ]; then
    MIGRATIONS_STATUS=off; export MIGRATIONS_STATUS
    MIGRATIONS_MESSAGE="migrations: off (MIGRATIONS=off)"
    return 0
  fi
  if [ "${DATABASE:-none}" = none ]; then
    if [ "$want" = on ]; then
      MIGRATIONS_MESSAGE="MIGRATIONS=on needs DATABASE=postgres or mysql"; return 1
    fi
    MIGRATIONS_STATUS=none; export MIGRATIONS_STATUS
    MIGRATIONS_MESSAGE="migrations: no database, nothing to apply"
    return 0
  fi
  dir="$(migrations_dir)"
  if ! migrations_has_files "$dir"; then
    if [ "$want" = on ]; then
      MIGRATIONS_MESSAGE="MIGRATIONS=on but no V*__*.sql under $dir (MIGRATIONS_DIR points at the micro's folder)"
      return 1
    fi
    MIGRATIONS_STATUS=none; export MIGRATIONS_STATUS
    MIGRATIONS_MESSAGE="migrations: no migrations found under $dir"
    return 0
  fi
  if migrations_embedded "${BUILD_CONTEXT:-../..}"; then
    if [ "$want" = auto ]; then
      MIGRATIONS_STATUS=embedded; export MIGRATIONS_STATUS
      MIGRATIONS_MESSAGE="migrations: the micro applies its own (Flyway in its build)"
      return 0
    fi
    count="$(migrations_count "$dir")"
    MIGRATIONS_STATUS=apply; MIGRATIONS_PATH="$dir"; MIGRATIONS_FILES="$count"
    export MIGRATIONS_STATUS MIGRATIONS_PATH MIGRATIONS_FILES
    MIGRATIONS_MESSAGE="migrations: applying $count file(s) from $dir with Flyway (MIGRATIONS=on overrides the embedded Flyway)"
    return 0
  fi
  count="$(migrations_count "$dir")"
  MIGRATIONS_STATUS=apply; MIGRATIONS_PATH="$dir"; MIGRATIONS_FILES="$count"
  export MIGRATIONS_STATUS MIGRATIONS_PATH MIGRATIONS_FILES
  MIGRATIONS_MESSAGE="migrations: applying $count file(s) from $dir with Flyway"
  return 0
}
