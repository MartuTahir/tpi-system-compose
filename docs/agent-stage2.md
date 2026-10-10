# Passive agent rollout for platform services

`TPI_AGENT_MODE=passive` enables request and record label propagation with `APP_VARIANT` empty. The optional
`docker-compose.agent.yml` mounts the read-only agent JAR and adds `-javaagent` through `JDK_JAVA_OPTIONS`. The
server's users and gateway images already set `JAVA_TOOL_OPTIONS`; Java 21 reads both variables. A disposable Java 21
`java -jar` check confirmed that the image setting `-XX:MaxRAMPercentage=75` and the overlay's agent plus another
system property were both applied.

## Preconditions

Deploy in a quiet window, one service at a time, in this order: `api-gateway`, `users-service`, then
`notifications-service`. The gateway is the load canary; users and notifications add Kafka listener coverage after the
first service is observed.

Before each service:

1. Confirm the host is below 85% RAM use with `free -m` and the service is below 85% of its 768 MiB limit with
   `docker stats --no-stream <service>`.
2. Confirm the service and its dependencies are healthy with `docker compose ps`; confirm Eureka reports the service
   `UP` at `http://127.0.0.1:8761/eureka/apps/<APP>` (`API-GATEWAY`, `USERS-SERVICE`, or `NOTIFICATIONS-SERVICE`).
3. From the repository root, confirm the artifact using `cd team/agent && sha256sum -c variant-agent.jar.sha256`.
4. Run `./scripts/agent-stage2.sh plan <service>` and review the plan and current service state.

Do not run `docker compose config`, print environment values, or copy `.env` files as part of this procedure. Keep the
existing server compose files and env-files in place. Never answer yes to a prompt about a `*-secrets` volume; the
script feeds `/dev/null` to Compose (which then answers no) and compares the creation time of every `*-secrets` volume before and after: Compose always prints its warning about those volumes on this stack, so the text alone is expected, but a changed creation time stops the script with an ALERT and no second recreate.

> The script recreates a service with the exact compose files and project name that created the running container (read from its `com.docker.compose.*` labels), so overlays such as `docker-compose.storage.yml` are never dropped. If the labels are missing it falls back to the five default files and says so; it refuses to run from a checkout other than the one that created the container.

## Apply and observe

Run only the selected service:

```sh
./scripts/agent-stage2.sh apply api-gateway --yes
```

After a successful canary, observe it before moving on. Then run the same command with `users-service`, observe again,
and finally run it with `notifications-service`. The script backs up the compose YAML files and agent artifact under
`.agent-stage2-backups/` (never `.env`), invokes `docker compose ... up -d --no-deps <service> </dev/null`, and waits up
to 240 seconds for Docker health, Eureka `UP`, and memory below the 85% limit. Any failure after the recreation
triggers the rollback command automatically.

For each service after it returns:

- Check `docker compose ps` and the corresponding Eureka record until both remain healthy.
- Check `docker logs <service>` for `[TPI-PASSIVE] installed` or a `[TPI-PASSIVE] disabled` message.
- Take at least three `docker stats --no-stream <service>` samples over two minutes; keep each below 85% of 768 MiB.
- Compare gateway 5xx rates and service error rates with the pre-change window. Keep watching through a normal request
  and a Kafka reaction flow.

## Abort criteria

Abort the current service and do not continue the sequence if the host crosses 85% RAM use, the service crosses 85%
of its memory limit, Docker health fails, Eureka does not return `UP` within four minutes, a new sustained 5xx/error
increase appears, or Compose mentions a `*-secrets` volume. The script automatically rolls back when post-recreation
checks fail. If the service is healthy but an operator decides to stop, use the explicit rollback below before moving
to another service.

## Exact rollback

From the repository root, run the rollback for only the affected service:

```sh
./scripts/agent-stage2.sh rollback api-gateway --yes
```

Use the same form with `users-service` or `notifications-service` as needed. This recreates that one service from the
base server compose files without `docker-compose.agent.yml`; it does not recreate dependencies. Confirm health and
Eureka `UP` before ending the window. The recorded pre-change YAML and JAR snapshot is under
`.agent-stage2-backups/<service>-<UTC timestamp>/`. If Compose refuses the rollback or warns about a `*-secrets`
volume, stop and use the platform operator's established recovery path; never confirm that prompt.

## Capacity evidence and service risks

The disposable Java 21 container used a 768 MiB cgroup and the default JVM heap. Three runs per mode each took five
`docker stats` samples. The median of the three per-run memory medians was 22.82 MiB without the agent and 41.53 MiB with passive mode,
an increase of 18.71 MiB. The first cold baseline run briefly read 65 MiB; the later baseline runs were around
23 MiB. Median JVM uptime at `main` was 37 ms without the agent and 581 ms with it, about 0.54 s extra. The same
8-second CPU workload measured 7,908 ms versus 7,869 ms of thread CPU time; Docker CPU samples were near 100% on the
one-core limit in both modes. This toy app did not load Spring MVC or Spring Kafka, so it does not model their class
transformation and request load.

At the measured 18.71 MiB increase, the survey's margins to 85% become approximately 236 MiB for gateway, 36 MiB for
users, and 71 MiB for notifications. Each service fits without raising its 768 MiB limit based on this measurement;
users has the least remaining headroom and must be checked before and after its individual rollout. The server survey
had about 8.9 GiB available RAM. Do not increase a limit unless real post-change samples cross the abort threshold.

The prior server survey measured roughly 18 seconds of gateway interruption and 11 seconds for users during recent
recreations. Reserve a quiet window and tell service owners before each one. Notifications has no measured recent
recreation duration; reserve at least four minutes for health and Eureka registration, including its 90-second health
start period, and measure the actual interruption during the rollout.

> Memory headroom: the overlay raises the limit of `users-service` and `notifications-service` from 768M to 896M (they already ran at 76-83% of 768M). Their JVM options take 75% of the limit as maximum heap, so the maximum heap grows with it. The gateway keeps its limit. Rolling back (recreating without the overlay) restores 768M.
