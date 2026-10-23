# Authoring M2M rollout

Audience: **course-service** for `course.cohorts.read` and **llm-service** for
`llm.generator.manage`. `practical-challenge-service` is the service client that consumes both.

## Registry release

Ship the reviewed registry release before granting anything. In `registry/services.yml`,
`llm-service` offers `llm.generator.manage` and `practical-challenge-service` needs it. Every
existing grant, including `course.cohorts.read`, stays in place.

## Update the existing client grant

Update the existing `practical-challenge-service` grant in users-service in place. Add
`llm.generator.manage` only; preserve every current scope and every existing token type. Do not
re-run `scripts/seed-service-client-v2.sh` for a scope-only change: it deletes and recreates the
client, which rotates the secret and can drop token types.

Touch Vault only if the client credential itself must rotate. A scope change is not a reason to
rotate it, and `APP_CLIENT_SECRET` stays as it is.

## Smoke test

Use the existing `practical-challenge-service` client-credentials **service** token, not a
teacher access token, through the real Gateway:

1. With audience `course-service` and scope `course.cohorts.read`, call
   `GET /api/course/course-cohorts/{cohort_id}`. Expect 200 and the matching `id` plus literal
   boolean `ai_enabled` and `authoring_enabled`. Both must be true to create a new operation.
2. With audience `llm-service` and scope `llm.generator.manage`, submit the existing merged
   request schema to `POST /api/llm/v1/courses/{cohort_id}/practical-change-set-requests`, then
   use its GET status and `/change-set` resources. Follow the existing peer contract for a valid
   delegated teacher UUID in `X-Delegated-User`; verify that the deployed Gateway transports
   delegation correctly while deriving trusted service identity from the validated JWT.
3. Confirm that missing/invalid tokens, wrong audiences, missing scopes, untrusted callers and
   missing/invalid delegated teachers are rejected at the responsible boundary. Never weaken
   authorization or trust browser-supplied identity headers to make a smoke test pass.
4. Distinguish durable acceptance (202, or the documented idempotent replay) from successful
   generation. Observe completion and the resulting proposal separately; model deployment,
   provider credentials, cohort flags and enabled/funded budget gates are prerequisites.

Prefer creating the operation through Practical as the authorized teacher so its dispatcher
exercises these M2M calls. A direct service call or mocked Gateway is not deployment evidence.
Record safe request IDs and statuses only; never publish raw tokens, secrets, prompts or snapshots.

This document describes pending rollout steps; it does not claim they were executed.
