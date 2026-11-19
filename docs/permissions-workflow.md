# Permission workflow

Use the permission matrix as the source of truth for person permissions and pack assignments. Compose owns the service catalogue and M2M scopes; Users owns the factory pack implementation and its pinned matrix snapshot.

## Add a service or permission

1. Edit `paquetes-base.yml` in the TUP documentation repository. Add the person permission, its scope and service, and its pack assignments. Keep person permission names distinct from M2M scopes in `offers` and `needs`.
2. Update the Compose registry in `registry/services.yml`. Add the service if it is new, then add catalogue entries for person permissions and update `offers` or `needs` for M2M scopes.
3. Render and check the Compose catalogue:

   ```sh
   scripts/render-registry.sh
   TPI_PERMISSION_MATRIX=/path/to/paquetes-base.yml scripts/check-permissions.py --strict
   ```

4. Update Users' `FactoryPack.java`, the pinned `factory-packs-compose-matrix.json`, and the matching migration and tests. Preserve the distinction between the matrix pack key and Users' Java pack name.
5. Run the complete cross-repository check with Users' snapshot and each service worktree:

   ```sh
   scripts/check-permissions.py \
     --matrix /path/to/paquetes-base.yml \
     --packs /path/to/tpi-users/src/test/resources/permission-catalog/factory-packs-compose-matrix.json \
     --annotation-root /path/to/tpi-course \
     --annotation-root /path/to/tpi-users \
     --strict
   ```

   Repeat `--annotation-root` for each service worktree. The scanner reads Java string literals in `@RequirePermission("...")`, `@RequirePermission(value = "...")`, and `requirePermission("...")` calls under production source trees. It skips tests, generated output, and references supplied through constants.

6. Run `scripts/render-registry.sh --check` and the repository verification before committing the Compose and Users changes.

## Checks and allowlist

Without `--strict`, the script prints a table and exits successfully so the report can be used during an in-progress migration. With `--strict`, it exits non-zero on unallowlisted differences. Pass `--matrix` to compare the matrix with the catalogue and find person-code/M2M-scope collisions; pass `--packs` and repeated `--annotation-root` options to include Users and service source checks.

`registry/permission-known-gaps.yml` lists services currently outside the Compose stack. Their matrix codes remain visible as `KNOWN` gaps, and do not fail strict matrix or pack checks. Add a service to this file only after the team confirms it is out of stack; in-stack gaps stay visible as differences.

`scripts/ci-verify.sh` runs the matrix and collision report when `TPI_PERMISSION_MATRIX` points to a local matrix file. If no matrix path is configured, it still checks catalogue codes against M2M scopes and prints that the matrix comparison was skipped. This CI report is non-blocking; use `--strict` locally when completing a migration.
