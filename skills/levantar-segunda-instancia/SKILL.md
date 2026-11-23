---
name: levantar-segunda-instancia
description: Takes a dev from zero to their own version of a micro running over Tailscale next to the stable one, in one skill - the name is suggested, the pinned team template runs the micro with APP_VARIANT, verify.sh confirms the routing, and, only if they want it, front-variant.sh points their local front at it. Use it when a dev asks to "levantar mi versión de un micro junto a la estable", "levantar una segunda instancia", "probar mi variante" or "que mi front local pegue a mi versión".
---

# A second instance of a micro, from zero to the route (and the local front, if wanted)

A variant is the dev's own version of a micro that is already in the registry, running next to the stable
instance. Only requests that select the variant reach it; everyone else keeps hitting the stable one. No
onboarding, no registry edit, no platform change. This skill is the single path: it sets up the micro and Tailscale, verifies the route and, only if the dev wants it, points
their local front at the instance. The front is optional: a dev may only offer the instance so others reach it with the
header or the cookie, without running any front. Architecture, limits and rollout live in
`tpi-system-compose/docs/variants.md`.

Para probar con eventos reales de Kafka, la skill te pregunta y deja `KAFKA_MODE=routed` en tu `.env`: el template valida
el agente antes de arrancar y muestra cómo comprobar su carga con `verify.sh mesh`.

**Language rule:** this file and every command stay in English; everything the dev reads on screen — what
you tell them and the scripts' output — is in Spanish.

## Step 0: say what is going to happen

Before running anything, say this in Spanish, naming the micro. Do not ask for keys yet; ask for each one at the
step where it is used:

> Vamos a levantar tu versión de `<micro>` al lado de la estable, con su propia base de datos y su propio
> nodo en la tailnet. Primero vemos si la variante se comparte con alguien más; después te pido cada clave
> cuando haga falta.

## Step 1: choose the shared name

The name is what unites the micros: any micro whose owner starts it with the same name joins the same path.
Before suggesting a name, ask in Spanish whether this variant will be shared with another person or with other
micros from the same work. If it will be shared, ask which name they use and set that exact name; do not suggest
a separate one. Anyone selecting that name reaches every instance that uses it. If it will not be shared, suggest
the name below and tell the dev, in Spanish, that another person using the same name will use the same instance of
the same micro.

For a standalone variant, the template library suggests a name with `variant_suggest_name`. If the micro
already has the template, source `.tpi/platform/variant-lib.sh`; on a first run fetch the pinned template first
(Step 2 installs the micro from the same clone):

    ( . .tpi/platform/variant-lib.sh && variant_suggest_name )

    rm -rf /tmp/tsc /tmp/tsc-env
    git clone --depth 1 --filter=blob:none --sparse https://github.com/2026-P4-BE/tpi-system-compose.git /tmp/tsc
    git -C /tmp/tsc sparse-checkout set team
    ( . /tmp/tsc/team/variant-lib.sh && variant_suggest_name )

Use this suggestion only when the variant is not shared. The order is `APP_VARIANT`, the surname in
`TS_HOSTNAME` (`group-NN-frontend-<surname>`), the last word of `git config user.name`, then `$USER`. When
none is usable it prints nothing: ask the dev for a name (lower case, numbers and inner dashes, up to 24
characters).

If the variant is not shared, tell them, in Spanish: **"Tu variante se llama `<nombre>`."** Ask only if they want a different one; never make them choose from scratch. Keep the final name in a shell
variable `VARIANT` for the later steps. If they want a different name, set it and confirm in Spanish: **"Listo: tu
variante se llama `<nombre>`."** and repeat the uniting line below with the final name. For a list of names, explain in Spanish that commas set
priority: `ibazeta,moya` tries `ibazeta` first, then `moya`, then the stable instance.

When the variant is shared, confirm the agreed name in Spanish. The general rule below to use your own name
applies only when working alone. In either case, add this line in Spanish:

> Ese nombre es el que une los micros: si otro micro se levanta con el mismo nombre, quien use ese nombre
> (con el header o la cookie, o tu front local si lo conectás) también pega a esa instancia.

## Step 2: the micro

`tpi-integration.yml` at the micro's repo root (written by `integrate-micro-gateway`) is the only input.

Stop before installing anything in two cases. For `users-service`, which has no variant lane in v1, tell the dev in
Spanish: "Todavía no se puede levantar una variante de `users-service`: el gateway no tiene habilitada una ruta de
variantes para ese micro." When `tpi-integration.yml` is missing (and the service is not the platform service
`notifications` below), tell the dev in Spanish: "Todavía no puedo levantar este micro: falta `tpi-integration.yml`.
Primero hay que completar la integración del micro (`integrate-micro-gateway`); no voy a inferir el servicio, el
segmento, el puerto ni la base de datos."

