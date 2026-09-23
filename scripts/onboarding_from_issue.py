#!/usr/bin/env python3
"""Turn an onboarding issue into a registry entry. The issue body is data: parsed, never executed.

  ISSUE_BODY=... ISSUE_NUMBER=12 scripts/onboarding_from_issue.py
    -> updates registry/services.yml, prints the serviceId, writes the PR body to $PR_BODY_FILE
"""
from __future__ import annotations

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


def extract_entry(body: str) -> tuple[str, dict]:
    match = BLOCK.search(body or "")
    if not match:
        raise ValueError("no ```yaml block with the registry entry in the issue")
    data = yaml.safe_load(match.group(1))
    if not isinstance(data, dict) or len(data) != 1:
        raise ValueError("the block must contain exactly one entry: <serviceId>: {...}")
    (service_id, entry), = data.items()
    if not isinstance(service_id, str) or not rr.NAME.match(service_id):
        raise ValueError(f"invalid serviceId {service_id!r}")
    if not isinstance(entry, dict):
        raise ValueError("the entry must be a mapping")
    return service_id, entry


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
    return (f"# Onboard {service_id}\n\nCloses #{issue}\n\n"
            f"## Description\nRegistry entry for `{service_id}` (team `{team}`) and the regenerated files.\n\n"
            f"## Server steps after the release that carries this PR\n{numbered}\n\n"
            "Until Vault is on the server, step 2 uses `--legacy-print` and the secret goes by a private channel.\n")


def main() -> int:
    body = os.environ.get("ISSUE_BODY", "")
    issue = int(os.environ["ISSUE_NUMBER"])
    path = rr.ROOT / "registry/services.yml"
    service_id, entry = extract_entry(body)
    text = add_entry(path.read_text(), service_id, entry)
    errors = rr.validate(yaml.safe_load(text))
    if errors:
        raise ValueError("invalid entry:\n" + "\n".join(f"- {e}" for e in errors))
    path.write_text(text)
    Path(os.environ["PR_BODY_FILE"]).write_text(pr_body(service_id, entry, issue, extract_members(body)))
    print(service_id)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ValueError as error:
        print(str(error), file=sys.stderr)
        sys.exit(2)
