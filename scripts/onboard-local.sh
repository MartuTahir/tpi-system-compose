#!/usr/bin/env bash
# Runs the onboarding flow locally, without GitHub Actions: reads the issue (or the
# skill's tpi-integration.yml), writes the registry entry, renders, verifies, pushes the
# branch and opens the PR. The server steps after the release are in the PR body.
#
#   ./scripts/onboard-local.sh --issue 12
#   ./scripts/onboard-local.sh --file ../mi-micro/tpi-integration.yml --members "ana beto"
#
# Flags:
#   --dry-run   validate and show the plan; writes, commits and pushes nothing
#   --no-push   stop after the commit and print the next commands
#
# The team never runs this: it needs push access to the repo (Identity does).
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  cat >&2 <<'EOF'
usage: ./scripts/onboard-local.sh (--issue <number> | --file <tpi-integration.yml>)
                                  [--members "ana beto"] [--dry-run] [--no-push]

  --issue    read the onboarding issue (needs gh authenticated)
  --file     read tpi-integration.yml directly (add --members for the Vault step)
  --dry-run  validate and show the plan, write nothing
  --no-push  stop after the commit and print the commands to push and open the PR
EOF
}

ISSUE=""; FILE=""; MEMBERS=""; DRY=0; PUSH=1
while [ "$#" -gt 0 ]; do
  case "$1" in
    --issue) ISSUE="${2:-}"; shift 2 ;;
    --file) FILE="${2:-}"; shift 2 ;;
    --members) MEMBERS="${2:-}"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --no-push) PUSH=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown flag: $1" >&2; usage; exit 2 ;;
  esac
done
if [ -n "$ISSUE" ] && [ -n "$FILE" ]; then
  echo "use --issue or --file, not both" >&2; exit 2
fi
if [ -z "$ISSUE" ] && [ -z "$FILE" ]; then
  usage; exit 2
fi
if [ -n "$MEMBERS" ] && [ -n "$ISSUE" ]; then
  echo "WARN  --members is ignored with --issue: the members are read from the issue" >&2
fi

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "run this inside a clone of tpi-system-compose" >&2; exit 1; }
python3 -c 'import yaml' 2>/dev/null || { echo "python3 with PyYAML is required: pip install pyyaml==6.0.2" >&2; exit 1; }
if [ -n "$ISSUE" ] || { [ "$DRY" -eq 0 ] && [ "$PUSH" -eq 1 ]; }; then
  command -v gh >/dev/null 2>&1 || { echo "gh is required (reading the issue and opening the PR); use --no-push for a local-only run" >&2; exit 1; }
fi

REPO="$(git remote get-url origin | sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##')"

# The input, as the extractor expects it: env vars for an issue, flags for a file.
ARGS=()
if [ -n "$ISSUE" ]; then
  gh auth status >/dev/null 2>&1 || { echo "gh is not authenticated: run gh auth login" >&2; exit 1; }
  ISSUE_BODY="$(gh issue view "$ISSUE" --repo "$REPO" --json body --jq .body)"
  export ISSUE_BODY ISSUE_NUMBER="$ISSUE"
  LABELS="$(gh issue view "$ISSUE" --repo "$REPO" --json labels --jq '[.labels[].name] | join(",")')"
  case ",$LABELS," in
    *,onboarding,*) ;;
    *) echo "WARN  issue #$ISSUE does not carry the 'onboarding' label: processing it anyway" >&2 ;;
  esac
else
  [ -f "$FILE" ] || { echo "no such file: $FILE" >&2; exit 1; }
  ARGS+=(--file "$FILE")
  if [ -n "$MEMBERS" ]; then ARGS+=(--members "$MEMBERS"); fi
fi

run_extractor() {
  if [ "${#ARGS[@]}" -gt 0 ]; then
    python3 scripts/onboarding_from_issue.py "${ARGS[@]}" "$@"
  else
    python3 scripts/onboarding_from_issue.py "$@"
  fi
}

git fetch origin --prune

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Build the new entry against develop's OWN registry, in an isolated root — never against this
# clone's working tree, and never by switching onto develop before running the extractor. Two
# reasons: this clone's onboarding_from_issue.py can be newer than develop's own copy (a
# `git switch develop` right before running it would silently run develop's OLDER copy instead,
# which may not understand a flag this script just passed it), and writing straight into the
# working tree before the branch-existence check below would leave develop dirty whenever an
# onboarding for this service is already open.
mkdir -p "$TMP/root/registry"
git show origin/develop:registry/services.yml > "$TMP/root/registry/services.yml"

if [ "$DRY" -eq 1 ]; then
  echo "DRY RUN — nothing is written"
  run_extractor --root "$TMP/root" --dry-run
  exit 0
fi

if [ -n "$(git status --porcelain)" ]; then
  echo "working tree is not clean: commit or stash first" >&2
  git status --short >&2
  exit 1
fi

export PR_BODY_FILE="$TMP/pr-body.md"

if ! SID="$(run_extractor --root "$TMP/root" 2>"$TMP/error.txt")"; then
  cat "$TMP/error.txt" >&2
  if [ -n "$ISSUE" ]; then
    { echo "The entry was rejected. Fix it by editing the issue:"; echo; echo '```'; cat "$TMP/error.txt"; echo '```'; } > "$TMP/comment.md"
    gh issue comment "$ISSUE" --repo "$REPO" --body-file "$TMP/comment.md" >/dev/null || true
    echo "commented the errors on issue #$ISSUE" >&2
  fi
  exit 2
fi
BRANCH="feature/onboard-$SID"
if git show-ref --verify --quiet "refs/heads/$BRANCH" || git show-ref --verify --quiet "refs/remotes/origin/$BRANCH"; then
  echo "branch $BRANCH already exists (locally or on origin): a run for this service is probably open." >&2
  echo "Finish that one, or delete the branch and run this again." >&2
  exit 1
fi

git switch -c "$BRANCH" origin/develop
cp "$TMP/root/registry/services.yml" registry/services.yml
scripts/render-registry.sh
./scripts/ci-verify.sh
git add registry/ .env.example
git commit -m "feat(registry): onboard $SID"
echo
echo "branch: $BRANCH"

if [ "$PUSH" -eq 0 ]; then
  echo "not pushed (--no-push). Next:"
  echo "  git push -u origin $BRANCH"
  echo "  gh pr create --repo $REPO --base develop --head $BRANCH --title 'feat(registry): onboard $SID' --body-file <body>"
  echo
  echo "PR body:"
  cat "$PR_BODY_FILE"
  exit 0
fi

gh auth status >/dev/null 2>&1 || { echo "gh is not authenticated: run gh auth login (or use --no-push)" >&2; exit 1; }
git push -u origin "$BRANCH"
gh pr create --repo "$REPO" --base develop --head "$BRANCH" \
  --title "feat(registry): onboard $SID" --body-file "$PR_BODY_FILE"
cat <<EOF

next:
  1. get the PR reviewed and merged to develop
  2. it reaches the server with the next release/* to main
  3. run the server steps printed in the PR body
EOF
