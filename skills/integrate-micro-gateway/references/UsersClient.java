package <BASE_PACKAGE>.web;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.MediaType;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.client.RestClient;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * EXAMPLE of a micro-to-micro call (adapt and rename). Flow that Cursos
 * uses to request the profile from users: service token via Gateway + call via
 * Gateway. Never straight to the destination micro.
 * Requires: `clientId`/secret provisioned (request it together with the allowlist)
 * and the scope in `ScopeCatalog` (if it is new, PR to users-service).
 */
@RestController
@RequestMapping("${app.api.private-path}/clients")
public class UsersClient {

    private static final Logger log = LoggerFactory.getLogger(UsersClient.class);

    private final RestClient http;
    private final String clientId;
    private final String clientSecret;

    public UsersClient(
            RestClient gatewayRestClient,   // from HttpClientConfig: baseUrl = gateway + propagates trace
            @Value("${app.client-id}") String clientId,
            @Value("${app.client-secret:}") String clientSecret) {
        this.http = gatewayRestClient;
        this.clientId = clientId;
        this.clientSecret = clientSecret;
    }

    @GetMapping("/{id}/profile")
    @PreAuthorize("isAuthenticated()")
    public Map<String, Object> userProfile(@PathVariable String id) {
        Map<String, Object> result = new LinkedHashMap<>();

        String token;
        try {
            // `audience` = serviceId of the TARGET and must match the one the
            // catalog associates with the scope (otherwise → 400). One token per audience.
            token = requestServiceToken("users-service", "users.profile.read");
            result.put("token", "obtained");
        } catch (Exception e) {
            log.warn("Could not obtain the service token", e);
            result.put("token", "FAILED: " + e.getMessage());
            return result;
        }

        try {
            Object profile = http.get()
                    .uri("/api/users/profile/{id}", id)
                    .header("Authorization", "Bearer " + token)
                    .retrieve()
                    .body(Object.class);
            result.put("profile", profile);
        } catch (Exception e) {
            log.warn("The token was issued but the call failed", e);
            result.put("profile", "FAILED: " + e.getMessage());
        }
        return result;
    }

    protected String requestServiceToken(String audience, String scope) {
        Map<String, String> body = Map.of(
                "client_id", clientId,
                "client_secret", clientSecret,
                "grant_type", "client_credentials",
                "scope", scope,
                "audience", audience);

        @SuppressWarnings("unchecked")
        Map<String, Object> response = http.post()
                .uri("/api/users/public/auth/token")
                .contentType(MediaType.APPLICATION_JSON)
                .body(body)
                .retrieve()
                .body(Map.class);

        if (response == null || response.get("access_token") == null) {
            throw new IllegalStateException("The response carries no access_token");
        }
        return (String) response.get("access_token");
    }
}
