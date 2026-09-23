# Onboarding a micro

```
team: integrate-micro-gateway ─► tpi-integration.yml ─► gh issue create (by the skill)
                                                                │
Action: parse + validate + render ─► PR feature/onboard-course-service → develop
                                                                │
Identity: review, merge ─► next release/* to main ─► run the steps in the PR body on the server
```

## What the team does

`integrate-micro-gateway`'s last step writes `tpi-integration.yml` (exactly one registry block,
`database` detected from `pom.xml`) and opens the onboarding issue itself with `gh issue create`.
The team never edits the registry, and no value goes by chat.

## What the Action does

Parses the issue body as data (never executed), validates it with the same rules as
`scripts/render_registry.py`, and opens a PR with the registry entry plus the regenerated files. On
failure it comments the errors on the issue — fix by editing the issue, no need to close it.

Three things an org admin sets up once:

1. **Settings → Actions → General → Workflow permissions**: allow GitHub Actions to create and
   approve pull requests.
2. Create the `onboarding` label on the repo.
3. **Settings → Branches**: set `develop` as the default branch. Workflows triggered by `issues`
   only run from the default branch.

A PR opened with `GITHUB_TOKEN` triggers no other workflow, so it shows no `verify` or
`branching-name-check` status and branch protection waits for them. Close and reopen the PR (or push
an empty commit) to make them run.

## What Identity does

Review the diff, merge to `develop`, and run the numbered steps from the PR body on the server on
the next `release/*` → `main`. They end with `./scripts/verify-onboarding.sh <serviceId> <segment>`.

## Branching

`feature/onboard-<serviceId>` → `develop`, reaching the server with the next release. An onboarding
that cannot wait goes as `hotfix/onboard-<serviceId>` → `main`, merged back into `develop` after.

## Local mode

A team testing against a flow-A platform on their own PC keeps a **throwaway, unpushed** local clone
of the registry with their entry added **without `image`**. That gives the micro its network and its
allowlist entry without the platform ever running a container for it. See `team/up.sh local`.

Verified end to end with a real Spring Boot micro built from the `integrate-micro-gateway` templates
(`team/up.sh local` → healthy → registered in Eureka → routed by the gateway at
`/api/<segment>/public/ping`, 200). It registers by **hostname**, not IP: the micro joins two bridge
networks in local mode (the platform's and its own, for a database), and Spring's IP selection
between them is not deterministic — it can announce an address the gateway cannot reach. Mesh mode
is unaffected (single network namespace, the tailnet IP is unambiguous).
