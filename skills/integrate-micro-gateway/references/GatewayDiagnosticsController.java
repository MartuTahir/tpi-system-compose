package <BASE_PACKAGE>.web;

import jakarta.servlet.http.HttpServletRequest;
import <BASE_PACKAGE>.config.IdentityHeaders;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.GrantedAuthority;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * EXAMPLE controller (adapt and rename). The three accesses of the convention:
 *   ${app.api.public-path}/ping      -> no token (anti-spoofing check)
 *   ${app.api.private-path}/whoami   -> any authenticated caller
 *   ${app.api.private-path}/internal -> only MS role with scope (layer 1 + layer 2)
 * HARD RULE: ${app.api.*} placeholders, NEVER literals "/api/...".
 */
@RestController
public class GatewayDiagnosticsController {

    @GetMapping("${app.api.public-path}/ping")
    public Map<String, Object> ping(HttpServletRequest req) {
        return respond(req, null);
    }

    @GetMapping("${app.api.private-path}/whoami")
    public Map<String, Object> whoami(HttpServletRequest req, Authentication auth) {
        return respond(req, auth);
    }

    @GetMapping("${app.api.private-path}/internal")
    @PreAuthorize("hasRole('MS') and hasAuthority('<SCOPE>')")  // e.g. cursos.ping.read (from the catalog)
    public Map<String, Object> internal(HttpServletRequest req, Authentication auth) {
        return respond(req, auth);
    }

    private Map<String, Object> respond(HttpServletRequest req, Authentication auth) {
        Map<String, String> headers = new LinkedHashMap<>();
        List.of(IdentityHeaders.PRINCIPAL_TYPE, IdentityHeaders.USER_ID,
                IdentityHeaders.USER_ROLES, IdentityHeaders.SERVICE_ID,
                IdentityHeaders.SERVICE_SCOPES, IdentityHeaders.REQUEST_ID)
                .forEach(h -> headers.put(h, req.getHeader(h)));
        headers.put("Authorization", req.getHeader("Authorization") == null
                ? null : "[present, not exposed]");

        Map<String, Object> r = new LinkedHashMap<>();
        r.put("service", "<SERVICE_ID>");
        r.put("path", req.getRequestURI());
        r.put("receivedHeaders", headers);
        r.put("principal", auth == null ? null : auth.getName());
        r.put("authorities", auth == null ? List.of()
                : auth.getAuthorities().stream().map(GrantedAuthority::getAuthority).sorted().toList());
        return r;
    }
}
