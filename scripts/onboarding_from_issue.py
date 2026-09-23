#!/usr/bin/env python3
"""Turn an onboarding request into a registry entry. The input is data: parsed, never executed.

  ISSUE_BODY=... ISSUE_NUMBER=12 scripts/onboarding_from_issue.py
    -> updates registry/services.yml, prints the serviceId, writes the PR body to $PR_BODY_FILE

  scripts/onboarding_from_issue.py --file /path/to/tpi-integration.yml [--members "ana beto"]
    -> the same, from the skill's file instead of an issue (no Actions needed)

  scripts/onboarding_from_issue.py --file ... --dry-run
    -> validate, show the plan, write nothing
"""
from __future__ import annotations

import argparse
import os
import re
import sys
from pathlib import Path

import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))
import render_registry as rr  # noqa: E402

BLOCK = re.compile(r"```yaml\s*\n(.*?)```", re.S)
MEMBERS = re.compile(r"### Team members for Vault[^\n]*\n+([^\n#]*)")
MEMBER = re.compile(r"^[a-z][a-z0-9-]*$")


def _check_entry(data) -> tuple[str, dict]:
    if not isinstance(data, dict) or len(data) != 1:
        raise ValueError("the entry must contain exactly one service: <serviceId>: {...}")
    (service_id, entry), = data.items()
    if not isinstance(service_id, str) or not rr.NAME.match(service_id):
        raise ValueError(f"invalid serviceId {service_id!r}")
    if not isinstance(entry, dict):
        raise ValueError("the entry must be a mapping")
    return service_id, entry


def extract_entry(body: str) -> tuple[str, dict]:
    match = BLOCK.search(body or "")
    if not match:
        raise ValueError("no ```yaml block with the registry entry in the issue")
    return _check_entry(yaml.safe_load(match.group(1)))


def entry_from_yaml(text: str) -> tuple[str, dict]:
    """tpi-integration.yml: exactly one registry entry, as integrate-micro-gateway writes it."""
    return _check_entry(yaml.safe_load(text))


def extract_members(body: str) -> list[str]:
    match = MEMBERS.search(body or "")
    if not match:
        return []
    return [m for m in match.group(1).split() if MEMBER.match(m) and m != "_No"]


def add_entry(registry_text: str, service_id: str, entry: dict) -> str:
    reg = yaml.safe_load(registry_text)
    if service_id in (reg.get("services") or {}) or service_id in (reg.get("platform") or {}):
        raise ValueError(f"{service_id} is already registered")
    block = yaml.safe_dump({service_id: entry}, sort_keys=False)
    indented = "".join(f"  {line}\n" for line in block.splitlines())
    text = re.sub(r"^services:\s*\{\}\s*$", "services:", registry_text, flags=re.M)
    return text.rstrip("\n") + "\n" + indented


def pr_body(service_id: str, entry: dict, issue: int, members: list[str]) -> str:
    team = entry["team"]
    steps = ["git pull"]
    if entry.get("needs"):
        steps.append(f"./scripts/seed-service-client-v2.sh --team {team} {service_id} {','.join(entry['needs'])}")
    if members:
        steps.append(f"./scripts/vault-onboard-team.sh {team} {' '.join(members)}   # first micro of the team only")
    steps += ["docker compose up -d   # platform.env changed: recreates api-gateway and users-service",
              f"./scripts/verify-onboarding.sh {service_id} {entry['segment']}"]
    numbered = "\n".join(f"{i}. `{s}`" for i, s in enumerate(steps, 1))
    closes = f"Closes #{issue}\n\n" if issue else ""
    # "step 2" only exists, and only means seed-service-client-v2.sh, when `needs` added it right
    # after "git pull" above; without `needs` there is no client to seed and no legacy-print note
    # to make.
    note = ("\nUntil Vault is on the server, step 2 uses `--legacy-print` and the secret goes by a "
             "private channel.\n") if entry.get("needs") else ""
    return (f"# Onboard {service_id}\n\n{closes}"
            f"## Description\nRegistry entry for `{service_id}` (team `{team}`) and the regenerated files.\n\n"
            f"## Server steps after the release that carries this PR\n{numbered}\n"
            f"{note}")


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--file", type=Path, help="tpi-integration.yml written by integrate-micro-gateway")
    parser.add_argument("--members", default="", help="team members for the Vault step (with --file)")
    parser.add_argument("--root", type=Path, default=rr.ROOT, help="repository root (default: this clone)")
    parser.add_argument("--dry-run", action="store_true", help="validate and show the plan, write nothing")
    args = parser.parse_args(argv)

    if args.file:
        service_id, entry = entry_from_yaml(args.file.read_text())
        members = [m for m in args.members.split() if MEMBER.match(m)]
    else:
        body = os.environ.get("ISSUE_BODY", "")
        service_id, entry = extract_entry(body)
        members = extract_members(body)

    issue = int(os.environ.get("ISSUE_NUMBER", "0") or 0)
    path = args.root / "registry/services.yml"
    text = add_entry(path.read_text(), service_id, entry)
    errors = rr.validate(yaml.safe_load(text))
    if errors:
        raise ValueError("invalid entry:\n" + "\n".join(f"- {e}" for e in errors))
    if args.dry_run:
        print(f"would add {service_id} to registry/services.yml")
        print(pr_body(service_id, entry, issue, members))
        return 0
    body_file = os.environ.get("PR_BODY_FILE")
    if not body_file:
        raise ValueError("set PR_BODY_FILE to where the PR body should be written")
    path.write_text(text)
    Path(body_file).write_text(pr_body(service_id, entry, issue, members))
    print(service_id)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ValueError as error:
        print(str(error), file=sys.stderr)
        sys.exit(2)
