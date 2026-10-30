#!/usr/bin/env bash
# Everything a team needs to run its micro, in one message: the .tpi/platform/.env pre-filled,
# the Vault credentials (role_id and a 12 h wrapped secret_id) and the two files (ca.pem and
# agent.hcl). Identity runs it on the server: it reads the registry, the platform's .env and
# Vault, and prints only what the team should have.
#
#   ./scripts/handover.sh <serviceId>
#
# The team still picks DB_PASSWORD (their database, their value); in --vault mode the same
# value has to be in secret/tpi/<team>/env, and the note in the output says so.
set -euo pipefail
cd "$(dirname "$0")/.."
SID="${1:?usage: handover.sh <serviceId>}"

INFO="$(python3 - "$SID" <<'PY'
import sys, yaml
reg = yaml.safe_load(open("registry/services.yml"))
sid = sys.argv[1]
entry = (reg.get("services") or {}).get(sid)
if not entry:
    sys.exit(f"{sid} is not in registry/services.yml")
print(f"SEGMENT={entry['segment']}")
print(f"PORT={entry['port']}")
print(f"DATABASE={entry['database']}")
print(f"TEAM={entry['team']}")
print("HAS_CLIENT=" + ("yes" if entry.get("needs") else "no"))
PY
)"
eval "$INFO"

ROOT="$(pwd)"
[ -f .env ] && { set -a; . ./.env; set +a; }
# The team's sidecar needs the tag:microservicio key. TS_AUTHKEY in this .env is the
# platform's own sidecar (tag:plataforma): printing that one would give a team a node
# with the platform's tag and its ACL grants.
: "${TS_AUTHKEY_MICROSERVICIO:?missing TS_AUTHKEY_MICROSERVICIO in .env: the tag:microservicio key a team's sidecar needs (TS_AUTHKEY is the platform's own, tag:plataforma)}"
if [ "$TS_AUTHKEY_MICROSERVICIO" = "${TS_AUTHKEY:-}" ]; then
  echo "TS_AUTHKEY_MICROSERVICIO and TS_AUTHKEY are the same key: one is the platform's (tag:plataforma), the other the teams' (tag:microservicio)" >&2
  exit 1
fi

export VAULT_CACERT="${VAULT_CACERT:-secrets/vault/tls/ca.pem}"
# shellcheck source=lib/vault.sh
. scripts/lib/vault.sh
vault_login

if ! vault_cli read "auth/approle/role/$TEAM/role-id" >/dev/null 2>&1; then
  echo "team '$TEAM' is not in Vault yet: run ./scripts/vault-onboard-team.sh $TEAM first" >&2
  exit 1
fi
ROLE_ID="$(vault_cli read -field=role_id "auth/approle/role/$TEAM/role-id" </dev/null)"
WRAPPED="$(vault_cli write -wrap-ttl=12h -f -field=wrapping_token "auth/approle/role/$TEAM/secret-id" </dev/null)"
CLIENT_SECRET=""
if [ "$HAS_CLIENT" = yes ]; then
  CLIENT_SECRET="$(vault_cli kv get -mount=secret -field=client_secret "tpi/shared/clients/$TEAM" </dev/null)"
fi
AGENT_HCL="$ROOT/secrets/vault/teams/$TEAM/agent.hcl"
[ -f "$AGENT_HCL" ] || { echo "missing $AGENT_HCL: run ./scripts/vault-onboard-team.sh $TEAM" >&2; exit 1; }

cat <<EOF
=== Handover ${SID} (team ${TEAM}) — send it over a private channel ===

--- .tpi/platform/.env (paste as is; DB_PASSWORD is the team's to pick) ---
SERVICE_ID=${SID}
SEGMENT=${SEGMENT}
TEAM=${TEAM}
PORT=${PORT}
DATABASE=${DATABASE}
BUILD_CONTEXT=../..
TS_AUTHKEY=${TS_AUTHKEY_MICROSERVICIO}
VAULT_ADDR=${VAULT_ADDR}
DB_PASSWORD=
AUTHZ_MODE=on
MULTI_ORG_MODE=on
EOF
[ -n "$CLIENT_SECRET" ] && echo "APP_CLIENT_SECRET=${CLIENT_SECRET}"

cat <<EOF

--- Vault (needed only for up.sh mesh --vault) ---
VAULT_ADDR      https://tpi-vault:8200
role_id         ${ROLE_ID}
wrapping token  ${WRAPPED}
                (valid 12 hours, one use)

--- steps (from .tpi/platform/) ---
1. mkdir -p .vault; put .vault/role_id, .vault/ca.pem and .vault/agent.hcl there
2. .tpi/platform/up.sh mesh
3. unwrap the token INSIDE the sidecar namespace:
   MSYS_NO_PATHCONV=1 docker run --rm -i --network container:${SID}-mesh \\
     -v "\$PWD/.vault/ca.pem:/ca.pem:ro" -e VAULT_ADDR=https://tpi-vault:8200 \\
     -e VAULT_CACERT=/ca.pem hashicorp/vault:2.1.1 \\
     vault unwrap -field=secret_id <TOKEN> > .vault/secret_id
4. .tpi/platform/up.sh mesh --vault
5. .tpi/platform/verify.sh mesh

In --vault mode, DB_PASSWORD also has to be in Vault with the same value as .env:
   vault kv patch -mount=secret tpi/${TEAM}/env DB_PASSWORD=<the same one>

--- ca.pem ---
$(cat "$ROOT/secrets/vault/tls/ca.pem")

--- agent.hcl ---
$(cat "$AGENT_HCL")
EOF
