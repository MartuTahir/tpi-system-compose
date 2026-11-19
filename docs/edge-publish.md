# Loopback edge publishing

`docker-compose.mesh.yml` keeps host ports closed for a tailnet-only deployment. When a host-level tunnel forwards the public edge to the Docker host, add `docker-compose.edge-publish.yml` after the mesh override. It binds nginx's container port to loopback ports 3000 and 3001 while leaving the other services unpublished.

Do not include this override when the host tunnel is not configured.
