# Variant routing: several backend versions of the same micro, selected by the caller

Date: 2026-10-04 · Status: revision 4 (cookie endpoint on the platform edge, custom-header guard, see 3.2 and 6) · Owner: Identity team

## 1. Problem

Two instances of the same micro that register with the same `serviceId` are split at random by the
gateway (Spring Cloud LoadBalancer, round-robin). So today only one version of a micro can be tested
at a time: a developer who runs a test build next to the stable one gets a mix of both. Teams also
cannot point their own front (local or on the server) at their own backend while everyone else keeps
using the stable one.

## 2. Goal

> A developer runs a variant of an already onboarded micro, selects it from their front, and only
> their traffic reaches it. Everyone else, and every request without a selector, keeps hitting the
> stable instance exactly as today.

Hard requirement from the owner: **nothing that works today may change** while the feature is off, and
the stable path must stay identical while it is on. The single allowed difference when on is listed in 3.3.

Out of scope: onboarding (a variant of a micro already in `registry/services.yml` needs no registry
entry, issue or PR), authorisation by role, any change to the stable resilience model, and variants of
`users-service` in v1 (it issues tokens and cookies and writes sessions; see D5).

## 3. Design

A request carries `X-Tpi-Variant: <hint>[,<hint>...]`. **One grammar everywhere** (nginx and gateway):
1 to 5 hints separated by a comma with no spaces, each hint `[a-z0-9]` with inner hyphens, 1 to 24
characters, no leading or trailing hyphen, lower case. An instance declares `metadata.hint` in Eureka with
the same grammar (an instance may declare several).

### 3.1 Selection rules (per hop, in the gateway)

1. Hints are evaluated in request order; the first hint that matches at least one instance wins and
   only the instances carrying it are candidates (round-robin among them).
2. If no hint matches, only instances **without** a hint (stable) are candidates.
3. Without a valid header, only stable instances are candidates: a variant never receives traffic from a
   request that carries no hint.
4. An instance may declare several hints; it matches when any of them is in the request list.
5. A service with only hinted instances and no match answers 503 (it never leaks a variant).
6. For a request that carried a valid hint, the gateway answers `X-Tpi-Served-By: <instance-id>` with the
   instance chosen for the **first** hop. Later hops are visible only in the micros' own logs.
7. A hint is accepted only if it is on the gateway allowlist `GATEWAY_VARIANTS_HINTS` (D1). An instance
   whose hint is not on the list is neither stable nor variant: it is ignored and logged.

Matching is exact and case-sensitive. A micro without variants (C in a chain) falls back to its stable
instance; to keep the network alive across hops it forwards `X-Tpi-Variant` on its outbound calls. A micro
that does not forward it breaks the chain at that hop and the rest runs against stable.

Cache windows: a new variant is invisible until the Eureka fetch and the LoadBalancer cache expire, and a
killed variant that did not deregister keeps being selected until Eureka evicts it. During that window a
hinted request gets 503 or a connection error; it does **not** fall to stable. (Only "stopped and evicted"
was tested; see §8.)

### 3.2 Components and where each change lives

