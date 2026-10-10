# JWT signing-key rotation with overlap

## Status and scope

This is a documented procedure only. It was **not executed** against the shared Vault, `sv-tpi`, or a local Vault. The current platform Agent writes only `jwks/dev.pem`, and the users Agent healthcheck also requires that file; before applying this procedure, deploy the Agent-template and healthcheck changes described below. [`vault/agent/users.hcl:42-48`](../vault/agent/users.hcl), [`docker-compose.vault.yml:14-28`](../docker-compose.vault.yml)

The users-service facts below were read from `tpi-users` `origin/develop` at `afdafebe52272feab406c497f89721b48fc55a50`; paths and line numbers refer to that source snapshot. The checkout was read with `git show` only; its working tree was not used or modified.

## Token lifetimes and overlap window

In that source snapshot, signed person access tokens have a default TTL of 10 minutes, signed service tokens 5 minutes, and assessment tokens may last up to 8 hours by default. The assessment lifetime is caller-supplied but is rejected when it exceeds `users.jwt.assessment-max-ttl`. (Sources: `tpi-users` `origin/develop@afdafebe52272feab406c497f89721b48fc55a50`, `src/main/resources/application.properties:92-93,130-137`; `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/services/TokenService.java:37-65`; `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/services/AssessmentTokenService.java:101-118`.)

The refresh cookie lasts 7 days, but it carries a random refresh identifier stored in Redis; `TokenService` signs the access token separately. The refresh identifier is opaque and is not signed with the JWT key, so the 7-day refresh TTL does **not** extend the old signing key's overlap window. A refresh after activation receives a new access token signed with the active key. (Sources: `tpi-users` `origin/develop@afdafebe52272feab406c497f89721b48fc55a50`, `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/services/AuthService.java:398-405,476-497`; `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/services/SessionCookieService.java:54-60`; `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/store/impl/RedisTokenStore.java:340-364`.)

Use this minimum wait after the **last users-service instance stops signing with the old key**:

```text
max(person access 10m, service 5m, assessment 8h) + 30m operational margin = 8h 30m
```

The 30-minute margin covers clock skew and in-flight issuance/rollout uncertainty; it is additional to the configured maximum lifetime. `USERS_JWT_ASSESSMENT_MAX_TTL` can override the 8-hour default, so confirm the deployed value before the rotation. Compose has an optional `config/users-service.env` but no explicit mapping for this variable; the deployed file may still set it. (Sources: `tpi-users` `origin/develop@afdafebe52272feab406c497f89721b48fc55a50`, `src/main/resources/application.properties:92-93`; `docker-compose.yml:198-226`.) If the deployed value is greater than 8 hours, wait that value plus 30 minutes. The deployed override is **a confirmar en el server**; do not shorten the overlap based only on the repository default.

The provider loads the private key and every `.pem` in the public-key directory at application startup. A public filename without `.pem` becomes its `kid`; the configured active `kid` must have a matching public file or startup fails. (Source: `tpi-users` `origin/develop@afdafebe52272feab406c497f89721b48fc55a50`, `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/keys/impl/FileSystemSigningKeyProvider.java:36-66,69-96`.) Therefore publish the new public key and restart users-service to load it **before** switching the active key. Keep the old public key published for the full wait above.

## Preconditions

1. Use an approved deployment checkout with the deployed Compose files and operator credentials available. Set `VAULT_ADDR` and `VAULT_CACERT` for the intended Vault and confirm `VAULT_ADDR` is not the shared Vault for a rehearsal.
2. Confirm the deployed users-service release supports reading every `*.pem` under `JWT_PUBLIC_KEYS_DIR` and selecting `JWT_ACTIVE_KID`. Those properties and behavior are present in the source snapshot cited above. (Sources: `tpi-users` `origin/develop@afdafebe52272feab406c497f89721b48fc55a50`, `src/main/resources/application.properties:135-137`; `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/keys/impl/FileSystemSigningKeyProvider.java:44-66,69-96`.)
3. Prepare a reviewed change to `vault/agent/users.hcl` that keeps the existing public-key template and adds a second template for the next key. For example, add a block that reads `public_key_next` from `secret/data/tpi/identity/jwt` and writes `/run/secrets/jwks/<new-kid>.pem`, with `error_on_missing_key = true`. The current template reads only `public_key` and writes `dev.pem`. [`vault/agent/users.hcl:42-48`](../vault/agent/users.hcl)
4. Prepare a reviewed change to `docker-compose.vault.yml`'s users-Agent healthcheck so it checks both public-key files during overlap and the new active file after retirement. The current healthcheck hardcodes `jwks/dev.pem`. [`docker-compose.vault.yml:14-28`](../docker-compose.vault.yml)
5. Confirm the currently deployed `JWT_ACTIVE_KID`, current Vault KV version, maximum deployed assessment TTL, and the JWKS route's actual `Cache-Control` header. The controller method returns the key set without setting an explicit cache header; gateways and clients may add their own caching. (Source: `tpi-users` `origin/develop@afdafebe52272feab406c497f89721b48fc55a50`, `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/controllers/JwksController.java:48-50`.)
6. Have a test client and a normal authenticated request available to verify new tokens without printing or saving token values in terminal output.

