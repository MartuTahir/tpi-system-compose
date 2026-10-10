#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
SKILL="$ROOT/skills/levantar-segunda-instancia/SKILL.md"
if grep -wi 'identity' "$SKILL" >/dev/null; then
  echo 'FAIL skill contains a prohibited term' >&2
  exit 1
fi
grep -q "grep -r 'APP_VARIANT_GROUP_SUFFIX' src/" "$SKILL"
grep -q 'Offer `shared` only when that suffix appears' "$SKILL"
grep -q 'otherwise offer only isolated or routed' "$SKILL"
printf 'PASS variant skill gates shared mode on a source search\n'
