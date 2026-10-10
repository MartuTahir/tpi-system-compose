#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/va3-stage2-shell.XXXXXX")
trap 'rm -rf "$work"' EXIT HUP INT TERM
mkdir -p "$work/bin" "$work/state"
cat > "$work/bin/docker" <<'DOCKER'
#!/bin/sh
printf '%s\n' "$*" >> "$VA3_DOCKER_LOG"
case "$1" in
  compose)
    case " $* " in
      *" ps -q "*) printf 'toy-container\n' ;;
      *" ps --format "*) printf 'healthy\n' ;;
      *" up "*)
        [ "${VA3_RECREATE_VOLUME:-0}" = 1 ] && : > "$VA3_VOLUME_MARK"
        [ "${VA3_SECRETS_WARNING:-0}" = 1 ] && printf 'Volume "tpi-plataforma_users-secrets" exists but doesn'"'"'t match configuration in compose file. Recreate (data will be lost)?\n'
        case " $* " in
          *docker-compose.agent.yml*)
            if [ "${VA3_PROMPT_SECRETS:-0}" = 1 ]; then printf 'Confirm volume jwt-secrets? [y/N]\n'; exit 1; fi
            ;;
        esac
        ;;
    esac
    ;;
  volume)
    case "$1 $2" in
      "volume ls") printf 'tpi-plataforma_users-secrets\n' ;;
      "volume inspect") if [ -e "$VA3_VOLUME_MARK" ]; then printf '2026-10-10T07:00:00Z\n'; else printf '2026-09-22T07:04:45Z\n'; fi ;;
    esac ;;
  stats) printf '%s.00%%\n' "${VA3_MEM_PERCENT:-70}" ;;
  inspect)
    case "$*" in
      *config_files*) [ "${VA3_NO_LABELS:-0}" = 1 ] || printf '%s,%s\n' "$VA3_ROOT/docker-compose.yml" "$VA3_ROOT/docker-compose.storage.yml" ;;
      *project.working_dir*) [ "${VA3_NO_LABELS:-0}" = 1 ] || printf '%s\n' "${VA3_WORKDIR:-$VA3_ROOT}" ;;
      *compose.project*) [ "${VA3_NO_LABELS:-0}" = 1 ] || printf 'tpi-plataforma\n' ;;
      *IPAddress*) printf '172.29.0.2 \n' ;;
      *) printf 'healthy\n' ;;
    esac ;;
  *) exit 0 ;;
esac
DOCKER
cat > "$work/bin/curl" <<'CURL'
#!/bin/sh
printf '%s\n' "$*" >> "$VA3_CURL_LOG"
if [ "${VA3_EUREKA_XML:-0}" = 1 ]; then printf '<application><instance><status>UP</status></instance></application>\n'; else printf '{"status":"UP"}\n'; fi
CURL
chmod +x "$work/bin/docker" "$work/bin/curl"
export VA3_DOCKER_LOG="$work/docker.log"
export VA3_ROOT="$ROOT"
export VA3_CURL_LOG="$work/curl.log"
export VA3_VOLUME_MARK="$work/volume-recreated"
export AGENT_STAGE2_STATE_DIR="$work/state"
export PATH="$work/bin:$PATH"

"$ROOT/scripts/agent-stage2.sh" > "$work/plan.out"
grep -q 'Plan only' "$work/plan.out"
if "$ROOT/scripts/agent-stage2.sh" apply users-service > /dev/null 2>&1; then
  echo 'FAIL apply without --yes was accepted' >&2
  exit 1
fi
if VA3_MEM_PERCENT=90 "$ROOT/scripts/agent-stage2.sh" apply users-service --yes > /dev/null 2>&1; then
  echo 'FAIL apply accepted service memory over 85%' >&2
  exit 1
fi
if grep -q ' up -d --no-deps users-service' "$VA3_DOCKER_LOG"; then
  echo 'FAIL memory preflight reached Compose' >&2
  exit 1
fi
"$ROOT/scripts/agent-stage2.sh" apply users-service --yes > "$work/apply.out"
grep -q 'Passive agent is active' "$work/apply.out"
grep -q ' up -d --no-deps users-service' "$VA3_DOCKER_LOG"
backup=$(cat "$work/state/users-service.latest")
[ -f "$backup/docker-compose.yml" ]
[ -f "$backup/variant-agent.jar" ]
[ ! -e "$backup/.env" ]
"$ROOT/scripts/agent-stage2.sh" rollback users-service --yes > "$work/rollback.out"
grep -q 'Rolled back users-service' "$work/rollback.out"
last_call=$(tail -1 "$VA3_DOCKER_LOG")
case "$last_call" in *docker-compose.agent.yml*) echo 'FAIL rollback kept the agent overlay' >&2; exit 1 ;; esac

