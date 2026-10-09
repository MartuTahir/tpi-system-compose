#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
AGENT_DIR="$(cd "$(dirname "$0")" && pwd)"
GUARD="${TPI_MEM_GUARD:-/home/ramiro/orca/workspaces/tpi-system-compose/jaeger/.spike/impl/multi-variant/guard.sh}"
MAVEN_CMD="${MAVEN_CMD:-mvn}"
if [ -x "$GUARD" ]; then MIN_MEM_MB=1500 "$GUARD" --adding 1; fi
mkdir -p "$ROOT/team/agent"
flock /tmp/tpi-exp-build.lock bash -c 'cd "$1" && MAVEN_OPTS=-Xmx512m "$2" -B clean verify' _ "$AGENT_DIR" "$MAVEN_CMD"
install -m 0644 "$AGENT_DIR/target/variant-agent.jar" "$ROOT/team/agent/variant-agent.jar"
(cd "$ROOT/team/agent" && sha256sum variant-agent.jar > variant-agent.jar.sha256)
echo "Built team/agent/variant-agent.jar and refreshed its SHA-256."
