# SPEC — Integration of a Spring Boot MVC microservice with the API Gateway (Topic 01)

> Version: 2026-09-27 rev 17. Precedence rule (valid on any machine, in any
> direction): between this canonical file (`spec-integration-micro-gateway.md`)
> and the snapshot (`SPEC.md`), **the highest rev wins, whichever file it is**;
> the lower-rev one is refreshed from the higher one. If either has no Version
> line, it counts as rev 0. This rule replaces any earlier "the canonical one
> wins": the direction is decided by the number, not by the filename.
>
> Status: spec to share with the teams. Canonical reference: `users-service`.
> (`echo-service` is only a test/dev repo, not part of the project: it serves as
> an example of a target micro, not as a reference for conventions.)
> Base conventions: integration conventions PPTX + `SPEC-api-gateway.md` §5.1.
> Scope: **MVC stack only** (`spring-boot-starter-web`). If the micro uses WebFlux,
> this spec does not apply (reactive filters `WebFilter` + Reactor context, no `MDC`).

## 1. Relationship with the conventions PPTX (resolved drifts)

| # | PPTX | Current status (the code is authoritative) |
|---|---|---|
| 1 | Routes via `DiscoveryLocatorConfig` + `include-expression` (slide 6) | **Obsolete.** Generation in Java: `AllowlistRouteLocator` + `gateway.routing.allowlist` (SpEL does not allow method calls and brought up a healthy gateway with an empty table → 404 for everything). Registration = `GATEWAY_ALLOWLIST` + gateway restart |
| 2 | `application.properties` (slides 1, 4) | Everything in `application.yml` |
| ✓ | Eureka `register:true, fetch:false, healthcheck:true`; only the gateway `fetch:true` (slide 4) | In force (+ `prefer-ip-address: true`) |
| ✓ | X-* headers + `traceparent`/`X-Request-Id`, `@PreAuthorize`, `aud` narrows the target (slides 7–9) | In force (+ `Authorization` is forwarded intact DEC-03, `on_behalf_of` only in the gateway log). Nuance slide 2: the gateway validates the RS256 signature + `exp` + `iss` in the Security chain; the `aud` is validated by `ServiceAudienceFilter` and **only for `type=service` tokens** (a person token carries no `aud`) |
| ✓ | 7-step pipeline (slide 9) | Drift: the real one is the Security chain (signature/exp/iss) → `SessionGuard` WebFilter `@Order(0)` (single session against Redis) → GlobalFilters: Correlation(10) → Logging(20) → PublicRouteGuard(30) → PrivateRouteGuard(40) → AccountStateGuard(50) → ServiceAudienceFilter(60) → IdentityPropagation(70) → InterMicroTrace(75) → RateLimit(80) → Bulkhead(90). Note: `SessionGuard` runs in the WebFilter chain, which is a DIFFERENT order than the GlobalFilters |
| ✓ | Roles in the header (slide 7: `ALUMNO,PROFESOR,ADMIN`) | Drift: on the wire the names of the `Role` enum travel in English —`ADMIN,GESTOR,PROFESSOR,STUDENT` (`TokenClaims` emits with `Enum::name`, the gateway forwards them verbatim and the micro builds `ROLE_` + the raw value). A `@PreAuthorize("hasRole('ALUMNO')")` gives a permanent 403. Always read the values from the enum, not from the slide |
| ✓ | Client env names | Drift: `echo-service` (test repo) uses `ECHO_CLIENT_ID/SECRET`; the project standard is `APP_CLIENT_ID/SECRET` read via `app.client-id/secret` (§4). A new micro uses the standard, not echo's names |
| ✓ | Exact matcher for `public-path` | Resolved: both `AntPathMatcher` and `PathPattern` match the bare `/api/<seg>/public` with the pattern `/api/<seg>/public/**` (the trailing `/**` accepts zero segments), so `publicPath + "/**"` alone is enough — `users-service`/`SecurityConfig.java:37` is correct as it is. The template (§5b) also lists the bare `publicPath`: redundant but harmless (belt-and-braces). There is NO users 401 on the exact path |
| ✓ | `app.api.public-path/private-path` in `@RequestMapping` (slide 5) | **Mandatory.** `users-service` already complies (8 controllers with `${app.api.*}`, the block in `application.yml`, `@Value` in `SecurityConfig`) |

