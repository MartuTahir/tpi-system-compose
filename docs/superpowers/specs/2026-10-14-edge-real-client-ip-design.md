# Edge real client IP: the visitor's address must reach the gateway and users-service

Date: 2026-10-14 · Status: revision 2 (trust narrowed to the edge gateway after the server check, see 4 and 7) · Owner: Identity team

## 1. Problem

Behind the platform edge, every request looks like it comes from a Docker address. In production
`GET /api/users/auth/sessions` returns `"ip_address": "172.25.0.1"` for a visitor who logged in from the
public site (issue #228). The edge sets `X-Real-IP` and `X-Forwarded-For` from `$remote_addr`, which is the
address of whoever opened the connection to nginx (a sidecar or a proxy), not the visitor's.

Effects:

- users-service cannot resolve a location: DB-IP does not know private addresses, so country and city are
  empty in the active sessions and the access history.
- The access history of every user shows the same private address.
- The gateway's per-IP limits (`/auth/**`, registration, invitations) are shared by all visitors, because
  they all look like one address.

## 2. Goal

> The address recorded for a request is the visitor's, and a client that talks to the edge directly cannot
> choose it.

Nothing else changes: same headers sent upstream, same routes, same timeouts. For traffic that carries no
`CF-Connecting-IP` the behaviour is byte-for-byte what it is today.

Out of scope: the DB-IP database download (a users-service configuration matter, see 6), restricting who can
reach the edge, and any change in users-service or the gateway.

## 3. Design

In the `server` block of `nginx/default.conf.template`:

```
set_real_ip_from 172.25.0.1;
real_ip_header CF-Connecting-IP;
```

With the real-IP module, when the connection comes from the trusted address nginx replaces `$remote_addr` with
the address in the header. `proxy-common.inc` already forwards `$remote_addr` as `X-Real-IP` and appends it to
`X-Forwarded-For`, so no other line changes.

`172.25.0.1` is the gateway of the `tpi-edge` network. On the server, ingress is `cloudflared` as a host service
mapping the public name to `http://127.0.0.1:3000`; a connection from the host to a published port reaches nginx
from that gateway. The edge network is pinned in `docker-compose.mesh.yml` (subnet `172.25.0.0/16`, gateway
`172.25.0.1`), so the address does not depend on what Docker picks when the network is created.

Why `CF-Connecting-IP`: Cloudflare sets it, and the tunnel and every proxy hop keep it as it is, while
`X-Forwarded-For` is rewritten by each hop. It was seen in 7 of 7 requests captured on the server, always equal to
the first `X-Forwarded-For` entry.

### 3.1 Behaviour

| Connection from | Header | `X-Real-IP` upstream |
|---|---|---|
| The edge gateway | valid address (IPv4 or IPv6) | the header's address |
| The edge gateway | absent or malformed | the connection address (as today) |
| Any other peer, in the Docker range or not | any | the connection address (header ignored) |

Seen in the module's behaviour: a comma list inside one header field selects the last address, while two
separate header fields select the first. The raw `CF-Connecting-IP` is still forwarded unchanged upstream, even
when it was ignored or malformed, so nothing downstream should read that header directly: `X-Real-IP` is the
value to use.

## 4. Decisions

- **D1. Header, not `X-Forwarded-For`.** With `real_ip_recursive`, `X-Forwarded-For` would stop at the first
  untrusted hop; if a hop in the chain appends a public address that is not the visitor's (a proxy, a tunnel),
  that address is recorded instead. `CF-Connecting-IP` crosses the hops intact. Revisit if the topology in
  section 7 turns out not to include Cloudflare.
- **D2. Trust the gateway only, not the Docker range.** The first revision trusted `172.16.0.0/12`, which also
  holds the Tailscale container and every other container on the edge network: any of them could send a forged
  `CF-Connecting-IP` and choose the stored session address and the rate-limit bucket (reproduced in review of
  this PR). The only legitimate peer is the gateway, where `cloudflared` connects from, so it is the only one
  trusted. Cloudflare's own ranges are not listed: Cloudflare never connects to nginx directly.
- **D3. Remaining limit.** Whatever runs on the host and connects to `127.0.0.1:3000` is the gateway for nginx,
  so a process on the host (not a container, not the tailnet) can still set the address. That is the same
  trust the host already has over the stack.
- **D4. No change in users-service or the gateway.** Both already trust `X-Real-IP` from the Docker range.

## 5. Verification

`nginx/test/real-ip-edge.sh` (Docker, run by `scripts/ci-verify.sh` when a daemon exists) starts the edge and
an echo upstream. The template trusts the production gateway, which a test network cannot have, so the script
swaps that one address for a fixed one on a throwaway network (and fails if the template does not trust exactly
one address). It then sends requests from:

- the trusted peer, with a valid header: `X-Real-IP` and `X-Forwarded-For` carry the visitor's address (IPv4 and IPv6).
- the trusted peer, with no header or a malformed one: the connection address is kept.
- another container on the same network and in the same `/12`, with a forged header: its own address is kept
  in `X-Real-IP` and in `X-Forwarded-For`.
- a network outside the Docker ranges, with the header: the header is ignored.

`nginx/test/variant-edge.sh` keeps passing unchanged, which covers the "same headers upstream" requirement.

## 6. Rollout and the DB-IP file

The edge is a configuration file mounted into the `nginx` container: apply it with a restart of that
container. It affects every team at once, so it merges to `develop` first and goes to the server with the
next release. Pinning the network changes its definition, so Compose recreates `tpi-plataforma_tpi-edge`
on the next `up`: the containers on it are stopped and started again, and the subnet it already has on the
server must be `172.25.0.0/16` (it is, per the server check), otherwise the change is a no-op for the gateway.

After it, a login from a public address should show that address in `GET /api/users/auth/sessions`. The
location also needs users-service to hold the DB-IP file. Nothing in `main` of users-service or in this
compose prevents it: the image runs as `nonroot` (uid 65532) and `/app` belongs to that user, so the default
`geo-data/dbip-city-lite.mmdb` is writable (checked on the `distroless/java21` base with the same `WORKDIR`),
and the downloader creates the missing folders. It needs outbound HTTPS to `download.db-ip.com`, and the
file is downloaded again whenever the container is recreated, since no volume is mounted. What remains is to
see it work on the first deployment: the users-service log shows `GEO_UPDATED` once the file is in place, or
`GEO_UPDATE_FAILED` with the cause.

## 7. Server topology (confirmed)

Checked read-only on the server: ingress is `cloudflared` as a host systemd service, mapping the public name to
`http://127.0.0.1:3000`; nginx sees `172.25.0.1`, the gateway of `tpi-plataforma_tpi-edge`, as the peer. A
60-second capture showed `CF-Connecting-IP` and `CF-Ray` in 7 of 7 requests. If the ingress ever moves (another
tunnel, a proxy in front), the trusted address and this section change with it.

After deploying, a fresh login is needed to confirm the stored address: existing sessions are not recalculated.