If Step 1 did not leave the pinned clone in `/tmp/tsc`, fetch it now:

    rm -rf /tmp/tsc /tmp/tsc-env
    git clone --depth 1 --filter=blob:none --sparse https://github.com/2026-P4-BE/tpi-system-compose.git /tmp/tsc
    git -C /tmp/tsc sparse-checkout set team

Install it into the micro without losing the secrets of a previous run, and pin the revision:

    if [ -f .tpi/platform/.env ]; then cp .tpi/platform/.env /tmp/tsc-env; fi    # keep the team's secrets
    rm -rf .tpi/platform && mkdir -p .tpi/platform && cp -R /tmp/tsc/team/. .tpi/platform/
    if [ -f /tmp/tsc-env ]; then mv /tmp/tsc-env .tpi/platform/.env; fi
    git -C /tmp/tsc rev-parse HEAD > .tpi/platform/VERSION && rm -rf /tmp/tsc

Idempotent and portable across Git Bash, Linux and macOS (git ≥ 2.25). Commit `.tpi/platform/` except
`.env` and `.generated/` (its `.gitignore` covers them). If `git commit` stops for a missing git user, commit inline
(`git -c user.name=<name> -c user.email=<email> commit -m "install platform template"`) and do not touch the global
git configuration.

Copy `.tpi/platform/.env.example` to `.tpi/platform/.env` and fill it from `tpi-integration.yml`:
`SERVICE_ID`, `SEGMENT`, `PORT`, `DATABASE`, `BUILD_CONTEXT=../..`, plus `APP_VARIANT=<name>`. Take `PORT` from `tpi-integration.yml`: when it disagrees with the value in `.env.example`,
the integration file wins (the example is only a skeleton). Ask only for:

- `TS_AUTHKEY`: for `mesh` mode, a reusable Tailscale key tagged `tag:microservicio`;
- `DB_PASSWORD`: the database password chosen by the team;
- `APP_CLIENT_SECRET`: only if this micro calls other services;
- `S3_ACCESS_KEY` and `S3_SECRET_KEY`: only if the micro stores or reads files in Garage (the keys of its bucket, given
  by the team that owns Garage); like the rest, they go in `.env`.

At this step, ask the dev in Spanish to enter each value directly in `.tpi/platform/.env`; tell them never to
send it in the conversation or save it in a repository, a log, or a chat. If they do not have a key or password,
tell them in Spanish to ask Rami Ibazeta or Santiago Moya. Never use another micro's `APP_CLIENT_SECRET`: without
its own, the micro still starts but the service-token call answers 401, so tell the dev in Spanish to ask for the
micro's own secret. When you run on the dev's own machine, you may copy the values from a file the dev names, only
the variables you were told to, straight into `.env` without printing them.

For a platform service (`notifications`) there is no `tpi-integration.yml`: take `SERVICE_ID`, `SEGMENT`, `PORT`,
`SPRING_PROFILES_ACTIVE`, `DATABASE` and `BUILD_CONTEXT` from `docs/variants.md`, "A variant of a platform service
(notifications)", and add `EXTRAS=redis,mail` so the variant gets its own cache and mail sink. A variant runs
`kafka`, not the `prod` profile of the platform's instance.

For a variant in `mesh` mode, inspect the micro before offering `shared`: search its source tree and non-secret
configuration with `grep -r 'APP_VARIANT_GROUP_SUFFIX' src/` (and the equivalent configuration directory when it exists).
Offer `shared` only when that suffix appears; otherwise offer only isolated or routed. Do not infer support from a verbal
claim. Then ask the dev about Kafka before starting it, and write the answer in `.tpi/platform/.env` (create the
`KAFKA_MODE` line if it is missing; it is not a secret). Ask in Spanish:

> ¿Tu variante necesita probar con eventos reales de Kafka (recibir lo que publican otros micros y que lo que ella publica llegue al resto)? Si no, usa su propio Kafka vacío y no toca nada real.

- No, or they are not sure: leave `KAFKA_MODE` empty (isolated). Do not ask anything else about Kafka.
- Yes: set `KAFKA_MODE=routed` and tell them, in Spanish, what it does and its limit (the `routed` sentence below).
  Set `shared` only when the source/configuration search above finds `${APP_VARIANT_GROUP_SUFFIX:}` in the consumer
  group definition; explain that `shared` does not filter events.
- If the dev picked `routed` for a micro that the preflight rejects, `up.sh` falls back to isolated and says why: pass
  that explanation on in Spanish and do not retry with another mode.

If the micro's `Dockerfile` copies a prebuilt artifact (for example `COPY target/*.jar`), build it first with the
micro's own wrapper (`bash mvnw -DskipTests package`; give Maven a small heap, for example `MAVEN_OPTS=-Xmx512m`),
otherwise `up.sh` fails. Start it:

    .tpi/platform/up.sh <local|mesh>