| Where | Change | Evidence |
|---|---|---|
| `tpi-api-gateway` | `VariantServiceInstanceListSupplier`, registered per LoadBalancer child context with `@LoadBalancerClients` (no `@Configuration` in the scanned package). Flag `gateway.variants.enabled`, default **false**. | W1, W2 |
| `tpi-api-gateway` | **Header filter**: a `GlobalFilter` ordered before the load-balancer filter that removes `X-Tpi-Variant` on routes that are not lanes and, on the lane, removes it unless it matches the full grammar (the lane predicate uses the same regex). This makes the lane and the supplier read the same value (review F1) and keeps `jwks` and any non-lane route on stable. | **not built yet** |
| `tpi-api-gateway` | **Route lanes**: with the flag on, each allowlisted service gets a second route `allowlist-<svc>-variant` (order -1; predicate `Path` plus `VariantLane`, a custom predicate that enters the lane only for exactly one `X-Tpi-Variant` line, valid per the grammar, with at least one hint on `GATEWAY_VARIANTS_HINTS`; review of the gateway PR) with its own breaker `<svc>.variant`. The stable route is untouched. The bulkhead key becomes `destination.lane`. The lane breaker has its **own configuration**: no `statusCodes` (only exceptions and timeouts count) and a longer time limit, via env, so debugging a variant does not trip it (review F21). | W2 (P1, P3); lane config **not built yet** |
| `tpi-api-gateway` | `ServedByHeaderFilter` emits `X-Tpi-Served-By` only for requests with a valid hint. The lane also removes `fu_at` from the `Cookie` header (3.3). | W2 emitted it for every request: **to change** |
| Platform edge nginx (`nginx/`, the one versioned nginx every browser crosses) | Validate `X-Tpi-Variant` with a `map`; forward it only when valid; add `X-Tpi-Variant-Ignored: invalid` otherwise. **Revision 3:** also map the `tpi_variant` cookie to the header (explicit valid header wins, else valid cookie) and serve the cookie endpoint itself under `/api/__variant/`: `POST /api/__variant/<hints>` and `/api/__variant/clear`, both requiring the custom header `X-Tpi-Variant-Set: 1` (and, when the browser sends `Sec-Fetch-Site`, `same-origin`: never `none`, `same-site` or `cross-site`); cookie `HttpOnly; SameSite=Lax; Max-Age=3600`; plus the read-only `GET /api/__variant/status`. The path is origin-relative, so the cookie is stored for whichever origin the browser used. | Simulated on the platform edge by the plan executors (61 cases, custom-header guard included) |
| Front edges (`local-front/`, the sv-tpi front) | **No change.** They already forward `/api/` and the `Cookie` header untouched, and neither is versioned (the front repo `2026-P4-FE/2026-PIV-TPI-FE` is the static SPA server only). To confirm in a real browser during the pilot. | reasoned from their config |
| Front dev server | `proxy.conf.json` sets the header for `ng serve` (no app code change, no CORS); documented in the front repo's `PROXY.md`. | claim checked by the plan, step 1 of Task 5 |
| `team/` template + `levantar-micro` | `APP_VARIANT` and one derived variable (§4). Empty `APP_VARIANT` = today's behaviour. | W3 covers only the Kafka part |
| `integrate-micro-gateway` templates | `HttpClientConfig` copies `X-Tpi-Variant` from the inbound request to outbound calls, next to trace propagation. Opt-in per micro. | none |
| Prometheus | For instances with a hint, relabel `job` to `<app>-variant` (or drop them from the stable job) and add a `variant` label from the first hint. Without this, variant series stay inside the stable `job` that the dashboards aggregate by. `promtool check config` before reload. | review F4 (checked); not simulated |
| `docs/` | `mesh.md`, the front contract page (not in this repo), `onboarding.md`, the §4 team rules. | none |

### 3.3 What does not change, and the single exception

