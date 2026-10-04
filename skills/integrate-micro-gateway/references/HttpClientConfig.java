package <BASE_PACKAGE>.config;

import jakarta.servlet.http.HttpServletRequest;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.web.client.RestClient;
import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.web.context.request.ServletRequestAttributes;

/**
 * Client towards the Gateway. Spring Boot 4 does NOT auto-configure a
 * RestClient.Builder just because starter-web is on the classpath,
 * so it is declared (rev 11: without this bean the context does NOT start —
 * UnsatisfiedDependencyException in every client).
 *
 * It is deliberately left WITHOUT baseUrl: the URL is set by whoever uses it, and in this
 * service it is ALWAYS the Gateway URL (R2). A builder with a shared baseUrl
 * invites someone to reuse it pointing straight at another micro, which is
 * exactly what must not be done.
 *
 * It also propagates the trace: copies `traceparent` and `X-Request-Id` from the incoming
 * request to the outgoing one. Without this the gateway generates a new trace
 * (CorrelationIdFilter) and the correlation breaks right at the hop between
 * micros, which is where it is most useful.
 *
 * It also forwards X-Tpi-Variant, so a request that selected a backend variant keeps it
 * across micro-to-micro hops.
 */
@Configuration
public class HttpClientConfig {

    @Bean
    RestClient.Builder restClientBuilder() {
        return RestClient.builder();
    }

    @Bean
    RestClient gatewayRestClient(RestClient.Builder builder,
            @Value("${app.gateway-url:http://api-gateway:8080}") String gatewayUrl) {
        return builder
                .baseUrl(gatewayUrl)
                .requestInterceptor((request, body, execution) -> {
                    HttpServletRequest incoming = currentRequest();
                    if (incoming != null) {
                        copy(incoming, request, "traceparent");
                        copy(incoming, request, IdentityHeaders.REQUEST_ID);
                        copy(incoming, request, "X-Tpi-Variant");
                    }
                    return execution.execute(request, body);
                })
                .build();
    }

    private HttpServletRequest currentRequest() {
        var attrs = RequestContextHolder.getRequestAttributes();
        return attrs instanceof ServletRequestAttributes sra ? sra.getRequest() : null;
    }

    private void copy(HttpServletRequest incoming,
            org.springframework.http.HttpRequest outgoing, String header) {
        String value = incoming.getHeader(header);
        if (value != null && !value.isBlank()) {
            outgoing.getHeaders().set(header, value);
        }
    }
}
