#!/usr/bin/env bash
# Registers a service client (client_credentials) in users-service and hands the
# secret to Vault instead of to the terminal.
#
#   ./scripts/seed-service-client-v2.sh [--team <team>] <clientId> [scope ...] [--token-type <type>] [--legacy-print]
#   ./scripts/seed-service-client-v2.sh --team cursos course-service users.profile.read
#   scopes: comma-separated (a,b) or separate arguments (a b).
#
# When one micro calls another there is NO user behind it, so it authenticates
# with its own credentials and asks for a service token. The Identity team
# issues those credentials — that is, this script — because the table is ours.
#
# What it does, in this order:
#   1. generates the clientSecret;
#   2. writes it, in clear, to Vault (see "Several clients in one team" below);
#   3. stores its BCrypt hash in MySQL (service_clients.secret_hash), which is
#      all users-service ever needs to verify it.
#
# Several clients in one team: a team's Vault namespace has ONE secret/tpi/shared/clients/<team>
# (client_id + client_secret) and ONE APP_CLIENT_SECRET in secret/tpi/<team>/env, so two micros of
# the same team (sandbox-service and community-service in g08) used to overwrite each other and the
# loser got 401 USERS_INVALID_CREDENTIALS. Now every client has its own slot:
#   - secret/tpi/shared/clients/<team>/<clientId>  the operator's record of that client;
#   - APP_CLIENT_SECRET_<CLIENT_ID> in secret/tpi/<team>/env  (upper case, dashes to underscores:
#     APP_CLIENT_SECRET_SANDBOX_SERVICE), the key that micro must read.
# The first client of a team (the one already named in secret/tpi/shared/clients/<team>, or the
# first one seeded) is its primary client: it also keeps the legacy slots (secret/tpi/shared/clients/<team>
# and APP_CLIENT_SECRET) that handover.sh and team/verify.sh read, so teams with a single client
# change nothing. A later client of the team never touches those legacy slots.
# Vault goes first: if the MySQL step fails, run it again (both steps are
# idempotent: Vault gets a new version, MySQL deletes and recreates).
#
# --team is required unless the clientId happens to be <team>-service: the
# registry (tpi-system-compose/registry/services.yml) already knows a micro's
# team, and it rarely equals the clientId with "-service" stripped (a course in
# English, a team in Spanish, for one). Without --team the old convention
# applies and a mismatch here means the team's AppRole cannot read its own
# secret/tpi/shared/clients/<team> at all.
#
# The secret is NOT printed. --legacy-print prints it once, as the old script did
# (for a consumer that still takes it from an environment variable).
# Reseeding rotates Vault values but cannot update the consuming micro's ignored .env mirror. Refresh that
# value through handover before deployment; team/verify.sh checks it against Vault without printing secrets.
#
# It is a script and not a Flyway migration on purpose: registering a client is
# a manual procedure. A migration would also run in production and sow a secret
# there that nobody chose.
set -euo pipefail

cd "$(dirname "$0")/.."

PRINT=0
TEAM=""
TOKEN_TYPES=()
ARGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --legacy-print) PRINT=1; shift ;;
    --team) TEAM="${2:-}"; shift 2 ;;
    --token-type) TOKEN_TYPES+=("${2:-}"); shift 2 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
CLIENT_ID="${ARGS[0]:-}"
# Scopes arrive comma-separated in the documented form (scope,scope), but the command in the
# accounting issue passed them as separate arguments and the extra ones were dropped silently.
# Join whatever is left with commas so both forms mean the same thing.
SCOPES="$(IFS=,; printf '%s' "${ARGS[*]:1}")"
SCOPES="${SCOPES:-users.profile.read}"

if [ -z "$CLIENT_ID" ]; then
  cat >&2 <<'USAGE'
Missing the clientId.

  ./scripts/seed-service-client-v2.sh [--team <team>] <clientId> [scope ...] [--token-type <type>] [--legacy-print]

By convention the clientId is the serviceId the micro registers in Eureka
with (course-service, engine-challenge-service). It is what later travels in
the `sub` of the token and in the X-Service-Id header, so them matching saves
surprises. --team is the value from that micro's registry entry (team:), and is
required unless it equals the clientId with "-service" stripped.

