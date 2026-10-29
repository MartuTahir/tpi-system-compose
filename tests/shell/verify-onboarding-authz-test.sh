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
      if [ "$container" = users-service ]; then printf 'AUTHZ_MODE=%s\n' "$AUTHZ_USERS_MODE"; fi
      ;;
    course-service)
      [ "$AUTHZ_SERVICE_MODE" = __unset__ ] || printf 'AUTHZ_MODE=%s\n' "$AUTHZ_SERVICE_MODE"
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
  local name="$1" expected_status="$2" users_mode="$3" service_mode="$4" expected_line="$5"
  local output status
  output="$(PATH="$work/bin:$PATH" AUTHZ_TEST_ROOT="$REPO" AUTHZ_USERS_MODE="$users_mode" \
    AUTHZ_SERVICE_MODE="$service_mode" bash "$REPO/scripts/verify-onboarding.sh" course-service cursos 2>&1)"
  status=$?
  if [ "$status" = "$expected_status" ] && grep -Fq "$expected_line" <<< "$output"; then
    echo "ok   $name"
  else
    echo "FAIL $name: expected status $expected_status and [$expected_line], got status $status"
    printf '%s\n' "$output"
    fail=1
  fi
}

check_case "both services on" 0 on on "OK    course-service runs with AUTHZ_MODE=on"
check_case "Users off" 1 off on "FAIL  users-service runs AUTHZ_MODE=off"
check_case "consumer off" 1 on off "FAIL  course-service runs AUTHZ_MODE=off"
check_case "consumer unset" 1 on __unset__ "FAIL  course-service runs AUTHZ_MODE=unset"

exit "$fail"