: > "$VA3_DOCKER_LOG"
if VA3_PROMPT_SECRETS=1 "$ROOT/scripts/agent-stage2.sh" apply users-service --yes > "$work/prompt.out" 2>&1; then
  echo 'FAIL secrets volume prompt did not abort apply' >&2
  exit 1
fi
grep -q 'jwt-secrets' "$work/state/users-service-compose-output.tmp"
[ "$(grep -c ' up -d --no-deps users-service' "$VA3_DOCKER_LOG")" -eq 2 ]
# The recreate must use the files and project of the running container (storage overlay included).
: > "$VA3_DOCKER_LOG"
"$ROOT/scripts/agent-stage2.sh" apply users-service --yes > /dev/null
grep -q -- "-p tpi-plataforma" "$VA3_DOCKER_LOG"
grep -q -- "-f $ROOT/docker-compose.storage.yml" "$VA3_DOCKER_LOG"
"$ROOT/scripts/agent-stage2.sh" rollback users-service --yes > /dev/null
rb=$(grep ' up -d --no-deps users-service' "$VA3_DOCKER_LOG" | tail -1)
case "$rb" in *docker-compose.storage.yml*) ;; *) echo 'FAIL rollback lost the storage overlay' >&2; exit 1 ;; esac
case "$rb" in *docker-compose.agent.yml*) echo 'FAIL rollback kept the agent overlay' >&2; exit 1 ;; esac
# A checkout different from the one that created the container is refused before touching Compose.
: > "$VA3_DOCKER_LOG"
if VA3_WORKDIR=/somewhere/else "$ROOT/scripts/agent-stage2.sh" apply users-service --yes > /dev/null 2>&1; then
  echo 'FAIL apply accepted a different working directory' >&2
  exit 1
fi
if grep -q ' up ' "$VA3_DOCKER_LOG"; then echo 'FAIL different checkout reached Compose' >&2; exit 1; fi
# Without labels the default five files (storage included) are used.
: > "$VA3_DOCKER_LOG"
VA3_NO_LABELS=1 "$ROOT/scripts/agent-stage2.sh" apply users-service --yes > /dev/null 2>&1
grep -q -- "-f $ROOT/docker-compose.storage.yml" "$VA3_DOCKER_LOG"
# Eureka is queried through the container address with a JSON Accept header, and an XML answer is accepted too.
grep -q -- "http://172.29.0.2:8761/eureka/apps/" "$VA3_CURL_LOG"
grep -q -- "Accept: application/json" "$VA3_CURL_LOG"
: > "$VA3_DOCKER_LOG"
VA3_EUREKA_XML=1 "$ROOT/scripts/agent-stage2.sh" apply users-service --yes > /dev/null 2>&1
grep -q ' up -d --no-deps users-service' "$VA3_DOCKER_LOG"
# The usual *-secrets warning is not an error when the volumes are untouched: one recreate, no rollback.
: > "$VA3_DOCKER_LOG"
VA3_SECRETS_WARNING=1 "$ROOT/scripts/agent-stage2.sh" apply users-service --yes > "$work/warn.out" 2>&1
grep -q 'Passive agent is active' "$work/warn.out"
[ "$(grep -c ' up -d --no-deps users-service' "$VA3_DOCKER_LOG")" -eq 1 ]
# A *-secrets volume that really changed stops the script without a second recreate.
: > "$VA3_DOCKER_LOG"; rm -f "$VA3_VOLUME_MARK"
if VA3_RECREATE_VOLUME=1 "$ROOT/scripts/agent-stage2.sh" apply users-service --yes > "$work/vol.out" 2>&1; then
  echo 'FAIL a recreated secrets volume was accepted' >&2
  exit 1
fi
grep -q 'ALERT' "$work/vol.out"
[ "$(grep -c ' up -d --no-deps users-service' "$VA3_DOCKER_LOG")" -eq 1 ]
rm -f "$VA3_VOLUME_MARK"
# users-service and notifications-service get memory headroom in the overlay; the gateway keeps its limit.
for svc in users-service notifications-service; do
  sed -n "/^  $svc:/,/^  [a-z-]*:/p" "$ROOT/docker-compose.agent.yml" | grep -q 'memory: 896M'
done
if sed -n '/^  api-gateway:/,/^  [a-z-]*:/p' "$ROOT/docker-compose.agent.yml" | grep -q 'memory:'; then
  echo 'FAIL the gateway limit must not change' >&2
  exit 1
fi
printf 'PASS agent-stage2 plan is read-only and apply validates artifact before Compose\n'
