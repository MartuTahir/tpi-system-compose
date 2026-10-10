# JWT signing-key rotation with overlap

## Status and scope

This is a documented procedure only. It was **not executed** against the shared Vault, `sv-tpi`, or a local Vault. It changes no Vault data until an operator runs it.

The users-service behavior and token-lifetime details below were checked against the `tpi-users` `origin/develop` snapshot at commit `afdafebe`. The checkout was read with `git show` only; its working tree was not used or modified.

The current users Agent writes only `/run/secrets/jwks/dev.pem`, and the users Agent healthcheck requires that file. The reviewed template and healthcheck changes in the preconditions must be deployed before this procedure. See `vault/agent/users.hcl`, the `jwks/dev.pem` template, and `docker-compose.vault.yml`, the `vault-agent-users` healthcheck.

## Token lifetimes and overlap window

In `tpi-users/src/main/resources/application.properties`, `users.jwt.access-ttl` defaults to 10 minutes, `users.jwt.service-ttl` to 5 minutes, and `users.jwt.assessment-max-ttl` to 8 hours. The `AssessmentTokenService` class in `tpi-users/src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/services/AssessmentTokenService.java` checks the caller-supplied end time against the assessment maximum. The 7-day refresh TTL is `users.jwt.refresh-ttl=P7D`; `SessionCookieService` in `tpi-users/src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/services/SessionCookieService.java` sets the cookie expiry. `AuthService` in `tpi-users/src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/services/AuthService.java` issues a separate signed access token, `TokenService` in `tpi-users/src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/services/TokenService.java` signs it, and `RedisTokenStore` in `tpi-users/src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/store/impl/RedisTokenStore.java` stores a random opaque refresh identifier; the refresh lifetime does **not** extend the old signing key's overlap window. A refresh after activation receives a new access token signed with the active key.

Wait at least this long after the **last users-service instance stops signing with the old key**:

```text
max(person access 10m, service 5m, assessment 8h) + 30m operational margin = 8h 30m
```

The 30-minute margin covers clock skew and in-flight issuance or rollout uncertainty. `USERS_JWT_ASSESSMENT_MAX_TTL` can override the 8-hour default, so confirm the deployed value before rotation. Compose includes optional `config/users-service.env` but does not explicitly map this variable; the deployed file may still set it. If the deployed assessment maximum exceeds 8 hours, wait that value plus 30 minutes. Confirm the deployed override on the server; do not shorten the overlap based only on the repository default.

The `FileSystemSigningKeyProvider` constructor in `tpi-users/src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/keys/impl/FileSystemSigningKeyProvider.java` loads the private key and every `*.pem` in `JWT_PUBLIC_KEYS_DIR` at application startup. Its `readPublicKey` method derives each `kid` from the public filename; the active kid must match a mounted public-key filename or startup fails. The provider reads the configured active public key and private key separately, so the rotation checks below compare their public-key fingerprints before starting users-service.

## Preconditions