Scopes that can be issued today are the rendered catalogue (USERS_SCOPE_CATALOG
in registry/generated/platform.env), built from the offers in
registry/services.yml. List them with:

  sed -n 's/^USERS_SCOPE_CATALOG=//p' registry/generated/platform.env | tr ',' '\n'

A scope that is not in that catalogue is rejected AT ISSUE, not at use. Adding
one is a registry change (an offer in registry/services.yml), rendered, released
and recreated in users-service and api-gateway.

--token-type grants the client a persisted token type (for example assessment):
the service_client_token_types row the issuer checks before minting a token
that is not a plain service token. Repeat it for several types. The insert runs
in the same transaction as the client rows, so it survives the delete/recreate
above (and the next re-seed has to pass it again); it needs the users-service
migration that creates the table (V93 and up).
USAGE
  exit 1
fi
[[ "$CLIENT_ID" =~ ^[a-z0-9-]+$ ]] || { echo "clientId must be lowercase letters, digits and dashes." >&2; exit 1; }
[[ "$SCOPES" =~ ^[A-Za-z0-9._,-]+$ ]] || { echo "invalid scopes: $SCOPES" >&2; exit 1; }
[ -n "$TEAM" ] || TEAM="${CLIENT_ID%-service}"
[[ "$TEAM" =~ ^[a-z][a-z0-9-]*$ ]] || { echo "invalid team: $TEAM" >&2; exit 1; }
if [ "${#TOKEN_TYPES[@]}" -gt 0 ]; then
  for tt in "${TOKEN_TYPES[@]}"; do
    [ -n "$tt" ] || { echo "--token-type needs a value." >&2; exit 1; }
    [[ "$tt" =~ ^[a-z][a-z0-9_-]*$ ]] || { echo "invalid token type: $tt" >&2; exit 1; }
  done
fi

[ -f .env ] || { echo "Missing .env. Copy it from .env.example." >&2; exit 1; }
set -a; . ./.env; set +a
# shellcheck source=lib/vault.sh
. scripts/lib/vault.sh
vault_login

# The least-privilege application password is in Vault; it goes to the
# container through the environment, never through the command line.
MYSQL_PWD="$(vault_cli kv get -mount=secret -field=app_password tpi/identity/db </dev/null)"
export MYSQL_PWD

SECRET="$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 40)"

ENV_KEY="APP_CLIENT_SECRET_$(printf '%s' "$CLIENT_ID" | tr 'a-z-' 'A-Z_')"
# Who holds the legacy team slots today? Empty when nobody does yet.
PRIMARY_ID="$(vault_cli kv get -mount=secret -field=client_id "tpi/shared/clients/$TEAM" </dev/null 2>/dev/null || true)"
if [ -z "$PRIMARY_ID" ] || [ "$PRIMARY_ID" = "$CLIENT_ID" ]; then PRIMARY=1; else PRIMARY=0; fi

printf '%s' "$SECRET" | vault_cli kv put -mount=secret "tpi/shared/clients/$TEAM/$CLIENT_ID" \
  client_id="$CLIENT_ID" client_secret=- >/dev/null
if [ "$PRIMARY" -eq 1 ]; then
  printf '%s' "$SECRET" | vault_cli kv put -mount=secret "tpi/shared/clients/$TEAM" \
    client_id="$CLIENT_ID" client_secret=- >/dev/null
fi

# The team's Agent renders secret/tpi/<team>/env into the micro's app.env, so the client
# secret goes there too: the team reads its own app.env and no file is copied around.
# Written with the team's own AppRole — the operator policy deliberately has no access to
# a team's namespace — and with kv patch, so the team's other values stay untouched. The
# secret exists: vault-onboard-team.sh created it at handover.
TEAM_TOKEN="$(VAULT_TOKEN= vault_cli write -field=token auth/approle/login \
  role_id="$(vault_cli read -field=role_id "auth/approle/role/$TEAM/role-id" </dev/null)" \
  secret_id="$(vault_cli write -f -field=secret_id "auth/approle/role/$TEAM/secret-id" </dev/null)" </dev/null)"
