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

/**
 * Observability on the microservice side. Puts `X-Request-Id` and the
 * `traceId`/`spanId` from `traceparent` into the MDC; ONE line per request.
 * Aligned with the gateway's CorrelationIdFilter: accepts ':' and up to 128 (if
 * the filter discarded what the gateway propagates, the correlation breaks
 * silently). NOTE: users-service's own RequestLogFilter is narrower
 * (`[A-Za-z0-9._-]{1,64}`) and does not set `spanId` (micrometer-tracing does);
 * this template intentionally follows the gateway, it is NOT a verbatim copy
 * of users. Never bodies, tokens or Authorization.
 */
@Component
@Order(Ordered.HIGHEST_PRECEDENCE)
public class RequestLogFilter extends OncePerRequestFilter {

    private static final Logger log = LoggerFactory.getLogger(RequestLogFilter.class);

    private static final Pattern VALID_ID = Pattern.compile("[A-Za-z0-9._:-]{1,128}");

    @Override
    protected void doFilterInternal(HttpServletRequest req, HttpServletResponse res,
                                    FilterChain chain) throws ServletException, IOException {
        long startNanos = System.nanoTime();
        String traceparent = req.getHeader("traceparent");
        putInMdc("requestId", req.getHeader(IdentityHeaders.REQUEST_ID));
        putInMdc("traceId", traceIdFrom(traceparent));
        putInMdc("spanId", spanIdFrom(traceparent));
        try {
            chain.doFilter(req, res);
        } finally {
            log.info("{} {} -> {} ({} ms)", req.getMethod(), req.getRequestURI(),
                    res.getStatus(), (System.nanoTime() - startNanos) / 1_000_000);
            MDC.remove("requestId");
            MDC.remove("traceId");
            MDC.remove("spanId");
        }
    }

    private void putInMdc(String key, String value) {
        if (value != null && VALID_ID.matcher(value).matches()) MDC.put(key, value);
    }

    /** W3C: `00-{traceId 32 hex}-{spanId 16 hex}-{flags}`. */
    private String traceIdFrom(String traceparent) {
        if (traceparent == null) return null;
        String[] parts = traceparent.split("-");
        return parts.length >= 3 && parts[1].matches("[0-9a-f]{32}") ? parts[1] : null;
    }

    private String spanIdFrom(String traceparent) {
        if (traceparent == null) return null;
        String[] parts = traceparent.split("-");
        return parts.length >= 4 && parts[2].matches("[0-9a-f]{16}") ? parts[2] : null;
    }
}
