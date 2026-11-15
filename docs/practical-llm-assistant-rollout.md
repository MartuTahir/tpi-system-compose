# Practical to LLM assistant M2M rollout

Audience: **llm-service**. `practical-challenge-service` is the service client that consumes one new scope:

- `llm.assistant.step`: run one step of the IDE assistant (`POST /assistant/steps`, JSON and SSE, and
  `DELETE /assistant/steps/{id}` to cancel it).

It is separate from `llm.tutor.interact` on purpose: the assistant may return code (`ASSISTED`) and call
tools (`AGENT`), the Socratic tutor may not. A grant for one must not imply the other.

## Registry release

Ship the registry release before granting anything. `llm-service` offers the scope, and
`practical-challenge-service` needs it and asserts it for the `llm-service` audience, like
`llm.tutor.interact`.

## Update the existing client grant

Update the existing `practical-challenge-service` grant in users-service in place: add
`llm.assistant.step` and keep every current scope. Do not re-run `scripts/seed-service-client-v2.sh` for a
scope-only change: it recreates the client and rotates the secret. Recreate users-service afterwards so
`USERS_SCOPE_CATALOG` is reloaded.

## Gateway route for the IDE assistant

The desktop app reaches practical on one path for the whole project:
`/api/practical-challenge/assessment/sessions/{sessionId}/ai/**`. It goes through the existing assessment
SSE transport (`config/api-gateway.env`), which streams bodies without aggregating them, with no retries
and no breaker, 300 s until response headers and 60 min in total. The same route carries the plain JSON
answers of the first release and the SSE stream of the agent mode, so the path never changes. It also
carries the existing tutor calls under the same prefix, which is fine for them.

`GATEWAY_ASSESSMENT_SSE_MAX_CONCURRENT` caps simultaneous streams (50 by default). With 5 to 15 s per
Ask answer that serves around 200 active students; raise it when a large cohort sits an exam at once.

## Still outside this repository

- LLM: the `/assistant/steps` endpoint and its service-token authorization ship in `tpi-llm`.
- practical: the `/ai/completions` endpoint and its policy ship in `tpi-practical-challenge`.
