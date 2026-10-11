# Shared by every location that forwards: without X-Forwarded-For the per-IP rate limit collapses.
proxy_http_version 1.1;
proxy_set_header Connection        $connection_upgrade;
proxy_set_header Upgrade           $http_upgrade;
proxy_set_header Host              $host;
proxy_set_header X-Real-IP         $remote_addr;
proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
proxy_set_header X-Forwarded-Proto $scheme;
proxy_set_header X-Forwarded-Host  $host;
# Variant routing: send a validated hint only, and flag the response when the client sent a bad header.
proxy_set_header X-Tpi-Variant $tpi_variant_out;
add_header X-Tpi-Variant-Ignored $tpi_variant_state always;

# Read/send timeouts are per location: the API is short, the SSE streams are long.
proxy_connect_timeout 5s;
proxy_intercept_errors off;
