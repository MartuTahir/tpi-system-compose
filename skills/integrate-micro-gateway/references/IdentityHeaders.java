package <BASE_PACKAGE>.config;

/** Gateway header contract, copied verbatim. A destination micro does not invent these names: it receives them.
 * (No aggregate list needed: the micro never removes headers —the gateway does—,
 * so there is no collective constant to maintain.) */
public final class IdentityHeaders {

    public static final String PRINCIPAL_TYPE = "X-Principal-Type";
    public static final String USER_ID = "X-User-Id";
    public static final String USER_ROLES = "X-User-Roles";
    public static final String SERVICE_ID = "X-Service-Id";
    public static final String SERVICE_SCOPES = "X-Service-Scopes";
    public static final String REQUEST_ID = "X-Request-Id";

    private IdentityHeaders() {
    }
}
