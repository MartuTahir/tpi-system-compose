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

# variant_slug <text>: a hint-shaped slug. ASCII lower case; accents are transliterated when iconv
# can, otherwise non-ASCII bytes are dropped; anything else becomes an inner dash, a leading legajo
# (^[0-9]+-) is dropped and the result is capped at 24 characters. Empty when nothing usable is left.
variant_slug() {
  local out
  if command -v iconv >/dev/null 2>&1; then
    out="$(printf '%s' "${1:-}" | iconv -f UTF-8 -t ASCII//TRANSLIT 2>/dev/null)" \
      || out="$(printf '%s' "${1:-}" | LC_ALL=C sed 's/[^ -~]//g')"
  else
    out="$(printf '%s' "${1:-}" | LC_ALL=C sed 's/[^ -~]//g')"
  fi
  out="$(printf '%s' "$out" | tr '[:upper:]' '[:lower:]')"
  out="$(printf '%s' "$out" | sed -e 's/[^a-z0-9]/-/g' -e 's/--*/-/g' -e 's/^-//' -e 's/-$//')"
  if [[ "$out" =~ ^[0-9]+-(.+)$ ]]; then out="${BASH_REMATCH[1]}"; fi
  out="$(printf '%s' "${out:0:24}" | sed -e 's/^-//' -e 's/-$//')"
  printf '%s\n' "$out"
}

# variant_offer <candidate>: prints its slug when that is a usable hint; fails otherwise.
variant_offer() {
  local candidate
  candidate="$(variant_slug "${1:-}")"
  [ -n "$candidate" ] || return 1
  variant_valid_hint "$candidate" || return 1
  printf '%s\n' "$candidate"
}

# variant_suggest_name: the hint this developer should use, from the first usable candidate, in
# order: APP_VARIANT (its first hint when it lists several), the surname in TS_HOSTNAME
# (group-<NN>-frontend-<surname>), the last word of git user.name, and $USER. Prints nothing and
# fails when none of them is usable; never returns 'clear' or 'status' (variant_valid_hint).
variant_suggest_name() {
  local value got gitname
  value="${APP_VARIANT:-}"; value="${value%%,*}"
  if got="$(variant_offer "$value")"; then printf '%s\n' "$got"; return 0; fi
  value="${TS_HOSTNAME:-}"
  case "$value" in
    group-[0-9]*-frontend-*) value="${value#group-*-frontend-}" ;;
    *) value="" ;;
  esac
  if got="$(variant_offer "$value")"; then printf '%s\n' "$got"; return 0; fi
  gitname="$(git config user.name 2>/dev/null || true)"
  for value in "$gitname" "${USER:-}"; do
    value="${value##* }"
    if got="$(variant_offer "$value")"; then printf '%s\n' "$got"; return 0; fi
  done
  return 1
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

# variant_kafka_mode <mode> <variant_csv> <kafka_mode>: prints the Kafka a run uses. "none" without a
# variant or outside mesh; "isolated" for the variant's own broker (the default), "shared" for the
# platform's broker without instrumentation, and "routed" for shared Kafka plus the variant agent.
variant_kafka_mode() {
  local mode="${1:-}" variant="${2:-}" kafka="${3:-}"
  if [ -z "$variant" ] || [ "$mode" != mesh ]; then printf 'none\n'; return 0; fi
  case "$kafka" in
    ''|isolated) printf 'isolated\n' ;;
    shared)      printf 'shared\n' ;;
    routed)      printf 'routed\n' ;;
    *) echo "KAFKA_MODE '$kafka' no es válido: usá 'isolated', 'shared' o 'routed'" >&2; return 1 ;;
  esac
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

# variant_instance_blocks <eureka_xml>: prints one <instance> element per line.
variant_instance_blocks() {
  printf '%s' "${1:-}" | tr -d '\n' | sed 's#</instance>#</instance>\n#g'
}

# variant_instance_id_for_ip <eureka_xml> <ip>: prints the instanceId of the first instance whose ipAddr is
# that IP; fails when no instance carries that IP or the one that does has no instanceId.
variant_instance_id_for_ip() {
  local block id
  block="$(variant_instance_blocks "${1:-}" | grep -F "<ipAddr>$2</ipAddr>" | head -1)"
  [ -n "$block" ] || return 1
  id="$(sed -n 's#.*<instanceId>\([^<]*\)</instanceId>.*#\1#p' <<< "$block" | head -1)"
  [ -n "$id" ] || return 1
  printf '%s\n' "$id"
}

# variant_hint_on_ip <eureka_xml> <csv> <ip>: succeeds when an instance registered with that ipAddr shows
# exactly that hint metadata. The instanceId it chose is not part of the identity: a micro that does not
# bind eureka.instance.instance-id to APP_INSTANCE_ID registers a hostname-derived id and still routes by hint.
variant_hint_on_ip() {
  local block
  block="$(variant_instance_blocks "${1:-}" | grep -F "<ipAddr>$3</ipAddr>")"
  grep -q -F "<hint>$2</hint>" <<< "$block"
}

# variant_hint_registered <eureka_xml> <csv> [instance_id]: succeeds when an instance (the one with that instanceId,
# if given) shows exactly that hint metadata.
variant_hint_registered() {
  local block
  block="$(variant_instance_blocks "${1:-}")"
  if [ -n "${3:-}" ]; then block="$(grep -F "<instanceId>$3</instanceId>" <<< "$block")"; fi
  grep -q -F "<hint>$2</hint>" <<< "$block"
}

# variant_unhinted_other_ips <eureka_xml> <ip>: prints the ipAddr of every registered instance that declares
# no hint and is not on that IP. The gateway treats those as stable replicas of the service and sends them
# everybody's traffic, so a second one that is not meant to be there breaks the stable for the whole platform.
variant_unhinted_other_ips() {
  local block ip
  while IFS= read -r block; do
    [ -n "$block" ] || continue
    grep -q -F '<hint>' <<< "$block" && continue
    ip="$(sed -n 's#.*<ipAddr>\([^<]*\)</ipAddr>.*#\1#p' <<< "$block" | head -1)"
    if [ -n "$ip" ] && [ "$ip" != "$2" ]; then printf '%s\n' "$ip"; fi
  done < <(variant_instance_blocks "${1:-}")
}

# variant_tailnet_label <sidecar>: prints the first DNS label Tailscale gave the node (empty when unknown).
# It differs from the requested hostname (INSTANCE) with a "-1" style suffix when another node already
# has that name: a stale node, or a second instance of the same service.
variant_tailnet_label() {
  docker exec "$1" tailscale status --self=true --peers=false --json 2>/dev/null \
    | sed -n 's/.*"DNSName": *"\([^."]*\)[^"]*".*/\1/p' | head -1
}
