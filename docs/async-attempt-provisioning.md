# Asynchronous practical attempt provisioning

`POST /attempts` in `practical-challenge-service` prepares a GitHub repository for the student (10-35 s).
In synchronous mode the engine waits for it and practical answers 503 once `sync-wait` (12 s) runs out.
In asynchronous mode the engine sends `Prefer: respond-async`, practical answers 201 at once
(`Preference-Applied: respond-async`) and the engine's sweeper polls `GET /attempts/{id}/provisioning-status`
until the workspace is READY, then reserves the life and activates the attempt. The front does not send
`Prefer`: the engine decides, from its own flag.

## Switches

| Service | Variable | Default | Meaning |
| --- | --- | --- | --- |
| engine-challenge | `APP_ATTEMPTS_ASYNC_PROVISIONING_ENABLED` | `false` | Turns the asynchronous path on for new attempts |
| engine-challenge | `APP_ATTEMPTS_ASYNC_PROVISIONING_TIMEOUT` | `PT2M` | Cancels an attempt not READY after this long (no retry consumed) |
| engine-challenge | `APP_ATTEMPTS_ASYNC_PROVISIONING_BATCH_SIZE` / `_INTERVAL_MS` | `5` / `2500` | Rows visited per sweep / pause between sweeps |
| practical-challenge | `APP_ATTEMPTS_PROVISIONING_CORE_THREADS` | `2` | Repositories prepared at once (the real concurrency) |
| practical-challenge | `APP_ATTEMPTS_PROVISIONING_MAX_THREADS` | `4` | Only used once the queue is full |
| practical-challenge | `APP_ATTEMPTS_PROVISIONING_QUEUE_CAPACITY` | `50` | Jobs waiting for a thread |
| practical-challenge | `APP_ATTEMPTS_PROVISIONING_MAX_PREPARATION` | `PT2M` | Practical aborts an async attempt not READY after this long, queue wait included |

Each micro's `.tpi/platform/docker-compose.yml` forwards these variables from `.tpi/platform/.env`. A host whose
compose predates the forwarding ignores `.env`: compare it with the repository's before changing anything.

## Sizing

Throughput is `CORE_THREADS / 30 s`. The last job of a burst must start before `MAX_PREPARATION` minus one
preparation (about 35 s), so for `N` students: `CORE_THREADS >= N / (floor((MAX_PREPARATION - 35 s) / 35 s) + 1)`.
With the defaults a class of 30 gets about 8 READY attempts and the rest are aborted. With `PT5M` the same class
needs 4 threads and a class of 60 needs 8. Keep the engine `TIMEOUT` above practical's `MAX_PREPARATION`
(for example `PT6M` for `PT5M`). More threads mean more concurrent GitHub calls: raise gradually and watch for
403/429 in the practical logs.

## Prerequisites and risks

- The asynchronous code has not served real traffic yet. Enable it outside class hours and run a canary first.
- Both micros must run a version that contains it, and the host compose must forward the variables above.
- Attempts cancelled by a timeout end `FAILED`/`CANCELLED` without consuming a retry; the student sees
  "could not prepare your repository" and can start a new attempt.
- An attempt stuck in `PROVISIONING` with a release reconciliation pending (`COMPENSATION_REJECTED`) leaves the
  sweep and needs manual follow-up.
- The engine sweeper is a single thread; run one engine replica while the flag is on.

## Enable (operator decision)

1. Set the practical capacity variables in its `.env`, recreate only that service.
2. Set `APP_ATTEMPTS_ASYNC_PROVISIONING_ENABLED=true` (and `TIMEOUT`) in the engine `.env`, recreate only that service.
3. Canary: one attempt answers 201 in under a second with `PROVISIONING`, practical logs `READY after`, the
   attempt becomes `STARTED`; then 3-5 simultaneous openings.
4. Watch `PRACTICAL_PROVISIONING_CANCELLED` (about 0), `provisioning_attempt_failed_total` and
   `provisioning_attempt_time_to_ready_seconds`.

## Roll back

Set `APP_ATTEMPTS_ASYNC_PROVISIONING_ENABLED=false` and recreate the engine. New attempts go back to the
synchronous path; rows already `PROVISIONING` keep being drained by the sweeper.
