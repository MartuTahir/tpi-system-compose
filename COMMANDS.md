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
