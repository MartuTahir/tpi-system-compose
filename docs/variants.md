# Variants: running your own version of a micro

A variant is your own version of an already onboarded micro, running next to the stable one. Only requests that
select it reach it; everyone else keeps hitting the stable instance. No onboarding, no registry entry.
Design: `docs/superpowers/specs/2026-10-04-variant-routing-design.md`.

## Quick start

1. The team template suggests the name and runs the micro: follow `skills/levantar-segunda-instancia/SKILL.md`, or
   set `APP_VARIANT=<hint>` in `.tpi/platform/.env` and run `.tpi/platform/up.sh mesh`.
2. Optional, only if you want your own local front on it (you can also just offer the instance, and others select it with the header or the cookie): point the local front at it in one command: `.tpi/platform/front-variant.sh <local-front-dir> on`. It appends
   `proxy_set_header X-Tpi-Variant "<hint>";` to the edge's shared include (the original is never edited) and starts
   the stack. That edge also carries the storage path (`/_s3`), so uploads and downloads from the
   local front need no CORS ([storage.md](storage.md)).
3. Another micro joins the same path when its owner starts it with the same `APP_VARIANT`.
4. The answer carries `X-Tpi-Served-By: <instance>`; `verify.sh` checks the hint end to end. Tear down with
   `up.sh <mode> --down` and `front-variant.sh <dir> off`.

## Start one

1. Use your own hint: one or more lower-case words (`ramiro`), comma separated, up to 5. No list entry is needed:
   with `GATEWAY_VARIANTS_HINTS=*` the gateway accepts any hint an instance declares (see "For Identity").
2. In `.tpi/platform/.env` set `APP_VARIANT=<hint>` (and `APP_VARIANT_GROUP=<one of the hints>` if you list several).
3. `.tpi/platform/up.sh mesh` then `.tpi/platform/verify.sh mesh`. It identifies your instance by its tailnet IP
   and its `hint` metadata and checks the gateway route, so a micro that does not bind
   `eureka.instance.instance-id` to `APP_INSTANCE_ID` still verifies.
4. Kafka: a variant in `mesh` mode gets its own broker by default (see "Kafka" below) and does not see the
   real events. A variant that publishes feeds every consumer only in `KAFKA_MODE=shared`.
5. The variant database starts empty like the stable one: the template applies the micro's migrations to it
   before the app starts, exactly as in [databases.md](databases.md); a micro that embeds Flyway migrates itself.

## Kafka

