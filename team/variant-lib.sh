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

# variant_db_host <segment>: the database host this instance must use.
variant_db_host() {
  if [ "${INSTANCE:-$SERVICE_ID}" = "$SERVICE_ID" ]; then echo "$1-db"; else echo "$INSTANCE-db"; fi
}

# variant_rename_db <file> <segment> <instance>: gives a generated database file its own service,
# container and volume names; the database and user names (the segment) stay.
variant_rename_db() {
  sed -e "s/$2-db/$3-db/g" "$1" > "$1.new" && mv "$1.new" "$1"
}

# variant_hint_registered <eureka_xml> <csv> [instance_id]: succeeds when an instance (the one with that instanceId,
# if given) shows exactly that hint metadata.
variant_hint_registered() {
  local block
  block="$(printf '%s' "$1" | tr -d '\n' | sed 's#</instance>#</instance>\n#g')"
  if [ -n "${3:-}" ]; then block="$(grep -F "<instanceId>$3</instanceId>" <<< "$block")"; fi
  grep -q -F "<hint>$2</hint>" <<< "$block"
}
