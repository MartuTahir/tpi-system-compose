# Variant Routing, Gateway Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship the variant-routing selection logic in `tpi-api-gateway` behind a flag that is off by default, with the review fixes (single header grammar, hint allowlist, lane breaker config, credential stripping, no leak on hint-free traffic).

**Architecture:** A proven patch (17 files, built and tested on 1.0.1) adds a custom `ServiceInstanceListSupplier`, a second route per service (the "variant lane") with its own breaker and bulkhead key, and an `X-Tpi-Served-By` filter. This plan applies that patch onto `develop` and then adds what the independent review demanded: one grammar enforced in the gateway, a hint allowlist, a `GlobalFilter` that sanitises the header and strips `fu_at` on the lane, a lane-specific breaker configuration, and exclusion of `users-service`.

**Tech Stack:** Java 21, Spring Boot 4.1.1, Spring Cloud Gateway 5.0.3 (WebFlux), Spring Cloud LoadBalancer 5.0.3, Resilience4j 2.3.0, JUnit 5, AssertJ, OkHttp MockWebServer, Testcontainers (Redis), Maven (Checkstyle + PMD in `verify`).

**Spec:** `docs/superpowers/specs/2026-10-04-variant-routing-design.md` (revision 4). Read sections 3, 5.1, 6 and 9 first. Related plans: `2026-10-04-variant-routing-edges.md`, `2026-10-04-variant-routing-team-template.md`; index in `2026-10-04-variant-routing-plans.md`.

## Global Constraints

- Repository: `2026-P4-BE/tpi-api-gateway` (separate from this repo). Branch `feature/variant-routing` off `develop`; PR back to `develop`; no direct pushes to `develop` or `main`, no force-push (git flow).
- Code, comments, Javadoc, tests, commit messages in **English**. No `Co-Authored-By`, no "Generated with", no session id or URL of any tool in a commit message or PR text. Re-read the full message before every commit.
- Flag `gateway.variants.enabled` (`GATEWAY_VARIANTS_ENABLED`) defaults to **false**; with it off the gateway must behave exactly as today.
- The stable route, its breaker name (`<serviceId>`) and its bulkhead key (`<destination>`) stay identical with the flag on and off.
- Header grammar everywhere: 1 to 5 hints separated by a bare comma, each `[a-z0-9]` with inner hyphens, 1 to 24 characters, no spaces, lower case.
- `users-service` gets no variant lane in v1 (`gateway.variants.excluded-services` defaults to `users-service`).
- Style of this repo: Javadoc on every method (including private ones), `@SuppressWarnings("PMD.AtLeastOneConstructor")` on classes without a constructor, no unused imports (Checkstyle and PMD run in `mvn verify` and fail the build).
- Full verification command is `mvn -B verify` (Checkstyle, Surefire `*Test`, package, Failsafe `*IT`, PMD). There is no Maven on the host: use the `mvnd` helper below.

**Maven helper (run once per shell, from the gateway repo root):**

```bash
mvnd() {
  docker run --rm --name "tpigw-mvn-$$" \
    -v "$PWD":/work -v tpigw-m2:/root/.m2 \
    -v /var/run/docker.sock:/var/run/docker.sock \
    --add-host=host.docker.internal:host-gateway \
    -e TESTCONTAINERS_HOST_OVERRIDE=host.docker.internal \
    -w /work maven:3.9-eclipse-temurin-21 mvn -B "$@"
}
# one unit test class:   mvnd -Dtest=VariantGrammarTest -Dsurefire.failIfNoSpecifiedTests=false test
# one integration test:  mvnd -Dtest=NoSuchTest -Dsurefire.failIfNoSpecifiedTests=false -Dit.test=VariantRoutingIT verify
```

## Review Focus

1. A header with a space (`ramiro, qa`), upper case, two header lines, a lone comma or six hints must never reach a variant instance. (Tasks 4 and 8; the header filter is the enforcement point: Spring Framework 7 splits a header value on commas before the lane predicate sees it, so some malformed values do enter the variant lane and are stripped there.)
2. Hint-free traffic with the flag on must be indistinguishable from today: same routes, same breaker and bulkhead keys, and no `X-Tpi-Served-By`. (Tasks 9 and 14)
3. An instance that declares a hint that is unlisted or malformed must never receive traffic from a request without a hint (it is neither stable nor a variant). (Task 6)
4. A hinted request to an excluded service (`users-service`) is served by a stable instance and the header is removed before the micro sees it. (Task 7)
5. A variant that answers 5xx, or is slower than the stable time limit, must not open the lane breaker for the wrong reason, and must never starve or trip the stable lane. (Task 10)

---

### Task 1: Branch off `develop` and record the baseline

**Files:**
- None changed.

**Interfaces:**
- Produces: the baseline numbers (tests run on a clean `develop`) that Task 2 and Task 14 compare against. Write them in the PR description, not in the repo.

- [ ] **Step 1: Clone and branch**

```bash
git clone git@github.com:2026-P4-BE/tpi-api-gateway.git tpi-api-gateway && cd tpi-api-gateway
git checkout develop && git pull --ff-only
git checkout -b feature/variant-routing
```

- [ ] **Step 2: Define `mvnd` (see header) and run the full suite on the clean branch**

Run: `mvnd verify 2>&1 | tee /tmp/gateway-baseline.log | tail -40`
Expected: `BUILD SUCCESS`. Record `Tests run: N` for the Surefire summary (call it `U0`) and for the Failsafe summary (`I0`). On 1.0.1 these were 94 and 72; `develop` is ahead, so they may differ.

- [ ] **Step 3: No commit** (nothing changed). Keep `/tmp/gateway-baseline.log`.

---

### Task 2: Apply the proven patch

**Files:**
- Apply: `docs/superpowers/plans/assets/variant-routing/gateway-variant-routing.patch` from the platform repo `tpi-system-compose` (17 files, +1425/-20, built on 1.0.1).
- Creates (from the patch): `loadbalancer/{ServedByHeaderFilter,VariantLanes,VariantLoadBalancerConfiguration,VariantServiceInstanceListSupplier}.java`, `config/properties/VariantProperties.java`, tests `VariantAllowlistRouteLocatorTest`, `BulkheadLaneKeyTest`, `VariantServiceInstanceListSupplierTest`, `ServedByHeaderFilterTest`, `VariantCircuitBreakerIT`, `VariantRoutingDisabledIT`, `VariantRoutingIT`, `VariantGatewayTest`.
- Modifies (from the patch): `ApiGatewayApplication.java`, `AllowlistRouteLocator.java`, `BulkheadFilter.java`, `application.yml`.

**Interfaces:**
- Produces (used by every later task): `VariantLanes.METADATA_KEY` / `VariantLanes.VARIANT`; `VariantServiceInstanceListSupplier.VARIANT_HEADER`; `ServedByHeaderFilter.SERVED_BY_HEADER`; `VariantProperties(boolean enabled)`; `AllowlistRouteLocator.VARIANT_BREAKER_SUFFIX` (package-private, value `".variant"`); `AllowlistRouteLocator.VARIANT_HINT_PATTERN`.

- [ ] **Step 1: Apply with a three-way merge**

```bash
PLATFORM=/absolute/path/to/your/tpi-system-compose/checkout   # the only value to fill in: where docs/superpowers/plans/assets/ lives
PATCH="$PLATFORM/docs/superpowers/plans/assets/variant-routing/gateway-variant-routing.patch"
git apply --3way --index "$PATCH"
git status --short
```
Expected: 17 paths staged. If `application.yml` reports a conflict (develop rewrote it), open it, keep both sides, and make sure the block below sits under the `gateway:` key (it is the only hunk that matters):

```yaml
  variants:
    enabled: ${GATEWAY_VARIANTS_ENABLED:false}
```

- [ ] **Step 2: Run the full suite with the flag off (default)**

Run: `mvnd verify 2>&1 | tee /tmp/gateway-after-patch.log | tail -40`
Expected: `BUILD SUCCESS`; Surefire `U0 + 17` tests, Failsafe `I0 + 16` tests, 0 failures. If the numbers differ, STOP: compare per-class counts with `/tmp/gateway-baseline.log`; the baseline classes must all be present and unchanged.

- [ ] **Step 3: Commit**

```bash
git add -A
git commit -m "feat(variants): add variant supplier, route lanes and lane-aware bulkhead

Behind gateway.variants.enabled (default false). With the flag off the stock
round-robin runs and the stable route is untouched."
```

---

### Task 3: One grammar for the header (`VariantGrammar`)

**Files:**
- Create: `src/main/java/ar/edu/utn/frc/tup/p4/apigateway/loadbalancer/VariantGrammar.java`
- Test: `src/test/java/ar/edu/utn/frc/tup/p4/apigateway/loadbalancer/VariantGrammarTest.java`

**Interfaces:**
- Produces: `VariantGrammar.LIST_PATTERN` (`String`, public), `VariantGrammar.isValidList(String) -> boolean`, `VariantGrammar.isValidHint(String) -> boolean`, `VariantGrammar.parse(String) -> List<String>` (empty when invalid).

- [ ] **Step 1: Write the failing test**

