# Object storage (Garage)

## Presigned URLs behind TLS termination

The storage layer and platform edge derive the Garage origin from `MESH_ADDRESS`, so the rewrite matches the origin used to sign browser URLs. The edge rewrites presigned URLs in API responses to same-origin `/_s3` links. If a TLS-terminating proxy sits in front of the edge, it must overwrite `X-Forwarded-Proto` with the original request scheme. The edge uses that value when it is `https`; otherwise, it uses the scheme it sees locally.

Files (profile photos today) live in [Garage](https://garagehq.deuxfleurs.fr/), an S3-compatible
object store, not in a database. `docker-compose.storage.yml` adds it to the server.

| | |
|---|---|
| Image | `dxflrs/garage:v2.3.0`, one node, `replication_factor = 1`, sqlite metadata, `metadata_fsync`/`data_fsync` on |
| Config | `garage/garage.toml` (no secrets) |
| S3 API | `garage:3900` inside Docker, `http://tpi-plataforma.tail767776.ts.net:3900` on the tailnet |
| Admin API | `:3903`, never published: use `docker compose exec garage /garage ...` |
| Volumes | `garage-meta`, `garage-data`: the only copy of every file. Never `down -v` |
| Buckets | declared in `registry/storage.yml`, applied by `scripts/garage-provision.sh` |

## How a file travels

The browser never sends the file through nginx (`client_max_body_size 2m`) or the gateway:

1. The front asks its micro for an upload URL (`POST /api/users/me/avatar/upload-url`). The key
   it signs is always under `pending/`, never the final `avatars/` key.
2. The micro checks type and size and answers a **presigned PUT** URL valid for 1 minute.
3. The browser `PUT`s the bytes straight to `:3900` with that URL, using `fetch`, so no cookies
   and no `Authorization` header are sent. Garage rejects a request that carries two signatures.
4. The front confirms (`PUT /api/users/me/avatar`). The micro checks the object with `HEAD`,
   **promotes** it (copies `pending/...` to `avatars/...`, then deletes the pending object) and
   deletes the previous avatar. Promoting out of `pending/` before the presigned URL expires means
   a re-upload to that same URL afterward can only recreate an abandoned `pending/` object — it
   can never reach the live avatar again, which now lives at a different key.
5. Reads return a presigned GET URL valid for 1 hour.
6. Whatever is left under `pending/` without a confirm — an abandoned upload, a crash mid-flow —
   expires after a day through the bucket's own lifecycle rule (step 6 of the deploy, below).
   No sweep job to write or schedule.

**Two endpoints.** users-service runs in a plain container, which cannot resolve MagicDNS. Its
`HEAD`/`DELETE` calls therefore go to `http://garage:3900` (`S3_ENDPOINT`). The URLs it hands to
browsers are signed for `http://<MESH_ADDRESS>:3900` (`S3_PUBLIC_ENDPOINT`). Signing makes no
network call, and Garage checks the signature against the `Host` the browser uses. The platform edge
rewrites that origin to its own `/_s3` in every JSON body it proxies, so a browser outside the mesh
uploads and downloads same-origin; a local front does the same in its own edge
([below](#files-from-a-local-front)).

The users-service content-addressed assets API is enabled by default in the platform compose file
with `ASSETS_ENABLED=true` and uses the existing `users-assets` bucket via `S3_ASSETS_BUCKET`.
Override `ASSETS_ENABLED=false` to disable it. The presigned asset PUT URL is for a caller outside
the users-service container, so the storage override sets `ASSETS_UPLOAD_ENDPOINT` to the same
tailnet Garage address used by `S3_PUBLIC_ENDPOINT`; override it only when asset callers need a
different reachable address. Garage credentials continue to come from the existing Vault-rendered
config tree and are not set in compose.

Enabling the API does not make the feature ready for callers by itself. The gateway must first
configure a dedicated route for `/api/users/public/assets/**` with the timeout and protections
tracked in [tpi-api-gateway#38](https://github.com/2026-P4-BE/tpi-api-gateway/issues/38).
`config/api-gateway.env` sets `GATEWAY_ASSETS_TIMEOUT=24s` as the deadline until response headers for `/api/users/public/assets/**`, below the global `GATEWAY_TIMEOUT=25s` and nginx's `proxy_read_timeout=30s`; it takes effect from the gateway release after 2.0.0 and is ignored by earlier releases.
The `users.assets.write` service scope
is a separate prerequisite handled outside this change. Do not grant or seed that scope as part of
this deployment setting.

## Files from a local front

A dev front built by the `local-front-through-tailscale-mesh` skill talks to the platform over the
mesh, but the browser on the dev's PC is not on the tailnet: it does not resolve
`tpi-plataforma.tail767776.ts.net`, and the bucket CORS admits only the platform origin. The front's
edge closes the gap:

- In the JSON answers of `/api/`, it rewrites the origin `http://tpi-plataforma.tail767776.ts.net:3900`
  to `<page origin>/_s3` (`sub_filter`), leaving the path and the query untouched.
- `location /_s3/` forwards to Garage through the sidecar (`tcp:3900`) with
  `Host: tpi-plataforma.tail767776.ts.net:3900` — the exact host the URL was signed with — and passes
  the path after the prefix, encoded as it arrived, and the query untouched: SigV4 covers the host,
  the encoded path and the query. It allows `GET`, `HEAD` and `PUT` only, strips `Cookie`,
  `Authorization`, `Origin` and `Referer`, does not log the query, and caps the body at 128 MiB (the
  API locations stay at 2 MiB).

The browser talks to a single origin, so no CORS is involved for the local front. The rule is
generic: it carries no bucket or service name, so it serves every micro and variant — all of them
sign the same host. Open the front at its loopback port (`http://localhost:<LOCAL_PORT>`), never at
the dev server's `4200`: only the edge carries the rewrite and `/_s3/`. The PUT is signed for 60 s
and the GET for 1 h, and the PUT `Content-Type` must be the signed one.

The front's tailnet node (`tag:frontend-edge`) reaches `tag:plataforma` on `tcp:80` and `tcp:3900`;
its connectivity test checks that `:8080`, `:8761`, `:9092` and `:3903` (Garage admin) stay denied.

From the dev's PC, outside Tailscale:

```bash
H=localhost:<LOCAL_PORT>
curl -i "$H/_s3/"                    # 403 with Garage's XML: the edge reached Garage, anonymous is refused
curl -i "$H/api/course/public/ping"  # still 200
```

| See | Think |
|---|---|
| `ERR_NAME_NOT_RESOLVED` | the URL was not rewritten: open the front at `http://localhost:<LOCAL_PORT>`, not at `:4200` |
| Timeout or `504` on `/_s3/` | the sidecar does not reach Garage `:3900` (ACL or `tailscale serve`) |
| `403 SignatureDoesNotMatch` | the `Content-Type` differs from the signed one, the URL was altered, or it expired |
| `413` | the body exceeds 128 MiB |

## Isolation between buckets

- Each micro has its own Garage credential, named after its `serviceId`. That credential has read
  and write on **its own buckets only**: Garage enforces it, not a convention.
- A micro that needs another micro's file asks the owner's API and gets a presigned URL, never
  a credential. For example, `GET /api/users/profile/{id}` returns `avatar_url`.
- A real cross-service need is an explicit, scoped `grants` entry in `registry/storage.yml`.
  It never widens the owner's credential.
- `owner` (change bucket settings such as CORS) belongs only to `tpi-admin`, the operators'
  credential. No code uses it.
- **Every bucket has a quota.** It is a safety net against a bug or a test uploading in a loop,
  and `storage_plan.py` rejects a bucket without one.

## `tailscale-serve` and the layer order

Compose replaces a list such as `command:` instead of merging it. Each layer that publishes a
port therefore repeats every line of the previous one. The storage layer:

- carries the notifications layer's lines (`:80`, `:8761`, `:9092`, `:8025`) plus `:3900`;
- **must be the last file** in `COMPOSE_FILE`.

Loaded without notifications, `:8025` points at a Mailpit that does not exist. The only supported
order is the server's:

```
COMPOSE_FILE=docker-compose.yml:docker-compose.mesh.yml:docker-compose.vault.yml:docker-compose.notifications.yml:docker-compose.storage.yml
```

## Deploy on the server

Run every command on `sv-tpi`, from the repo folder. Steps 4 to 6 need an operator session, and
the host is not on the tailnet, so the Vault CLI runs inside the `tailscale` container's namespace.

### 1. Secrets and start

`openssl` generates the values inside the command, so they never land in the shell history:

```bash
git pull
echo >> .env                      # in case .env does not end with a newline
{
  echo "GARAGE_RPC_SECRET=$(openssl rand -hex 32)"
  echo "GARAGE_ADMIN_TOKEN=$(openssl rand -base64 32)"
  echo "GARAGE_METRICS_TOKEN=$(openssl rand -base64 32)"
} >> .env
# Edit .env: remove the empty GARAGE_* lines copied from .env.server.example, if any, and append
# :docker-compose.storage.yml at the end of COMPOSE_FILE.
docker compose up -d
docker compose up -d --force-recreate --no-deps tailscale-serve
docker compose ps garage          # healthy
```

### 2. Layout (once)

A new Garage refuses every write until it knows how much space it may use:

```bash
garage() { docker compose exec -T -e RUST_LOG=warn garage /garage "$@"; }
ID="$(garage node id -q | cut -d@ -f1)"
garage layout assign -z tpi -c 20G "$ID"
garage layout apply --version 1
garage status                     # the node now shows its capacity
```

`-c` is the node's share for placing data, not a hard cap: the hard caps are the bucket quotas.

### 3. Buckets, credentials and permissions

```bash
./scripts/garage-provision.sh
```

This creates one credential per bucket owner (and grantee) plus `tpi-admin`, and every bucket
declared in `registry/storage.yml` with its quota, granting read and write to its owner and owner
to `tpi-admin`. Today that is `users-avatars` (3 GiB, `users-service`), `users-assets`
(5 GiB, `users-service`), `users-privacy-exports` (1 GiB), `users-privacy-evidence` (512 MiB) and
`users-privacy-ledger` (1.5 GiB), all `users-service`, `course-materials` (7 GiB, `course-service`)
and `community-attachments` (2 GiB, `community-service`) — all test-mode
allocations, raised on request. It is safe to re-run.
It never prints a secret, and it only adds: to revoke a permission removed from
`registry/storage.yml`, run `garage bucket deny ...` by hand.

### 4. Credentials into Vault

```bash
set -a; . ./.env; set +a
export VAULT_DOCKER_NETWORK=container:tailscale
. scripts/lib/vault.sh
vault_login                        # operator user and password

# Pipes a Garage credential into a Vault path without printing it.
store_key() {
  local info id secret
  info="$(docker compose exec -T -e RUST_LOG=warn garage /garage key info --show-secret "$1")"
  id="$(sed -n 's/^Key ID: *//p' <<<"$info" | tr -d '\r')"
  secret="$(sed -n 's/^Secret key: *//p' <<<"$info" | tr -d '\r')"
  [ -n "$id" ] && [ -n "$secret" ] || { echo "no credential '$1' in Garage: run step 3" >&2; return 1; }
  printf '{"access_key":"%s","secret_key":"%s"}' "$id" "$secret" \
    | vault_cli kv put -mount=secret "$2" - >/dev/null && echo "stored: $2"
}
store_key users-service tpi/identity/storage-users
store_key tpi-admin     tpi/identity/garage-admin
```

### 5. Policy and Agent

```bash
./scripts/vault-apply-policies.sh                   # identity-users can now read storage-users
docker compose up -d --force-recreate vault-agent-users
docker compose exec vault-agent-users ls /run/secrets/config   # s3-access-key, s3-secret-key
```

### 6. CORS and the pending/ expiration rule (with `tpi-admin`)

The web is served on `:80` and Garage on `:3900`. A different port is a different origin, so the
platform front's browser needs CORS. A local front is exempt: its edge serves `/api/` and `/_s3/`
from the page's own origin ([above](#files-from-a-local-front)), so it needs no origin here. Uploads
also land under a `pending/` prefix (`docs/storage.md`'s flow, below) before the owner promotes
a confirmed one (users-service to `avatars/`, community-service to `attachments/`): a lifecycle rule expires whatever is left under `pending/` after a
day, so an upload nobody ever confirms does not sit there forever.

```bash
cat > /tmp/cors.json <<'EOF'
{"CORSRules": [{
  "AllowedOrigins": ["http://tpi-plataforma.tail767776.ts.net"],
  "AllowedMethods": ["GET", "PUT", "HEAD"],
  "AllowedHeaders": ["*"],
  "ExposeHeaders": ["ETag"],
  "MaxAgeSeconds": 3600
}]}
EOF
cat > /tmp/lifecycle.json <<'EOF'
{"Rules": [{
  "ID": "expire-pending-uploads",
  "Status": "Enabled",
  "Filter": {"Prefix": "pending/"},
  "Expiration": {"Days": 1}
}]}
EOF
export AWS_ACCESS_KEY_ID="$(vault_cli kv get -mount=secret -field=access_key tpi/identity/garage-admin)"
export AWS_SECRET_ACCESS_KEY="$(vault_cli kv get -mount=secret -field=secret_key tpi/identity/garage-admin)"
for bucket in users-avatars community-attachments; do
  docker run --rm --network tpi-plataforma_tpi-users \
    -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_DEFAULT_REGION=garage \
    -v /tmp/cors.json:/cors.json:ro amazon/aws-cli:2.27.0 \
    --endpoint-url http://garage:3900 \
    s3api put-bucket-cors --bucket "$bucket" --cors-configuration file:///cors.json
  docker run --rm --network tpi-plataforma_tpi-users \
    -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_DEFAULT_REGION=garage \
    -v /tmp/lifecycle.json:/lifecycle.json:ro amazon/aws-cli:2.27.0 \
    --endpoint-url http://garage:3900 \
    s3api put-bucket-lifecycle-configuration --bucket "$bucket" --lifecycle-configuration file:///lifecycle.json
done
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; rm /tmp/cors.json /tmp/lifecycle.json
```

Garage's lifecycle support only covers `Expiration`/`AbortIncompleteMultipartUpload` through a
`Filter.Prefix` (never the deprecated top-level `Prefix`); that is exactly what this needs.

`users-assets` takes CORS too, but read-only and with the dev front as a second origin; it gets no
lifecycle rule (its objects are immutable and addressed by hash). One rule per origin: Garage echoes
the whole `AllowedOrigins` list of a matching rule, and a browser only accepts a single origin (or
`*`):

```bash
cat > /tmp/cors-assets.json <<'EOF'
{"CORSRules": [
  {"AllowedOrigins": ["http://tpi-plataforma.tail767776.ts.net"],
   "AllowedMethods": ["GET", "HEAD"], "AllowedHeaders": ["*"],
   "ExposeHeaders": ["ETag"], "MaxAgeSeconds": 3600},
  {"AllowedOrigins": ["http://localhost:4200"],
   "AllowedMethods": ["GET", "HEAD"], "AllowedHeaders": ["*"],
   "ExposeHeaders": ["ETag"], "MaxAgeSeconds": 3600}
]}
EOF
docker run --rm --network tpi-plataforma_tpi-users \
  -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_DEFAULT_REGION=garage \
  -v /tmp/cors-assets.json:/cors.json:ro amazon/aws-cli:2.27.0 \
  --endpoint-url http://garage:3900 \
  s3api put-bucket-cors --bucket users-assets --cors-configuration file:///cors.json
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; rm /tmp/cors-assets.json
```

### Privacy buckets: expiry and the ledger

`users-privacy-exports` and `users-privacy-evidence` get a lifecycle rule too. The rules are the
`expire` entries of `registry/storage.yml`; the quotas add up to the 20G layout (17 GiB of the other
buckets, then 1 + 0.5 + 1.5 GiB) and are caps, not reservations.

On a local Garage `scripts/garage-seed.sh provision` applies them. On the server, apply them with the
admin credential, one file per bucket (the paths below are the ones the commands read):

```bash
cat > /tmp/lifecycle-users-privacy-exports.json <<'EOT'
{"Rules": [{"ID": "expire-all", "Status": "Enabled", "Filter": {"Prefix": ""}, "Expiration": {"Days": 7}}]}
EOT
cat > /tmp/lifecycle-users-privacy-evidence.json <<'EOT'
{"Rules": [{"ID": "expire-pending", "Status": "Enabled", "Filter": {"Prefix": "pending/"}, "Expiration": {"Days": 1}}]}
EOT
export AWS_ACCESS_KEY_ID="$(vault_cli kv get -mount=secret -field=access_key tpi/identity/garage-admin)"
export AWS_SECRET_ACCESS_KEY="$(vault_cli kv get -mount=secret -field=secret_key tpi/identity/garage-admin)"
for bucket in users-privacy-exports users-privacy-evidence; do
  docker run --rm --network tpi-plataforma_tpi-users     -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_DEFAULT_REGION=garage     -v /tmp/lifecycle-$bucket.json:/lifecycle.json:ro amazon/aws-cli:2.27.0     --endpoint-url http://garage:3900     s3api put-bucket-lifecycle-configuration --bucket "$bucket" --lifecycle-configuration file:///lifecycle.json
  # verify: prints the rule Garage stored (Days 7 for exports, Prefix pending/ and Days 1 for evidence)
  docker run --rm --network tpi-plataforma_tpi-users     -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_DEFAULT_REGION=garage     amazon/aws-cli:2.27.0 --endpoint-url http://garage:3900     s3api get-bucket-lifecycle-configuration --bucket "$bucket"
done
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; rm /tmp/lifecycle-users-privacy-*.json
```

- **Exports** expire 7 days after upload, whatever happened to them. users-service's `ExportCleanupJob`
  deletes downloaded or expired exports earlier; the rule is the backstop if the job is down.
- **Evidence**: only what stays under `pending/` for a day expires. Confirmed evidence moves out of
  `pending/` and is kept until the request's retention ends, when users-service deletes it.
- **Ledger**: no expiry. `users-privacy-ledger` copies every erasure so it survives a restore of the
  MySQL database. That only holds if the ledger is not lost with the database, and today **Garage
  runs on the same node and disk as MySQL**: a node loss takes both. The ledger needs its own
  backup outside this node (an encrypted off-host copy of the bucket on its own schedule and
  retention, separate from the MySQL backup), and the restore runbook must say which copy is
  authoritative. Until that backup exists the ledger protects against a bad database restore, not
  against losing the server.

### 7. Tailnet ACL (request to Identity)

The ACL is not in this repo, and Identity maintains it. Send this request:

> Please add port `3900` to the existing ACL rules that reach `tag:plataforma`: the rule for the
> micros (`tag:microservicio`) and the rule for people (members who use the web on `:80`). It is
> Garage's S3 API, published through `tailscale serve` on the `tpi-plataforma` node. No new tag
> and no new auth key are needed. Port `3903` stays closed: it is not even published.

### 8. users-service

Bump `USERS_IMAGE` in `.env` to the first tpi-users release with the avatar endpoints, then:

```bash
docker compose up -d users-service
```

It reads `/run/secrets/config/s3-*` at startup. If you seed or rotate the credential later,
recreate it again.

## Verification checklist

```bash
docker compose ps garage                                    # healthy
docker compose exec tailscale tailscale --socket=/var/run/tailscale/tailscaled.sock serve status
# lists :80, :8761, :9092, :8025 and :3900
garage bucket info users-avatars                            # quota 3 GiB, RW users-service, RWO tpi-admin
garage bucket info users-assets                             # quota 5 GiB, RW users-service, RWO tpi-admin
garage bucket info course-materials                         # quota 7 GiB, RW course-service, RWO tpi-admin
garage bucket info community-attachments                    # quota 2 GiB, RW community-service, RWO tpi-admin
garage bucket info users-privacy-exports                    # quota 1 GiB, RW users-service, RWO tpi-admin
garage bucket info users-privacy-evidence                   # quota 512 MiB, RW users-service, RWO tpi-admin
garage bucket info users-privacy-ledger                     # quota 1.5 GiB, RW users-service, RWO tpi-admin
docker run --rm --network tpi-plataforma_tpi-users -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY \
  -e AWS_DEFAULT_REGION=garage amazon/aws-cli:2.27.0 --endpoint-url http://garage:3900 \
  s3api get-bucket-lifecycle-configuration --bucket users-avatars   # expire-pending-uploads, 1 day
```

From a machine on the tailnet:

```bash
H=tpi-plataforma.tail767776.ts.net
curl -s -o /dev/null -w '%{http_code}\n' http://$H:3900/              # 403: Garage answers, anonymous is refused
curl -s -i -X OPTIONS http://$H:3900/users-avatars/x \
  -H 'Origin: http://tpi-plataforma.tail767776.ts.net' \
  -H 'Access-Control-Request-Method: PUT' | grep -i access-control-allow-origin
curl -s -m 5 http://$H:3903/ || echo "3903 closed (expected)"
```

Then log in on the web and upload a photo on the profile page. `GET /api/users/me` should now
return an `avatar_url`. A timeout on `:3900` means the ACL or `tailscale serve`. A `403` on the
browser's `PUT` means the URL was signed for another host (`S3_PUBLIC_ENDPOINT`) or the
`Content-Type` differs from the signed one.

## Local development

To run a Garage on your PC and point users-service at it, start from the repo root:

```bash
docker run -d --name garage -p 3900:3900 \
  -e GARAGE_RPC_SECRET="$(openssl rand -hex 32)" -e GARAGE_ADMIN_TOKEN=dev -e GARAGE_METRICS_TOKEN=dev \
  -v "$PWD/garage/garage.toml:/etc/garage.toml:ro" dxflrs/garage:v2.3.0
garage() { MSYS_NO_PATHCONV=1 docker exec -e RUST_LOG=warn garage /garage "$@"; }
garage layout assign -z dev -c 1G "$(garage node id -q | cut -d@ -f1)" && garage layout apply --version 1
garage bucket create users-avatars
garage key create users-service                  # prints Key ID and Secret key
garage bucket allow --read --write --owner users-avatars --key users-service
```

The local key also gets `owner`, which is fine on your PC only, so it can set CORS for the dev
front (`ng serve` on `http://localhost:4200`). Run this with that key in
`AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`, and with the CORS JSON from step 6 saved as
`cors.json`, its origin changed to `http://localhost:4200`:

```bash
MSYS_NO_PATHCONV=1 docker run --rm --network host -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY \
  -e AWS_DEFAULT_REGION=garage -v "$PWD/cors.json:/cors.json:ro" amazon/aws-cli:2.27.0 \
  --endpoint-url http://localhost:3900 s3api put-bucket-cors --bucket users-avatars \
  --cors-configuration file:///cors.json
```

Then start users-service with:

```
S3_ENDPOINT=http://localhost:3900      # S3_PUBLIC_ENDPOINT defaults to the same value
S3_ACCESS_KEY=GK...
S3_SECRET_KEY=...
```

Without those two keys users-service still starts, and its avatar endpoints answer `503`.

## Teams

Identity provisions each team's bucket and key from `registry/storage.yml`
(`scripts/garage-provision.sh`) and patches `S3_ACCESS_KEY` and `S3_SECRET_KEY` into
`secret/tpi/<team>/env`. The bucket belongs to the micro (`course-materials` for Courses,
`community-attachments` for Community, `users-avatars` for users-service).

- With `--vault`: nothing to copy. The Agent renders both fields into `app.env`, and
  `team/docker-compose.vault.yml` resets the same environment variables so an empty `.env` cannot
  shadow them.
- Without `--vault`: the two values go in `.tpi/platform/.env`; the template forwards them.

`up.sh` sets the endpoints per mode: `S3_ENDPOINT` and `S3_PUBLIC_ENDPOINT` point at
`http://garage:3900` in `local` (the local platform needs the storage layer) and at
`http://tpi-plataforma.tail767776.ts.net:3900` in `mesh`; the ACL lets micros and members through
`tag:plataforma:3900`.

## Pending improvements

- **Garage secrets in Vault.** Read them with `GARAGE_*_FILE` instead of `.env`.
- **Browser cache for avatars.** Every response signs a new GET URL, so browsers never cache
  avatars. Keys are immutable, so signing with the time truncated to a window (for example, 30
  minutes) would make the URL identical within that window.
- **Resize to 512 px in the browser** before uploading.
