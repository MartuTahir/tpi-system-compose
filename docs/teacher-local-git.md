# Teacher local Git at the edge

Companion to [Gateway PR #73](https://github.com/2026-P4-BE/tpi-api-gateway/pull/73).
The teacher repository paths under
`/api/practical-challenge/challenges/{id}/git-local/repository.git/` use a dedicated
nginx location. It preserves the request path, query, Basic authorization and Git
headers, streams requests and responses without proxy buffering, accepts bodies up
to 50 MiB, and uses 360-second read/send idle timeouts. These exceed the Gateway's
300-second Git idle timeout; the Gateway still enforces its own transport limits
and exact method/path/query authentication rules.

Bootstrap exchange and browser authorization management retain the ordinary
`/api/` location (2 MiB bodies and 30-second read/send timeouts). Student assessment
Git keeps its existing separate location and limits. Authentication and challenge
ownership remain the responsibility of the Gateway and Practical Challenge.

Validate the rendered template and real HTTP uploads locally:

```sh
bash nginx/test/teacher-git-edge.sh
./scripts/ci-verify.sh
```

The edge test uses disposable Docker containers, verifies 3 MiB uploads with both
Content-Length and chunked framing, preserves Basic/Git headers, rejects teacher
uploads above 50 MiB, and checks that exchange, management and unrelated API paths
retain the smaller body limit. It does not exercise deployed credentials or Git
repository operations. After merging, deploy the updated edge together with the
compatible Gateway and Practical Challenge images, then test bootstrap, clone,
fetch, push and revocation on the real stack. A merge to `develop` alone does not
replace an already-running nginx configuration.
