# Market to LLM credit M2M rollout

Audience: **llm-service**. `market-service` is the service client that consumes two scopes:

- `llm.credit-purchase.manage`: reserve, read, credit and cancel an AI credit order.
- `llm.credit-pool.manage`: link, read and close the pool of an offer.

They are separate on purpose: managing pools commits funding and must not ride with the purchase scope.
The names are proposed; LLM and Identity may rename them before the B8 contract is approved.

## Registry release

Ship the registry release before granting anything. `llm-service` offers both scopes, and `market-service`
needs them and asserts them for the `llm-service` audience.

## Update the existing client grant

Update the existing `market-service` grant in users-service in place: add both scopes and keep every
current scope. Do not re-run `scripts/seed-service-client-v2.sh` for a scope-only change: it recreates the
client and rotates the secret. Recreate users-service afterwards so `USERS_SCOPE_CATALOG` is reloaded.

## Still outside this repository

- Gateway: `/api/llm/internal/**` has no organization route class yet (`/api/llm/admin/**` is `platform`).
- LLM: its allowed-services list and scope names are empty by default (empty means 403).
- Nothing here enables production use before the B8 contract is approved.
