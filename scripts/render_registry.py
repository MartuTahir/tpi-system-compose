#!/usr/bin/env python3
"""Validate registry/services.yml and render the files derived from it.

Outputs: registry/generated/{platform.env,micros.yml,clients.txt} and the generated block of
.env.example.

  scripts/render_registry.py           render and write
  scripts/render_registry.py --check   render in memory, diff against the repo, write nothing
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
NAME = re.compile(r"^[a-z][a-z0-9-]*$")
SCOPE = re.compile(r"^[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*)+$")
RESERVED_NAMES = {"api-gateway", "eureka", "eureka-server"}
TOP_KEYS = {"tailnet", "platform", "services"}
PLATFORM_KEYS = {"segment", "offers", "account_exempt"}
SERVICE_KEYS = {"image", "segment", "port", "team", "database", "offers", "needs",
                "account_exempt", "metrics"}
ENGINES = {
    "mysql": {
        "template": "team/db/mysql.yml",
        "url": "jdbc:mysql://{seg}-db:3306/{seg}?connectionTimeZone=UTC&preserveInstants=true",
    },
    "postgres": {
        "template": "team/db/postgres.yml",
        "url": "jdbc:postgresql://{seg}-db:5432/{seg}",
    },
}


def env_prefix(segment: str) -> str:
    return segment.upper().replace("-", "_")


def _image_ok(ref) -> bool:
    if not isinstance(ref, str) or not ref or " " in ref:
        return False
    last = ref.rsplit("/", 1)[-1]
    if "@sha256:" in last:
        return True
    return ":" in last and last.rsplit(":", 1)[1] not in ("", "latest")


def validate(reg) -> list[str]:
    errors: list[str] = []
    if not isinstance(reg, dict):
        return ["the registry must be a mapping with tailnet, platform and services"]
    if set(reg) - TOP_KEYS:
        errors.append(f"unknown top-level keys: {sorted(set(reg) - TOP_KEYS)}")
    tailnet = reg.get("tailnet")
    if not isinstance(tailnet, str) or not tailnet.endswith(".ts.net"):
        errors.append("tailnet must be set, for example tail767776.ts.net")
    platform = reg.get("platform") or {}
    services = reg.get("services") or {}
    if not isinstance(platform, dict) or not isinstance(services, dict):
        return errors + ["platform and services must be mappings"]

    segments: dict[str, str] = {}
    offered: dict[str, str] = {}
    ports: dict[int, str] = {}

    def common(name, entry, allowed, is_service):
        if not isinstance(entry, dict):
            errors.append(f"{name}: entry must be a mapping")
            return
        if not NAME.match(name) or name in RESERVED_NAMES:
            errors.append(f"{name}: invalid or reserved name")
        if set(entry) - allowed:
            errors.append(f"{name}: unknown keys {sorted(set(entry) - allowed)}")
        seg = entry.get("segment")
        # The gateway derives the route from the serviceId (GatewayRoutingProperties): a global replace.
        derived = name.lower().replace("-service", "")
        if not isinstance(seg, str) or not NAME.match(seg):
            errors.append(f"{name}: segment must match {NAME.pattern}")
            seg = None
        else:
            # Two independent checks, so a wrong segment that also collides reports both.
            if is_service and seg != derived:
                errors.append(f"{name}: segment must be '{derived}': the gateway routes /api/{derived}/**")
            if seg in segments:
                errors.append(f"{name}: segment '{seg}' is already used by {segments[seg]}")
            else:
                segments[seg] = name
        offers = entry.get("offers") or []
        if not isinstance(offers, list):
            errors.append(f"{name}: offers must be a list")
            offers = []
        for scope in offers:
            if not isinstance(scope, str) or not SCOPE.match(scope):
                errors.append(f"{name}: invalid scope '{scope}'")
            elif scope in offered:
                errors.append(f"{name}: scope '{scope}' is already offered by {offered[scope]}")
            else:
                offered[scope] = name
        exempt = entry.get("account_exempt")
        if exempt is not None:
            prefix = f"/api/{seg}/" if (is_service and seg) else "/api/"
            if not isinstance(exempt, str) or not exempt.startswith(prefix):
                errors.append(f"{name}: account_exempt must start with {prefix}")

    for name, entry in platform.items():
        common(name, entry, PLATFORM_KEYS, is_service=False)

    for name, entry in services.items():
        common(name, entry, SERVICE_KEYS, is_service=True)
        if not isinstance(entry, dict):
            continue
        port = entry.get("port")
        if not isinstance(port, int) or isinstance(port, bool) or not 1024 <= port <= 65534:
            errors.append(f"{name}: port must be an integer between 1024 and 65534")
        else:
            for p in (port, port + 1):
                if p in ports:
                    errors.append(f"{name}: port {p} is already used by {ports[p]}")
                else:
                    ports[p] = name
        team = entry.get("team")
        if not isinstance(team, str) or not NAME.match(team):
            errors.append(f"{name}: team must match {NAME.pattern}")
        if entry.get("database", "none") not in ("none", *ENGINES):
            errors.append(f"{name}: database must be one of none, {', '.join(ENGINES)}")
        if "metrics" in entry and not isinstance(entry["metrics"], bool):
            errors.append(f"{name}: metrics must be true or false")
        if "image" in entry and not _image_ok(entry["image"]):
            errors.append(f"{name}: image must carry an explicit tag or digest, never latest")
        if not isinstance(entry.get("needs") or [], list):
            errors.append(f"{name}: needs must be a list")

    for name, entry in services.items():
        if isinstance(entry, dict) and isinstance(entry.get("needs"), list):
            for scope in entry["needs"]:
                if scope not in offered:
                    errors.append(f"{name}: needs '{scope}', which nobody offers")
    return errors
