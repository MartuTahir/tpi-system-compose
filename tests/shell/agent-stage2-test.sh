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
        case " $* " in
          *docker-compose.agent.yml*)
            if [ "${VA3_PROMPT_SECRETS:-0}" = 1 ]; then printf 'Confirm volume jwt-secrets? [y/N]\n'; exit 1; fi
            ;;
        esac
        ;;
    esac
    ;;
  stats) printf '%s.00%%\n' "${VA3_MEM_PERCENT:-70}" ;;
  inspect) printf 'healthy\n' ;;
  *) exit 0 ;;
esac
DOCKER
cat > "$work/bin/curl" <<'CURL'
#!/bin/sh
printf '{"status":"UP"}\n'
CURL
chmod +x "$work/bin/docker" "$work/bin/curl"
export VA3_DOCKER_LOG="$work/docker.log"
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
printf 'PASS agent-stage2 plan is read-only and apply validates artifact before Compose\n'
