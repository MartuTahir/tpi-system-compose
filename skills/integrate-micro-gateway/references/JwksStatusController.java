package <BASE_PACKAGE>.web;

import <BASE_PACKAGE>.job.JwksRefreshJob;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * JWKS job status (rev 11). Requires authentication (layer 1 =
 * authenticated, no MS scope): it is the micro's own observability, not a
 * business endpoint. Verification: `GET ${app.api.private-path}/jwks-status`
 * responds `{"result":"ok","keys":N,"kids":[...]}`.
 */
@RestController
public class JwksStatusController {

    private final JwksRefreshJob job;

    public JwksStatusController(JwksRefreshJob job) {
        this.job = job;
    }

    @GetMapping("${app.api.private-path}/jwks-status")
    @PreAuthorize("isAuthenticated()")
    public Map<String, Object> status() {
        JwksRefreshJob.Status s = job.status();
        Map<String, Object> r = new LinkedHashMap<>();
        r.put("service", "<SERVICE_ID>");
        r.put("result", s.result());
        r.put("keys", s.keyCount());
        r.put("kids", s.kids());
        r.put("updatedAt", s.updatedAt());
        return r;
    }
}