```java
package ar.edu.utn.frc.tup.p4.apigateway.loadbalancer;

import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * Unit tests for the single grammar of the {@code X-Tpi-Variant} header.
 */
class VariantGrammarTest {

    @ParameterizedTest
    @ValueSource(strings = {"ramiro", "a", "0", "ramiro,martina", "a,b,c,d,e", "a-b", "ab1-c2",
            "aaaaaaaaaaaaaaaaaaaaaaaa"})
    void accepts_valid_lists(String value) {
        assertThat(VariantGrammar.isValidList(value)).isTrue();
    }

    @ParameterizedTest
    @ValueSource(strings = {"", " ", "Ramiro", "ramiro, qa", " ramiro", "ramiro ", "-a", "a-", "a,,b", ",", "-",
            "a,b,c,d,e,f", "aaaaaaaaaaaaaaaaaaaaaaaaa", "a_b", "ramiro;x", "ramiro\n", "a,", ",a"})
    void rejects_invalid_lists(String value) {
        assertThat(VariantGrammar.isValidList(value)).isFalse();
    }

    @Test
    void rejects_null() {
        assertThat(VariantGrammar.isValidList(null)).isFalse();
        assertThat(VariantGrammar.isValidHint(null)).isFalse();
    }

    @Test
    void a_single_hint_cannot_contain_a_comma() {
        assertThat(VariantGrammar.isValidHint("ramiro")).isTrue();
        assertThat(VariantGrammar.isValidHint("ramiro,qa")).isFalse();
        assertThat(VariantGrammar.isValidHint("")).isFalse();
    }

    @Test
    void parse_returns_the_hints_in_order_or_nothing() {
        assertThat(VariantGrammar.parse("ramiro,martina")).containsExactly("ramiro", "martina");
        assertThat(VariantGrammar.parse("ramiro, martina")).isEmpty();
        assertThat(VariantGrammar.parse(null)).isEmpty();
    }
}
```

- [ ] **Step 2: Run it to see it fail**

Run: `mvnd -Dtest=VariantGrammarTest -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: compilation FAIL, `cannot find symbol: variable VariantGrammar`.

- [ ] **Step 3: Write the implementation**

```java
package ar.edu.utn.frc.tup.p4.apigateway.loadbalancer;

import java.util.List;
import java.util.regex.Pattern;

/**
 * The single grammar of the {@code X-Tpi-Variant} header: one to five hints
 * separated by a bare comma, each hint made of lower-case letters and digits
 * with inner hyphens, one to 24 characters. The platform edge nginx enforces
 * the same grammar; the gateway repeats it because its port is also reachable
 * without passing through nginx.
 */
public final class VariantGrammar {

    /** One hint: lower-case alphanumerics with inner hyphens, 1 to 24 characters. */
    static final String HINT = "[a-z0-9](?:[a-z0-9-]{0,22}[a-z0-9])?";

    /** A whole header line: one to five hints, bare commas, no spaces. */
    public static final String LIST_PATTERN = "^" + HINT + "(?:," + HINT + "){0,4}$";

    /** Compiled form of {@link #LIST_PATTERN}. */
    private static final Pattern LIST = Pattern.compile(LIST_PATTERN);

    /** Compiled form of a single hint. */
    private static final Pattern SINGLE = Pattern.compile("^" + HINT + "$");

    private VariantGrammar() {
    }

    /**
     * Tells whether a whole header line follows the grammar.
     *
     * @param value raw header line, may be {@code null}
     * @return {@code true} when it is a valid list of one to five hints
     */
    public static boolean isValidList(String value) {
        return value != null && LIST.matcher(value).matches();
    }

    /**
     * Tells whether one hint follows the grammar.
     *
     * @param hint a single hint, may be {@code null}
     * @return {@code true} when it is a valid hint
     */
    public static boolean isValidHint(String hint) {
        return hint != null && SINGLE.matcher(hint).matches();
    }

    /**
     * Splits one header line into its hints.
     *
     * @param value raw header line, may be {@code null}
     * @return the hints in order, or an empty list when the line is invalid
     */
    public static List<String> parse(String value) {
        return isValidList(value) ? List.of(value.split(",")) : List.of();
    }

}
```

- [ ] **Step 4: Run it to see it pass**

Run: `mvnd -Dtest=VariantGrammarTest -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: `Tests run: 29` (8 valid rows + 18 invalid rows + 3 plain tests), `Failures: 0`.

- [ ] **Step 5: Commit**

```bash
git add src/main/java/ar/edu/utn/frc/tup/p4/apigateway/loadbalancer/VariantGrammar.java \
        src/test/java/ar/edu/utn/frc/tup/p4/apigateway/loadbalancer/VariantGrammarTest.java
git commit -m "feat(variants): add the single X-Tpi-Variant grammar"
```

---

### Task 4: The supplier and the lane predicate use the grammar

**Files:**
- Modify: `src/main/java/ar/edu/utn/frc/tup/p4/apigateway/loadbalancer/VariantServiceInstanceListSupplier.java` (method `requestedHints` and the imports)
- Modify: `src/main/java/ar/edu/utn/frc/tup/p4/apigateway/config/AllowlistRouteLocator.java` (constant `VARIANT_HINT_PATTERN`)
- Modify tests: `.../config/VariantAllowlistRouteLocatorTest.java` (line with `"^[a-z0-9,-]+$"`), `.../loadbalancer/VariantServiceInstanceListSupplierTest.java`

**Interfaces:**
- Consumes: `VariantGrammar.parse`, `VariantGrammar.LIST_PATTERN`.
- Produces: the request side of the supplier accepts only a single, valid header line.

- [ ] **Step 1: Write the failing tests**

In `VariantServiceInstanceListSupplierTest`, add:

```java
    @Test
    void a_malformed_header_selects_only_stable_instances() {
        assertThat(ids(select("ramiro, qa"))).containsExactly("users-stable");
        assertThat(ids(select("Ramiro"))).containsExactly("users-stable");
        assertThat(ids(select("ramiro", "qa"))).containsExactly("users-stable");
        assertThat(ids(select(","))).containsExactly("users-stable");
        assertThat(ids(select("a,b,c,d,e,ramiro"))).containsExactly("users-stable");
    }
```

In `VariantAllowlistRouteLocatorTest`, replace `.containsEntry("regexp", "^[a-z0-9,-]+$")` with:

```java
                .containsEntry("regexp", VariantGrammar.LIST_PATTERN);
```
and add `import ar.edu.utn.frc.tup.p4.apigateway.loadbalancer.VariantGrammar;`.

- [ ] **Step 2: Run to see them fail**

Run: `mvnd -Dtest='VariantServiceInstanceListSupplierTest,VariantAllowlistRouteLocatorTest' -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: FAIL in `a_malformed_header_selects_only_stable_instances` (the current supplier trims `ramiro, qa` and selects the ramiro instance) and in the regexp assertion.

- [ ] **Step 3: Implement**

In `VariantServiceInstanceListSupplier`, replace the whole body of `requestedHints` after the `headers == null` check with:

```java
        List<String> values = headers.get(VARIANT_HEADER);
        if (values == null || values.size() != 1) {
            return List.of();
        }
        return VariantGrammar.parse(values.get(0));
```
Update the `@return` of `requestedHints` to `the grammar-validated hints in order, or an empty list when the header is absent, repeated, or invalid`. Delete the now unused imports `java.util.ArrayList`, `java.util.LinkedHashSet`, `java.util.Set`. Keep `splitCsv` (it still reads the instance `hint` metadata, which stays lenient on purpose: see Task 6).

In `AllowlistRouteLocator`, replace the constant and its Javadoc:

```java
    /**
     * Regex a header value must match to enter the variant lane: the single
     * grammar of {@code X-Tpi-Variant}. Anything else stays on the stable route.
     */
    static final String VARIANT_HINT_PATTERN = VariantGrammar.LIST_PATTERN;
```
and add `import ar.edu.utn.frc.tup.p4.apigateway.loadbalancer.VariantGrammar;`.

- [ ] **Step 4: Run to see them pass**

Run: `mvnd -Dtest='VariantServiceInstanceListSupplierTest,VariantAllowlistRouteLocatorTest' -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: all green.

- [ ] **Step 5: Commit**

```bash
git add -A
git commit -m "fix(variants): enforce one header grammar in the supplier and the lane predicate"
```

---

### Task 5: Variant properties (hints, lane timeout, excluded services)

**Files:**
- Modify: `src/main/java/ar/edu/utn/frc/tup/p4/apigateway/config/properties/VariantProperties.java`
- Modify: `src/main/resources/application.yml` (the `variants:` block added by the patch)
- Test: `src/test/java/ar/edu/utn/frc/tup/p4/apigateway/config/properties/VariantPropertiesTest.java`

**Interfaces:**
- Produces: `VariantProperties(boolean enabled, Duration laneTimeout, List<String> hints, List<String> excludedServices)`; convenience `new VariantProperties(boolean enabled)`; accessors `enabled()`, `laneTimeout()`, `hints()`, `excludedServices()`. Defaults: lane timeout 28 s, no hints, excluded `["users-service"]`. With the flag on, an invalid hint in `hints` throws `IllegalArgumentException` at construction (startup fails fast); with the flag off nothing is validated. The canonical constructor carries `@ConstructorBinding`: with two constructors Spring Boot cannot deduce which one to bind and falls back to JavaBean binding, which a record cannot satisfy (the gateway would not start).

- [ ] **Step 1: Write the failing test**

```java
package ar.edu.utn.frc.tup.p4.apigateway.config.properties;

import org.junit.jupiter.api.Test;

import java.time.Duration;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

/**
 * Unit tests for the defaults and the fail-fast validation of the variant settings.
 */
class VariantPropertiesTest {

    @Test
    void the_defaults_allow_no_hint_exclude_users_service_and_give_the_lane_28_seconds() {
        VariantProperties props = new VariantProperties(true);

        assertThat(props.enabled()).isTrue();
        assertThat(props.hints()).isEmpty();
        assertThat(props.excludedServices()).containsExactly("users-service");
        assertThat(props.laneTimeout()).isEqualTo(Duration.ofSeconds(28));
    }

    @Test
    void an_empty_excluded_list_is_kept_and_not_replaced_by_the_default() {
        VariantProperties props = new VariantProperties(true, null, List.of(), List.of());

        assertThat(props.excludedServices()).isEmpty();
    }

    @Test
    void an_invalid_hint_in_the_allowlist_fails_at_startup() {
        assertThatThrownBy(() -> new VariantProperties(true, null, List.of("ramiro", "Martina"), null))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("Martina");
    }

    @Test
    void with_the_flag_off_a_typo_in_the_allowlist_does_not_stop_the_gateway() {
        assertThatCode(() -> new VariantProperties(false, null, List.of("Martina"), null)).doesNotThrowAnyException();
    }
}
```