## 2. Integration flow (interactive)

**Step 1 — Detect (without asking).** Inspect the target repo: `pom.xml`
(`starter-web` vs `webflux`, Eureka client, Boot/Cloud versions), the
`*Application.java` class (base package), the existing `application.yml` (respect
what is already there), `@RequestMapping`/`@GetMapping` with a literal `"/api/`
(note file:line).

**Step 2 — Ask (only what was not detected, everything with a default):**
`serviceId` (default `<folder>-service`, lowercase, ends in `-service`),
segment = `serviceId` without `-service` (`users-service` → `/api/users/**`, the
same as `GatewayRoutingProperties`), app port (next free pair: `8082/8083`
users, `8084/8085` echo → `8086`; management = app+1, DEC-28),
`GATEWAY_URL` (default `http://api-gateway:8080`),
`EUREKA_URL` (default `http://eureka:8761/eureka/`), scopes it exposes/consumes.
Show the resolved values before writing.

**Interactive variables (everything that can change per team is a question,
nothing is hardcoded):**

| Variable | Question | Default | Where it lands |
|---|---|---|---|
| `serviceId` / segment | Service name? | `<folder>-service` / without `-service` (warn: no embedded `-service`, because the derivation uses a global `replace()` and `mi-service-service` yields the segment `mi`) | `spring.application.name`, `app.api.*`, allowlist |
| app / management port | Ports? | Next free pair (management = app+1) | `server.port`, `management.server.port`, `expose:`, healthcheck |
| `GATEWAY_URL` | Gateway URL? | `http://api-gateway:8080` | `RestClient` micro-to-micro |
| `EUREKA_URL` | Eureka URL? | `http://eureka:8761/eureka/` | `eureka.client.service-url` |
| networks | — | Not asked: the team template of tpi-system-compose joins tpi-<segment> (local) or the tailnet (mesh) | team/ |
| database | — | Not asked: the registry declares `mysql`/`postgres`/`none` and the team template supplies the connection | nothing in the micro: the platform sets `SPRING_PROFILES_ACTIVE=prod` + `SPRING_DATASOURCE_URL/USERNAME/PASSWORD` (docs/databases.md) |
| own onboarding | Does the micro bring its own registration/onboarding (unenabled accounts that must call outside of users)? | No → nothing; Yes → ask for `GATEWAY_ACCOUNT_EXEMPT` (see §9, DEC-23) | notice to the Gateway team |
| `clientId` / secret | Service id as a client? | `= serviceId`; the secret is generated by the Identity & Users team, travels via an environment variable, never to the repo | `app.client-*`, compose `environment` |
| scopes | Which scopes does it emit/consume? | — (no default: if it is not in `ScopeCatalog`, it must be registered, see §7) | `@PreAuthorize`, token |

**Step 3 — Generate** (§4–§7). **Step 4 — Verify** (§8). **Step 5 — Report** (§9).

## 3. Hard rules (non-negotiable)

1. **The micro does NOT validate the JWT** (DEC-08). Its `Authentication` comes only from the X-* headers.
2. **No published `ports:`** — only `expose:`. That is what makes the X-* headers trustworthy.
3. **The path is NOT rewritten.** The micro receives the full URL with the prefix.
4. **Routes via properties** `app.api.*`, never literals `"/api/..."` in mappings.
5. **`fetch-registry: false`.** Only the gateway resolves `lb://`.
6. **Micro-to-micro always via `GATEWAY_URL`** (R2), never directly to the target micro.
7. Service token with a **mandatory `audience`** = `<target>-service` (DEC-17),
   which must match the target the catalog associates with the scope (§7).
