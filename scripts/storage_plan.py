#!/usr/bin/env python3
"""Validate registry/storage.yml and print the Garage plan that scripts/garage-provision.sh applies.

One line per action, space separated:

  key <name>                      an S3 credential named after a serviceId (or tpi-admin)
  bucket <name> <quota>           a bucket and its max size
  allow <bucket> <key> <perms>    perms is a comma list of read, write, owner
  expire <bucket> <prefix> <days> objects under prefix ('-' is the whole bucket) expire after days

  scripts/storage_plan.py           validate and print the plan
  scripts/storage_plan.py --check   validate only
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
ADMIN_KEY = "tpi-admin"
# \A/\Z, not ^/$: Python's $ also matches just before a trailing newline, which
# would pass a name that breaks the line-oriented plan scripts/garage-provision.sh
# parses. xn-- and -s3alias are reserved by S3 naming rules that Garage enforces too.
BUCKET = re.compile(r"\A(?!xn--)[a-z0-9][a-z0-9-]{1,61}[a-z0-9](?<!-s3alias)\Z")
QUOTA = re.compile(r"^[1-9][0-9]*(MiB|GiB|TiB)$")
BUCKET_KEYS = {"owner", "quota", "grants", "expire"}
PREFIX = re.compile(r"\A([a-z0-9][a-z0-9._-]*/)?\Z")
GRANT_PERMS = {"read", "write"}


def known_services(registry) -> set[str]:
    registry = registry or {}
    return set(registry.get("platform") or {}) | set(registry.get("services") or {})


def validate(storage, services: set[str]) -> list[str]:
    if not isinstance(storage, dict) or set(storage) != {"buckets"}:
        return ["storage.yml must be a mapping with only a 'buckets' key"]
    buckets = storage["buckets"] or {}
    if not isinstance(buckets, dict):
        return ["'buckets' must be a mapping"]
    errors: list[str] = []
    for name, spec in buckets.items():
        if not BUCKET.match(str(name)):
            errors.append(f"bucket '{name}': not a valid S3 bucket name")
        if not isinstance(spec, dict):
            errors.append(f"bucket '{name}': must be a mapping")
            continue
        if set(spec) - BUCKET_KEYS:
            errors.append(f"bucket '{name}': unknown keys {sorted(set(spec) - BUCKET_KEYS)}")
        # A str check first: an unhashable owner (a YAML list) would make `in` raise TypeError.
        if not isinstance(spec.get("owner"), str) or spec["owner"] not in services:
            errors.append(f"bucket '{name}': owner '{spec.get('owner')}' is not in registry/services.yml")
        # Every bucket has a quota: a safety net against a bug or a test uploading in a loop.
        if not QUOTA.match(str(spec.get("quota", ""))):
            errors.append(f"bucket '{name}': quota is required, like 10GiB (MiB, GiB or TiB)")
        if "expire" in spec:
            expire = spec["expire"]
            if (not isinstance(expire, dict) or set(expire) != {"prefix", "days"}
                    or not isinstance(expire["prefix"], str) or not PREFIX.match(expire["prefix"])
                    or isinstance(expire["days"], bool) or not isinstance(expire["days"], int) or expire["days"] < 1):
                errors.append(f"bucket '{name}': expire must be {{prefix: '' or 'dir/', days: a positive integer}}")
        grants = spec.get("grants") or {}
        if not isinstance(grants, dict):
            errors.append(f"bucket '{name}': grants must map a serviceId to a list of permissions")
            continue
        for svc, perms in grants.items():
            if svc not in services or svc == spec.get("owner"):
                errors.append(f"bucket '{name}': grant to '{svc}' must name another registered service")
            if (not isinstance(perms, list) or not perms
                    or not all(isinstance(p, str) for p in perms) or set(perms) - GRANT_PERMS):
                errors.append(f"bucket '{name}': grant to '{svc}' must be a list of read/write")
    return errors


def plan(storage) -> list[str]:
    buckets = storage["buckets"] or {}
    keys = sorted({s["owner"] for s in buckets.values()}
                  | {svc for s in buckets.values() for svc in (s.get("grants") or {})})
    lines = [f"key {k}" for k in keys + [ADMIN_KEY]]
    for name, spec in buckets.items():
        lines.append(f"bucket {name} {spec['quota']}")
        lines.append(f"allow {name} {spec['owner']} read,write")
        for svc, perms in (spec.get("grants") or {}).items():
            lines.append(f"allow {name} {svc} {','.join(p for p in ('read', 'write') if p in perms)}")
        # Only the operator's credential may change bucket settings such as CORS.
        lines.append(f"allow {name} {ADMIN_KEY} read,write,owner")
        if "expire" in spec:
            lines.append(f"expire {name} {spec['expire']['prefix'] or '-'} {spec['expire']['days']}")
    return lines


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true", help="validate only")
    args = parser.parse_args()
    storage = yaml.safe_load((ROOT / "registry/storage.yml").read_text(encoding="utf-8"))
    registry = yaml.safe_load((ROOT / "registry/services.yml").read_text(encoding="utf-8"))
    errors = validate(storage, known_services(registry))
    if errors:
        for e in errors:
            print(f"registry/storage.yml: {e}", file=sys.stderr)
        return 1
    if not args.check:
        print("\n".join(plan(storage)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
