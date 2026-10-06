# Shared include of the local front edge, shipped with the team template next to default.conf. It is the same
# file the catalogue entry `local-front-through-tailscale-mesh` carries: keep both in sync.
#
# Shared by every location that forwards: without X-Forwarded-For the gateway's per-IP rate limit
# collapses, and the gateway's trusted-proxy list (172.16/12, 127.0.0.1) keeps the real client IP.
# The Host header is deliberately NOT set here: the API goes out through `tailscale serve`, which
# routes by the incoming hostname and answers `404 page not found` to anything else, while the dev
# server needs the local one. Each location sets it in default.conf - and if it is set both here and
# there, nginx sends two Host headers and the tailscale server rejects the request with `400`.
#
# Read/send timeouts are NOT set here either: they are per location. The API needs a short timeout,
# but the front location carries the HMR WebSocket, and a socket closed by nginx makes Vite's client
# reload the whole page (the dev server pings every 30s, so a 30s read timeout loses the race).
proxy_http_version 1.1;
proxy_set_header Connection        $connection_upgrade;
proxy_set_header Upgrade           $http_upgrade;
proxy_set_header X-Real-IP         $remote_addr;
proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header X-Forwarded-Host  $host;
proxy_connect_timeout 5s;
proxy_intercept_errors off;
