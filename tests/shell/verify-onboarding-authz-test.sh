#!/usr/bin/env bash
# Exercise the authz mode checks without connecting to Docker or a server.
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

cat > "$work/bin/docker" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = inspect ]; then
  container="${4:-}"
  case "$container" in
    api-gateway|users-service)
      cat "$AUTHZ_TEST_ROOT/registry/generated/platform.env"
      if [ "$container" = users-service ]; then
        [ "$AUTHZ_USERS_MODE" = __unset__ ] || printf 'AUTHZ_MODE=%s\n' "$AUTHZ_USERS_MODE"
        [ "$MULTI_ORG_USERS_MODE" = __unset__ ] || printf 'MULTI_ORG_MODE=%s\n' "$MULTI_ORG_USERS_MODE"
      fi
      ;;
    course-service)
      [ "$AUTHZ_SERVICE_MODE" = __unset__ ] || printf 'AUTHZ_MODE=%s\n' "$AUTHZ_SERVICE_MODE"
      [ "$MULTI_ORG_SERVICE_MODE" = __unset__ ] || printf 'MULTI_ORG_MODE=%s\n' "$MULTI_ORG_SERVICE_MODE"
      ;;
  esac
  exit 0
fi
if [ "${1:-}" = exec ]; then
  case "${2:-}" in
    users-service) cat "$AUTHZ_TEST_ROOT/registry/generated/permissions.json"; exit 0 ;;
    eureka) printf '<status>UP</status>\n'; exit 0 ;;
    nginx) printf 'HTTP/1.1 200 OK\n'; exit 0 ;;
  esac
fi
exit 0
STUB
chmod +x "$work/bin/docker"

fail=0
check_case() {
  local name="$1" expected_status="$2" users_authz="$3" service_authz="$4"
  local users_multi_org="$5" service_multi_org="$6" expected_line="$7"
  local output status
  output="$(PATH="$work/bin:$PATH" AUTHZ_TEST_ROOT="$REPO" AUTHZ_USERS_MODE="$users_authz" \
    AUTHZ_SERVICE_MODE="$service_authz" MULTI_ORG_USERS_MODE="$users_multi_org" \
    MULTI_ORG_SERVICE_MODE="$service_multi_org" \
    bash "$REPO/scripts/verify-onboarding.sh" course-service cursos 2>&1)"
  status=$?
  if [ "$status" = "$expected_status" ] && grep -Fq "$expected_line" <<< "$output"; then
    echo "ok   $name"
  else
    echo "FAIL $name: expected status $expected_status and [$expected_line], got status $status"
    printf '%s\n' "$output"
    fail=1
  fi
}

check_case "both services on" 0 on on on on "OK    course-service runs with MULTI_ORG_MODE=on"
check_case "Users authz off" 1 off on on on "FAIL  users-service runs AUTHZ_MODE=off"
check_case "consumer authz off" 1 on off on on "FAIL  course-service runs AUTHZ_MODE=off"
check_case "consumer authz unset" 1 on __unset__ on on "FAIL  course-service runs AUTHZ_MODE=unset"
check_case "Users multi-org off" 1 on on off on "FAIL  users-service runs MULTI_ORG_MODE=off"
check_case "consumer multi-org off" 1 on on on off "FAIL  course-service runs MULTI_ORG_MODE=off"
check_case "consumer multi-org unset" 1 on on on __unset__ "FAIL  course-service runs MULTI_ORG_MODE=unset"

exit "$fail"