## Procedure

Run from the platform repository root with the intended environment loaded. Commands below use variable placeholders; do not paste secret values into the command line or terminal output.

1. Set the operator endpoint and record the current KV version and key identifier. This records metadata and the public key only; it does not read the current private key. Also set the externally reachable JWKS URL through the gateway; the documented route is `/.well-known/jwks.json`. [`docs/mesh.md:41-44`](mesh.md)

   ```bash
   export VAULT_ADDR="https://<vault-host>:8200"
   export VAULT_CACERT="<path-to-trusted-ca.pem>"
   export JWKS_URL="http://<gateway-host>:8080/.well-known/jwks.json"
   OLD_VERSION="$(vault kv metadata get -format=json -mount=secret tpi/identity/jwt | jq -er '.current_version')"
   OLD_KID="$(vault kv get -field=kid -mount=secret tpi/identity/jwt)"
   NEW_KID="key-$(date -u +%Y%m%d)-1"
   ROTATION_DIR="$(mktemp -d)"
   chmod 700 "$ROTATION_DIR"
   umask 077
   vault kv get -field=public_key -mount=secret tpi/identity/jwt > "$ROTATION_DIR/$OLD_KID.pem"
   ```

2. Generate a new key pair in the private temporary directory. Keep `private.pem` available only until the procedure and any rollback window are complete.

   ```bash
   openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$ROTATION_DIR/private.pem"
   openssl rsa -in "$ROTATION_DIR/private.pem" -pubout -out "$ROTATION_DIR/$NEW_KID.pem"
   chmod 600 "$ROTATION_DIR/private.pem"
   ```

3. Add the new public key to Vault without changing the active private key. The current Agent does not read `public_key_next` yet; this only stages the public value in KV.

   ```bash
   vault kv patch -mount=secret tpi/identity/jwt \
     "public_key_next=@$ROTATION_DIR/$NEW_KID.pem"
   ```

4. Deploy the reviewed Agent-template and healthcheck change from the preconditions, then recreate the users Agent. Keep the old template and healthcheck during the overlap. A change to an Agent HCL file needs an Agent recreate; `docs/vault.md` documents that Compose does not detect changed bind-mounted file contents by itself. [`docs/vault.md:48-57`](vault.md)

   ```bash
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     up -d --force-recreate vault-agent-users
   ```

5. Wait for Vault Agent to render both keys, then recreate users-service so its startup-loaded JWKS contains both public keys. The existing public filename is `dev.pem`; use the confirmed `OLD_KID` when checking the current deployment.

   ```bash
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     up -d --force-recreate users-service
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users sh -c "test -s /run/secrets/jwks/$OLD_KID.pem && test -s /run/secrets/jwks/$NEW_KID.pem"
   curl -fsS "$JWKS_URL" | jq -e --arg old "$OLD_KID" --arg new "$NEW_KID" \
     '[.keys[].kid] | index($old) != null and index($new) != null'
   ```

   Before activation, wait at least the maximum observed JWKS cache lifetime from the moment both keys were published. Check the response header and the configured refresh interval of token-verifying clients; if either is unknown, it is **a confirmar en el server** and activation must wait until it is known.

6. Once the JWKS endpoint returns both keys, the cache wait has passed, and the normal authenticated request still succeeds with the old `kid`, stage the new private key in Vault. This updates the rendered private-key file but does not change the running users-service process yet.

   ```bash
   vault kv patch -mount=secret tpi/identity/jwt \
     "private_key=@$ROTATION_DIR/private.pem" "kid=$NEW_KID"
   ```

