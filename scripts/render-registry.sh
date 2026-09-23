#!/usr/bin/env bash
# Runs scripts/render_registry.py with a local Python that has PyYAML, or in a container otherwise.
set -euo pipefail
cd "$(dirname "$0")/.."
if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
  exec python3 scripts/render_registry.py "$@"
fi
export MSYS_NO_PATHCONV=1
exec docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/work" -w /work python:3.12-slim \
  sh -c 'pip install -q --no-cache-dir --disable-pip-version-check --target /tmp/py pyyaml==6.0.2 \
         && PYTHONPATH=/tmp/py python scripts/render_registry.py "$@"' sh "$@"