`local` needs a flow-A platform on this PC and the micro's entry in its registry without `image`; `up.sh
local` stops with the exact edit when that is missing. `mesh` is the shared server. `levantar-micro` still
exists for a micro with no variant (it keeps `APP_VARIANT` empty).

When the dev starts a variant in `mesh` mode, explain the Kafka behavior selected by `KAFKA_MODE` in Spanish:

- Empty or `isolated`: **"Tu variante usa su propio Kafka: no recibe eventos reales."**
- `shared`: **"Tu variante comparte el Kafka real y necesita un grupo propio. Este modo no filtra eventos; puede ejecutar los mismos efectos que la estable."**
- `routed`: **"Tu variante comparte el Kafka real con un grupo propio y filtra por pista. No garantiza efectos únicos frente a la estable."**

If routed preflight fails, `up.sh` falls back to isolated and prints that it did so; explain that actual mode.

The isolated Kafka starts empty. If the micro's log reports that required topics are missing (for example
`KafkaTopicCheck`), its event relay waits until they exist: tell the dev in Spanish that the variant has no topics of
its own yet and that events do not flow, and never create topics on the platform's Kafka.

With extras, one more line, in Spanish:

> Tu variante tiene su propio Redis y su propio Mailpit: los mails no salen a ningún lado y no tocan los de la
> plataforma. Leelos con `docker exec <instancia>-mailpit-1 wget -qO- http://127.0.0.1:8025/api/v1/messages`.

`up.sh` also applies the micro's migrations to the variant's empty database when the micro ships
`src/main/resources/db/migration/V*__*.sql` and does not embed Flyway (no `flyway` in its
`pom.xml`/`build.gradle*`): a one-shot `flyway/flyway` container runs first and the app waits for it.
Set `MIGRATIONS=off` in `.tpi/platform/.env` to disable it (or `on` to force it); `MIGRATIONS_DIR`
points at another folder. `verify.sh` fails on a missing or failed migration history and warns when
the database has no tables; a micro that embeds Flyway migrates itself and the template does nothing.

## Step 3: the local front (optional)

Ask the dev, in Spanish, and do nothing else here until they answer:

> ¿Querés que tu front local le pegue a tu instancia, o solo querés ofrecerla para que otras personas la prueben
> (con el header `X-Tpi-Variant: <nombre>` o con la cookie)?

If they only want to offer the instance, skip to Step 4: the micro is already reachable by anyone who selects the
name, and no front, front key or `front-variant.sh` is involved. If they want their local front on it:

The local front is the folder with its own `docker-compose.yml`; if several front checkouts exist, confirm which
compose project owns the published edge port before touching files, and on Windows run these Bash commands inside the
WSL distro connected to Docker with the path in WSL form. When it exists, first make sure its edge is the
current one: it must carry the route to the shared object storage (`/_s3/`, there is no local Garage) and the long
timeouts that hot reload and the event streams need (an older edge reloads the page by itself every 30 s). This
step does not depend on any other skill: the template ships the pair of files in `.tpi/platform/front-nginx/`
(`default.conf` and `proxy-common.inc`), the same pair as the catalogue entry `local-front-through-tailscale-mesh`,
section "The edge nginx config". They go together: the new `default.conf` sets the timeouts per location and the new
include sets none.

    FRONT="/absolute/path/to/local-front"    # the directory that owns the running front's docker-compose.yml
    if ! cmp -s "$FRONT/nginx/default.conf" .tpi/platform/front-nginx/default.conf || ! cmp -s "$FRONT/nginx/proxy-common.inc" .tpi/platform/front-nginx/proxy-common.inc; then
      cp -n "$FRONT/nginx/default.conf" "$FRONT/nginx/default.conf.pre-storage"
      cp -n "$FRONT/nginx/proxy-common.inc" "$FRONT/nginx/proxy-common.inc.pre-storage"
      cp .tpi/platform/front-nginx/default.conf .tpi/platform/front-nginx/proxy-common.inc "$FRONT/nginx/"
    fi

When it copied, tell the dev, in Spanish: "Actualicé el nginx de tu front para que llegue al Garage del servidor y no
se recargue solo; guardé los originales como `.pre-storage`." Then point the front at the variant (the next command
regenerates the variant include from the new `proxy-common.inc` and recreates the edge):

    .tpi/platform/front-variant.sh "$FRONT" on --name "$VARIANT"

Always pass the name confirmed in Step 1; never let `front-variant.sh` infer it again. The script sends one hint only:
when `APP_VARIANT` is a list such as `a,b`, ask the dev which single hint the front should send and pass it with
`--name`.