- [ ] **Step 2: Run to see it fail**

Run: `mvnd -Dtest=VariantPropertiesTest -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: compilation FAIL (the record has one component).

- [ ] **Step 3: Implement**

Replace the whole file:

```java
package ar.edu.utn.frc.tup.p4.apigateway.config.properties;

import ar.edu.utn.frc.tup.p4.apigateway.loadbalancer.VariantGrammar;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.boot.context.properties.bind.ConstructorBinding;

import java.time.Duration;
import java.util.List;

/**
 * Variant routing settings. Off by default: with the flag off the stock
 * round-robin runs and {@code X-Tpi-Variant} is ignored.
 *
 * @param enabled whether the variant supplier and the variant route lane are wired
 * @param laneTimeout time limit of the variant lane breakers, longer than the stable one so a
 *                    developer can debug a variant
 * @param hints the hints that are allowed to select an instance; an instance declaring only other
 *              hints is ignored
 * @param excludedServices services that never get a variant lane (their hinted requests go stable)
 */
// Four components need four @param tags; the 6-line Javadoc cap cannot fit them.
@SuppressWarnings("PMD.CommentSize")
@ConfigurationProperties(prefix = "gateway.variants")
public record VariantProperties(boolean enabled,
                                Duration laneTimeout,
                                List<String> hints,
                                List<String> excludedServices) {

    /**
     * Default time limit of the variant lane: above the production gateway timeout (25 s),
     * below nginx's 30 s read timeout.
     */
    private static final Duration DEFAULT_LANE_TIMEOUT = Duration.ofSeconds(28);

    /** Services that never get a variant lane unless the property says otherwise. */
    private static final List<String> DEFAULT_EXCLUDED = List.of("users-service");

    /**
     * Applies the defaults and, with the flag on, validates every allowed hint against the grammar
     * (a typo in the allowlist of a gateway whose feature is off must not stop it).
     *
     * @param enabled whether the variant lane is wired
     * @param laneTimeout lane time limit, {@code null} for the default
     * @param hints allowed hints, {@code null} for none
     * @param excludedServices excluded services, {@code null} for the default
     */
    @ConstructorBinding
    @SuppressWarnings("PMD.UnusedAssignment")   // false positive: PMD misses the implicit field assignment of a compact constructor
    public VariantProperties {
        laneTimeout = laneTimeout == null ? DEFAULT_LANE_TIMEOUT : laneTimeout;
        hints = hints == null ? List.of() : List.copyOf(hints);
        excludedServices = excludedServices == null ? DEFAULT_EXCLUDED : List.copyOf(excludedServices);
        if (enabled) {
            for (String hint : hints) {
                if (!VariantGrammar.isValidHint(hint)) {
                    throw new IllegalArgumentException("gateway.variants.hints contains an invalid hint: " + hint);
                }
            }
        }
    }

    /**
     * Creates the settings with every default, for callers that only care about the flag.
     *
     * @param variantsEnabled whether the variant lane is wired
     */
    public VariantProperties(boolean variantsEnabled) {
        this(variantsEnabled, null, null, null);
    }
}
```

In `application.yml` replace the `variants:` block by:

```yaml
  variants:
    enabled: ${GATEWAY_VARIANTS_ENABLED:false}
    lane-timeout: ${GATEWAY_VARIANTS_LANE_TIMEOUT:28s}
    hints: ${GATEWAY_VARIANTS_HINTS:}
    excluded-services: ${GATEWAY_VARIANTS_EXCLUDED_SERVICES:users-service}
```
Keep the explanatory comment above it, and extend it with one line: `# hints: the allowlist of hints (CSV). Empty = no hint can select a variant.`

- [ ] **Step 4: Run to see it pass**

Run: `mvnd -Dtest=VariantPropertiesTest -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: 4 tests green (defaults, empty exclusions, invalid hint with the flag on, typo with the flag off).

- [ ] **Step 5: Keep the existing variant ITs working** (they use `users-service` and invented hints)

In `src/test/java/.../support/VariantGatewayTest.java`, inside `variantInstances(DynamicPropertyRegistry r)` add as the first two lines:

```java
        r.add("gateway.variants.hints", () -> "ramiro,qa,martina,broken,solo");
        r.add("gateway.variants.excluded-services", () -> "");
```

- [ ] **Step 6: Commit**

```bash
git add -A
git commit -m "feat(variants): add hint allowlist, lane timeout and excluded services settings"
```

---

### Task 6: The hint allowlist selects instances (decision D1)

**Files:**
- Modify: `src/main/java/.../loadbalancer/VariantServiceInstanceListSupplier.java`
- Modify: `src/main/java/.../loadbalancer/VariantLoadBalancerConfiguration.java`
- Test: `src/test/java/.../loadbalancer/VariantServiceInstanceListSupplierTest.java`

**Interfaces:**
- Consumes: `VariantProperties.hints()`.
- Produces: `new VariantServiceInstanceListSupplier(ServiceInstanceListSupplier delegate, Collection<String> hints)` (the parameter is not called `allowedHints`: Checkstyle `HiddenField` rejects a parameter named like a field). An instance whose declared hints are all unlisted is neither stable nor a variant, and is logged once as `VARIANT_HINT_NOT_ALLOWED`.

- [ ] **Step 1: Write the failing tests**

In `VariantServiceInstanceListSupplierTest`: change the field to pass the allowlist,

```java
    private final VariantServiceInstanceListSupplier supplier =
            new VariantServiceInstanceListSupplier(delegate(List.of(STABLE, RAMIRO, QA)),
                    Set.of("ramiro", "qa", "martina"));
```
add `import java.util.Set;`, add an overload of the helper next to `select(String...)`:

```java
    private List<ServiceInstance> selectWith(VariantServiceInstanceListSupplier custom, String... headerValues) {
        MockServerHttpRequest.BaseBuilder<?> builder =
                MockServerHttpRequest.get("http://localhost/api/users/public/ping");
        for (String value : headerValues) {
            builder.header(VARIANT_HEADER, value);
        }
        RequestData data = new RequestData(builder.build());
        Request<RequestDataContext> request = new DefaultRequest<>(new RequestDataContext(data));
        return custom.get(request).blockFirst();
    }
```
and add the tests:

```java
    @Test
    void a_hint_that_is_not_on_the_allowlist_never_selects_an_instance() {
        VariantServiceInstanceListSupplier onlyQa = new VariantServiceInstanceListSupplier(
                delegate(List.of(STABLE, RAMIRO, QA)), Set.of("qa"));

        assertThat(ids(selectWith(onlyQa, "ramiro"))).containsExactly("users-stable");
        assertThat(ids(selectWith(onlyQa, "qa"))).containsExactly("users-qa");
    }

    @Test
    void with_an_empty_allowlist_no_variant_is_ever_returned_and_hinted_instances_are_not_stable() {
        VariantServiceInstanceListSupplier none = new VariantServiceInstanceListSupplier(
                delegate(List.of(STABLE, RAMIRO, QA)), Set.of());

        assertThat(ids(selectWith(none))).containsExactly("users-stable");
        assertThat(ids(selectWith(none, "ramiro"))).containsExactly("users-stable");
    }

    @Test
    void an_instance_with_a_malformed_hint_is_never_served_to_hint_free_requests() {
        ServiceInstance typo = instance("users-typo", "Ramiro");
        VariantServiceInstanceListSupplier custom = new VariantServiceInstanceListSupplier(
                delegate(List.of(STABLE, typo)), Set.of("ramiro"));

        assertThat(ids(selectWith(custom))).containsExactly("users-stable");
        assertThat(ids(selectWith(custom, "ramiro"))).containsExactly("users-stable");
    }

    @Test
    void an_instance_whose_hint_is_only_a_comma_is_not_stable() {
        ServiceInstance comma = instance("users-comma", ",");
        VariantServiceInstanceListSupplier custom = new VariantServiceInstanceListSupplier(
                delegate(List.of(STABLE, comma)), Set.of("ramiro"));

        assertThat(ids(selectWith(custom))).containsExactly("users-stable");
    }
```
The existing test `rule5_a_service_with_only_variants_and_no_match_returns_an_empty_list` builds the supplier with one argument and no longer compiles; give it the allowlist too:

```java
        VariantServiceInstanceListSupplier variantsOnly =
                new VariantServiceInstanceListSupplier(delegate(List.of(RAMIRO, QA)),
                        Set.of("ramiro", "qa", "martina"));
```

- [ ] **Step 2: Run to see them fail**

Run: `mvnd -Dtest=VariantServiceInstanceListSupplierTest -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: compilation FAIL (constructor with two arguments does not exist).

- [ ] **Step 3: Implement the supplier**

Add imports `java.util.Collection`, `java.util.Set`, `java.util.concurrent.ConcurrentHashMap`, `org.slf4j.Logger`, `org.slf4j.LoggerFactory`. Add the members and replace the constructor and `select`:

```java
    /** Logger of the ignored-hint warnings. */
    private static final Logger LOG = LoggerFactory.getLogger(VariantServiceInstanceListSupplier.class);

    /** Hints allowed to select an instance. */
    private final Set<String> allowedHints;

    /** Instances already reported as ignored, so the warning is logged once. */
    private final Set<String> reportedIgnored = ConcurrentHashMap.newKeySet();

    /**
     * Creates the supplier on top of the stock discovery chain.
     *
     * @param delegate stock supplier that resolves the full instance list
     * @param hints hints allowed to select an instance; an empty collection allows no variant
     */
    public VariantServiceInstanceListSupplier(ServiceInstanceListSupplier delegate,
                                              Collection<String> hints) {
        super(delegate);
        this.allowedHints = Set.copyOf(hints);
    }
```
```java
    private List<ServiceInstance> select(List<ServiceInstance> instances, List<String> requestedHints) {
        reportIgnored(instances);
        for (String hint : requestedHints) {
            if (!allowedHints.contains(hint)) {
                continue;
            }
            List<ServiceInstance> matches = instances.stream()
                    .filter(instance -> declaredHints(instance).contains(hint))
                    .toList();
            if (!matches.isEmpty()) {
                return matches;
            }
        }
        return stableInstances(instances);
    }

    /**
     * Logs once every instance that declares hints but none of them is allowed.
     *
     * @param instances all instances registered for the service
     */
    private void reportIgnored(List<ServiceInstance> instances) {
        for (ServiceInstance instance : instances) {
            List<String> declared = declaredHints(instance);
            if (!declared.isEmpty() && declared.stream().noneMatch(allowedHints::contains)
                    && reportedIgnored.add(instance.getInstanceId() + "=" + declared)) {
                LOG.warn("VARIANT_HINT_NOT_ALLOWED service={} instance={} hints={}",
                        instance.getServiceId(), instance.getInstanceId(), declared);
            }
        }
    }
```
Keep the Javadoc style of the file on `select` (add `@param`/`@return` as already there). In `declaredHints` replace `return splitCsv(raw);` with `List<String> tokens = splitCsv(raw);` and `return tokens.isEmpty() ? List.of(raw) : tokens;`: a registered but malformed hint such as `,` must never count as "no hint" (stable).

- [ ] **Step 4: Implement the configuration**

Replace the body of `VariantLoadBalancerConfiguration` (drop the `VARIANT_FILTER` constant and the `ServiceInstanceListSupplierBuilder` import):

```java
    @Bean
    @Primary
    @ConditionalOnProperty(prefix = "gateway.variants", name = "enabled", havingValue = "true")
    public ServiceInstanceListSupplier variantServiceInstanceListSupplier(ConfigurableApplicationContext context) {
        VariantProperties variants = context.getBean(VariantProperties.class);
        return ServiceInstanceListSupplier.builder()
                .withDiscoveryClient()
                .withCaching()
                .with((ctx, delegate) -> new VariantServiceInstanceListSupplier(delegate, variants.hints()))
                .build(context);
    }
```
Add `import ar.edu.utn.frc.tup.p4.apigateway.config.properties.VariantProperties;`. Update the Javadoc of the method (`@param context ...`, `@return ...`) as it was.

- [ ] **Step 5: Run unit tests, then the variant ITs**

Run: `mvnd -Dtest=VariantServiceInstanceListSupplierTest -Dsurefire.failIfNoSpecifiedTests=false test` → green.
Run: `mvnd -Dtest=NoSuchTest -Dsurefire.failIfNoSpecifiedTests=false -Dit.test='VariantRoutingIT,VariantCircuitBreakerIT,VariantRoutingDisabledIT' verify` → green (the hints are allowed through `VariantGatewayTest`, Task 5 step 5).

- [ ] **Step 6: Commit**

```bash
git add -A
git commit -m "feat(variants): only allowlisted hints can select an instance"
```

---

### Task 7: Excluded services get no lane (decision D5)

**Files:**
- Modify: `src/main/java/.../config/AllowlistRouteLocator.java`
- Test: `src/test/java/.../config/VariantAllowlistRouteLocatorTest.java`
- Create test: `src/test/java/.../integration/VariantExcludedServiceIT.java`

**Interfaces:**
- Consumes: `VariantProperties.excludedServices()`.
- Produces: for an excluded service only the stable route exists even with the flag on.

- [ ] **Step 1: Write the failing tests**

In `VariantAllowlistRouteLocatorTest` add:

```java
    @Test
    void an_excluded_service_gets_no_variant_lane_even_with_the_flag_on() {
        AllowlistRouteLocator locator = new AllowlistRouteLocator(props,
                new VariantProperties(true, null, null, List.of("users-service")));

        List<RouteDefinition> definitions =
                locator.allowlistRouteDefinitions().getRouteDefinitions().collectList().block();

        assertThat(definitions).extracting(RouteDefinition::getId).containsExactly(STABLE_ID);
    }
```
The existing helper `definitions(boolean)` of that test builds `new VariantProperties(enabled)`, whose default now excludes `users-service`, the service of the fixture: the existing lane tests would stop seeing the lane. Make the helper pass an empty exclusion list:

```java
    private List<RouteDefinition> definitions(boolean enabled) {
        AllowlistRouteLocator locator = new AllowlistRouteLocator(props,
                new VariantProperties(enabled, null, null, List.of()));
        return locator.allowlistRouteDefinitions().getRouteDefinitions().collectList().block();
    }
```

Create `VariantExcludedServiceIT.java`:

```java
package ar.edu.utn.frc.tup.p4.apigateway.integration;

import ar.edu.utn.frc.tup.p4.apigateway.loadbalancer.ServedByHeaderFilter;
import ar.edu.utn.frc.tup.p4.apigateway.support.AbstractGatewayTest;
import okhttp3.mockwebserver.RecordedRequest;
import org.junit.jupiter.api.Test;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;

import static ar.edu.utn.frc.tup.p4.apigateway.loadbalancer.VariantServiceInstanceListSupplier.VARIANT_HEADER;
import static org.assertj.core.api.Assertions.assertThat;

/**
 * With the flag on and the default exclusion, a hinted request to
 * {@code users-service} is served as stable traffic and the header never reaches the micro.
 */
class VariantExcludedServiceIT extends AbstractGatewayTest {

    @DynamicPropertySource
    static void variantsEnabled(DynamicPropertyRegistry r) {
        r.add("gateway.variants.enabled", () -> "true");
        r.add("gateway.variants.hints", () -> "ramiro");
    }

    @Test
    void a_hinted_request_to_an_excluded_service_is_served_stable_and_loses_the_header() throws Exception {
        client.get().uri("/api/users/public/ping").header(VARIANT_HEADER, "ramiro")
                .exchange().expectStatus().isOk()
                .expectHeader().doesNotExist(ServedByHeaderFilter.SERVED_BY_HEADER);

        RecordedRequest received = lastRequestToDestination();
        assertThat(received.getHeader(VARIANT_HEADER)).isNull();
    }
}
```
(`VariantExcludedServiceIT` extends `AbstractGatewayTest`, not `VariantGatewayTest`, so the default exclusion applies and no variant instances exist.) This IT only passes once Task 8 removes the header, so write it now and expect it to fail on the header assertion until then.

- [ ] **Step 2: Run the unit test to see it fail**

Run: `mvnd -Dtest=VariantAllowlistRouteLocatorTest -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: FAIL in `an_excluded_service_gets_no_variant_lane...` (two ids returned).

- [ ] **Step 3: Implement**

In `AllowlistRouteLocator` add a field and set it in the autowired constructor:

```java
    /** Services that never get a variant lane. */
    private final Set<String> excludedServices;
```
```java
        this.excludedServices = Set.copyOf(variantProperties.excludedServices());
```
and add `import java.util.Set;`. Change `routesFor`:

```java
    private Stream<RouteDefinition> routesFor(String serviceId) {
        RouteDefinition stable = routeFor(serviceId);
        if (!variantsEnabled || excludedServices.contains(serviceId)) {
            return Stream.of(stable);
        }
        return Stream.of(variantRouteFor(serviceId), stable);
    }
```

- [ ] **Step 4: Run to see the unit test pass**

Run: `mvnd -Dtest=VariantAllowlistRouteLocatorTest -Dsurefire.failIfNoSpecifiedTests=false test` → green.

- [ ] **Step 5: Commit** (the new IT stays red until Task 8; commit it with that task if the pipeline requires green commits, otherwise commit now)

```bash
git add -A
git commit -m "feat(variants): never create a variant lane for excluded services"
```

---

### Task 8: Sanitise the header and strip `fu_at` on the lane

**Files:**
- Create: `src/main/java/.../loadbalancer/VariantHeaderFilter.java`
- Test: `src/test/java/.../loadbalancer/VariantHeaderFilterTest.java`
- Create test: `src/test/java/.../integration/VariantHeaderFilterIT.java`

**Interfaces:**
- Consumes: `VariantGrammar.isValidList`, `VariantLanes`, `VariantServiceInstanceListSupplier.VARIANT_HEADER`, `CookieOrHeaderBearerConverter.ACCESS_COOKIE`.
- Produces: `VariantHeaderFilter` (`GlobalFilter`, order `VariantHeaderFilter.ORDER` = 95) that (a) removes `X-Tpi-Variant` unless the request is on the variant lane and the header is exactly one valid line, (b) removes the `fu_at` cookie from the `Cookie` header on the variant lane. Package-private static helpers `removeAccessCookie(HttpHeaders)` and `withoutAccessCookie(String)`.

- [ ] **Step 1: Write the failing unit test**

```java
package ar.edu.utn.frc.tup.p4.apigateway.loadbalancer;

import org.junit.jupiter.api.Test;
import org.springframework.cloud.gateway.filter.ReactiveLoadBalancerClientFilter;
import org.springframework.http.HttpHeaders;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * Unit tests for the cookie stripping done on the variant lane.
 */
class VariantHeaderFilterTest {