1. Use an approved deployment checkout with the deployed Compose files and operator credentials available. Set `VAULT_ADDR` and `VAULT_CACERT` for the intended Vault. Do not use the shared Vault for a rehearsal.
2. Confirm the deployed users-service release supports reading every `*.pem` under `JWT_PUBLIC_KEYS_DIR` and selecting `JWT_ACTIVE_KID`. These properties are in `tpi-users/src/main/resources/application.properties`; the startup behavior is in `tpi-users/src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/keys/impl/FileSystemSigningKeyProvider.java`, especially its constructor and `readPublicKey` method.
3. **Confirm both the current Vault `kid` and the effective Compose-resolved `JWT_ACTIVE_KID` are exactly `dev`.** `vault/agent/users.hcl` always renders the current public key as `jwks/dev.pem`, regardless of the Vault `kid` field. Step 1 checks this. If it is not `dev`, stop; do not rename files or improvise a mapping.
4. Prepare and review an Agent-template change that keeps the current public-key template at `dev.pem` and adds a template that reads `public_key_next` and writes the new key to `/run/secrets/jwks/<new-kid>.pem` with `error_on_missing_key = true`. Keep the existing private-key template unchanged during the overlap. Prepare a post-overlap template that reads `public_key` into that same new-kid filename and removes the old-public template.
5. Prepare and review healthcheck changes: during overlap, require the private file plus `dev.pem` and the new-kid PEM; after retirement, require the private file and new-kid PEM. The current check hardcodes `dev.pem` in `docker-compose.vault.yml`.
6. Confirm the deployed `JWT_ACTIVE_KID`, current Vault KV version, maximum assessment TTL, JWKS route's actual `Cache-Control` header, and the configured refresh interval for token-verifying clients. `JwksController.jwks` in `tpi-users/src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/controllers/JwksController.java` does not set an explicit cache header; gateways and clients may add caching. Activation must wait until the effective maximum cache interval is known.
7. Before the procedure, agree on the operational rollback-window deadline and confirm a maintenance mechanism that stops all users-service instances and holds any auto-heal, redeploy, or other process that could restart them during the activation and retirement cutovers. Do not proceed if that restart hold cannot be enforced.
8. Have a test client and a normal authenticated request available to verify tokens without printing or saving token values.

## Procedure

Run from the platform repository root in Bash with the intended environment loaded. Commands use variable placeholders; do not print secret values. The restart hold in steps 6 and 9 is mandatory.

1. Set the operator endpoint, record the current KV version and key identifier, and verify the `dev` precondition. Then save the current public key under the filename the Agent actually uses. Set the externally reachable JWKS URL through the gateway; the documented route is `/.well-known/jwks.json` in [mesh.md, Port contract](mesh.md).

   ```bash
   set -euo pipefail
   export VAULT_ADDR="https://<vault-host>:8200"
   export VAULT_CACERT="<path-to-trusted-ca.pem>"
   export JWKS_URL="http://<gateway-host>:8080/.well-known/jwks.json"
   OLD_VERSION="$(vault kv metadata get -format=json -mount=secret tpi/identity/jwt | jq -er '.current_version')"
   OLD_KID="$(vault kv get -field=kid -mount=secret tpi/identity/jwt)"
   if [ "$OLD_KID" != "dev" ]; then
     printf 'Stop: current Vault kid is not dev; no rotation was started.\n' >&2
     exit 1
   fi
   ACTIVE_KID="$(docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml config --format json | jq -er '.services["users-service"].environment.JWT_ACTIVE_KID')"
   if [ "$ACTIVE_KID" != "dev" ]; then
     printf 'Stop: effective JWT_ACTIVE_KID is not dev; no rotation was started.\n' >&2
     exit 1
   fi
   NEW_KID="key-$(date -u +%Y%m%d)-1"
   ROTATION_DIR="$(mktemp -d)"
   chmod 700 "$ROTATION_DIR"
   umask 077
   vault kv get -field=public_key -mount=secret tpi/identity/jwt > "$ROTATION_DIR/dev.pem"
   ```

2. Generate a new key pair in the private temporary directory. Preserve `private.pem` and the new public PEM until the procedure and the agreed rollback window are complete.

   ```bash
   openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$ROTATION_DIR/private.pem"
   openssl pkey -in "$ROTATION_DIR/private.pem" -pubout -out "$ROTATION_DIR/$NEW_KID.pem"
   chmod 600 "$ROTATION_DIR/private.pem"
   ```

3. Add the new public key to Vault without changing the active private key or current `kid`.

   ```bash
   vault kv patch -mount=secret tpi/identity/jwt \
     "public_key_next=@$ROTATION_DIR/$NEW_KID.pem"
   ```

4. Deploy the reviewed overlap Agent-template and healthcheck changes from the preconditions, then recreate the users Agent. Keep the existing `dev.pem` template and healthcheck during overlap. Recreating the Agent is required for a changed bind-mounted HCL file; see [vault.md, Changing an Agent template needs a recreate](vault.md).

   ```bash
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     up -d --force-recreate vault-agent-users
   ```