- The stable route, its circuit breaker name, and its bulkhead key (asserted by tests, flag on and off).
- The micro never publishes ports; identity headers stay trustworthy (`docs/mesh.md` rule 1).
- Hint-free traffic is byte-identical except that nothing is added to it: `X-Tpi-Served-By` appears only on
  hinted requests. (W2's build adds it to every request, which contradicts this; fix before the PR.)
- **A selected variant receives the caller's credentials.** The browser does hold the access token: it is
  the `HttpOnly` cookie `fu_at`, which the gateway forwards untouched (`IdentityPropagationFilter` strips only
  the five reserved headers), plus any service `Authorization`. A variant already gets them today if it is
  stable; the new risk is that a *hijacked or mistaken hint* delivers them to a work-in-progress instance.
  So the variant lane strips `fu_at` from `Cookie` (identity reaches the micro through the injected headers,
  not the cookie). To verify with a non-identity variant; `users-service` is excluded in v1.

## 4. The variant template

A variant is the same micro started with `APP_VARIANT=<hint>`. `up.sh` validates it against the grammar and
rejects the reserved words `clear` and `status` (the cookie endpoint owns them).

- **One derived variable (verified need):** `INSTANCE=${SERVICE_ID}${APP_VARIANT:+-$APP_VARIANT}`, used for the
  Compose project `name:`, every `container_name`, every volume, the database container and `TS_HOSTNAME`.
  The template names the project `${SERVICE_ID}` (`team/docker-compose.yml:2`): running a second variant of
  the same micro from another directory **silently replaces** the first one (`Container ... Recreated`,
  reproduced locally) and would reuse `mesh-state` and the database volume. Fixed `container_name`s also make
  Docker reject a second container with the same name. On the tailnet a repeated hostname gets a numeric
  suffix (sv-tpi already lists `market-service-1` and `theoretical-challenge-service-1`); Eureka registers by
  IP so routing is unaffected, but names stop being predictable.
- **Eureka:** `metadata.hint=<hint>`; `instance-id=<SERVICE_ID>:<group>`, where the group is the single hint that names the
  containers and the Kafka group (`APP_VARIANT_GROUP`, default: the variant). Two developers with the same
  hint therefore overwrite each other's registration (the last one wins, `docs/mesh.md` rule 11), which is why
  hint ownership is enforced (D1).
- **Database:** its own database container and volume; never the stable one.
- **Kafka (proved in W3):** `group.id = <base>` when `APP_VARIANT` is empty, `<base>.<APP_VARIANT_GROUP>` when
  set; `APP_VARIANT_GROUP` defaults to the variant and **must be set explicitly** for an instance with several
  hints (D3). A variant that joins the stable group steals messages (30 records split 11/19): fail at startup
  if it would. `auto.offset.reset=latest` only applies to a group with no committed offset, so teardown deletes
  the variant group (possible once the consumer is stopped) and a restart resets an inactive group to latest.
- **Producers and side effects:** a variant that **publishes** to a shared topic feeds every stable consumer, and
  one that consumes sends the same mail and writes the same rows. A variant publishes to a prefixed topic or with
  its producer off, and uses sandboxed resources or switches side effects off, under the same flag that adds
  the group suffix.
- **Vault:** the variant reuses the **team's** AppRole (`role_id`, `secret_id`, `ca.pem` in `.vault/`) and
  `secret/tpi/<team>/env`; no new onboarding. `DB_PASSWORD` must be in Vault and in `.env` with the same value.
  The role has `secret_id_ttl=0` and no use limit (`scripts/vault-onboard-team.sh:42-43`), and one `secret_id`
  logged in 17 times from different sources on a local Vault with those parameters. **Rotation does not revoke
  copies:** the script creates a new `secret_id` on each run and never destroys the old ones, so a copy on a
  developer laptop stays valid until the role is deleted or its accessor is destroyed. Each variant machine
  should get its own handover (a fresh wrapped `secret_id`) so a single copy can be revoked. The real role was
  not queried; ask an operator for `vault read auth/approle/role/<team>`.
- **Prometheus:** see 3.2.

## 5. Evidence

All simulations ran locally, in disposable Docker stacks, with expected results written before the first
run. Artifacts live under `.spike/` (git-excluded) in the worktree; the coordinator's own validations are in
`.spike/evidence/validations-2026-10-04.md`; the independent review is `.spike/review/r1.md`.

| Spike | What it showed | Result |
|---|---|---|
| W1 `variants/` | The stock `HintBasedServiceInstanceListSupplier` of LoadBalancer 5.0.3 returns all instances when the hint is absent or unmatched, compares the whole string, and leaks variants on hinted-only services (six cases behaved **as predicted, i.e. wrongly**). The custom supplier meets rules 1-6 in a three-hop chain; the flag-off control equals stock **as sets over 20 sequential requests**, not as a distribution. | S1 6/6, M1-M15 37/37 |
| W2 `gateway-real/` | On the real gateway code (commit `900270d`, 1.0.1): flag off = 111 unit + 88 IT green; existing suite with the flag on = 183 green (the log does not prove the flag state in that JVM; add a startup assertion); checkstyle and PMD clean; `changes.patch` (17 files) applies clean to the pinned commit and to `release/1.0.1`. **P1 confirmed**: without lanes a broken variant opened the per-service breaker and the stable request got 503; with lanes the lane opens and stable stays 200. **P3 confirmed** and fixed by the lane key. P4: the header arrives intact. | all green on the pinned base |
| W3 `kafka/` | Distinct `group.id` isolates (30/30 each, stable offsets identical); the same group does not; `latest` skips history only for a new group; the hint does not travel in Kafka headers (console producer only; Spring Kafka not tested); a group is deletable only when empty. | 38/38 |
| W4 `nginx/` | **Platform edge:** no-header traffic reaches the upstream with a header set identical to the original; invalid and duplicate headers dropped and flagged. **Front edge:** cookie maps to header; header beats cookie. Front-edge parity for no-header traffic and WebSocket upgrade was **not** checked. | 18/18 |
| R1 review | Independent read-only review: `APPROVE WITH CHANGES`, no blocker, 30 findings (6 major), all addressed below. | `.spike/review/r1.md` |

### 5.1 Findings that shape the work

1. The supplier and its configuration class must not carry `@Configuration` inside the scanned package; they
   are registered with `@LoadBalancerClients`. Otherwise the gateway does not start
   (`'serviceId' must not be empty`).
2. The breaker and the bulkhead are per destination, so lanes are required (P1, P3).
3. **Pre-existing, flag-independent (to confirm):** when the breaker converts a 500/502/503/504, its fallback
   commits the response and the default `Retry` never retries. W2 demonstrated it with the flag on; run the same
   assertion on the baseline copy to support "pre-existing". A retry stays in the hint pool only when it happens
   at all. Separate PR (D4).
4. `GATEWAY_VARIANTS_ENABLED` beats `@DynamicPropertySource` inside LoadBalancer child contexts: CI runs the
   flag-off control with the variable unset.
5. nginx joins duplicate `X-Tpi-Variant` lines with `, `; the modified edge drops the merged value. An empty
   header is indistinguishable from an absent one, so it is not flagged (never forwarded).
6. The lane predicate in W2 and the supplier parsed the header differently (a regex over comma-separated tokens, because
   Spring Framework 7 splits a header value on commas before the predicate sees it, versus split-and-trim in the
   supplier), so a malformed value such as `ramiro, qa` could enter the lane and still be routed to the variant. The header
   filter in 3.2 is the enforcement point: it drops anything that is not exactly one valid line, whichever route matched.
   Tests: `ramiro, qa`, `Ramiro,ramiro`, `,`, `-`, six tokens, two header lines.

## 6. Security

- A selected variant receives **real traffic and credentials** (3.3). Selection is opt-in by whoever sends the hint.
- **The cookie endpoint.** A link clicked from a chat or mail client is a navigation (`Sec-Fetch-Site: none`), so a
  `GET` endpoint would let a shared link set the cookie. `Sec-Fetch-Site` alone is not a usable guard either: browsers
  send it only to https and localhost, and the tailnet edge is plain HTTP, so it is normally absent there. The guard is
  therefore a custom header (`X-Tpi-Variant-Set: 1`) on a `POST`: a link or a form cannot add it, and a cross-site
  `fetch` would need a CORS preflight that this nginx never answers. A present `Sec-Fetch-Site` that is not
  `same-origin` is also refused. Plus a 1-hour cookie, and a way to see the active variant
  (`GET /api/__variant/status` and the `X-Tpi-Served-By` header; a visible banner in the Angular app can follow separately).
- The gateway port is reachable from the tailnet, so a client can send the header past nginx. The header filter
  enforces the grammar and the 5-hint cap in the gateway too; an unlisted or invalid hint matches nothing.
- **Hint ownership** (D1): with a registry-less convention two developers can collide, and with the same
  `instance-id` the last registration wins (a takeover, flapping at every re-register). Any `tag:microservicio` node
  can already register a hint-less instance, so the new risk is mostly accidental collision plus the credentials above.
- **Credential spread:** variants run work-in-progress code on developer machines that hold the team AppRole files and
  `APP_CLIENT_SECRET` (§4 Vault).
- **Logging:** the gateway logs the lane and the served-by instance id, never the raw header (log forging).

## 7. Rollout (each step independently reversible)

0. Pre-flight, on the real server: no instance in Eureka carries a `hint` (**checked today: 8 instances, none**).
   Repeat right before step 3.
1. Gateway PR (`feature/*` off `develop`). The evidence is on 1.0.1; `develop` is 9 commits ahead (`application.yml`
   and `ResilienceIT` changed), so **rebase the patch onto `develop` and re-run** the flag-off suite, the flag-on
   suite and the new tests there. Add the header filter, the lane breaker config, the served-by change and the
   tests listed in 5.1 #6. Flag **off** in the image; verify no change.
2. Platform edge nginx change (no-op without a header); deploy.
3. Turn the gateway flag on in the versioned `config/api-gateway.env` (a PR and a release) with `GATEWAY_VARIANTS_HINTS` empty. Not a pure no-op (extra routes,
   another supplier chain, a gateway restart), so run a canary: for hint-free requests, same status codes and response
   headers and the same metric names as before, plus the new `.variant` names.
4. Template, `levantar-micro` and `HttpClientConfig` changes; pilot one variant of a non-identity micro against stable C.
5. Confirm in a real browser, against the local front and the sv-tpi front, that `POST /api/__variant/<hint>` stores the cookie
   and the next `/api/` call is routed (no front edge change is needed).
6. Prometheus relabel (own check) and docs.

Rollback: unset the flag and restart the gateway (breaker and session-cache state reset); revert the nginx files;
stop the variant (it leaves Eureka).

## 8. Not covered

The feature itself on the real server (only read-only checks of its containers, tailnet peers and Eureka were made),
Redis/session behaviour with variants, a real Kafka client (Spring Kafka), the real Vault role (parameters come from
the repo script and were reproduced locally), a killed variant that has not been evicted yet, WebSocket and SSE routes
through the lane, the front edge's no-header parity and its HMR upgrade, the sv-tpi front, and Prometheus relabelling.
Assumptions to confirm: Eureka and LoadBalancer cache defaults; Reactor Netty header limits; one gateway instance (breaker
and bulkhead state is per instance); no micro logic reads `Cookie`; `ng serve` honours `headers`; a developer machine can
reach the gateway and Eureka under the tag ACL.

## 9. Decisions

- **D1, hint ownership: gateway-side allowlist in v1.** `GATEWAY_VARIANTS_HINTS=ramiro,martina,...`, restart to change,
  like `GATEWAY_ALLOWLIST`. Instances with an unlisted hint are ignored and logged;
  `verify.sh` stays as a convenience. A per-team `variants:` registry entry (and one lane per hint) can follow.
- **D2, shared lane breaker: accept for v1**, with the lane's own configuration (3.2) and the interference between variants
  of one service written in the docs.
- **D3, Kafka group token: explicit `APP_VARIANT_GROUP`**, defaulting to the variant, required when an instance has several hints.
- **D4, Retry/breaker issue: separate PR**, keeping the pinning test in the first PR so the fix flips it on purpose.
- **D5, `users-service` excluded from variants in v1**, until a sandbox Redis and separate signing keys exist.

## 10. Review log

R1 returned 30 findings. Re-verified by the coordinator before accepting: F1 (grammar mismatch), F2 (credentials forwarded),
F4 (Prometheus `job`), F6 (rotation claim was wrong and is removed), F7 (project-name replacement, now reproduced), F8 (served-by
on hint-free requests), F22 (pre-flight, now checked), F23 (`develop` is 9 commits ahead). The remaining findings are folded into
the sections above as tests, wording or notes. Revision 3 (while writing the plans): the front
repo turned out to be a static SPA server and the front edges are unversioned, so the cookie endpoint and the cookie-to-header map
moved to the platform edge. Open: re-run the cookie flow on the platform edge, build the header filter and the lane breaker
configuration, and move the gateway patch to `develop`.

### Gateway PR review (2026-10-04)

A reviewer found, and tests reproduced, two ways to enter the variant lane without a usable selector: a grammatical
hint that is not on the allowlist, and repeated `X-Tpi-Variant` lines with one valid line (the stock `Header`
predicate matches when any value matches and knows nothing about the allowlist). Such requests were served by stable
instances but with the lane's bulkhead, longer time limit, no status code conversion and without the access cookie.
Fixed: the lane predicate is now `VariantLane` (one valid line, at least one allowlisted hint); everything else runs on
the stable route. With an empty allowlist no request enters the lane, and `X-Tpi-Served-By` appears only for requests
that did.