    @Test
    void removes_only_the_access_cookie_and_keeps_the_others_in_order() {
        assertThat(VariantHeaderFilter.withoutAccessCookie("fu_at=abc; theme=dark")).isEqualTo("theme=dark");
        assertThat(VariantHeaderFilter.withoutAccessCookie("theme=dark; fu_at=abc; lang=es"))
                .isEqualTo("theme=dark; lang=es");
        assertThat(VariantHeaderFilter.withoutAccessCookie("fu_at=abc")).isEmpty();
        assertThat(VariantHeaderFilter.withoutAccessCookie("fu_at_other=1; x=2")).isEqualTo("fu_at_other=1; x=2");
    }

    @Test
    void drops_the_cookie_header_when_nothing_is_left() {
        HttpHeaders headers = new HttpHeaders();
        headers.add(HttpHeaders.COOKIE, "fu_at=abc");

        VariantHeaderFilter.removeAccessCookie(headers);

        assertThat(headers.containsHeader(HttpHeaders.COOKIE)).isFalse();
    }

    @Test
    void handles_several_cookie_lines() {
        HttpHeaders headers = new HttpHeaders();
        headers.add(HttpHeaders.COOKIE, "fu_at=abc; a=1");
        headers.add(HttpHeaders.COOKIE, "b=2");

        VariantHeaderFilter.removeAccessCookie(headers);

        assertThat(headers.get(HttpHeaders.COOKIE)).containsExactly("a=1", "b=2");
    }

    @Test
    void runs_after_the_bulkhead_and_before_the_load_balancer_filter() {
        int bulkheadOrder = 90;
        assertThat(new VariantHeaderFilter().getOrder())
                .isGreaterThan(bulkheadOrder)
                .isLessThan(ReactiveLoadBalancerClientFilter.LOAD_BALANCER_CLIENT_FILTER_ORDER);
    }
}
```

- [ ] **Step 2: Run to see it fail**

Run: `mvnd -Dtest=VariantHeaderFilterTest -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: compilation FAIL (`VariantHeaderFilter` does not exist).

- [ ] **Step 3: Implement the filter**

```java
package ar.edu.utn.frc.tup.p4.apigateway.loadbalancer;

import ar.edu.utn.frc.tup.p4.apigateway.security.CookieOrHeaderBearerConverter;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.cloud.gateway.filter.GatewayFilterChain;
import org.springframework.cloud.gateway.filter.GlobalFilter;
import org.springframework.cloud.gateway.route.Route;
import org.springframework.core.Ordered;
import org.springframework.http.HttpHeaders;
import org.springframework.stereotype.Component;
import org.springframework.web.server.ServerWebExchange;
import reactor.core.publisher.Mono;

import java.util.Arrays;
import java.util.List;
import java.util.stream.Collectors;

import static org.springframework.cloud.gateway.support.ServerWebExchangeUtils.GATEWAY_ROUTE_ATTR;

/**
 * Keeps the variant machinery honest. On every route that is not the variant
 * lane it removes {@code X-Tpi-Variant}, so a hinted request to a service
 * without a lane (the static jwks route, an excluded service) is plain stable
 * traffic. On the variant lane it keeps the header only when it is exactly one
 * line that follows {@link VariantGrammar}, and it removes the access-token
 * cookie so a selected variant never receives the caller's session credential.
 * Wired only while {@code gateway.variants.enabled=true}.
 */
@Component
@ConditionalOnProperty(prefix = "gateway.variants", name = "enabled", havingValue = "true")
// The Javadoc states the two behaviours of the filter: trimming it to six lines would drop the contract.
@SuppressWarnings({"PMD.AtLeastOneConstructor", "PMD.CommentSize"})
public class VariantHeaderFilter implements GlobalFilter, Ordered {

    /** After the bulkhead (90) and long before the load-balancer filter (10150). */
    public static final int ORDER = 95;

    /**
     * Sanitises the variant header and the access cookie, then continues the chain.
     *
     * @param exchange the current exchange
     * @param chain the rest of the filter chain
     * @return completion of the filtered exchange
     */
    @Override
    public Mono<Void> filter(ServerWebExchange exchange, GatewayFilterChain chain) {
        boolean lane = isVariantLane(exchange);
        List<String> values = exchange.getRequest().getHeaders().get(VariantServiceInstanceListSupplier.VARIANT_HEADER);
        if (values == null && !lane) {
            return chain.filter(exchange);
        }
        boolean keepHeader = lane && values != null && values.size() == 1
                && VariantGrammar.isValidList(values.get(0));
        ServerWebExchange sanitized = exchange.mutate().request(request -> request.headers(headers -> {
            if (!keepHeader) {
                headers.remove(VariantServiceInstanceListSupplier.VARIANT_HEADER);
            }
            if (lane) {
                removeAccessCookie(headers);
            }
        })).build();
        return chain.filter(sanitized);
    }

    /**
     * Runs after the bulkhead.
     *
     * @return {@link #ORDER}
     */
    @Override
    public int getOrder() {
        return ORDER;
    }

    /**
     * Tells whether the matched route is the variant lane.
     *
     * @param exchange the current exchange
     * @return {@code true} when the route metadata marks it as the variant lane
     */
    private static boolean isVariantLane(ServerWebExchange exchange) {
        Route route = exchange.getAttribute(GATEWAY_ROUTE_ATTR);
        return route != null && VariantLanes.VARIANT.equals(route.getMetadata().get(VariantLanes.METADATA_KEY));
    }

    /**
     * Removes the access-token cookie from every {@code Cookie} line and drops lines that become empty.
     *
     * @param headers the request headers, modified in place
     */
    static void removeAccessCookie(HttpHeaders headers) {
        List<String> cookies = headers.get(HttpHeaders.COOKIE);
        if (cookies == null) {
            return;
        }
        List<String> cleaned = cookies.stream()
                .map(VariantHeaderFilter::withoutAccessCookie)
                .filter(line -> !line.isBlank())
                .toList();
        headers.remove(HttpHeaders.COOKIE);
        cleaned.forEach(line -> headers.add(HttpHeaders.COOKIE, line));
    }

    /**
     * Removes the access-token pair from one {@code Cookie} line.
     *
     * @param cookieLine one {@code Cookie} header value
     * @return the same line without the access cookie, pairs joined by {@code "; "}
     */
    static String withoutAccessCookie(String cookieLine) {
        String prefix = CookieOrHeaderBearerConverter.ACCESS_COOKIE + "=";
        return Arrays.stream(cookieLine.split(";"))
                .map(String::trim)
                .filter(pair -> !pair.isEmpty() && !pair.startsWith(prefix))
                .collect(Collectors.joining("; "));
    }

}
```

- [ ] **Step 4: Run the unit test to see it pass**

Run: `mvnd -Dtest=VariantHeaderFilterTest -Dsurefire.failIfNoSpecifiedTests=false test` → 4 tests green.

- [ ] **Step 5: Write the integration test**

```java
package ar.edu.utn.frc.tup.p4.apigateway.integration;

import ar.edu.utn.frc.tup.p4.apigateway.security.CookieOrHeaderBearerConverter;
import ar.edu.utn.frc.tup.p4.apigateway.support.TokenFactory;
import ar.edu.utn.frc.tup.p4.apigateway.support.VariantGatewayTest;
import okhttp3.mockwebserver.RecordedRequest;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.data.redis.core.ReactiveStringRedisTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.springframework.test.web.reactive.server.WebTestClient;

import java.util.UUID;

import static ar.edu.utn.frc.tup.p4.apigateway.loadbalancer.VariantServiceInstanceListSupplier.VARIANT_HEADER;
import static org.assertj.core.api.Assertions.assertThat;

/**
 * The variant lane only carries a clean header and never carries the caller's access cookie.
 */
class VariantHeaderFilterIT extends VariantGatewayTest {

    @Autowired
    ReactiveStringRedisTemplate redis;

    @DynamicPropertySource
    static void variantsEnabled(DynamicPropertyRegistry r) {
        r.add("gateway.variants.enabled", () -> "true");
    }

    private WebTestClient.ResponseSpec ping(String... hintValues) {
        WebTestClient.RequestHeadersSpec<?> spec = client.get().uri("/api/users/public/ping");
        for (String hint : hintValues) {
            spec = spec.header(VARIANT_HEADER, hint);
        }
        return spec.exchange();
    }

    @Test
    void a_header_with_a_space_reaches_no_variant_instance() throws Exception {
        int ramiro = RAMIRO_A.getRequestCount() + RAMIRO_B.getRequestCount() + QA.getRequestCount();

        ping("ramiro, qa").expectStatus().isOk();

        assertThat(RAMIRO_A.getRequestCount() + RAMIRO_B.getRequestCount() + QA.getRequestCount())
                .as("no variant instance saw the request").isEqualTo(ramiro);
        assertThat(lastRequestToDestination().getHeader(VARIANT_HEADER)).isNull();
    }

    @Test
    void two_header_lines_are_dropped_and_the_request_goes_to_a_stable_instance() throws Exception {
        int variants = RAMIRO_A.getRequestCount() + RAMIRO_B.getRequestCount() + QA.getRequestCount();

        ping("ramiro", "qa").expectStatus().isOk();

        assertThat(RAMIRO_A.getRequestCount() + RAMIRO_B.getRequestCount() + QA.getRequestCount())
                .isEqualTo(variants);
        assertThat(lastRequestToDestination().getHeader(VARIANT_HEADER)).isNull();
    }

    @Test
    void upper_case_and_a_lone_comma_never_select_a_variant() throws Exception {
        int variants = RAMIRO_A.getRequestCount() + RAMIRO_B.getRequestCount() + QA.getRequestCount();

        ping("Ramiro").expectStatus().isOk();
        ping(",").expectStatus().isOk();
        ping("Ramiro,ramiro").expectStatus().isOk();
        ping("-").expectStatus().isOk();
        ping("a,b,c,d,e,ramiro").expectStatus().isOk();

        assertThat(RAMIRO_A.getRequestCount() + RAMIRO_B.getRequestCount() + QA.getRequestCount())
                .isEqualTo(variants);
    }

    @Test
    void the_variant_lane_strips_the_access_cookie_and_keeps_the_other_cookies() throws Exception {
        UUID user = UUID.randomUUID();
        seedSession(redis, user, "sid-variant");
        String jwt = TokenFactory.person(user, "sid-variant");

        client.get().uri("/api/users/me")
                .cookie(CookieOrHeaderBearerConverter.ACCESS_COOKIE, jwt)
                .cookie("theme", "dark")
                .header(VARIANT_HEADER, "ramiro")
                .exchange().expectStatus().isOk();

        RecordedRequest received = requestToAnyRamiro();
        assertThat(received.getHeader("Cookie")).isEqualTo("theme=dark");
        assertThat(received.getHeader(VARIANT_HEADER)).isEqualTo("ramiro");
    }

    @Test
    void the_stable_lane_keeps_the_access_cookie_exactly_as_today() throws Exception {
        UUID user = UUID.randomUUID();
        seedSession(redis, user, "sid-stable");
        String jwt = TokenFactory.person(user, "sid-stable");

        client.get().uri("/api/users/me")
                .cookie(CookieOrHeaderBearerConverter.ACCESS_COOKIE, jwt)
                .exchange().expectStatus().isOk();

        assertThat(lastRequestToDestination().getHeader("Cookie"))
                .contains(CookieOrHeaderBearerConverter.ACCESS_COOKIE + "=");
    }
}
```

