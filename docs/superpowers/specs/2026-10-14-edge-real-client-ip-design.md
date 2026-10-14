# Edge real client IP: the visitor's address must reach the gateway and users-service

Date: 2026-10-14 · Status: draft, pending confirmation of the server topology (section 7) · Owner: Identity team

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
set_real_ip_from 172.16.0.0/12;
real_ip_header CF-Connecting-IP;
```

With the real-IP module, when the connection comes from a trusted range nginx replaces `$remote_addr` with
the address in the header. `proxy-common.inc` already forwards `$remote_addr` as `X-Real-IP` and appends it to
`X-Forwarded-For`, so no other line changes.

Why `CF-Connecting-IP`: Cloudflare is in front of the public site and sets it, and a proxy hop keeps unknown
headers as they are, while `X-Forwarded-For` is rewritten by each hop. Why `172.16.0.0/12`: it is the Docker
range, and the same default that users-service (`app.client-ip.trusted-proxies`) and the gateway trust, so the
three layers agree on which hops may speak for a client.

### 3.1 Behaviour

| Connection from | Header | `X-Real-IP` upstream |
|---|---|---|
| Docker range | valid address | the header's address |
| Docker range | absent or malformed | the connection address (as today) |
| Anywhere else | any | the connection address (header ignored) |

## 4. Decisions

- **D1. Header, not `X-Forwarded-For`.** With `real_ip_recursive`, `X-Forwarded-For` would stop at the first
  untrusted hop; if a hop in the chain appends a public address that is not the visitor's (a proxy, a tunnel),
  that address is recorded instead. `CF-Connecting-IP` crosses the hops intact. Revisit if the topology in
  section 7 turns out not to include Cloudflare.
- **D2. Trust the Docker range, not Cloudflare's ranges.** The edge is never reached by Cloudflare directly:
  there is at least one hop of ours in between (on the server, `tailscale serve` runs in the Docker
  network and `nginx` publishes no port). Listing Cloudflare's ranges would trust nothing that ever connects.
- **D3. Accepted limit.** Anything that reaches the edge through the Docker range can set the address,
  including a node of the tailnet (`docs/mesh.md`, port 80). That lets a team member pick the location and
  dodge a per-IP limit; it does not give access to anything. Closing it needs the hop to strip or overwrite the
  header, which belongs to whoever runs that hop (section 7).
- **D4. No change in users-service or the gateway.** Both already trust `X-Real-IP` from the Docker range.

## 5. Verification

`nginx/test/real-ip-edge.sh` (Docker, run by `scripts/ci-verify.sh` when a daemon exists) starts the edge and
an echo upstream and sends requests from a container on a network inside `172.16.0.0/12` and from one outside
it:

- trusted network, valid header: `X-Real-IP` and `X-Forwarded-For` carry the visitor's address (IPv4 and IPv6).
- trusted network, no header or a malformed one: the connection address is kept.
- network outside the range, with the header: the header is ignored in both `X-Real-IP` and `X-Forwarded-For`.

`nginx/test/variant-edge.sh` keeps passing unchanged, which covers the "same headers upstream" requirement.

## 6. Rollout and the DB-IP file

The edge is a configuration file mounted into the `nginx` container: apply it with a restart of that
container. It affects every team at once, so it merges to `develop` first and goes to the server with the
next release.

After it, a login from a public address should show that address in `GET /api/users/auth/sessions`. The
location also needs users-service to hold the DB-IP file. Nothing in `main` of users-service or in this
compose prevents it: the image runs as `nonroot` (uid 65532) and `/app` belongs to that user, so the default
`geo-data/dbip-city-lite.mmdb` is writable (checked on the `distroless/java21` base with the same `WORKDIR`),
and the downloader creates the missing folders. It needs outbound HTTPS to `download.db-ip.com`, and the
file is downloaded again whenever the container is recreated, since no volume is mounted. What remains is to
see it work on the first deployment: the users-service log shows `GEO_UPDATED` once the file is in place, or
`GEO_UPDATE_FAILED` with the cause.

## 7. Open question for the server owner

How does traffic from Cloudflare reach the edge? Only the last hop is visible in this repo (`tailscale serve`
to `nginx:3000`). The design assumes that Cloudflare's `CF-Connecting-IP` survives every hop between it and the
edge. If some hop drops or rewrites it, the address stays private and this change has no effect (it fails
safe: today's behaviour). If it turns out that the public site is not behind Cloudflare, D1 changes to the
header that hop sets, with the trusted range narrowed to that hop.