7. Wait for the Agent to render the new private PEM. Change `JWT_ACTIVE_KID` in the deployment `.env` to `$NEW_KID`, then recreate users-service so it starts with the new private key and matching active `kid`. Do not route traffic to a restarted instance until its healthcheck passes.

   ```bash
   EXPECTED_KEY_HASH="$(sha256sum "$ROTATION_DIR/private.pem" | cut -d' ' -f1)"
   ACTUAL_KEY_HASH="$(docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users sha256sum /run/secrets/jwt-private.pem | cut -d' ' -f1)"
   test "$EXPECTED_KEY_HASH" = "$ACTUAL_KEY_HASH"
   # Edit the deployment .env: JWT_ACTIVE_KID=<new-kid>
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     up -d --force-recreate users-service
   ```

8. Verify the new active key before starting the overlap timer:
   - The users-service healthcheck is healthy and the normal authenticated request succeeds.
   - The returned access-token JOSE header has `kid=$NEW_KID`; inspect only the decoded header, never print the token.
   - JWKS contains both `$OLD_KID` and `$NEW_KID`.
   - A client with a previously cached JWKS can still verify an old token, and a client that has refreshed JWKS can verify a new token.

   Start the **8 h 30 min minimum timer only after every serving users-service instance uses `$NEW_KID`**. Keep both public keys rendered and published for that full interval. If the deployed assessment maximum is greater than 8 hours, use that configured maximum plus 30 minutes.

9. After the full overlap expires, record the current KV version as `OVERLAP_VERSION`. Prepare and deploy a second Agent-template/healthcheck change: remove the old public-key template, change the next-key template to read `public_key` and render it to `/run/secrets/jwks/<new-kid>.pem`, and make the healthcheck assert that file. Recreate only the Agent first; it still has the old public key in `public_key`, so do not restart users-service yet. Then replace the Vault record's old `public_key` plus temporary `public_key_next` with the new current public key. Preserve `private_key` and `kid` as active.

   ```bash
   OVERLAP_VERSION="$(vault kv metadata get -format=json -mount=secret tpi/identity/jwt | jq -er '.current_version')"
   # Deploy the reviewed post-overlap Agent-template and healthcheck change first.
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     up -d --force-recreate vault-agent-users
   vault kv put -mount=secret tpi/identity/jwt \
     "private_key=@$ROTATION_DIR/private.pem" \
     "public_key=@$ROTATION_DIR/$NEW_KID.pem" \
     "kid=$NEW_KID"
   # Wait until the Agent has rendered the new public key, then remove the stale old file.
   EXPECTED_PUBLIC_HASH="$(sha256sum "$ROTATION_DIR/$NEW_KID.pem" | cut -d' ' -f1)"
   ACTUAL_PUBLIC_HASH="$(docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users sha256sum "/run/secrets/jwks/$NEW_KID.pem" | cut -d' ' -f1)"
   test "$EXPECTED_PUBLIC_HASH" = "$ACTUAL_PUBLIC_HASH"
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users rm -f "/run/secrets/jwks/$OLD_KID.pem"
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     up -d --force-recreate users-service
   curl -fsS "$JWKS_URL" | jq -e --arg new "$NEW_KID" \
     '[.keys[].kid] == [$new]'
   ```

10. Verify users-service is healthy, the new `kid` is the only one published, and an authenticated request succeeds. Record `OLD_VERSION`, `OVERLAP_VERSION`, and `NEW_VERSION` in the change record before removing temporary local key files after the operational rollback window.

   ```bash
   NEW_VERSION="$(vault kv metadata get -format=json -mount=secret tpi/identity/jwt | jq -er '.current_version')"
   rm -rf "$ROTATION_DIR"
   unset OLD_VERSION OLD_KID NEW_KID OVERLAP_VERSION ROTATION_DIR
   ```

## Verification and client JWKS caches

The signing-key provider builds the JWKS from every mounted PEM at startup, and `/.well-known/jwks.json` publishes that set. The key identifier is the public PEM filename without its extension. (Sources: `tpi-users` `origin/develop@afdafebe52272feab406c497f89721b48fc55a50`, `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/keys/impl/FileSystemSigningKeyProvider.java:44-66,69-96`; `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/controllers/JwksController.java:48-50`.) Check the published key IDs with the `curl`/`jq` commands in the procedure, and check an authenticated request after each users-service restart.