5. Wait for the Agent to render both public files, then recreate users-service so its startup-loaded JWKS contains both keys. The private file and active `kid` are still the old matching pair, so a restart at this point is safe.

   ```bash
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users sh -c 'test -s /run/secrets/jwks/dev.pem && test -s "/run/secrets/jwks/'"$NEW_KID"'.pem"'
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     up -d --force-recreate users-service
   curl -fsS "$JWKS_URL" | jq -e --arg new "$NEW_KID" \
     '[.keys[].kid] | index("dev") != null and index($new) != null'
   ```

   Wait at least the maximum observed JWKS cache lifetime from the moment both keys were published. Check the response header and token-verifier refresh intervals; if either is unknown, activation must wait until it is known. Confirm the normal authenticated request still succeeds with the old `kid`.

6. Activate the new signer under a restart hold so no users-service can start while its private key and active `kid` are changing against the staged dual-key JWKS. Engage and verify the hold on every auto-heal, redeploy, and other automatic restart path first; then stop all users-service instances. Keep that hold until step 7's checks pass. While users-service is stopped, change `JWT_ACTIVE_KID` in the deployment `.env` to `$NEW_KID`, then patch the Vault private key and `kid`. Wait for the Agent to render the new private file and verify that the expected public key, rendered private key, rendered new-kid public file, `.env` value, and both public files all match the intended state.

   ```bash
   # Engage and verify the external restart hold before stopping the service.
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml stop users-service
   # Edit the deployment .env: JWT_ACTIVE_KID=<new-kid>
   grep -Fqx "JWT_ACTIVE_KID=$NEW_KID" .env
   vault kv patch -mount=secret tpi/identity/jwt \
     "private_key=@$ROTATION_DIR/private.pem" "kid=$NEW_KID"

   EXPECTED_PUBLIC_FP="$(openssl pkey -in "$ROTATION_DIR/private.pem" -pubout -outform DER 2>/dev/null | openssl dgst -sha256 | awk '{print $NF}')"
   ACTUAL_PRIVATE_FP="$(docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users cat /run/secrets/jwt-private.pem | openssl pkey -pubout -outform DER 2>/dev/null | openssl dgst -sha256 | awk '{print $NF}')"
   ACTUAL_PUBLIC_FP="$(docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users cat "/run/secrets/jwks/$NEW_KID.pem" | openssl pkey -pubin -outform DER 2>/dev/null | openssl dgst -sha256 | awk '{print $NF}')"
   test "$EXPECTED_PUBLIC_FP" = "$ACTUAL_PRIVATE_FP"
   test "$EXPECTED_PUBLIC_FP" = "$ACTUAL_PUBLIC_FP"
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users sh -c 'test -s /run/secrets/jwks/dev.pem && test -s "/run/secrets/jwks/'"$NEW_KID"'.pem"'
   ```

   If any command or check fails, keep the users-service restart hold in place. Complete the missing update or restore `OLD_VERSION`, patch `public_key_next` from the retained new public PEM, and set `JWT_ACTIVE_KID=dev`. Wait for the Agent to render the old private/public pair and both public files, verify them, and only then resume users-service.

7. Recreate users-service only after step 6's checks pass. Keep the restart hold until every instance is healthy, uses the new `kid`, and the normal authenticated request succeeds. Verify that the returned access-token JOSE header has `kid=$NEW_KID`; inspect only the decoded header, never print the token. Verify JWKS contains both `dev` and `$NEW_KID`, and confirm clients with both cached and refreshed JWKS sets can validate the relevant token generations. Then release the restart hold.

   ```bash
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     up -d --force-recreate users-service
   curl -fsS "$JWKS_URL" | jq -e --arg new "$NEW_KID" \
     '[.keys[].kid] | index("dev") != null and index($new) != null'
   ```

   Start the **8 h 30 min minimum timer only after every serving users-service instance uses `$NEW_KID`**. Keep both public keys rendered and published for the full interval. If the deployed assessment maximum exceeds 8 hours, use that maximum plus 30 minutes.