A variant used to join the real Kafka consumer group of its micro (`course-service` reads it from
`APP_KAFKA_CONSUMER_GROUP`, most others hard-code it), so while it ran it took partitions and events from the
stable instance, and everything it published landed in the real topics
([#123](https://github.com/2026-P4-BE/tpi-system-compose/issues/123)). Now, with a variant in `mesh` mode,
`up.sh` starts a single-node Kafka (KRaft) inside the variant's own compose project and points the micro's
`KAFKA_SERVERS` at `kafka:9092`, so the variant neither reads nor writes the platform's topics. The
container is `<instance>-kafka-1`, and its data is ephemeral like the variant's database (no volume).

Why it is harmless:

- It only applies to a variant in `mesh` mode (`APP_VARIANT` set). Without a variant, or in `local` mode, the
  compose configuration is the same as before: the stable instance keeps its broker and its group.
- The broker lives inside the variant's project, so `up.sh mesh --down` removes it with everything else and
  nothing is added to the platform or the server.
- The cost is one more container per variant (capped heap, roughly 300-450 MB).

What changes for whoever runs the variant: it no longer receives the real events; it sees only the events it
publishes itself into its own broker, which is what almost every test wants.

To use the real events anyway, opt in with `KAFKA_MODE=shared` in `.tpi/platform/.env`: the variant talks to
the platform's broker again and the template passes `APP_VARIANT_GROUP_SUFFIX=.<hint>` so a micro that appends
`${APP_VARIANT_GROUP_SUFFIX:}` to its group id does not compete with the stable instance. A micro that ignores
the variable still competes. `verify.sh` prints the mode it found (and checks the variant's own broker in the
default one), and warns in `shared` mode.

### Enrutamiento con el agente (etapa 1)

Para probar una variante contra Kafka real sin cambiar el micro, usá `KAFKA_MODE=routed` en `.tpi/platform/.env`.
Este modo solo está disponible para una variante en `mesh`: conserva la conexión al broker real, monta
`team/agent/variant-agent.jar` como solo lectura y agrega `-javaagent` al final de `JAVA_TOOL_OPTIONS`, respetando
las opciones que ya estaban configuradas.

Antes de agregar esa variable, `up.sh` comprueba que el jar sea legible, que coincida con su SHA-256 y que el
arranque de la imagen pueda identificarse como JVM. Si falta una condición, avisa en español y levanta la variante
en `isolated`, como hasta ahora. `verify.sh mesh` muestra el modo, el log de carga, el grupo con sufijo y
`auto.offset.reset=latest`; si el micro todavía no creó un consumidor, informa que esa comprobación queda pendiente.

El agente propaga `X-Tpi-Variant` desde Spring MVC y `ThreadPoolTaskExecutor` a los records y reacciones Kafka,
etiqueta con el nombre de la variante lo que emite una instancia variante (incluido su outbox después de reiniciar),
y agrega el sufijo a los grupos incluso cuando el micro los fija en código. Cada grupo de variante procesa solo
records con una de sus pistas; los demás avanzan en ese grupo independiente y no alteran los offsets estables.
Los grupos nuevos empiezan en `latest` para no reproducir el historial anterior a la creación del grupo: se evita
que una variante nueva ejecute efectos sobre eventos pasados. `earliest` haría justamente esa reproducción.

En WebFlux, listeners batch y ejecutores no cubiertos el agente avisa y desactiva el enrutamiento. La etapa 1 no
instrumenta las instancias estables; por eso sus efectos siguen el comportamiento actual. No se debe usar para
afirmar procesamiento único entre la estable y la variante.

## Extras: Redis and a mail sink

A micro that needs a cache or sends mail (notifications sends the 2FA, activation and reset mails) can get both
inside its own project with `EXTRAS=redis,mail` in `.tpi/platform/.env`:

- `redis`: a Redis capped at 48 MB with the platform's cache policy, passed to the micro as `REDIS_HOST=redis`
  and `REDIS_PORT=6379`.
- `mail`: a Mailpit sink, passed as `MAIL_HOST=mailpit` and `MAIL_PORT=1025`. Nothing leaves the machine, and
  the platform's Mailpit is never touched.

They are opt-in and live only while the instance runs: `up.sh <mode> --down` removes them with the rest, and
without `EXTRAS` the composed configuration is the same as before. `verify.sh` checks the containers when the
extras are on. Read the instance's mailbox as JSON with
`docker exec <instance>-mailpit-1 wget -qO- http://127.0.0.1:8025/api/v1/messages` (the UI is not published;
serve it from the sidecar with `tailscale serve` if your ACL lets you reach it).

## A variant of a platform service (notifications)

The notifications micro runs on the platform host and is registered under `platform:` in the registry, so it has
no `services:` entry and no `tpi-integration.yml`. The template still runs a variant of it in `mesh` mode; the
values come from the micro itself (`docs/notifications.md`):

    SERVICE_ID=notifications-service
    SEGMENT=notifications
    PORT=8102
    SPRING_PROFILES_ACTIVE=kafka
    DATABASE=postgres
    BUILD_CONTEXT=../../notificaciones
    EXTRAS=redis,mail

The template builds the image from the module (`notificaciones/Dockerfile`), the micro migrates its own database
(it embeds Flyway) and registers in Eureka as `notifications-service` with the hint, so the gateway routes
`X-Tpi-Variant` to it like to any other variant. Its Kafka is its own broker (the default), so the 2FA and reset
mails it would otherwise consume never leave the platform: they land in the variant's Mailpit.

## Select it

- Dev server: add `"headers": {"X-Tpi-Variant": "<hint>"}` to the proxy rule (front repo `PROXY.md`).
- Browser behind the platform edge: from a page of the same origin, in the console,
  `fetch('/api/__variant/<hint>', {method: 'POST', headers: {'X-Tpi-Variant-Set': '1'}})` (a cookie for one hour);
  `fetch('/api/__variant/status')` shows it and `fetch('/api/__variant/clear', {headers: {'X-Tpi-Variant-Set': '1'}})`
  removes it. The custom header is the protection: a link, a form or another site cannot add it.
- Any client: the header `X-Tpi-Variant: <hint>[,<hint>...]`. The answer carries `X-Tpi-Served-By: <instance-id>`.

A chain keeps the hint across micros only if each micro forwards the header (the `integrate-micro-gateway` template does).
If no instance matches a hint at some hop, that hop is served by the stable instance.

## Tear down

Stop the variant with `.tpi/platform/up.sh <mode> [--vault] --down` (add `--volumes` to drop its database, its
broker and its tailnet state; use the same mode and `--vault` flag you started it with). Only in
`KAFKA_MODE=shared` there is a real Kafka group to delete once the consumer is stopped:
`kafka-consumer-groups.sh --delete --group <base>.<group>`. An abandoned group keeps accumulating lag.

## Limits

- All the variants of one service share one variant-lane circuit breaker: a broken or paused variant can open the lane for
  another developer's variant of the same service. It never affects the stable traffic.
- A new variant becomes visible after the Eureka fetch and the gateway cache expire (30 to 60 s), and a killed variant that did
  not deregister keeps being selected until Eureka evicts it. Meanwhile a hinted request gets 503 or a connection error; it does
  **not** fall back to the stable instance.
- A variant that publishes to a shared Kafka topic feeds every consumer, and one that consumes sends the same mails and writes
  the same rows: use sandboxed resources or switch those effects off. A restarted variant resumes from its old offsets.
- In the default mode a variant does not touch the real Kafka (see "Kafka"); with `KAFKA_MODE=shared` the previous
  bullet applies to it again.

## For Identity: rollout (each step reversible)

0. Pre-flight, right before step 3: `python3 scripts/variants_preflight.py --eureka http://tpi-plataforma.tail767776.ts.net:8761/eureka`
   must print `OK`. With the flag on, an instance that already carries a hint stops being stable.
1. Release the gateway image with the flag off (`GATEWAY_VARIANTS_ENABLED=false`); check nothing changed.
2. Release the platform edge (header validation, cookie, `/api/__variant/`); with no header it is a no-op.
3. Capture a canary before: `for u in /api/users/public/ping /.well-known/jwks.json; do curl -s -o /dev/null -D - http://tpi-plataforma.tail767776.ts.net$u | grep -v -i -E '^(date|x-request-id):' ; done > before.txt`.
   Set `GATEWAY_VARIANTS_ENABLED=true` and `GATEWAY_VARIANTS_HINTS=` (empty) in `config/api-gateway.env`, release, run the
   same loop into `after.txt`, and `diff before.txt after.txt`: it must be empty. Metric names must not change, plus the new `.variant` ones.
4. Set `GATEWAY_VARIANTS_HINTS=*` in `config/api-gateway.env`, release, and let each developer start a variant
   without asking anything: the gateway accepts every hint an instance declares in its Eureka metadata (an empty
   value keeps variants off; a comma-separated list restricts them to those names, for a team that prefers control).
   With `*`, the name is chosen by whoever registers the instance (tailnet access with the micro tag) and by whoever
   calls; a request without a header always gets the stable instance. Pilot with one micro that is not
   `users-service`.
5. Confirm in a real browser that `POST /api/__variant/<hint>` stores the cookie and the next `/api/` call is routed.
6. Prometheus relabel: `monitoring/prometheus.yml`; check `promtool check config` and the three labels with `monitoring/test/relabel-variant.sh`.

Rollback: set `GATEWAY_VARIANTS_ENABLED=false` and recreate the gateway; revert the nginx files; stop the variants.
`users-service` has no variant lane in v1.