- [ ] **Step 6: Run the new ITs and the ones from Task 7**

Run: `mvnd -Dtest=NoSuchTest -Dsurefire.failIfNoSpecifiedTests=false -Dit.test='VariantHeaderFilterIT,VariantExcludedServiceIT,VariantRoutingIT' verify`
Expected: all green. If `the_stable_lane_keeps_the_access_cookie...` fails because the gateway already drops the cookie before the micro, STOP and report: it contradicts review finding F2 and changes the credential-stripping task.

- [ ] **Step 7: Commit**

```bash
git add -A
git commit -m "feat(variants): sanitise X-Tpi-Variant and strip the access cookie on the variant lane"
```

---

### Task 9: `X-Tpi-Served-By` only for hinted requests

**Files:**
- Modify: `src/main/java/.../loadbalancer/ServedByHeaderFilter.java`
- Modify tests: `.../integration/VariantRoutingIT.java`, `.../integration/VariantCircuitBreakerIT.java`, `.../loadbalancer/ServedByHeaderFilterTest.java`

**Interfaces:**
- Produces: the header is written only when the request still carries a (valid) `X-Tpi-Variant`. Hint-free responses are untouched.

- [ ] **Step 1: Update the tests first**

Five assertions expect the header on a request without a hint. In each of them, replace
`.expectHeader().valueEquals(ServedByHeaderFilter.SERVED_BY_HEADER, "users-stable")` with
`.expectHeader().doesNotExist(ServedByHeaderFilter.SERVED_BY_HEADER)`:

- `VariantRoutingIT.rule3_a_request_WITHOUT_the_header_is_served_only_by_a_stable_instance`
- `VariantRoutingIT.rule6_served_by_reports_the_instance_of_the_hop` (its first `ping()`; the `ping("ramiro")` and later ones keep the header)
- `VariantRoutingIT.p3_a_HUNG_variant_does_not_consume_the_stable_lane_bulkhead` (the `ping()` inside the `try`)
- `VariantCircuitBreakerIT.p1_A_BROKEN_variant_opens_ONLY_its_lane_and_the_stable_traffic_keeps_flowing`
- `VariantCircuitBreakerIT.the_variant_lane_breaker_is_shared_by_EVERY_variant_of_the_service`

Requests that carry a hint (`ping("ghost")`, `ping("does-not-exist")`, ...) keep `valueEquals(..., "users-stable")`. Replacing the header check removes the only proof that the stable instance answered, so keep that proof with a request count: in the two `VariantCircuitBreakerIT` tests, take `int stable = DESTINATION.getRequestCount();` before the `ping()` and add `assertThat(DESTINATION.getRequestCount()).as("the stable instance answered").isGreaterThan(stable);` after it (`DESTINATION` is the stable instance of `VariantGatewayTest`).

In `VariantRoutingIT` add:

```java
    @Test
    void a_request_without_a_hint_gets_no_served_by_header() {
        ping().expectStatus().isOk().expectHeader().doesNotExist(ServedByHeaderFilter.SERVED_BY_HEADER);
    }
```
In `ServedByHeaderFilterTest`, in the test that expects the header, change the request to `MockServerHttpRequest.get("/api/users/public/ping").header("X-Tpi-Variant", "ramiro").build()`, and add:

```java
    @Test
    void writes_nothing_on_a_hint_free_request_even_when_an_instance_was_chosen() {
        MockServerWebExchange exchange = MockServerWebExchange.from(
                MockServerHttpRequest.get("/api/users/public/ping").build());
        DefaultServiceInstance instance =
                new DefaultServiceInstance("users-stable", "users-service", "localhost", 9000, false, Map.of());
        exchange.getAttributes().put(GATEWAY_LOADBALANCER_RESPONSE_ATTR, new DefaultResponse(instance));

        filter.filter(exchange, ex -> Mono.empty()).block();

        assertThat(exchange.getResponse().getHeaders().getFirst(ServedByHeaderFilter.SERVED_BY_HEADER)).isNull();
    }
```

- [ ] **Step 2: Run to see failures**

Run: `mvnd -Dtest='ServedByHeaderFilterTest' -Dsurefire.failIfNoSpecifiedTests=false -Dit.test='VariantRoutingIT,VariantCircuitBreakerIT' verify`
Expected: FAIL on the new hint-free assertions (the filter still writes the header).

- [ ] **Step 3: Implement**

At the top of `ServedByHeaderFilter.filter` insert:

```java
        if (!exchange.getRequest().getHeaders().containsHeader(VariantServiceInstanceListSupplier.VARIANT_HEADER)) {
            return chain.filter(exchange);
        }
```
Update the class Javadoc: `Writes the header only for requests that carry a valid X-Tpi-Variant; hint-free traffic is left untouched.` (`VariantHeaderFilter`, order 95, has already removed invalid headers by the time this filter runs at LB order + 1.)

- [ ] **Step 4: Run to see them pass**

Same command as Step 2. Expected: green.

- [ ] **Step 5: Commit**

```bash
git add -A
git commit -m "fix(variants): emit X-Tpi-Served-By only on hinted requests"
```

---

### Task 10: The variant lane breaker has its own configuration

**Files:**
- Modify: `src/main/java/.../config/AllowlistRouteLocator.java` (method `circuitBreakerFor`)
- Modify: `src/main/java/.../config/ResilienceConfig.java`
- Modify tests: `.../integration/VariantCircuitBreakerIT.java`, `.../integration/VariantRoutingIT.java`, `.../config/VariantAllowlistRouteLocatorTest.java`

**Interfaces:**
- Consumes: `VariantProperties.laneTimeout()`, `AllowlistRouteLocator.VARIANT_BREAKER_SUFFIX`.
- Produces: the stable breaker keeps `statusCodes=500,502,503,504` and `time-limiter-timeout`; the lane breaker has no `statusCodes` (only exceptions and timeouts count) and uses `laneTimeout`.

- [ ] **Step 1: Write the failing tests**

In `VariantAllowlistRouteLocatorTest` add:

```java
    @Test
    void the_lane_breaker_does_not_convert_status_codes_but_the_stable_one_still_does() {
        List<RouteDefinition> definitions = definitions(true);

        assertThat(breakerOf(byId(definitions, VARIANT_ID)).getArgs()).doesNotContainKey("statusCodes");
        assertThat(breakerOf(byId(definitions, STABLE_ID)).getArgs())
                .containsEntry("statusCodes", "500,502,503,504");
    }
```
In `VariantAllowlistRouteLocatorTest.flag_ON_adds_the_variant_lane_with_its_own_breaker_and_lane_metadata`, the existing assertion still demands `statusCodes` on the lane breaker, which this task removes on purpose: delete the line `.containsEntry("statusCodes", "500,502,503,504");` and end the previous `.containsEntry("fallbackUri", "forward:/fallback/servicio")` with the semicolon.

In `VariantCircuitBreakerIT`:
1. Add `import okhttp3.mockwebserver.SocketPolicy;` and `import java.util.concurrent.TimeUnit;`.
2. In `fillTheVariantLaneWithFailures` replace the dispatcher body with a dropped connection (`DISCONNECT_AT_START` is ignored when it is returned from a `Dispatcher` in MockWebServer 4.12: the server answers an empty 200 instead, so use `DISCONNECT_AFTER_REQUEST`):

```java
            public MockResponse dispatch(RecordedRequest request) {
                return new MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST);
            }
```
3. Add the two new tests:

```java
    @Test
    void a_variant_answering_500_does_not_open_the_lane_and_the_status_reaches_the_caller() {
        BROKEN.setDispatcher(new Dispatcher() {
            @Override
            public MockResponse dispatch(RecordedRequest request) {
                return new MockResponse().setResponseCode(500);
            }
        });
        for (int i = 0; i < FILL_REQUESTS; i++) {
            ping("broken").expectStatus().isEqualTo(500);
        }

        assertThat(circuitBreakerRegistry.circuitBreaker("users-service.variant").getState())
                .as("a plain 5xx from a variant is a debugging signal, not a lane failure")
                .isEqualTo(CircuitBreaker.State.CLOSED);
    }

    @Test
    void the_variant_lane_waits_longer_than_the_stable_time_limit() {
        BROKEN.setDispatcher(new Dispatcher() {
            @Override
            public MockResponse dispatch(RecordedRequest request) {
                return new MockResponse().setResponseCode(200).setBody("slow")
                        .setHeadersDelay(4, TimeUnit.SECONDS);
            }
        });

        // 4 s is above the stable time limit (3 s) and far below the lane limit (28 s).
        ping("broken").expectStatus().isOk();
    }
```
In `VariantRoutingIT` replace the whole test `p2_a_BREAKER_FALLBACK_commits_the_response_and_defeats_the_retry` (and its comment) by:

```java
    @Test
    void p2_on_the_variant_lane_a_5xx_is_retried_inside_the_hint_pool() {
        // The lane breaker does not convert status codes, so nothing commits the
        // response before the Retry filter runs: the GET is retried once, and the
        // retry goes through the supplier again with the same hint.
        Dispatcher sharedAttempts = failOnceDispatcher(500);
        RAMIRO_A.setDispatcher(sharedAttempts);
        RAMIRO_B.setDispatcher(sharedAttempts);

        int ramiroA = RAMIRO_A.getRequestCount();
        int ramiroB = RAMIRO_B.getRequestCount();

        ping("ramiro").expectStatus().isOk();

        assertThat(RAMIRO_A.getRequestCount() - ramiroA + RAMIRO_B.getRequestCount() - ramiroB)
                .as("two attempts, both inside the ramiro pool")
                .isEqualTo(2);
    }
```

- [ ] **Step 2: Run to see failures**

Run: `mvnd -Dtest=VariantAllowlistRouteLocatorTest -Dsurefire.failIfNoSpecifiedTests=false -Dit.test='VariantCircuitBreakerIT,VariantRoutingIT' verify`
Expected: FAIL (the lane still has `statusCodes`, and the 4 s variant request is cut by the 3 s limit).

- [ ] **Step 3: Implement the route locator change**

Replace `circuitBreakerFor` and its two callers:

```java
    private FilterDefinition circuitBreakerFor(String breakerName, boolean convertStatusCodes) {
        FilterDefinition breaker = new FilterDefinition("CircuitBreaker");
        Map<String, String> args = new LinkedHashMap<>();
        args.put("name", breakerName);
        args.put("fallbackUri", "forward:/fallback/servicio");
        if (convertStatusCodes) {
            args.put("statusCodes", "500,502,503,504");
        }
        breaker.setArgs(args);
        return breaker;
    }
```
In `routeFor` call `circuitBreakerFor(serviceId, true)`; in `variantRouteFor` call `circuitBreakerFor(serviceId + VARIANT_BREAKER_SUFFIX, false)`. Add `import java.util.LinkedHashMap;`. Use this Javadoc (the shorter layout passes PMD `CommentSize`):

```java
    /**
     * Builds this route's own CircuitBreaker filter definition.
     * @param breakerName circuit-breaker name: the serviceId for the stable
     *                    lane, the serviceId plus a suffix for the variant lane
     * @param convertStatusCodes whether a 5xx answer counts as a breaker failure
     *                           (stable lane only)
     * @return filter definition wired to the shared fallback
     */
```

- [ ] **Step 4: Implement the resilience change**

In `ResilienceConfig` change the bean to:

```java
    @Bean
    Customizer<ReactiveResilience4JCircuitBreakerFactory> defaults(ResilienceProperties props,
                                                                   VariantProperties variants) {
        return factory -> factory.configureDefault(id -> {
            Duration timeout = id.endsWith(AllowlistRouteLocator.VARIANT_BREAKER_SUFFIX)
                    ? variants.laneTimeout()
                    : props.timeLimiterTimeout();
            return new Resilience4JConfigBuilder(id)
                    .circuitBreakerConfig(CircuitBreakerConfig.custom()
                            .slidingWindowType(CircuitBreakerConfig.SlidingWindowType.COUNT_BASED)
                            .slidingWindowSize(props.breakerSlidingWindowSize())
                            .failureRateThreshold(props.breakerFailureRateThreshold())
                            .waitDurationInOpenState(props.breakerWaitOpen())
                            .permittedNumberOfCallsInHalfOpenState(props.breakerHalfOpenCalls())
                            .build())
                    .timeLimiterConfig(TimeLimiterConfig.custom()
                            .timeoutDuration(timeout)
                            .build())
                    .build();
        });
    }
```
Keep every existing comment line of the original method (the "SMALLER than the client's timeout" explanation) next to the line it explains, and update the `@param` Javadoc for `variants` (`variant routing settings, for the lane time limit`). Add `import ar.edu.utn.frc.tup.p4.apigateway.config.properties.VariantProperties;` and `import java.time.Duration;`.

- [ ] **Step 5: Run to see them pass**

Same command as Step 2. Expected: green. If `p2_on_the_variant_lane_a_5xx_is_retried...` shows a different attempt count, STOP and report the real count: it is the evidence for spec section 5.1 #3.

- [ ] **Step 6: Commit**

```bash
git add -A
git commit -m "feat(variants): give the variant lane its own breaker configuration"
```

---

### Task 11: Pin the pre-existing Retry/breaker behaviour with the flag off (decision D4)

**Files:**
- Create test: `src/test/java/.../integration/PreExistingRetryBreakerIT.java`

**Interfaces:**
- Produces: a test that documents today's behaviour of the STABLE lane (a 5xx converted by the breaker fallback is not retried). A future fix flips this test on purpose.

- [ ] **Step 1: Write the test**

```java
package ar.edu.utn.frc.tup.p4.apigateway.integration;

import ar.edu.utn.frc.tup.p4.apigateway.support.AbstractGatewayTest;
import io.github.resilience4j.circuitbreaker.CircuitBreaker;
import io.github.resilience4j.circuitbreaker.CircuitBreakerRegistry;
import okhttp3.mockwebserver.Dispatcher;
import okhttp3.mockwebserver.MockResponse;
import okhttp3.mockwebserver.RecordedRequest;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * Pins a behaviour that exists today, with the variant flag off: on the stable lane a 500 is converted
 * by the breaker fallback, which commits the response, so the default Retry filter never re-issues the
 * call. When this is fixed in its own change, this test must be flipped on purpose.
 */
class PreExistingRetryBreakerIT extends AbstractGatewayTest {

    @Autowired
    CircuitBreakerRegistry circuitBreakerRegistry;

    @AfterEach
    void restore() {
        circuitBreakerRegistry.getAllCircuitBreakers().forEach(CircuitBreaker::reset);
        DESTINATION.setDispatcher(okDispatcher());
    }

    private static Dispatcher okDispatcher() {
        return new Dispatcher() {
            @Override
            public MockResponse dispatch(RecordedRequest request) {
                return new MockResponse().setResponseCode(200).setBody("ok");
            }
        };
    }

    @Test
    void a_500_converted_by_the_stable_breaker_fallback_is_not_retried() {
        AtomicInteger calls = new AtomicInteger();
        DESTINATION.setDispatcher(new Dispatcher() {
            @Override
            public MockResponse dispatch(RecordedRequest request) {
                return calls.getAndIncrement() == 0
                        ? new MockResponse().setResponseCode(500)
                        : new MockResponse().setResponseCode(200).setBody("ok");
            }
        });

        client.get().uri("/api/users/public/ping").exchange().expectStatus().isEqualTo(503);

        assertThat(calls.get())
                .as("pre-existing: the fallback commits the response and the Retry never re-issues the call")
                .isEqualTo(1);
    }
}
```

- [ ] **Step 2: Run it on the branch (flag off)**

Run: `mvnd -Dtest=NoSuchTest -Dsurefire.failIfNoSpecifiedTests=false -Dit.test=PreExistingRetryBreakerIT verify`
Expected: PASS. If it fails (the call is retried, or the status is not 503), STOP and report: spec section 5.1 #3 is wrong and must be corrected before the PR.

- [ ] **Step 3: Prove it is pre-existing: run the same test on a clean `develop`**

```bash
git fetch origin
git worktree add ../gateway-develop-check origin/develop
cp src/test/java/ar/edu/utn/frc/tup/p4/apigateway/integration/PreExistingRetryBreakerIT.java \
   ../gateway-develop-check/src/test/java/ar/edu/utn/frc/tup/p4/apigateway/integration/
( cd ../gateway-develop-check && mvnd -Dtest=NoSuchTest -Dsurefire.failIfNoSpecifiedTests=false -Dit.test=PreExistingRetryBreakerIT verify ); rc=$?
# Maven ran as root inside Docker, so target/ is root-owned: remove it with a container before removing the worktree
docker run --rm --name tpigw-clean-wt -v "$PWD/../gateway-develop-check":/w alpine rm -rf /w/target
git worktree remove --force ../gateway-develop-check
test "$rc" -eq 0 && echo "pre-existing behaviour confirmed on develop"
```
(If an earlier attempt left the worktree behind, `git worktree remove --force ../gateway-develop-check` first. In a sandbox clone without a remote, use the local `develop` branch instead of `origin/develop` and skip `git fetch`.)
Expected: the test passes on a clean `develop`, which is the evidence for "pre-existing, flag-independent" in the PR. If it fails there, the claim in spec section 5.1 #3 is wrong: STOP and report.

- [ ] **Step 4: Commit**

```bash
git add src/test/java/ar/edu/utn/frc/tup/p4/apigateway/integration/PreExistingRetryBreakerIT.java
git commit -m "test(variants): pin the pre-existing Retry and breaker-fallback interaction"
```

---

### Task 12: Log the flag state at startup

