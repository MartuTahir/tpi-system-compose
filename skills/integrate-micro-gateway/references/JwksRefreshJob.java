package <BASE_PACKAGE>.job;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;
import org.springframework.web.client.RestClient;

import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Well-known (JWKS) job — optional but recommended (rev 11).
 *
 * Purpose: prove that the micro resolves the `.well-known/jwks.json` of
 * users-service and detects `kid` rotation without validating the JWT locally
 * (DEC-08: that is done by the gateway). If the active `kid` changes and this job
 * does not see it, the gateway will not see it either: it is the canary of the
 * signing chain.
 *
 * Documented exception to R2: this read is infrastructure bootstrap
 * (public keys), NOT a business call, which is why it goes DIRECTLY to
 * `app.jwks-url` and not through the gateway. Everything else keeps going through
 * `GATEWAY_URL` without exception.
 *
 * Requires `@EnableScheduling` on the `*Application` class. Never logs
 * keys or tokens: only the key count and the list of kids.
 */
@Component
public class JwksRefreshJob {

    private static final Logger log = LoggerFactory.getLogger(JwksRefreshJob.class);

    private final RestClient http;
    private final String jwksUrl;
    private final AtomicReference<Status> status =
            new AtomicReference<>(new Status("never", 0, List.of(), null));

    public JwksRefreshJob(RestClient.Builder builder,
            @Value("${app.jwks-url:http://api-gateway:8080/.well-known/jwks.json}") String jwksUrl) {
        this.http = builder.build();
        this.jwksUrl = jwksUrl;
    }

    @Scheduled(fixedDelayString = "${app.jwks-refresh-ms:300000}")
    public void refresh() {
        try {
            @SuppressWarnings("unchecked")
            Map<String, Object> jwks = http.get().uri(jwksUrl).retrieve().body(Map.class);
            List<?> keys = jwks == null ? List.of() : (List<?>) jwks.getOrDefault("keys", List.of());
            List<String> kids = keys.stream()
                    .filter(Map.class::isInstance)
                    .map(m -> String.valueOf(((Map<?, ?>) m).get("kid")))
                    .sorted().toList();
            status.set(new Status("ok", keys.size(), kids, Instant.now().toString()));
            log.info("JWKS ok keys={} kids={}", keys.size(), kids);
        } catch (Exception e) {
            log.warn("JWKS refresh failed url={}", jwksUrl, e);
            Status previous = status.get();
            status.set(new Status("failed: " + e.getMessage(), previous.keyCount(),
                    previous.kids(), previous.updatedAt()));
        }
    }

    public Status status() {
        return status.get();
    }

    public record Status(String result, int keyCount, List<String> kids, String updatedAt) {
    }
}