8. Never log bodies, tokens or the `Authorization` header.
9. Registration in Eureka ≠ exposure: outside the **allowlist** → 404 by design.

## 4. `application.yml` (merge, replace `<...>`)

```yaml
spring:
  application:
    name: <SERVICE_ID>
server:
  port: ${SERVER_PORT:<APP_PORT>}
management:
  server:
    port: ${MANAGEMENT_PORT:<MGMT_PORT>}
  endpoints:
    web:
      exposure:
        include: health,info
  endpoint:
    health:
      probes:
        enabled: true
      show-details: never
eureka:
  client:
    service-url:
      defaultZone: ${EUREKA_URL:http://localhost:8761/eureka/}
    register-with-eureka: true
    fetch-registry: false
    healthcheck:
      enabled: true
  instance:
    prefer-ip-address: true
app:
  api:
    public-path: /api/<SEGMENT>/public
    private-path: /api/<SEGMENT>
  client-id: ${APP_CLIENT_ID:<SERVICE_ID>}  # from the environment; default = serviceId
  client-secret: ${APP_CLIENT_SECRET:}
  gateway-url: ${GATEWAY_URL:http://api-gateway:8080}  # micro-to-micro: always the gateway
  # JWKS (job §7b): reads PUBLIC keys, infrastructure bootstrap — the ONLY
  # call that does NOT go through the gateway (documented exception to R2).
  jwks-url: ${JWKS_URL:http://api-gateway:8080/.well-known/jwks.json}
  jwks-refresh-ms: ${JWKS_REFRESH_MS:300000}
logging:
  pattern:
    level: "%5p [${spring.application.name},%X{traceId:-},%X{spanId:-},%X{requestId:-}]"
```

`pom.xml`: add `spring-boot-starter-web` + `spring-boot-starter-security`
+ `spring-cloud-starter-netflix-eureka-client` + `spring-boot-starter-actuator`
(versions via BOM, Boot FIRST). `security` is mandatory: without it,
`SecurityConfig` and `GatewayIdentityFilter` do not compile (§5a/§5b). And
`-parameters` in `maven-compiler-plugin` (without it, a `@PathVariable` with no
explicit name throws 500 at runtime).

## 5. Propagated identity (header contract)

`IdentityPropagationFilter` first **erases** the 5 reserved headers and then **injects** them from the JWT.

| Header | When | Value |
|---|---|---|
| `X-Principal-Type` | with identity | `user` \| `service` |
| `X-User-Id` / `X-User-Roles` | `user` | UUID / `ADMIN,GESTOR,PROFESSOR,STUDENT` (names of the `Role` enum, in English: they travel verbatim via `Enum::name`. `GESTOR` is already registered in `Role.java` and users-service authorises with `hasAnyRole('ADMIN','GESTOR')`, so `hasRole('GESTOR')` is valid) |
| `X-Service-Id` / `X-Service-Scopes` | `service` | sub / `MS,<scope>...` (`MS`→`ROLE_MS`, the rest are bare authorities) |
| `traceparent` / `X-Request-Id` | always | W3C Trace Context / UUID (the gateway returns it in the response) |

