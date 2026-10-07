#!/usr/bin/env bash
# Sourced by up.sh and verify.sh: turns EXTRAS into the overlays a run loads and the containers it checks.
# Grammar: empty, or a comma-separated list of redis and mail (no spaces, no unknown values).

extras_die() { echo "EXTRAS: $*" >&2; return 1; }

# extras_resolve <extras_csv>: prints the normalized list (redis,mail) or nothing; fails on an unknown
# value. Each entry names its overlay: docker-compose.<entry>.yml.
extras_resolve() {
  local extras="${1:-}" item redis="" mail=""
  [ -n "$extras" ] || return 0
  local -a items
  IFS=, read -ra items <<< "$extras"
  for item in "${items[@]}"; do
    case "$item" in
      redis) redis=1 ;;
      mail)  mail=1 ;;
      *) extras_die "'$item' no es válido: usá redis, mail (o dejalo vacío)" || return 1 ;;
    esac
  done
  local out=""
  if [ -n "$redis" ]; then out="redis"; fi
  if [ -n "$mail" ]; then out="${out:+$out,}mail"; fi
  printf '%s\n' "$out"
}
