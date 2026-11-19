# LLM credits V2 funding permissions rollout

Audience: **users-service** and **llm-service**. Six person permissions open the Credits V2 funding routes of
`llm-service`. Each route checks the new code **and** an existing budget code, so a pack needs both:

| New code | Also required | Default pack | Routes (`/api/llm/v2/credits/courses/{course}`) |
|---|---|---|---|
| `llm.funding-admin.write` | `llm.budget-admin.write` | ADMIN | `POST /funding/admin-contribution` |
| `llm.funding-backing.write` | `llm.budget-admin.write` | ADMIN | `POST /funding/backing`, `POST /funding/substitutions` |
| `llm.funding-limits.write` | `llm.budget-admin.write` | ADMIN | `POST /funding/limits` |
| `llm.funding-origin.read` | `llm.budget.read` | ADMIN | `GET /funding/sources`, `/funding/economy`, `/funding/limits` |
| `llm.funding.approve` | `llm.budget-admin.write` | ADMIN | `POST /funding/decisions` |
| `llm.funding.request` | `llm.budget.write` | PROFESSOR | `POST /funding/requests`, `/funding/cancellations`, `GET /funding/requests/me` |

`llm.funding.request` also needs an active membership in the course: one that can mutate for the commands, a
teaching one for `/funding/requests/me`.

## Registry release

1. Deploy the registry commit that declares the six codes.
2. Recreate Users so it reads the new catalogue: `docker compose up -d users-service`. Users reads
   `permissions.json` only at startup; until it restarts, every V2 funding route answers 403.
3. Check that the running container mounts the current file: `scripts/verify-onboarding.sh`. It compares the mounted
   file with the repo, not what Users loaded, so run it after step 2.
4. Enable the routes on `llm-service` last (`llm.credits.http-enabled=true`). They are off by default.

No client grant changes: these are person permissions, not service scopes.

## Packs

At startup Users adds each `(pack, code)` pair from `default_packs` to the **system** packs once. An
organization's custom packs get nothing: an administrator who wants a custom pack to fund courses adds the new code
and its required budget code from the table by hand. A system pair a platform administrator removed is never
added back.

## Known gaps

- Teachers get 403 on `/funding/sources` and `/funding/limits`. `llm-service` checks no course membership on those
  reads, so `llm.funding-origin.read` stays ADMIN-only until `tpi-llm` checks it there. Teachers still see their own
  requests and the course economy (`/economy`, `llm.budget.read`).
- GESTOR holds `llm.budget.write` but no funding code. Whether managers may request contributions is a product
  decision still open.
