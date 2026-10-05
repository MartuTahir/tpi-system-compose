#!/usr/bin/env python3
"""Fails when any Eureka instance already declares a `hint` metadata key.

Run it before turning the gateway's variant flag on: with the flag on, an instance with a hint stops
being a stable instance. Usage:
    variants_preflight.py --eureka http://tpi-plataforma.tail767776.ts.net:8761/eureka
    variants_preflight.py --file apps.json
"""
import argparse
import json
import sys
import urllib.request


def _as_list(value):
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


def hinted_instances(apps_json):
    """Return (app, instance_id, hint) for every instance that has a `hint` metadata key."""
    found = []
    applications = (apps_json.get("applications") or {}).get("application")
    for application in _as_list(applications):
        for instance in _as_list(application.get("instance")):
            metadata = instance.get("metadata") or {}
            if "hint" in metadata:
                found.append((application.get("name"), instance.get("instanceId"), metadata["hint"]))
    return found


def _fetch(eureka_url):
    request = urllib.request.Request(eureka_url.rstrip("/") + "/apps", headers={"Accept": "application/json"})
    with urllib.request.urlopen(request, timeout=10) as response:
        return json.load(response)


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--eureka", help="Eureka base URL, for example http://host:8761/eureka")
    source.add_argument("--file", help="a saved /eureka/apps JSON response")
    try:
        args = parser.parse_args(argv)
    except SystemExit:
        return 2
    try:
        if args.file:
            with open(args.file, encoding="utf-8") as handle:
                data = json.load(handle)
        else:
            data = _fetch(args.eureka)
    except (OSError, ValueError) as error:
        print(f"cannot read the registry: {error}", file=sys.stderr)
        return 2

    found = hinted_instances(data)
    for app_name, instance_id, hint in found:
        print(f"{'HINT ' if hint.strip() else 'blank'} {app_name} {instance_id} hint={hint!r}")
    blocking = [item for item in found if item[2].strip()]
    if blocking:
        print(f"FAIL: {len(blocking)} instance(s) already carry a hint; do not enable the variant flag yet")
        return 1
    print(f"OK: no instance carries a hint ({len(found)} blank)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