8. Wait the full overlap. Keep both public keys and the new signer active. Do not remove the old public key while the timer is running.

9. Retire the old public key under a second restart hold. Save `OVERLAP_VERSION` while Vault still contains the old and new public keys, engage and verify the hold on auto-heal, redeploy, and other automatic restart paths, then stop all users-service instances. First patch `public_key` to the new value while retaining `public_key_next`; this lets the overlap Agent keep rendering both files correctly. Then deploy the reviewed post-overlap Agent template and healthcheck: it reads `public_key` into `/run/secrets/jwks/<new-kid>.pem` and requires that file. Recreate the Agent, wait for the new file, and remove `dev.pem`. Replace the Vault record with only the active private key, active public key, and new `kid` so `public_key_next` is removed. Compare public-key fingerprints, confirm `dev.pem` is absent and `JWT_ACTIVE_KID` remains the new `kid`, then recreate users-service. Keep the restart hold until only the new key is published, the service is healthy, and the authenticated request succeeds.

   ```bash
   OVERLAP_VERSION="$(vault kv metadata get -format=json -mount=secret tpi/identity/jwt | jq -er '.current_version')"
   # Engage and verify the external restart hold before stopping the service.
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml stop users-service
   vault kv patch -mount=secret tpi/identity/jwt \
     "public_key=@$ROTATION_DIR/$NEW_KID.pem"

   # Deploy the reviewed post-overlap Agent template and healthcheck.
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     up -d --force-recreate vault-agent-users
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users sh -c 'test -s "/run/secrets/jwks/'"$NEW_KID"'.pem"'
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users rm -f /run/secrets/jwks/dev.pem
   vault kv put -mount=secret tpi/identity/jwt \
     "private_key=@$ROTATION_DIR/private.pem" \
     "public_key=@$ROTATION_DIR/$NEW_KID.pem" \
     "kid=$NEW_KID"

   EXPECTED_PUBLIC_FP="$(openssl pkey -pubin -in "$ROTATION_DIR/$NEW_KID.pem" -outform DER 2>/dev/null | openssl dgst -sha256 | awk '{print $NF}')"
   ACTUAL_PRIVATE_FP="$(docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users cat /run/secrets/jwt-private.pem | openssl pkey -pubout -outform DER 2>/dev/null | openssl dgst -sha256 | awk '{print $NF}')"
   ACTUAL_PUBLIC_FP="$(docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users cat "/run/secrets/jwks/$NEW_KID.pem" | openssl pkey -pubin -outform DER 2>/dev/null | openssl dgst -sha256 | awk '{print $NF}')"
   test "$EXPECTED_PUBLIC_FP" = "$ACTUAL_PRIVATE_FP"
   test "$EXPECTED_PUBLIC_FP" = "$ACTUAL_PUBLIC_FP"
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     exec -T vault-agent-users sh -c 'test ! -e /run/secrets/jwks/dev.pem'
   grep -Fqx "JWT_ACTIVE_KID=$NEW_KID" .env
   docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
     up -d --force-recreate users-service
   curl -fsS "$JWKS_URL" | jq -e --arg new "$NEW_KID" \
     '[.keys[].kid] == [$new]'
   ```

   Release the restart hold only after the final checks pass. If retirement fails before users-service is restarted, keep it stopped, roll Vault back to `OVERLAP_VERSION`, redeploy the overlap Agent template, verify both files, and then resume the new signer.

10. Verify users-service is healthy, the new `kid` is the only one published, and an authenticated request succeeds. Record `OLD_VERSION`, `OVERLAP_VERSION`, and the resulting `NEW_VERSION` in the change record. Preserve `$ROTATION_DIR/private.pem`, `$ROTATION_DIR/$NEW_KID.pem`, and all three version variables through the agreed operational rollback-window deadline; do not clean them up at this step.

   ```bash
   NEW_VERSION="$(vault kv metadata get -format=json -mount=secret tpi/identity/jwt | jq -er '.current_version')"
   ```

