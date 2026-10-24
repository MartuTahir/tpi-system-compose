#!/usr/bin/env python3
"""Helpers for scripts/vault-load-env.sh and scripts/vault-export-check.sh.

Values travel only through stdout (into a pipe the caller owns) or are compared in memory: this
never prints a value. Everything a person reads (stderr, or stdout for `compare`) is key names and
counts.

  dotenv <file|->                          KEY=value file -> JSON object
  compose-map <compose> <service> <dotenv> [--all]
                                           the service's environment entries that are a plain
                                           ${VAR} reference to the dotenv, as {ENTRY: value};
                                           without --all only secret-looking entry names
  file <key> <file|->                      a whole file as {key: content}
  merge <current> <new> [--replace]        JSON to store (nothing when unchanged) + a summary
  compare <expected> <actual> [--actual-format json|properties]
                                           exit 1 when a key is missing or differs

<current>, <expected> and <actual> are paths, usually /dev/fd/N from a process substitution. An
empty <current> means the Vault path does not exist yet; a Vault `kv get -format=json` answer is
unwrapped (data.data).
"""
from __future__ import annotations

import json
import re
import sys

SECRET_NAME = re.compile(r"PASSWORD|SECRET|_KEY|KEYS|TOKEN|CREDENTIAL|PRIVATE", re.I)
REFERENCE = re.compile(r"^\$\{([A-Za-z_][A-Za-z0-9_]*)(?:(?::?[-?])[^}]*)?\}$")


def read(path: str) -> str:
    if path == "-":
        return sys.stdin.read()
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def parse_dotenv(text: str) -> dict[str, str]:
    """Compose/dotenv style: KEY=value, optional `export `, one level of matching quotes, # comments."""
    out: dict[str, str] = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].lstrip()
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        if not re.match(r"^[A-Za-z_][A-Za-z0-9_.-]*$", key):
            raise SystemExit(f"not a KEY=value line (key {key!r})")
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        elif " #" in value:
            value = value.split(" #", 1)[0].rstrip()
        out[key] = value
    return out


def parse_properties(text: str) -> dict[str, str]:
    """The subset of java.util.Properties the Agent's KEY=value lines can produce (no continuations)."""
    out: dict[str, str] = {}
    for raw in text.splitlines():
        line = raw.lstrip()
        if not line or line[0] in "#!":
            continue
        m = re.match(r"^((?:\\.|[^=:\s\\])+)\s*[=:\s]\s*(.*)$", line)
        key, value = (m.group(1), m.group(2)) if m else (line, "")
        unescape = lambda s: re.sub(r"\\(.)", lambda g: {"n": "\n", "t": "\t", "r": "\r"}.get(g.group(1), g.group(1)), s)
        out[unescape(key)] = unescape(value)
    return out


def load_json(path: str) -> dict:
    text = read(path).strip()
    if not text:
        return {}
    data = json.loads(text)
    if isinstance(data, dict) and isinstance(data.get("data"), dict) and "metadata" in data["data"]:
        data = data["data"]["data"] or {}
    if not isinstance(data, dict):
        raise SystemExit("expected a JSON object")
    return {str(k): ("" if v is None else str(v)) for k, v in data.items()}


def compose_map(compose: str, service: str, dotenv: str, include_all: bool) -> dict[str, str]:
    import yaml  # only this command needs PyYAML

    doc = yaml.safe_load(read(compose)) or {}
    svc = (doc.get("services") or {}).get(service)
    if svc is None:
        raise SystemExit(f"service {service!r} is not in {compose}")
    env = svc.get("environment") or {}
    if isinstance(env, list):
        env = dict(item.split("=", 1) if "=" in item else (item, None) for item in env)
    values = parse_dotenv(read(dotenv))
    out: dict[str, str] = {}
    for name, ref in env.items():
        m = REFERENCE.match(str(ref or ""))
        if not m or m.group(1) not in values:
            continue
        if include_all or SECRET_NAME.search(name):
            out[name] = values[m.group(1)]
    return out


def main(argv: list[str]) -> int:
    if not argv:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, args = argv[0], argv[1:]
    if cmd == "dotenv":
        json.dump(parse_dotenv(read(args[0])), sys.stdout)
    elif cmd == "compose-map":
        json.dump(compose_map(args[0], args[1], args[2], "--all" in args[3:]), sys.stdout)
    elif cmd == "file":
        json.dump({args[0]: read(args[1])}, sys.stdout)
    elif cmd == "merge":
        current, new = load_json(args[0]), load_json(args[1])
        replace = "--replace" in args[2:]
        result = dict(new) if replace else {**current, **new}
        added = sorted(k for k in new if k not in current)
        changed = sorted(k for k in new if k in current and current[k] != new[k])
        removed = sorted(k for k in current if k not in result)
        same = len(new) - len(added) - len(changed)
        print(f"  {len(new)} keys: {len(added)} added, {len(changed)} changed, {same} unchanged"
              + (f", {len(removed)} removed" if removed else ""), file=sys.stderr)
        for label, names in (("added", added), ("changed", changed), ("removed", removed)):
            if names:
                print(f"  {label}: {' '.join(names)}", file=sys.stderr)
        if result != current or not current:
            json.dump(result, sys.stdout)
    elif cmd == "compare":
        fmt = args[args.index("--actual-format") + 1] if "--actual-format" in args else "json"
        expected = load_json(args[0])
        actual = parse_properties(read(args[1])) if fmt == "properties" else load_json(args[1])
        bad = 0
        for key in sorted(expected):
            if key not in actual:
                print(f"MISSING  {key}"); bad += 1
            elif actual[key] != expected[key]:
                print(f"DIFFERS  {key}"); bad += 1
            else:
                print(f"ok       {key}")
        extra = sorted(set(actual) - set(expected))
        if extra:
            print(f"extra (not in the source, fine): {' '.join(extra)}")
        print(f"{len(expected) - bad}/{len(expected)} match")
        return 1 if bad else 0
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