It regenerates `nginx/proxy-common.variant.inc` from the original (the original is never edited), writes the
compose overlay that mounts it on the `edge` service, starts the stack, and prints the name and the
`APP_VARIANT=<nombre>` line another micro needs. Running it again is idempotent.

When the folder does not exist, tell the dev, in Spanish, that the local front comes first:

> Todavía no tenés el front local: hay que armarlo una vez. Para el nodo necesito tu grupo y apellido
> (`group-NN-frontend-<apellido>`) y una clave reutilizable de Tailscale con etiqueta `tag:frontend-edge`.

Save that key only in the front's `.env`, never in a repository, a log, or a chat. If they do not have it,
tell them in Spanish to ask Rami Ibazeta or Santiago Moya. Do not ask for the micro's key to let the front
reach more services.

The catalogue skill `local-front-through-tailscale-mesh` builds it: fetch it with `get_skill` and follow it,
using the key and node name already collected, then come back to this step.

## Step 4: verify

Wait until the micro reports healthy (the first run right after `up.sh` can fail on readiness and Eureka propagation;
run it again after a minute):

    .tpi/platform/verify.sh <local|mesh>

It checks the Eureka hint and the route through the gateway, and every failure names its next action. The probe
without a header goes to the stable instance: if the stable instance of that micro is not running, it answers 503,
which is not a failure of the variant. When Step 3 set up the local front, check that it still reaches the shared storage:

    curl -s -o /dev/null -w '%{http_code}\n' http://localhost:<LOCAL_PORT>/_s3/

Use the host port the front publishes (`LOCAL_PORT` in its `.env`, `8000` by default).

`403` is the expected unauthenticated answer of Garage and means the edge reaches it. A `502` or `504` means nginx
could not reach Garage: check the front sidecar's route and ACL, DNS and Garage health. A `404` alone is
inconclusive: check that nginx has `location /_s3/` before replacing the pair of Step 3.
Then tell the dev how to see it, in Spanish. With the local front: open it and look at the response; when a registered
variant serves the request it carries `X-Tpi-Served-By: <instance>` (a response from the stable instance may omit it),
and that instance is theirs when the name matches, and with the browser devtools open every
`/api/` and `/.well-known/` call carries their `X-Tpi-Variant`. Without a front (only offering the instance): anyone can
try it by sending the header `X-Tpi-Variant: <name>` to the gateway, or by activating the cookie from a page served by the
platform edge (`docs/variants.md`).

## Step 5: another micro on the same path

Any micro joins when its owner starts it with the same `APP_VARIANT`; nothing else changes. The first name (or
`APP_VARIANT_GROUP`) names the containers and the shared-mode Kafka group. With the default isolated Kafka, variants of different micros do
not exchange Kafka events with each other: each one has its own broker.

## Step 6: tear it down

    .tpi/platform/up.sh <mode> --down             # the micro, its sidecar, its agent and its database
    .tpi/platform/up.sh <mode> --down --volumes   # also drops its volumes
    docker image rm <service-id>-<group>-app      # down keeps the image built for the variant; <group> is APP_VARIANT_GROUP, or the single name
    .tpi/platform/front-variant.sh "$FRONT" off      # only if the local front was pointed at the variant

`off` removes the two generated files and, when the front is running, re-ups it without the variant overlay.
It is idempotent. With isolated Kafka there is nothing to delete: the broker goes away with the variant. With
`KAFKA_MODE=shared`, if the micro appends the configured suffix, delete only your own `<base>.<group>` group after
stopping its consumer. With `KAFKA_MODE=routed`, stop the variant and delete only its `.variant.<group>` group; never
delete the stable group. A stopped group otherwise keeps accumulating lag.

## Rules

- Keys travel only through the private channel: never print them, never log them, never commit them, and
  write them only to `.tpi/platform/.env` (or the local front's `.env`).
- Never add `ports:` to the micro; never forward `:8082` or any platform port.
- Two people with the same name overwrite the same instance **of the same micro**; different micros can share
  a name. Use your own name.
- The local front reaches the shared Garage through its own edge (`/_s3`); there is no local Garage. Step 3 puts the
  template's edge config (`.tpi/platform/front-nginx/`) in a front that lacks it, before `front-variant.sh on`.
- A variant in `mesh` runs its own Kafka by default: it neither reads nor writes the real topics. `shared` uses the
  platform broker and requires a separate group, but does not filter records. `routed` also uses the platform broker,
  adds a separate group and filters by hint; neither mode guarantees unique effects compared with the stable instance.
  After stopping a routed variant, delete only its `.variant.<group>` consumer group; never delete the stable group.
- Never start the micro in `mesh` without `APP_VARIANT` while a stable one exists: an instance with no hint is
  treated as another stable replica and receives everybody's traffic, which shows up as intermittent 503 for the
  whole platform. `./verify.sh mesh` fails when it sees one; remove the leftover instance before testing again.