11. **Final cleanup — run only after the operational rollback window has ended and no rollback is pending.** Confirm the version identifiers are in the change record, then remove the temporary key directory and clear the shell variables.

   ```bash
   rm -rf -- "$ROTATION_DIR"
   unset OLD_VERSION OLD_KID NEW_KID OVERLAP_VERSION NEW_VERSION ROTATION_DIR
   ```

## Failure windows

- Before step 6, a restart uses the old private key and `JWT_ACTIVE_KID=dev`; the Agent and users-service have both `dev.pem` and the new public PEM. Those values are consistent, so an ordinary restart is safe.
- From the start of step 6 until step 7 passes, all users-service instances are stopped and restart automation is held. Do not permit any restart while the deployment `.env`, rendered private file, or Vault record is changing. If a command fails, keep the hold and either finish the updates or restore `OLD_VERSION` and `JWT_ACTIVE_KID=dev`, render and verify the old pair, then start the service.
- After step 7, every instance signs with the new private key and `NEW_KID` while JWKS still publishes both the old and new public keys. Restarts remain consistent during the overlap.
- From the start of step 9 until the final checks pass, all users-service instances are stopped and restart automation is held while the public-key field, Agent template, and mounted JWKS files change. Do not restart in that interval. If retirement fails, restore `OVERLAP_VERSION`, deploy the overlap Agent template, verify both key files and the new active private key, then start users-service. The hold removes the intermediate restart window; there is no residual interval in which the procedure permits a start with mismatched material.

## Verification and client JWKS caches

`FileSystemSigningKeyProvider` in `tpi-users/src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/keys/impl/FileSystemSigningKeyProvider.java` builds the JWKS from every mounted PEM at startup, and `JwksController.jwks` in `tpi-users/src/main/java/ar/edu/utn/frc/tup/p4/usersservice/auth/controllers/JwksController.java` publishes that set at `/.well-known/jwks.json`. The `kid` comes from the public PEM filename without its extension. Check the published key IDs with the `curl`/`jq` commands above, and check an authenticated request after each users-service restart.

Clients that cache JWKS may keep the previous set until their cache expires. Publish the new key first, inspect actual JWKS response headers and the maximum refresh interval configured by token-verifying clients, then wait at least that interval before activation. Keep the old public key published throughout the token overlap. A client with a stale set that lacks the new `kid` may reject new tokens until it refreshes; a client that has both keys can validate both generations. `JwksController.jwks` does not set an explicit cache header itself, so measure the effective header and client cache duration before activation.

## Rollback

Before retiring the old public key, use `OLD_VERSION` to restore the original private/public pair and the `dev` `kid`. Stop users-service and hold restart automation before changing the Vault version or `.env`. The original version lacks `public_key_next`, so re-add it from the retained new public PEM while the overlap Agent template is deployed. Wait for both keys and the old private/public fingerprints to match before starting users-service. If rollback returns `dev` to active signing, restart the 8 h 30 min retirement timer when the last instance again stops using the old key.

```bash
# Engage and verify the external restart hold before stopping the service.
docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml stop users-service
# Edit deployment .env: JWT_ACTIVE_KID=dev
vault kv rollback -mount=secret -version="$OLD_VERSION" tpi/identity/jwt
vault kv patch -mount=secret tpi/identity/jwt \
  "public_key_next=@$ROTATION_DIR/$NEW_KID.pem"
docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
  up -d --force-recreate vault-agent-users
# Wait for both PEMs and verify that both files exist.
docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
  exec -T vault-agent-users sh -c 'test -s /run/secrets/jwks/dev.pem && test -s "/run/secrets/jwks/'"$NEW_KID"'.pem"'
# Compare the public fingerprints derived from the private key and dev.pem.
ROLLBACK_PRIVATE_FP="$(docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
  exec -T vault-agent-users cat /run/secrets/jwt-private.pem | openssl pkey -pubout -outform DER 2>/dev/null | openssl dgst -sha256 | awk '{print $NF}')"
ROLLBACK_PUBLIC_FP="$(docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
  exec -T vault-agent-users cat /run/secrets/jwks/dev.pem | openssl pkey -pubin -outform DER 2>/dev/null | openssl dgst -sha256 | awk '{print $NF}')"
test "$ROLLBACK_PRIVATE_FP" = "$ROLLBACK_PUBLIC_FP"
grep -Fqx "JWT_ACTIVE_KID=dev" .env
docker compose -f docker-compose.yml -f docker-compose.mesh.yml -f docker-compose.vault.yml \
  up -d --force-recreate users-service
```