Clients that cache JWKS may keep the previous one until their cache expires. Publish the new key first, inspect the actual JWKS response headers and the maximum refresh interval configured by token-verifying clients, then wait at least that interval before activating the new signer. Keep the old public key published throughout the token overlap. A client with a stale set that lacks the new `kid` may reject new tokens until it refreshes; a client that already has both keys can validate both generations. The JWKS controller does not set an explicit cache header itself, so the effective header and client cache duration must be measured or **a confirmar en el server** before activation. (Source: `tpi-users` `origin/develop@afdafebe52272feab406c497f89721b48fc55a50`, `src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/controllers/JwksController.java:48-50`.)

## Rollback

Before removing the old public key, keep both keys published and roll back to the saved pre-rotation KV version. Restore `JWT_ACTIVE_KID` to `$OLD_KID`, then render the old Vault version and restart the Agent and users-service. Because the pre-rotation record does not contain `public_key_next`, re-add the new public key field before restarting the Agent if the currently deployed template still requires it. If rollback returns the old key to active signing, restart the 8 h 30 min retirement timer when the final instance again stops using that old key.

```bash
# Edit deployment .env: JWT_ACTIVE_KID=<old-kid>
vault kv rollback -mount=secret -version="$OLD_VERSION" tpi/identity/jwt
vault kv patch -mount=secret tpi/identity/jwt \
  "public_key_next=@$ROTATION_DIR/$NEW_KID.pem"
docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
  up -d --force-recreate vault-agent-users users-service
```

Verify the old `kid` is active and both public keys are still published. If the old private key is suspected compromised, do not roll back to it; keep the new key active and follow the incident response path. Once the old public key has been removed, restore `OVERLAP_VERSION` and redeploy the overlap Agent template to republish both keys. If the new signer itself must be rolled back, restore `OLD_VERSION`, add the new public key again with `public_key_next`, and follow the rollback commands above before restarting users-service.

## How to test locally

This procedure was **not executed**. To rehearse against an isolated dev-mode Vault, use a local-only random root token and loopback-only port; do not source `.env` or point `VAULT_ADDR` at a shared environment.

```bash
LOCAL_ROOT_TOKEN="$(openssl rand -hex 24)"
SEED_DIR="$(mktemp -d)"
ROTATION_DIR="$(mktemp -d)"
umask 077
docker run --detach --rm --name vault-jwt-rotation-local --cap-add=IPC_LOCK \
  -p 127.0.0.1:18200:8200 \
  -e VAULT_DEV_ROOT_TOKEN_ID="$LOCAL_ROOT_TOKEN" \
  hashicorp/vault:2.1.1 server -dev -dev-listen-address=0.0.0.0:8200
export VAULT_ADDR=http://127.0.0.1:18200 VAULT_TOKEN="$LOCAL_ROOT_TOKEN"
vault status
vault secrets list
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$SEED_DIR/private.pem"
openssl rsa -in "$SEED_DIR/private.pem" -pubout -out "$SEED_DIR/dev.pem"
vault kv put -mount=secret tpi/identity/jwt \
  "private_key=@$SEED_DIR/private.pem" "public_key=@$SEED_DIR/dev.pem" kid=dev
OLD_VERSION="$(vault kv metadata get -format=json -mount=secret tpi/identity/jwt | jq -er '.current_version')"
NEW_KID="local-test-1"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$ROTATION_DIR/private.pem"
openssl rsa -in "$ROTATION_DIR/private.pem" -pubout -out "$ROTATION_DIR/$NEW_KID.pem"
vault kv patch -mount=secret tpi/identity/jwt "public_key_next=@$ROTATION_DIR/$NEW_KID.pem"
vault kv patch -mount=secret tpi/identity/jwt \
  "private_key=@$ROTATION_DIR/private.pem" "kid=$NEW_KID"
vault kv rollback -mount=secret -version="$OLD_VERSION" tpi/identity/jwt
docker rm -f vault-jwt-rotation-local
rm -rf "$SEED_DIR" "$ROTATION_DIR"
unset LOCAL_ROOT_TOKEN VAULT_TOKEN VAULT_ADDR OLD_VERSION NEW_KID ROTATION_DIR
```

These commands rehearse Vault KV writes and rollback only. They do not run Vault Agent or users-service; checking rendered files and JWKS requires a dedicated local Compose stack with the reviewed Agent-template and healthcheck changes. That end-to-end rehearsal was not run because it is not a lightweight Vault-only check. Remove the temporary key directories and container after the rehearsal.