**Files:**
- Create: `src/main/java/.../loadbalancer/VariantStartupLogger.java`
- Test: `src/test/java/.../loadbalancer/VariantStartupLoggerTest.java`

**Interfaces:**
- Produces: one INFO line at boot: `VARIANTS enabled=<bool> hints=<list> excludedServices=<list> laneTimeout=<duration>`, so a deployment can be audited from the log (the flag state in a JVM was not provable from the suite logs).

- [ ] **Step 1: Write the failing test**

```java
package ar.edu.utn.frc.tup.p4.apigateway.loadbalancer;

import ar.edu.utn.frc.tup.p4.apigateway.config.properties.VariantProperties;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;

import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * The startup line states the flag, the allowlist and the exclusions.
 */
@ExtendWith(OutputCaptureExtension.class)
class VariantStartupLoggerTest {

    @Test
    void logs_the_flag_the_hints_and_the_exclusions(CapturedOutput output) {
        new VariantStartupLogger(new VariantProperties(true, null, List.of("ramiro"), null)).run(null);

        assertThat(output.getAll())
                .contains("VARIANTS enabled=true hints=[ramiro] excludedServices=[users-service]");
    }
}
```

- [ ] **Step 2: Run to see it fail**

Run: `mvnd -Dtest=VariantStartupLoggerTest -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: compilation FAIL.

- [ ] **Step 3: Implement**

```java
package ar.edu.utn.frc.tup.p4.apigateway.loadbalancer;

import ar.edu.utn.frc.tup.p4.apigateway.config.properties.VariantProperties;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.stereotype.Component;

/**
 * Logs the variant settings once at startup, with the flag on or off, so a
 * deployment can be audited from its log.
 */
@Component
public class VariantStartupLogger implements ApplicationRunner {

    /** Logger of the startup line. */
    private static final Logger LOG = LoggerFactory.getLogger(VariantStartupLogger.class);

    /** The variant settings. */
    private final VariantProperties properties;

    /**
     * Creates the logger.
     *
     * @param variantProperties the variant settings
     */
    public VariantStartupLogger(VariantProperties variantProperties) {
        this.properties = variantProperties;
    }

    /**
     * Writes the startup line.
     *
     * @param args application arguments, unused
     */
    @Override
    public void run(ApplicationArguments args) {
        LOG.info("VARIANTS enabled={} hints={} excludedServices={} laneTimeout={}",
                properties.enabled(), properties.hints(), properties.excludedServices(), properties.laneTimeout());
    }
}
```

- [ ] **Step 4: Run to see it pass**

Run: `mvnd -Dtest=VariantStartupLoggerTest -Dsurefire.failIfNoSpecifiedTests=false test` → green. Checkstyle and PMD do not run in `mvn test`: run `mvnd verify` once now (not only in Task 14) so a style failure in Tasks 3 to 12 shows up where it was introduced.

- [ ] **Step 5: Commit**

```bash
git add -A
git commit -m "feat(variants): log the variant settings at startup"
```

---

### Task 13: Operator documentation and the CI note

**Files:**
- Create: `docs/variants.md`
- Modify: `COMMANDS.md`

- [ ] **Step 1: Write `docs/variants.md`**

```markdown
# Variant routing

Lets several versions of the same micro run at once and lets the caller pick one with the
`X-Tpi-Variant` header. Off by default.

## Settings

| Variable | Default | Meaning |
|---|---|---|
| `GATEWAY_VARIANTS_ENABLED` | `false` | Master switch. Off = stock round-robin, header ignored. |
| `GATEWAY_VARIANTS_HINTS` | empty | Allowlist of hints (CSV). Empty = no hint can select a variant. |
| `GATEWAY_VARIANTS_EXCLUDED_SERVICES` | `users-service` | Services that never get a variant lane. |
| `GATEWAY_VARIANTS_LANE_TIMEOUT` | `28s` | Time limit of the variant lane breaker (above the production `GATEWAY_TIMEOUT` of 25 s, below nginx's 30 s read timeout). |

## Rules

1. The header is `X-Tpi-Variant: h1[,h2...]`: 1 to 5 hints, bare commas, each hint `[a-z0-9]` with inner
   hyphens, 1 to 24 characters, lower case. Anything else is dropped.
2. The first hint that is allowed and matches an instance wins; otherwise stable instances serve.
3. Without a valid header only stable instances serve; an instance with `metadata.hint` is never stable.
4. A service with only hinted instances and no match answers 503.
5. `X-Tpi-Served-By: <instance-id>` answers hinted requests only.
6. Hinted requests run on a second route (the variant lane) with its own breaker `<service>.variant` and its
   own bulkhead key. The stable route, breaker and bulkhead are unchanged.
7. On the lane the `fu_at` cookie is removed before the micro sees the request.

## Before turning it on in an environment

Check that no registered instance already carries a `hint` metadata key:
`curl -s -H 'Accept: application/json' $EUREKA/eureka/apps`. With the flag off such an instance would still
receive stock round-robin traffic; with the flag on it stops being stable.

## Tests

The flag-off control test (`VariantRoutingDisabledIT`) must run with `GATEWAY_VARIANTS_ENABLED` **unset**:
the environment variable beats `@DynamicPropertySource` inside LoadBalancer child contexts.
```

- [ ] **Step 2: Add to `COMMANDS.md`** a line under the test commands:

```markdown
- Variant routing control test: `unset GATEWAY_VARIANTS_ENABLED && mvn -B verify` (the variable must not be set). See `docs/variants.md`.
```

- [ ] **Step 3: Commit**

```bash
git add docs/variants.md COMMANDS.md
git commit -m "docs(variants): add the operator guide and the CI note"
```

---

### Task 14: Final verification and pull request

**Files:**
- None changed.

- [ ] **Step 1: Full suite with the flag off (default, variable unset)**

Run: `unset GATEWAY_VARIANTS_ENABLED; mvnd verify 2>&1 | tee /tmp/gateway-final-off.log | tail -40`
Expected: `BUILD SUCCESS`; Surefire and Failsafe totals strictly greater than `U0` / `I0`, 0 failures; every class listed in `/tmp/gateway-baseline.log` still present with the same count.

- [ ] **Step 2: Existing suite with the flag forced on** (proves the stable path is untouched, with a lane for every service)

Run: `mvnd -DGATEWAY_VARIANTS_ENABLED=true -DGATEWAY_VARIANTS_EXCLUDED_SERVICES= -Dlogging.level.org.springframework.cloud.gateway=DEBUG -Dit.test='!Variant*IT,!PreExistingRetryBreakerIT' verify 2>&1 | tee /tmp/gateway-final-on.log | tail -40`
Expected: `BUILD SUCCESS`, every pre-existing test green (157 unit and 230 Failsafe tests: a Failsafe pattern made only of negations also re-runs the 157 unit classes, plus the 73 pre-existing integration tests), 0 failures. Check the evidence that the lane really existed in that run:
`grep -c 'RouteDefinition allowlist-users-service-variant applying' /tmp/gateway-final-on.log` (non-zero) and `grep -o 'VARIANTS enabled=true hints=\[\] excludedServices=\[\] laneTimeout=PT28S' /tmp/gateway-final-on.log | sort | uniq -c`. The variable beats `@DynamicPropertySource`, so the `Variant*IT` classes are excluded here on purpose; the empty `GATEWAY_VARIANTS_EXCLUDED_SERVICES` gives `users-service`, where almost every existing integration test sends its traffic, a variant lane too.

- [ ] **Step 3: Check the stable lane is identical**

Run: `mvnd -Dtest='VariantAllowlistRouteLocatorTest,BulkheadLaneKeyTest' -Dsurefire.failIfNoSpecifiedTests=false test`
Expected: both classes green (6 and 2 tests), including `the_STABLE_route_definition_is_identical_with_the_flag_on_and_off`.

- [ ] **Step 4: Check commit messages and history**

Run: `git log --format='%B' develop..HEAD | grep -i -E 'claude|co-authored|generated|session|anthropic|https?://'`
Expected: no output. Re-read every message.

- [ ] **Step 5: Push and open the PR only when the owner confirms**

```bash
git push -u origin feature/variant-routing
gh pr create --base develop --title "feat: variant routing behind a flag (off by default)" \
  --body-file /tmp/gateway-pr-body.md
```
The body (written in English, no tool attribution) lists: the flag and its default, the test totals from steps 1 and 2 against `U0`/`I0`, the review findings addressed (F1, F2, F8, F21, F22 of `.spike/review/r1.md`), and the pre-existing Retry/breaker finding with its pinning test.

---

## Self-review (completed by the author of this plan)

- **Verified by execution:** the plan was run end to end on the real `develop` (5da9ea9): baseline 94 unit and 73 integration tests, after the patch 111 and 89, at the end 157 and 99 with the flag off (BUILD SUCCESS, Checkstyle and PMD clean), and the same totals were reproduced independently.
- **Spec coverage:** selection rules 1 to 7 (Tasks 3, 4, 6), lanes (Task 2), header filter and cookie (Task 8), served-by (Task 9), lane breaker (Task 10), excluded services (Task 7), allowlist D1 (Tasks 5, 6), D4 (Task 11), flag audit (Task 12), docs (Task 13). **Not here on purpose:** logging the lane in the access log (review F27) and the supplier-chain equality pin test (F9): both need reading `LoggingFilter` and the stock chain and carry no behaviour risk; track them as follow-ups.
- **Type consistency:** `VariantProperties` has four components everywhere after Task 5; the supplier takes `Collection<String>` after Task 6; `VariantHeaderFilter.ORDER` is 95 in the filter and in the spec.
- **Placeholders:** the only value to fill in is `PLATFORM` in Task 2; conditional "STOP and report" steps are explicit checks of a claim in the spec, not deferred work.