No headers → public route (does not authenticate, does not fail). `Authorization` is forwarded intact (DEC-03), but it only ever carries a **service** token: a **person** token travels in the `fu_at` cookie, and a person token sent in the `Authorization` header is rejected by the gateway with a 401 whose `type` is `not-authenticated` (`person-via-header` is only the reason in the gateway's log, not the response `type`).

Files in this section (in `<package>/config/`): `IdentityHeaders.java`
(name constants —the snippets use it instead of literals—),
`GatewayIdentityFilter.java`, `SecurityConfig.java`.

### 5a. `GatewayIdentityFilter.java` (`<package>/config/`, copy of users/echo)

```java
package <BASE_PACKAGE>.config;

import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.lang.NonNull;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.GrantedAuthority;
import org.springframework.security.core.authority.SimpleGrantedAuthority;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.stereotype.Component;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;
import java.util.Arrays;
import java.util.List;

@Component
public class GatewayIdentityFilter extends OncePerRequestFilter {
    @Override
    protected void doFilterInternal(@NonNull HttpServletRequest req,
            @NonNull HttpServletResponse res, @NonNull FilterChain chain)
            throws ServletException, IOException {
        String principalType = req.getHeader(IdentityHeaders.PRINCIPAL_TYPE);
        if ("user".equals(principalType)) {
            authenticate(req.getHeader(IdentityHeaders.USER_ID), rolesOf(req.getHeader(IdentityHeaders.USER_ROLES)));
        } else if ("service".equals(principalType)) {
            authenticate(req.getHeader(IdentityHeaders.SERVICE_ID), scopesOf(req.getHeader(IdentityHeaders.SERVICE_SCOPES)));
        }
        chain.doFilter(req, res);
    }
    private void authenticate(String principal, List<GrantedAuthority> a) {
        SecurityContextHolder.getContext().setAuthentication(
            UsernamePasswordAuthenticationToken.authenticated(principal, null, a));
    }
    private List<GrantedAuthority> rolesOf(String h) { // ROLE_ + each role
        return parts(h).stream().map(r -> (GrantedAuthority)
            new SimpleGrantedAuthority("ROLE_" + r)).toList();
    }
    private List<GrantedAuthority> scopesOf(String h) { // MS -> ROLE_MS
        return parts(h).stream().map(s -> (GrantedAuthority)
            new SimpleGrantedAuthority("MS".equals(s) ? "ROLE_MS" : s)).toList();
    }
    private List<String> parts(String h) {
        if (h == null || h.isBlank()) return List.of();
        return Arrays.stream(h.split(",")).map(String::trim)
            .filter(s -> !s.isEmpty()).toList();
    }
}
```

### 5b. `SecurityConfig.java` (stateless, 401/403 `problem+json`, no resource server)

```java
package <BASE_PACKAGE>.config;

import jakarta.servlet.http.HttpServletResponse;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.security.config.annotation.method.configuration.EnableMethodSecurity;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.config.http.SessionCreationPolicy;
import org.springframework.security.web.SecurityFilterChain;
import org.springframework.security.web.authentication.UsernamePasswordAuthenticationFilter;

@Configuration
@EnableMethodSecurity
public class SecurityConfig {
    @Bean
    SecurityFilterChain chain(HttpSecurity http, GatewayIdentityFilter identityFilter,
            @Value("${app.api.public-path}") String publicPath) throws Exception {
        return http
            .csrf(csrf -> csrf.disable())
            .sessionManagement(s -> s.sessionCreationPolicy(SessionCreationPolicy.STATELESS))
            .httpBasic(b -> b.disable()).formLogin(f -> f.disable())
            .addFilterBefore(identityFilter, UsernamePasswordAuthenticationFilter.class)
            .authorizeHttpRequests(a -> a
                .requestMatchers(publicPath, publicPath + "/**").permitAll()
                // bare publicPath too: redundant, /** already matches it (belt-and-braces)
                .requestMatchers("/actuator/health/**").permitAll()
                .requestMatchers("/error").permitAll() // ERROR dispatch without the identity filter
                .anyRequest().authenticated())
            .exceptionHandling(e -> e
                .authenticationEntryPoint((rq, rs, ex) -> {
                    rs.setStatus(401); rs.setContentType("application/problem+json");
                    rs.getWriter().write("{\"type\":\"https://tpi.utn.frc/errors/not-authenticated\","
                        + "\"title\":\"Not authenticated\",\"status\":401,"
                        + "\"detail\":\"The request does not contain validated identity headers.\","
                        + "\"instance\":\"" + rq.getRequestURI() + "\"}"); })
                .accessDeniedHandler((rq, rs, ex) -> {
                    rs.setStatus(403); rs.setContentType("application/problem+json");
                    rs.getWriter().write("{\"type\":\"https://tpi.utn.frc/errors/access-denied\","
                        + "\"title\":\"Access denied\",\"status\":403,"
                        + "\"detail\":\"You do not have permission for this operation.\","
                        + "\"instance\":\"" + rq.getRequestURI() + "\"}"); }))
            .build();
    }
}
```

401 = "I do not know who you are" (at login); 403 = "I know who you are and you
cannot". Do not mix them. Authorization in two layers: **layer 1**
`@PreAuthorize` (role ↔ endpoint, e.g.
`hasRole('MS') and hasAuthority('<SCOPE>')` —`<SCOPE>` is a catalog scope
(see §7), not a free-form name—, **layer 2** the business rule
in the use case.

### 5c. Controllers (placeholders, never literals)

```java
@GetMapping("${app.api.public-path}/ping")        // no token (anti-spoofing check)
@GetMapping("${app.api.private-path}/whoami")     // any authenticated caller
@GetMapping("${app.api.private-path}/internal")   // + @PreAuthorize("hasRole('MS') and hasAuthority('<SCOPE>')")
@PreAuthorize("hasRole('MS') or hasRole('ADMIN')") // example shared endpoint
```

## 6. Tracing (`RequestLogFilter`, `@Order(HIGHEST_PRECEDENCE)`, aligned with the gateway's `CorrelationIdFilter`)

```java
package <BASE_PACKAGE>.web;

import <BASE_PACKAGE>.config.IdentityHeaders;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.slf4j.MDC;
import org.springframework.core.Ordered;
import org.springframework.core.annotation.Order;
import org.springframework.stereotype.Component;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;
import java.util.regex.Pattern;

@Component
@Order(Ordered.HIGHEST_PRECEDENCE)
public class RequestLogFilter extends OncePerRequestFilter {
    private static final Logger log = LoggerFactory.getLogger(RequestLogFilter.class);
    private static final Pattern VALID_ID = Pattern.compile("[A-Za-z0-9._:-]{1,128}");
    // Aligned with the gateway's CorrelationIdFilter: accepts ':' and up to 128.
    // An X-Request-Id that the gateway propagates but this filter discards
    // breaks the correlation silently (log line without traceId).
    @Override
    protected void doFilterInternal(HttpServletRequest req, HttpServletResponse res,
            FilterChain chain) throws ServletException, IOException {
        long startNanos = System.nanoTime();
        String traceparent = req.getHeader("traceparent");
        putInMdc("requestId", req.getHeader(IdentityHeaders.REQUEST_ID));
        putInMdc("traceId", traceIdFrom(traceparent));
        putInMdc("spanId", spanIdFrom(traceparent));
        try { chain.doFilter(req, res); }
        finally {
            log.info("{} {} -> {} ({} ms)", req.getMethod(), req.getRequestURI(),
                res.getStatus(), (System.nanoTime() - startNanos) / 1_000_000);
            MDC.remove("requestId"); MDC.remove("traceId"); MDC.remove("spanId");
        }
    }
    private void putInMdc(String k, String v) {
        if (v != null && VALID_ID.matcher(v).matches()) MDC.put(k, v);
    }
    private String traceIdFrom(String tp) { // 00-{traceId32}-{spanId16}-{flags}
        if (tp == null) return null;
        String[] p = tp.split("-");
        return p.length >= 3 && p[1].matches("[0-9a-f]{32}") ? p[1] : null;
    }
    private String spanIdFrom(String tp) { // 00-{traceId32}-{spanId16}-{flags}
        if (tp == null) return null;
        String[] p = tp.split("-");
        return p.length >= 4 && p[2].matches("[0-9a-f]{16}") ? p[2] : null;
    }
}
```

## 7. Micro-to-micro (via Gateway, token with `audience`)

```java
package <BASE_PACKAGE>.config;

import jakarta.servlet.http.HttpServletRequest;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.web.client.RestClient;
import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.web.context.request.ServletRequestAttributes;

@Configuration
public class HttpClientConfig {
    // Boot 4 does NOT auto-configure a RestClient.Builder just because
    // starter-web is present: it is declared (rev 11: without this bean the
    // context does NOT start — UnsatisfiedDependencyException in every client).
    // It is left WITHOUT baseUrl: each client sets it, and it is ALWAYS the
    // gateway's (R2).
    @Bean
    RestClient.Builder restClientBuilder() {
        return RestClient.builder();
    }

    @Bean
    RestClient gatewayRestClient(RestClient.Builder builder,
            @Value("${app.gateway-url:http://api-gateway:8080}") String gatewayUrl) {
        return builder
                .baseUrl(gatewayUrl)
                // Propagates the trace across the hop between micros: without this
                // the gateway generates a new trace and correlation breaks right here.
                .requestInterceptor((request, body, execution) -> {
                    var attrs = RequestContextHolder.getRequestAttributes();
                    if (attrs instanceof ServletRequestAttributes sra) {
                        HttpServletRequest incoming = sra.getRequest();
                        copy(incoming, request, "traceparent");
                        copy(incoming, request, IdentityHeaders.REQUEST_ID);
                    }
                    return execution.execute(request, body);
                })
                .build();
    }

    private void copy(HttpServletRequest incoming,
            org.springframework.http.HttpRequest outgoing, String header) {
        String value = incoming.getHeader(header);
        if (value != null && !value.isBlank()) {
            outgoing.getHeaders().set(header, value);
        }
    }
}
```

```java
// Client fragment (imports: MediaType, RestClient, @Value, Map).
// http = RestClient gatewayRestClient injected via constructor;
// clientId/secret from properties (secret via the environment, never in the repo,
// client-id WITHOUT default: if it is missing, startup fails).

// 1) Request a token. NOTE: `audience` is NOT free-form — it is derived from the
// scope via ScopeCatalog (users-service) and if it does not match exactly → 400
// (ServiceClientService.java:76-81). Also, scopes of different services in the
// same request → 400: one token per audience (lines 70-74).
// And the catalog is CLOSED: today only `users.profile.read` → `users-service`
// (ScopeCatalog.java:9-10). Issuing tokens for your micro needs two things:
//   a) the scope in ScopeCatalog.java (a Java constant: open a PR in
//      users-service and deploy it). Without it, a scope of your own dies with
//      400 (lines 60-64).
//   b) the client and its secret: on the server, run
//      `tpi-system-compose/scripts/seed-service-client-v2.sh --team <team> <clientId>
//      <scopes>` (idempotent; the secret goes to Vault, only its hash to MySQL).
// Request both together with the allowlist (§9), not after.
Map<String, String> body = Map.of("client_id", clientId, "client_secret", clientSecret,
    "grant_type", "client_credentials", "scope", "<catalog-scope>",
    "audience", "<target>-service");   // = the target the catalog associates with the scope
Map<?, ?> r = http.post().uri("/api/users/public/auth/token")
    .contentType(MediaType.APPLICATION_JSON).body(body)
    .retrieve().body(Map.class);
String token = (String) r.get("access_token");

// 2) Use it against the target through the Gateway:
http.get().uri("/api/<target>/.../{id}", id)
    .header("Authorization", "Bearer " + token)
    .retrieve().body(Object.class);
```

Person token: it is forwarded as-is when there is a person behind the request
(it is not swapped for a service token in the middle of the chain). `clientSecret`
via an environment variable, never in the repo (request it from the Identity &
Users team).

### Well-known (JWKS) job — optional but recommended (rev 11)

It proves that the micro resolves the `.well-known/jwks.json` of users-service
and detects `kid` rotation without validating the JWT locally (DEC-08: the
gateway does that). It is the canary of the signing chain: if this job does not
see the active `kid`, the gateway will not see it either.

Files: `JwksRefreshJob.java` (in `<package>/job/`, copy of `references/`),
`JwksStatusController.java` (in `<package>/web/`), plus `@EnableScheduling` on
the `*Application` class and the keys `app.jwks-url` / `app.jwks-refresh-ms`
(§4). Verification: `GET ${app.api.private-path}/jwks-status` with any valid
token responds `{"result":"ok","keys":N,"kids":[...]}`. The job
logs only the count and kids — never keys or tokens.

## 8. Compose + verification

The compose is not generated by this skill: see `levantar-micro` and
`tpi-system-compose/team/`. The micro's network (`tpi-<segment>`) and its allowlist entry come
from the platform's registry, not from anything written here.

**Out of scope:** observability (Prometheus/Grafana sidecar) is covered by
another skill; here we only require exposing `health,info`. Discovery: Eureka
(`register:true, fetch:false`, §4) — it is what this stack uses.

**Script `test-round-trip.sh`** (variables `GATEWAY`, `SEG`, `CLIENT_ID`, `CLIENT_SECRET`;
uses `curl -s -o /dev/null -w "%{http_code}"` and shows the `X-Request-Id` of each
step —the only correlation id the gateway returns in the response; `traceparent`
travels downstream and is verified in the micro's logs, not in the response—):

1. `GET $GATEWAY/api/$SEG/public/ping` without a token (+ a spoofed `X-User-Roles: ADMIN` header) → 200 and role NOT propagated.
2. Person login in users (the access token travels in the `fu_at` cookie, NOT in `Authorization`; it only exists after `/auth/2fa/verify`) → `GET $GATEWAY/api/$SEG/whoami` → 200 with `X-User-Id`.
   (No intermediate segment: `private-path` is `/api/<seg>` by itself.)
3. `POST $GATEWAY/api/users/public/auth/token` `{client_credentials, scope, audience:<SERVICE_ID>}` → `access_token`.
4. `GET $GATEWAY/api/$SEG/…/internal` with that token → 200.
5. Same token against another target (`/api/echo/internal`) → 403 `invalid-audience`.
6. `mvn -q compile` + blocking grep: no literal `@*Mapping("/api/`; `public-path` ends in `/public` and `private-path` is its prefix; `SecurityConfig` uses `@Value`, not a literal.

Error guide: `404 route-not-found` → missing allowlist · `503 + Retry-After` → no
UP instances · `401` → identity **or session**: a signed and valid token still
gives 401 `session-superseded` (another device logged in, single-session) or
`session-closed` (Redis, `SessionGuard`) — do not retry the login blindly, look
at the `type` · `403 invalid-audience` → `aud`≠target.

Dockerfile note: the healthcheck uses `wget` — the final image must ship it
(`eclipse-temurin:21-jre-alpine` ships it via busybox; if you change the base,
add it).

## 9. Report (emit at the end, ~150 words, table + notices)

| Item | Status |
|---|---|
| Unique name (`serviceId`, path `/api/<seg>`) | ✅/❌ |
| Eureka (register, no fetch, healthcheck) | ✅/❌ |
| Ports without collision + `expose` without `ports` | ✅/❌ |
| Routes via `app.api.*` (no literals) — blocking | ✅/❌ |
| Identity filter (does not validate JWT, reads X-*) | ✅/❌ |
| `@PreAuthorize` layer 1 + business rule layer 2 | ✅/❌ |
| Tracing (`traceId`/`spanId`/`requestId` in logs) | ✅/❌ |
| Round trip against users (token `aud`) | ✅/❌ |
| Scope registration (if it emits/consumes its own: `ScopeCatalog` + `service_clients`) | ✅/❌/N/A |

**Notify the Gateway team**: nothing by chat. `tpi-integration.yml` and the onboarding
issue (`references/report.md`) already carry `serviceId`, segment, port, team, scopes and
—only if the micro brings its own onboarding— its `account_exempt` prefix (DEC-23: an unenabled
account only reaches the exempt
ones + `public/**`; default `/api/users/**`).
Effect: `GATEWAY_ALLOWLIST+=<SERVICE_ID>` and `docker compose up -d api-gateway`.
