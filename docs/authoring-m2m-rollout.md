# Authoring M2M rollout

Audience: **course-service** for `course.cohorts.read` and **llm-service** for
`llm.generator.manage`. `practical-challenge-service` is the service client that consumes both.

## Registry release

Ship the reviewed registry release before granting anything. In `registry/services.yml`,
`llm-service` offers `llm.generator.manage` and `practical-challenge-service` needs it. Every
existing grant, including `course.cohorts.read`, stays in place.

## Delegated teacher

Practical asks Users for the service token with `on_behalf_of: <teacher uuid>`; the Gateway then forwards the
signed actor to llm-service. A raw `X-Delegated-User` header does not work: the Gateway strips it. Users only
issues that token to a client whose allowed scopes hold the internal grant `users.authz.on-behalf-of`, which is
not requested in the token `scope`. `users-service` offers it and `practical-challenge-service` needs it, so the
registry release carries it and the update below must include it. Without it the token request is a 400 and
authoring fails permanently.

## Update the existing client grant

Update the existing `practical-challenge-service` grant in users-service in place. Add
`llm.generator.manage` and `users.authz.on-behalf-of` only; preserve every current scope and every existing
token type. Do not
re-run `scripts/seed-service-client-v2.sh` for a scope-only change: it deletes and recreates the
client, which rotates the secret and can drop token types.

Touch Vault only if the client credential itself must rotate. A scope change is not a reason to
rotate it, and `APP_CLIENT_SECRET` stays as it is.

The assessment session scopes and the Sandbox ping grant follow the same in-place rule; see
[Practical challenge client grants rollout](practical-challenge-grants-rollout.md).

## Smoke test

Use the existing `practical-challenge-service` client-credentials **service** token, not a
teacher access token, through the real Gateway:

1. With audience `course-service` and scope `course.cohorts.read`, call
   `GET /api/course/course-cohorts/{cohort_id}`. Expect 200 and the matching `id` plus literal
   boolean `ai_enabled` and `authoring_enabled`. Both must be true to create a new operation.
2. With audience `llm-service` and scope `llm.generator.manage`, submit the existing merged
   request schema to `POST /api/llm/v1/courses/{cohort_id}/practical-change-set-requests`, then
   use its GET status and `/change-set` resources. Request the token with `on_behalf_of` set to a
   valid teacher UUID and verify that the deployed Gateway forwards the signed actor while deriving
   trusted service identity from the validated JWT. Send `?organization_id=` with the owner of the
   cohort: llm-service denies a course it has not registered when no selector arrives.
3. Confirm that missing/invalid tokens, wrong audiences, missing scopes, untrusted callers and
   missing/invalid delegated teachers are rejected at the responsible boundary. Never weaken
   authorization or trust browser-supplied identity headers to make a smoke test pass.
4. Distinguish durable acceptance (202, or the documented idempotent replay) from successful
   generation. Observe completion and the resulting proposal separately; model deployment,
   provider credentials, cohort flags and enabled/funded budget gates are prerequisites.

5. With events on (`AUTHORING_LLM_EVENTS_ENABLED=true` in Practical and `llm.events` present), confirm that a
   finished request settles the operation without waiting for the safety sweep, that
   `AUTHORING_CHANGESET_READY` or `_FAILED` carries `organization_id` in envelope and header, and that the
   group `<practical group>-authoring` exists.

Prefer creating the operation through Practical as the authorized teacher so its dispatcher
exercises these M2M calls. A direct service call or mocked Gateway is not deployment evidence.
Record safe request IDs and statuses only; never publish raw tokens, secrets, prompts or snapshots.

This document describes pending rollout steps; it does not claim they were executed.