After the old public key has been retired, if the overlap state must be restored, first engage the restart hold and stop all users-service instances. Restore `OVERLAP_VERSION` and redeploy the overlap Agent template; verify that both public files and the new private/public fingerprint match before starting users-service with the new signer. If the old signer must then be restored, use the original-version rollback above under the same restart hold. If the new signer itself is suspected compromised, do not roll back to it; keep it inactive and follow the incident-response path. Keep all rollback files and version variables until the agreed deadline.

## How to test locally

This procedure was **not executed**. A local rehearsal uses an ephemeral dev-mode Vault with no real data and a loopback-only port. Use the repository's Vault image and tag, `hashicorp/vault:2.1.1`. Passing the exported token by environment-variable name keeps its value out of the `docker run` argument list; Docker still records container environment values, so the token is visible to users with access to `docker inspect`.

```bash
LOCAL_ROOT_TOKEN="$(openssl rand -hex 24)"
export LOCAL_ROOT_TOKEN
export VAULT_DEV_ROOT_TOKEN_ID="$LOCAL_ROOT_TOKEN"
SEED_DIR="$(mktemp -d)"
ROTATION_DIR="$(mktemp -d)"
umask 077
docker run --detach --rm --name vault-jwt-rotation-local --cap-add=IPC_LOCK \
  -p 127.0.0.1:18200:8200 \
  -e VAULT_DEV_ROOT_TOKEN_ID \
  hashicorp/vault:2.1.1 server -dev -dev-listen-address=0.0.0.0:8200
export VAULT_ADDR=http://127.0.0.1:18200
export VAULT_TOKEN="$LOCAL_ROOT_TOKEN"
vault status
vault secrets list
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$SEED_DIR/private.pem"
openssl pkey -in "$SEED_DIR/private.pem" -pubout -out "$SEED_DIR/dev.pem"
vault kv put -mount=secret tpi/identity/jwt \
  "private_key=@$SEED_DIR/private.pem" "public_key=@$SEED_DIR/dev.pem" kid=dev
OLD_VERSION="$(vault kv metadata get -format=json -mount=secret tpi/identity/jwt | jq -er '.current_version')"
NEW_KID="local-test-1"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$ROTATION_DIR/private.pem"
openssl pkey -in "$ROTATION_DIR/private.pem" -pubout -out "$ROTATION_DIR/$NEW_KID.pem"
vault kv patch -mount=secret tpi/identity/jwt "public_key_next=@$ROTATION_DIR/$NEW_KID.pem"
vault kv patch -mount=secret tpi/identity/jwt \
  "private_key=@$ROTATION_DIR/private.pem" "kid=$NEW_KID"
vault kv rollback -mount=secret -version="$OLD_VERSION" tpi/identity/jwt
docker rm -f vault-jwt-rotation-local
rm -rf -- "$SEED_DIR" "$ROTATION_DIR"
unset LOCAL_ROOT_TOKEN VAULT_DEV_ROOT_TOKEN_ID VAULT_TOKEN VAULT_ADDR OLD_VERSION NEW_KID ROTATION_DIR
```

These commands rehearse Vault KV writes and rollback only. They do not run Vault Agent or users-service; checking rendered files and JWKS requires a dedicated local Compose stack with the reviewed Agent-template and healthcheck changes. That end-to-end rehearsal was not run because it is not a lightweight Vault-only check. The local container is isolated to loopback, runs without real data, and is disposable.
