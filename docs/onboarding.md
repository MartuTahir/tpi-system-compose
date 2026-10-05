# Onboarding a micro

A team registers its micro in the platform by opening one issue. Identity turns that issue into a
PR. The **local runner** is the path used today (GitHub Actions is not available); the Action is the
same flow automated, kept for when it is.

```
team: integrate-micro-gateway ─► tpi-integration.yml ─► gh issue create (by the skill)
                                                              │
Identity: ./scripts/onboard-local.sh --issue <N> ─► PR feature/onboard-<serviceId> → develop
                                                              │
Identity: review, merge ─► next release/* to main ─► run the steps in the PR body on the server
```

## What the team does

`integrate-micro-gateway`'s last step writes `tpi-integration.yml` (exactly one registry block,
`database` detected from `pom.xml`) and opens the onboarding issue itself with `gh issue create`.
The team never edits the registry, and no value goes by chat.

A **variant** of a micro that is already in the registry does not go through onboarding: `docs/variants.md` has the plug-and-play path (Quick start).

## The skills: where they live, how a team installs them

The skills are versioned in this repo, under `skills/`:

- `skills/integrate-micro-gateway/` — the integration skill, with its `references/` and
  `scripts/test-round-trip.sh`.
- `skills/levantar-micro/SKILL.md` — runs a micro in local or mesh mode.
- `skills/levantar-segunda-instancia/SKILL.md` — runs the dev's own version of a micro and points the local
  front at it, in one skill.

The repo is private: org members can read it. A team clones it once, next to its micro, and asks its
agent to install these folders — the agent knows the skills directory it reads (Claude Code:
`.claude/skills/`, opencode and any other: its own):

    Clone https://github.com/2026-P4-BE/tpi-system-compose.git next to this project
    (git clone <url> ../tpi-system-compose) and install skills/levantar-micro and
    skills/integrate-micro-gateway into the skills directory you read at startup.
    Keep the clone: a git pull there updates the skills.

Commit the installed folder so the whole team has them. `levantar-micro` runs a sparse clone of its
own (Step 1) to fetch `team/`; installing the skill is the one thing a team does before it.

## Processing the issue locally

`./scripts/onboard-local.sh --issue <N>` runs on a clone with push access (Identity's):

1. Reads the issue body with `gh` (it is data: parsed, never executed) and validates it with the
   same rules as `scripts/render_registry.py`.
2. Starts from the current `develop`, creates `feature/onboard-<serviceId>`, writes the entry and
   runs `render-registry.sh` and `ci-verify.sh`.
3. Commits, pushes the branch and opens the PR to `develop` with the server steps in its body.
4. On a rejected entry it comments the errors on the issue — fix by editing the issue, no need to
   close it. On success, the PR appears linked on the issue (`Closes #N`).

A request that arrives as a file, without an issue, works the same:

```bash
./scripts/onboard-local.sh --file tpi-integration.yml --members "ana beto"
```

`--dry-run` validates and shows the plan without writing anything; `--no-push` stops after the
commit and prints the next commands. No label, no Actions permission and no default-branch change
are needed.

## What the Action does (when GitHub Actions is enabled)

Parses the issue body as data (never executed), validates it with the same rules as
`scripts/render_registry.py`, and opens a PR with the registry entry plus the regenerated files. On
failure it comments the errors on the issue — fix by editing the issue, no need to close it.

Three things an org admin sets up once:

1. **Settings → Actions → General → Workflow permissions**: allow GitHub Actions to create and
   approve pull requests.
2. Create the `onboarding` label on the repo (it is what triggers the workflow).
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
