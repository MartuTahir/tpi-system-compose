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

/**
 * DEC-08 — This service does NOT validate the JWT. Its Authentication comes
 * EXCLUSIVELY from the X-* headers injected by the Gateway.
 * What makes them trustworthy is that the port is NOT published (no `ports:`).
 */
@Component
public class GatewayIdentityFilter extends OncePerRequestFilter {

    @Override
    protected void doFilterInternal(@NonNull HttpServletRequest req,
                                    @NonNull HttpServletResponse res,
                                    @NonNull FilterChain chain) throws ServletException, IOException {
        String principalType = req.getHeader(IdentityHeaders.PRINCIPAL_TYPE);

        if ("user".equals(principalType)) {
            authenticate(req.getHeader(IdentityHeaders.USER_ID),
                    rolesOf(req.getHeader(IdentityHeaders.USER_ROLES)));
        } else if ("service".equals(principalType)) {
            authenticate(req.getHeader(IdentityHeaders.SERVICE_ID),
                    scopesOf(req.getHeader(IdentityHeaders.SERVICE_SCOPES)));
        }
        // No headers -> public route. Does not authenticate and does not fail.

        chain.doFilter(req, res);
    }

    private void authenticate(String principal, List<GrantedAuthority> authorities) {
        SecurityContextHolder.getContext().setAuthentication(
                UsernamePasswordAuthenticationToken.authenticated(principal, null, authorities));
    }

    private List<GrantedAuthority> rolesOf(String header) {
        return parts(header).stream()
                .map(r -> (GrantedAuthority) new SimpleGrantedAuthority("ROLE_" + r))
                .toList();
    }

    /** DEC-05: MS is a ROLE (-> ROLE_MS); scopes are bare authorities. */
    private List<GrantedAuthority> scopesOf(String header) {
        return parts(header).stream()
                .map(s -> (GrantedAuthority) new SimpleGrantedAuthority("MS".equals(s) ? "ROLE_MS" : s))
                .toList();
    }

    private List<String> parts(String header) {
        if (header == null || header.isBlank()) {
            return List.of();
        }
        return Arrays.stream(header.split(",")).map(String::trim).filter(s -> !s.isEmpty()).toList();
    }
}
