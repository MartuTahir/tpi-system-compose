#!/usr/bin/env bash
# Gives a service of the LOCAL stack its Vault identity and its Agent config
# (docs/local-vault-garage.md). Same shape as a team on the server (scripts/vault-onboard-team.sh),
# with the service id as the team name and no hand-over: everything stays in $STACK_DIR/secrets.
#
#   scripts/vault-local-onboard.sh <service> [--file <key>]... [--rotate]
#   scripts/vault-local-onboard.sh users-service
#   scripts/vault-local-onboard.sh practical-challenge-service --file github-app.pem
#
#   policy  team-<service>  (vault/policies/team.hcl.tpl: its own secret/tpi/<service>/*)
#   AppRole <service>, token_ttl 1h, secret_id without expiry (re-run with --rotate for a new one)
#   $STACK_DIR/secrets/vault/agents/<service>/{role_id,secret_id,agent.hcl}, 0640 for gid 1000 (the
#   Agent's group inside its container; the host user keeps ownership)
#   agent.hcl renders secret/tpi/<service>/env to /run/secrets/app.env and, per --file, the key of
#   secret/tpi/<service>/files to /run/secrets/<key>
#
# Creates secret/tpi/<service>/env empty when it does not exist (the Agent errors on a missing secret).
# Never prints a role_id or secret_id.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../local/vault-garage/lib.sh
. "$REPO/local/vault-garage/lib.sh"

SERVICE="${1:-}"; [ -n "$SERVICE" ] && shift || { sed -n '2,20p' "$0" >&2; exit 2; }
valid_service "$SERVICE"
FILES=() ROTATE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --file) [[ "${2:-}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "invalid --file key" >&2; exit 2; }
            FILES+=("$2"); shift 2 ;;
    --rotate) ROTATE=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

local_vault_token
sed "s/__TEAM__/$SERVICE/g" "$REPO/vault/policies/team.hcl.tpl" | vault_cli policy write "team-$SERVICE" - >/dev/null
vault_cli write "auth/approle/role/$SERVICE" token_policies="team-$SERVICE" \
  token_ttl=1h token_max_ttl=4h secret_id_ttl=0 >/dev/null </dev/null
echo "policy team-$SERVICE, approle $SERVICE"

vault_cli kv get -mount=secret "tpi/$SERVICE/env" >/dev/null 2>&1 </dev/null \
  || { echo '{}' | vault_cli kv put -mount=secret "tpi/$SERVICE/env" - >/dev/null; echo "created: secret/tpi/$SERVICE/env (empty)"; }

dir="$SECRETS_DIR/vault/agents/$SERVICE"
mkdir -p "$dir"
chmod 0750 "$SECRETS_DIR/vault/agents" "$dir"
( umask 027
  vault_cli read -field=role_id "auth/approle/role/$SERVICE/role-id" </dev/null > "$dir/role_id"
  if [ "$ROTATE" = 1 ] || [ ! -s "$dir/secret_id" ]; then
    vault_cli write -f -field=secret_id "auth/approle/role/$SERVICE/secret-id" </dev/null > "$dir/secret_id.new"
    mv "$dir/secret_id.new" "$dir/secret_id"
    echo "issued: secret_id for $SERVICE"
  fi
  {
    sed "s/__TEAM__/$SERVICE/g" "$REPO/vault/agent/team-agent.hcl.tpl"
    for f in "${FILES[@]:-}"; do
      [ -z "$f" ] && continue
      cat <<EOF

template {
  contents             = "{{ with secret \"secret/data/tpi/$SERVICE/files\" }}{{ index .Data.data \"$f\" }}{{ end }}"
  destination          = "/run/secrets/$f"
  perms                = "0444"
  error_on_missing_key = true
}
EOF
    done
  } > "$dir/agent.hcl"
)
# The Agent runs as uid 100, gid 1000 in its container: readable through the group bit only.
[ "$(id -g)" = 1000 ] || docker run --rm -v "$dir:/out" alpine:3.20 chgrp -R 1000 /out
chmod 0640 "$dir/role_id" "$dir/secret_id" "$dir/agent.hcl"
echo "agent config: secrets/vault/agents/$SERVICE/agent.hcl (renders /run/secrets/app.env${FILES[*]:+ and ${FILES[*]}})"
