---
name: levantar-variante
description: Run a variant of an already onboarded micro and send the local front's traffic to it, plug and play: the name is suggested, the micro starts with APP_VARIANT, the front gets X-Tpi-Variant with one command, and verify.sh confirms the routing. Use it when a dev asks to "probar mi variante", "levantar mi version de un micro" or "que mi front pegue a mi variante".
---

# Run a variant (plug and play)

A variant is the dev's own version of a micro that is already in the registry, running next to the stable
one. No onboarding, no registry edit, no platform change. This skill is the single path a dev follows; the
architecture, the limits and the rollout are in `tpi-system-compose/docs/variants.md`.

**Language rule:** this file and every command stay in English; everything the dev reads on screen — what
you tell them and the scripts' output — is in Spanish.

## Step 0: say what is going to happen

Before running anything, two lines, in Spanish:

> Vamos a levantar tu versión de `<micro>` al lado de la estable y a mandar tu front local a esa variante.
> No hace falta onboarding ni tocar la plataforma.

## Step 1: the name

The template suggests one. If the local front directory is already known (Step 4), this also generates its
files without starting anything:

    .tpi/platform/front-variant.sh <local-front-dir> on --no-start

Otherwise, source the library of the micro's template:

    ( . .tpi/platform/variant-lib.sh && variant_suggest_name )

The order is `APP_VARIANT`, the surname in `TS_HOSTNAME` (`group-NN-frontend-<surname>`), the last word of
`git config user.name`, then `$USER`. When none is usable it prints nothing: ask the dev for a name
(lower case, numbers and inner dashes, up to 24 characters).

Tell them, in Spanish: **"Tu variante se llama `<nombre>`."** Ask only if they want a different one; never
make them choose from scratch.

## Step 2: the gateway allowlist

The name must be in the gateway's `GATEWAY_VARIANTS_HINTS`; whoever manages the gateway adds it. Until then
the gateway ignores the hint and the request is served by the stable instance. `verify.sh` says so when the
hint is missing, so run it (Step 5) before blaming the micro.

## Step 3: the micro

Follow the `levantar-micro` skill with `APP_VARIANT=<nombre>` in `.tpi/platform/.env` (add
`APP_VARIANT_GROUP=<one of the hints>` only when it lists several). Ask only for:

- `TS_AUTHKEY` (mesh; reusable key with `tag:microservicio`, from Identity by a private channel);
- `DB_PASSWORD`;
- `APP_CLIENT_SECRET`, only if the micro calls other services.

Secrets travel only through the private channel: never print them, log them or commit them, and never invent
values.

## Step 4: the local front

When the local front directory exists (the one the skill `local-front-through-tailscale-mesh` set up):

    .tpi/platform/front-variant.sh <local-front-dir> on

It regenerates `nginx/proxy-common.variant.inc` from the original (the original is never edited), writes the
compose overlay that mounts it on the `edge` service, and starts the stack. It prints, in Spanish, the name
and the `APP_VARIANT=<nombre>` line another micro needs. When the directory does not exist yet, tell the dev,
in Spanish, that the local front comes first: run `local-front-through-tailscale-mesh` (it asks for the
`tag:frontend-edge` key and the surname for `TS_HOSTNAME`) and come back to this step.

## Step 5: verify

    .tpi/platform/verify.sh <local|mesh>

It checks the Eureka hint and the route through the gateway. Then tell the dev how to see it in the browser:
open the local front and look at the response; it carries `X-Tpi-Served-By: <instancia>`, and that instance
is theirs when the name matches. With the browser devtools open, every `/api/` and `/.well-known/` call
carries their `X-Tpi-Variant`.

## Step 6: bring another micro into the same path

Any micro joins when its owner starts it with the same `APP_VARIANT`; nothing else changes. Several hints
separated by commas are a priority order: with `ibazeta,moya` the gateway tries `ibazeta` first, then `moya`,
then the stable instance.

## Step 7: tear it down

    .tpi/platform/up.sh <mode> --down        # the micro, its sidecar and its database (add --volumes to drop them)
    .tpi/platform/front-variant.sh <local-front-dir> off

`off` removes the two generated files and, when the front is running, re-ups it without the variant overlay.
It is idempotent.

## Rules

- Never add `ports:` to the micro; never forward `:8082` or any platform port.
- Never reuse another person's name **for the same micro**: two people with the same name overwrite the same
  instance. Different micros can share a name.
- `APP_VARIANT` is the only name the dev uses: no hand-edited `proxy.conf.json`, no cookies, no console. A
  front that does not go through the local edge sends the header `X-Tpi-Variant: <nombre>` itself.
- Delete the Kafka group once the variant is stopped (see `docs/variants.md`).
