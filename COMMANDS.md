### 1. Start a change
```bash
git checkout develop && git pull
git checkout -b feature/<short-name>      # or fix/<short-name>
```
- Open the PR against `develop`. `branching-name-check` comments on it with the result.

---

### 2. Validate before pushing
```bash
./scripts/ci-verify.sh
```
- Runs `docker compose config -q` for every supported layering and checks the registry render.
- The same script runs in CI (`verify.yml`) on PRs to `develop`, `main` and `release/**`.

---

### 3. Publish to the server
```bash
git checkout develop && git pull
git checkout -b release/<version>
```
- Open the PR against `main`. Urgent fixes use `hotfix/<short-name>` against `main`.

---

### 4. Onboard a micro (registry)
```bash
scripts/render-registry.sh              # rewrite registry/generated/ from registry/services.yml
scripts/render-registry.sh --check      # fail if registry/generated/ is stale, write nothing
```
- The `integrate-micro-gateway` skill writes `tpi-integration.yml` and opens the onboarding issue;
  the Action runs the render and opens the PR. See `docs/onboarding.md`.
- No GitHub Actions: `./scripts/onboard-local.sh --issue <N>` (or `--file tpi-integration.yml
  --members "ana beto"`) does it locally — entry, render, `ci-verify.sh`, branch, push and PR.
  `--dry-run` shows the plan; `--no-push` stops after the commit.

---

### 5. Run the whole platform (flow A)
```bash
cp .env.example .env    # fill in the secrets
docker login ghcr.io    # token with read:packages
docker compose up -d
./scripts/smoke-flow-a.sh
```
- See `docs/flows.md`.

---

### 6. Server: onboard a micro
```bash
./scripts/verify-onboarding.sh <serviceId> <segment>
```
- Last step of every onboarding PR body. See `docs/onboarding.md`.

---

### 7. Run a micro (team side)
```bash
team/up.sh <local|mesh> [--vault]
team/verify.sh <local|mesh>
```
- Filled by the `levantar-micro` skill from `tpi-integration.yml`. See `docs/mesh.md`.

---

### 8. Vault (phase 2, server)
```bash
./scripts/vault-onboard-team.sh <team> [member ...]
./scripts/seed-service-client-v2.sh --team <team> <serviceId> <scopes>
```
- Deploy and namespace layout: `docs/vault.md`.