ENV_PATCH=("$ENV_KEY=$SECRET")
if [ "$PRIMARY" -eq 1 ]; then ENV_PATCH+=("APP_CLIENT_SECRET=$SECRET"); fi
VAULT_TOKEN="$TEAM_TOKEN" vault_cli kv patch -mount=secret "tpi/$TEAM/env" "${ENV_PATCH[@]}" >/dev/null

# BCrypt cost 12, the project standard. htpasswd comes from a throwaway image
# so we do not depend on it being installed on the machine. The password is read
# from stdin, not from the command line.
HASH="$(printf '%s' "$SECRET" | docker run --rm -i httpd:alpine htpasswd -inBC 12 "" 2>/dev/null | tr -d ':\r\n')"
case "$HASH" in
  '$2'*) ;;
  *) echo "Could not generate the BCrypt hash." >&2; exit 1 ;;
esac

SQL="SET @id = UUID();
DELETE s FROM service_client_scopes s
  JOIN service_clients c ON c.id = s.service_client_id
  WHERE c.client_id = '${CLIENT_ID}';
DELETE FROM service_clients WHERE client_id = '${CLIENT_ID}';
INSERT INTO service_clients (id, client_id, secret_hash, description, created_at)
  VALUES (@id, '${CLIENT_ID}', '${HASH}', 'Service client for ${CLIENT_ID}', UTC_TIMESTAMP(6));"
for sc in $(echo "$SCOPES" | tr ',' ' '); do
  SQL="${SQL}
INSERT INTO service_client_scopes (service_client_id, scope) VALUES (@id, '${sc}');"
done
if [ "${#TOKEN_TYPES[@]}" -gt 0 ]; then
  for tt in "${TOKEN_TYPES[@]}"; do
    SQL="${SQL}
INSERT INTO service_client_token_types (service_client_id, token_type) VALUES (@id, '${tt}');"
  done
fi

printf '%s\n' "$SQL" | docker compose exec -T -e MYSQL_PWD mysql mysql -uusers_service users

if [ "$PRIMARY" -eq 1 ]; then
  PRIMARY_LINE="               It is the primary client of ${TEAM}: APP_CLIENT_SECRET carries the same value."$'\n'
else
  PRIMARY_LINE="               ${PRIMARY_ID} is the primary client of ${TEAM}, so APP_CLIENT_SECRET was NOT touched:"$'\n'"               this micro must read ${ENV_KEY} (e.g. app.client-secret=\${${ENV_KEY}:\${APP_CLIENT_SECRET:}})."$'\n'
fi
TOKEN_TYPES_LINE=""
if [ "${#TOKEN_TYPES[@]}" -gt 0 ]; then TOKEN_TYPES_LINE="    token types: ${TOKEN_TYPES[*]}"$'\n'; fi
cat <<FIN

  Service client registered
    client_id: ${CLIENT_ID}
    team:      ${TEAM}
    scopes:    ${SCOPES}
${TOKEN_TYPES_LINE}    secret:    Vault, secret/tpi/shared/clients/${TEAM}/${CLIENT_ID} (field client_secret) and
               secret/tpi/${TEAM}/env (${ENV_KEY}), which the team's Agent
               renders into the micro's app.env.
${PRIMARY_LINE}
  The owning team reads it with its own AppRole; nobody has to pass it around.

  How the owning team uses it — WATCH OUT, grant_type is required:

    POST http://localhost:3000/api/users/public/auth/token
    {
      "client_id":     "${CLIENT_ID}",
      "client_secret": "...",
      "grant_type":    "client_credentials",
      "scope":        "${SCOPES%%,*}",
      "audience":     "users-service"
    }

  The token lasts 5 minutes, carries the MS role and only works against the
  \`audience\` it asked for. Against any other destination: 403
  invalid-audience.

FIN

if [ "$PRINT" -eq 1 ]; then
  cat <<FIN
  --legacy-print: clientSecret (printed a single time, it will end up in a
  terminal history and a scrollback):

    ${SECRET}

FIN
fi
