#!/usr/bin/env python3
"""Validate registry/services.yml and render the files derived from it.

Outputs: registry/generated/{platform.env,micros.yml,clients.txt,permissions.json,permissions.i18n.json} and the
generated block of .env.example. Client rows may include a compact organization_assert JSON field.

  scripts/render_registry.py           render and write
  scripts/render_registry.py --check   render in memory, diff against the repo, write nothing
"""
from __future__ import annotations

import argparse
import difflib
import hashlib
import json
import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
NAME = re.compile(r"^[a-z][a-z0-9-]*$")
SCOPE = re.compile(r"^[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*)+$")
# A person permission: service.entity.action, never a wildcard (contract section 3).
PERMISSION = re.compile(r"^[a-z][a-z0-9-]*\.[a-z][a-z0-9-]*\.[a-z][a-z0-9-]*$")
PERMISSION_KEYS = {"code", "label", "description", "scope", "reason", "label_en", "description_en", "default_packs"}
# English texts are optional so a service can adopt them later; present, they must not be blank.
PERMISSION_TEXTS_EN = ("label_en", "description_en")
# Any other action is a third one and must say why two roles differ today.
PERMISSION_ACTIONS = {"read", "write"}
PERMISSION_SCOPES = {"organization", "platform"}
# The Users system packs a new code is seeded into; ADMIN also covers ORG_ADMIN, which shares its set.
DEFAULT_PACKS = {"organization": {"STUDENT", "PROFESSOR", "GESTOR", "ADMIN"}, "platform": {"PLATFORM_SUPER_ADMIN"}}
# The first part of a permission is its service's segment; this extra one is reserved to users-service.
RESERVED_SEGMENT = "platform"
RESERVED_NAMES = {"api-gateway", "eureka", "eureka-server"}
TOP_KEYS = {"platform", "services", "organizations", "default_organization_services",
            "default_organization_excluded_services"}
ORGANIZATION_KEYS = {"id", "services"}
ORGANIZATION_ID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
ORGANIZATION_ASSERT_KEYS = {"audiences", "platform_cross_org"}
PLATFORM_KEYS = {"segment", "offers", "needs", "team", "account_exempt", "permissions",
                 "organization_assert", "organization_exempt"}
SERVICE_KEYS = {"image", "segment", "port", "team", "database", "offers", "needs",
                "account_exempt", "metrics", "permissions", "organization_assert", "organization_exempt",
                "isolated", "static_uri"}
STATIC_URI = re.compile(r"^http://[a-z0-9]([a-z0-9.-]*[a-z0-9])?:[0-9]{4,5}$")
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
        return ["the registry must be a mapping with platform and services"]
    if set(reg) - TOP_KEYS:
        errors.append(f"unknown top-level keys: {sorted(set(reg) - TOP_KEYS)}")
    platform = reg.get("platform") or {}
    services = reg.get("services") or {}
    organizations = reg.get("organizations", {})
    default_organization_services = reg.get("default_organization_services", [])
    if not isinstance(platform, dict) or not isinstance(services, dict):
        return errors + ["platform and services must be mappings"]
    if not isinstance(organizations, dict):
        errors.append("organizations must be a mapping")
    if not isinstance(default_organization_services, list):
        errors.append("default_organization_services must be a list")
        default_organization_services = []
    default_organization_excluded_services = reg.get("default_organization_excluded_services", [])
    if not isinstance(default_organization_excluded_services, list):
        errors.append("default_organization_excluded_services must be a list")
        default_organization_excluded_services = []

    segments: dict[str, str] = {}
    offered: dict[str, str] = {}
    declared: dict[str, str] = {}
    ports: dict[int, str] = {}

    def permissions(name, entry, seg):
        items = entry.get("permissions") or []
        if not isinstance(items, list):
            errors.append(f"{name}: permissions must be a list")
            return
        # The platform namespace belongs to Users: no other service may declare it.
        prefixes = {seg} if seg else set()
        if name == "users-service":
            prefixes.add(RESERVED_SEGMENT)
        for item in items:
            if not isinstance(item, dict):
                errors.append(f"{name}: each permission must be a mapping")
                continue
            code = item.get("code")
            if set(item) - PERMISSION_KEYS:
                errors.append(f"{name}: permission '{code}' has unknown keys {sorted(set(item) - PERMISSION_KEYS)}")
            if not isinstance(code, str) or not PERMISSION.match(code):
                errors.append(f"{name}: invalid permission code '{code}': use service.entity.action, three "
                              "lowercase parts, no wildcard")
                continue
            if code.split(".")[0] not in prefixes:
                errors.append(f"{name}: permission '{code}' must start with one of {sorted(prefixes)}")
            if code in declared:
                errors.append(f"{name}: permission '{code}' is already declared by {declared[code]}")
            else:
                declared[code] = name
            for key in ("label", "description"):
                if not isinstance(item.get(key), str) or not item[key].strip():
                    errors.append(f"{name}: permission '{code}' needs a non-empty {key}")
            for key in PERMISSION_TEXTS_EN:
                if key in item and (not isinstance(item[key], str) or not item[key].strip()):
                    errors.append(f"{name}: permission '{code}' has an empty {key}")
            if item.get("scope") not in PERMISSION_SCOPES:
                errors.append(f"{name}: permission '{code}' scope must be one of {sorted(PERMISSION_SCOPES)}")
            reason = item.get("reason")
            if code.split(".")[2] not in PERMISSION_ACTIONS and (not isinstance(reason, str) or not reason.strip()):
                errors.append(f"{name}: permission '{code}' is a third action and needs a non-empty reason")
            elif "reason" in item and (not isinstance(reason, str) or not reason.strip()):
                errors.append(f"{name}: permission '{code}' has an empty reason")
            if "default_packs" in item:
                default_packs(name, code, item)

    def default_packs(name, code, item):
        packs = item["default_packs"]
        if not isinstance(packs, list) or not packs or not all(isinstance(p, str) for p in packs):
            errors.append(f"{name}: permission '{code}' default_packs must be a non-empty list of pack keys")
            return
        if len(set(packs)) != len(packs):
            errors.append(f"{name}: permission '{code}' repeats a pack in default_packs")
        allowed = DEFAULT_PACKS.get(item.get("scope"), set())
        if set(packs) - allowed:
            errors.append(f"{name}: permission '{code}' default_packs {sorted(set(packs) - allowed)} cannot hold "
                          f"its scope; use {sorted(allowed)}")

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
        elif seg == RESERVED_SEGMENT:
            errors.append(f"{name}: segment '{seg}' is reserved to Users permissions")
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
        permissions(name, entry, seg)
        exempt = entry.get("account_exempt")
        if exempt is not None:
            prefix = f"/api/{seg}/" if (is_service and seg) else "/api/"
            if not isinstance(exempt, str) or not exempt.startswith(prefix):
                errors.append(f"{name}: account_exempt must start with {prefix}")

    for name, entry in platform.items():
        common(name, entry, PLATFORM_KEYS, is_service=False)
        if not isinstance(entry, dict):
            continue
        # A platform entry runs no container here, but it can still be an M2M client: the client
        # is seeded under its team's Vault namespace, so needs without a team cannot be seeded.
        if not isinstance(entry.get("needs") or [], list):
            errors.append(f"{name}: needs must be a list")
        if entry.get("needs") and not (isinstance(entry.get("team"), str) and NAME.match(entry["team"])):
            errors.append(f"{name}: team must match {NAME.pattern} when needs is set")

    for name, entry in services.items():
        common(name, entry, SERVICE_KEYS, is_service=True)
        if not isinstance(entry, dict):
            continue
        if "isolated" in entry and not isinstance(entry["isolated"], bool):
            errors.append(f"{name}: isolated must be true or false")
        static_uri = entry.get("static_uri")
        if static_uri is not None and (not isinstance(static_uri, str) or not STATIC_URI.match(static_uri)):
            errors.append(f"{name}: static_uri must look like http://host:port")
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

    organization_ids: dict[str, str] = {}
    known_services = set(platform) | set(services)
    seen_default_services = set()
    for service in default_organization_services:
        if not isinstance(service, str):
            errors.append("default_organization_services: service names must be strings")
            continue
        if service not in known_services:
            errors.append(f"default_organization_services: unknown service '{service}'")
        elif service in seen_default_services:
            errors.append(f"default_organization_services: duplicate service '{service}'")
        seen_default_services.add(service)
    seen_excluded_services = set()
    for service in default_organization_excluded_services:
        if not isinstance(service, str):
            errors.append("default_organization_excluded_services: service names must be strings")
            continue
        if service not in known_services:
            errors.append(f"default_organization_excluded_services: unknown service '{service}'")
        elif service in seen_excluded_services:
            errors.append(f"default_organization_excluded_services: duplicate service '{service}'")
        elif service in seen_default_services:
            errors.append(f"{service}: cannot be both enabled and excluded")
        seen_excluded_services.add(service)
    # A registered service is either reachable by default or excluded on purpose: a new service
    # that forgets the default matrix would otherwise stay invisible to every organization.
    if "default_organization_services" in reg:
        for service in known_services:
            if service not in seen_default_services and service not in seen_excluded_services:
                errors.append(f"{service}: must be in default_organization_services or "
                              "default_organization_excluded_services")
    if isinstance(organizations, dict):
        for slug, entry in organizations.items():
            if not isinstance(slug, str) or not NAME.match(slug):
                errors.append(f"organization '{slug}': invalid slug")
            if not isinstance(entry, dict):
                errors.append(f"organization '{slug}': entry must be a mapping")
                continue
            if set(entry) - ORGANIZATION_KEYS:
                errors.append(f"organization '{slug}': unknown keys {sorted(set(entry) - ORGANIZATION_KEYS)}")
            organization_id = entry.get("id")
            if not isinstance(organization_id, str) or not ORGANIZATION_ID.match(organization_id):
                errors.append(f"organization '{slug}': id must be a lowercase UUID")
            elif organization_id in organization_ids:
                errors.append(f"organization '{slug}': id is already used by {organization_ids[organization_id]}")
            else:
                organization_ids[organization_id] = slug
            allowed = entry.get("services")
            if not isinstance(allowed, list):
                errors.append(f"organization '{slug}': services must be a list")
                continue
            seen_services = set()
            for service in allowed:
                if not isinstance(service, str):
                    errors.append(f"organization '{slug}': service names must be strings")
                    continue
                if service not in known_services:
                    errors.append(f"organization '{slug}': unknown service '{service}'")
                elif service in seen_services:
                    errors.append(f"organization '{slug}': duplicate service '{service}'")
                seen_services.add(service)

    for name, entry in [*platform.items(), *services.items()]:
        if isinstance(entry, dict) and isinstance(entry.get("needs"), list):
            for scope in entry["needs"]:
                if scope not in offered:
                    errors.append(f"{name}: needs '{scope}', which nobody offers")
    for name, entry in [*platform.items(), *services.items()]:
        if not isinstance(entry, dict):
            continue
        needs = entry.get("needs") or []
        if not isinstance(needs, list):
            needs = []
        asserted: set[str] = set()
        assertion = entry.get("organization_assert")
        if assertion is not None:
            if not isinstance(assertion, dict):
                errors.append(f"{name}: organization_assert must be a mapping")
            else:
                if set(assertion) - ORGANIZATION_ASSERT_KEYS:
                    errors.append(f"{name}: organization_assert has unknown keys "
                                  f"{sorted(set(assertion) - ORGANIZATION_ASSERT_KEYS)}")
                audiences = assertion.get("audiences")
                if not isinstance(audiences, dict) or not audiences:
                    errors.append(f"{name}: organization_assert.audiences must be a non-empty mapping")
                    audiences = {}
                if "platform_cross_org" in assertion and assertion["platform_cross_org"] is not True:
                    errors.append(f"{name}: organization_assert.platform_cross_org must be true when present")
                if not needs:
                    errors.append(f"{name}: organization_assert requires at least one need")
                for audience, scopes in audiences.items():
                    if not isinstance(audience, str) or "*" in audience:
                        errors.append(f"{name}: organization_assert audience '{audience}' must be explicit; wildcards are not allowed")
                        audience_valid = False
                    elif audience not in known_services:
                        errors.append(f"{name}: organization_assert names unknown audience '{audience}'")
                        audience_valid = False
                    else:
                        audience_valid = True
                    if not isinstance(scopes, list) or not scopes:
                        errors.append(f"{name}: organization_assert audience '{audience}' scopes must be a non-empty list")
                        continue
                    if all(isinstance(scope, str) for scope in scopes) and len(set(scopes)) != len(scopes):
                        errors.append(f"{name}: organization_assert audience '{audience}' repeats a scope")
                    for scope in scopes:
                        if not isinstance(scope, str):
                            errors.append(f"{name}: organization_assert audience '{audience}' scopes must be strings")
                            continue
                        if "*" in scope:
                            errors.append(f"{name}: organization_assert scope '{scope}' must be explicit; wildcards are not allowed")
                            continue
                        asserted.add(scope)
                        if scope not in needs:
                            errors.append(f"{name}: organization_assert scope '{scope}' must appear in needs")
                        owner = offered.get(scope)
                        if owner is None:
                            errors.append(f"{name}: organization_assert scope '{scope}' must exist in offers")
                        elif audience_valid and owner != audience:
                            errors.append(f"{name}: organization_assert scope '{scope}' is offered by '{owner}', not audience '{audience}'")
        exempted: set[str] = set()
        exempt = entry.get("organization_exempt")
        if exempt is not None:
            if not isinstance(exempt, list) or not all(isinstance(scope, str) for scope in exempt):
                errors.append(f"{name}: organization_exempt must be a list of scopes")
            else:
                if len(set(exempt)) != len(exempt):
                    errors.append(f"{name}: organization_exempt repeats a scope")
                for scope in exempt:
                    if "*" in scope:
                        errors.append(f"{name}: organization_exempt scope '{scope}' must be explicit; wildcards are not allowed")
                        continue
                    exempted.add(scope)
                    if scope not in needs:
                        errors.append(f"{name}: organization_exempt scope '{scope}' must appear in needs")
                    if scope in asserted:
                        errors.append(f"{name}: organization_exempt scope '{scope}' is already asserted")
        for scope in needs:
            if scope not in asserted and scope not in exempted:
                errors.append(f"{name}: needs '{scope}', which is neither in organization_assert nor in "
                              "organization_exempt")
    # The two catalogues stay apart: a person permission never reads as a service scope in logs or docs.
    for code, owner in declared.items():
        if code in offered:
            errors.append(f"{owner}: permission '{code}' has the same text as a scope offered by {offered[code]}")
    return errors


ENV_BEGIN = "# >>> generated by scripts/render-registry.sh from registry/services.yml, do not edit"
ENV_END = "# <<< end of generated block"
HEADER = "# Generated by scripts/render-registry.sh from registry/services.yml. Do not edit.\n"
SHARED = ("api-gateway", "eureka", "prometheus", "event-bus")


def permission_catalogue(entries) -> str:
    """The people's permission catalogue, apart from USERS_SCOPE_CATALOG; revision = hash of its content."""
    items = sorted(
        ({"code": p["code"], "label": p["label"], "description": p["description"],
          "scope": p["scope"], "service": name, **({"reason": p["reason"]} if "reason" in p else {}),
          **({"default_packs": sorted(p["default_packs"])} if "default_packs" in p else {})}
         for name, e in entries for p in (e or {}).get("permissions") or []),
        key=lambda p: p["code"])
    canonical = json.dumps(items, sort_keys=True, separators=(",", ":"))
    revision = hashlib.sha256(canonical.encode()).hexdigest()
    return json.dumps({"revision": revision, "permissions": items}, indent=2) + "\n"


def permission_translations(entries) -> str:
    """English texts of the catalogue, apart from permissions.json: Users rejects keys it does not know."""
    items = sorted(
        ({"code": p["code"], **{k: p[k] for k in PERMISSION_TEXTS_EN if k in p}}
         for _, e in entries for p in (e or {}).get("permissions") or [] if any(k in p for k in PERMISSION_TEXTS_EN)),
        key=lambda p: p["code"])
    # The revision is the catalogue's, so a reader pairs each translation file with the catalogue it translates.
    revision = json.loads(permission_catalogue(entries))["revision"]
    return json.dumps({"revision": revision, "permissions": items}, indent=2, ensure_ascii=False) + "\n"


def _db_fragment(root: Path, engine: str, seg: str) -> dict:
    text = (root / ENGINES[engine]["template"]).read_text()
    text = (text.replace("__SEGMENT__", seg)
                .replace("__DB_NETWORK__", f"tpi-{seg}-db")
                .replace("__PASSWORD_VAR__", f"{env_prefix(seg)}_DB_PASSWORD"))
    return yaml.safe_load(text)


def _micro_service(name: str, e: dict) -> dict:
    seg, port = e["segment"], e["port"]
    prefix = env_prefix(seg)
    svc = {
        "image": e["image"],
        "container_name": name,
        "restart": "unless-stopped",
        "expose": [str(port), str(port + 1)],
        "environment": {
            "SERVER_PORT": str(port),
            "MANAGEMENT_PORT": str(port + 1),
            "EUREKA_URL": "http://eureka:8761/eureka/",
            # Micros must register: some apps default eureka.client.enabled to false.
            "EUREKA_CLIENT_ENABLED": "true",
            "GATEWAY_URL": "http://api-gateway:8080",
            "JWKS_URL": "http://api-gateway:8080/.well-known/jwks.json",
            "KAFKA_SERVERS": "event-bus:29092",
            "APP_CLIENT_ID": name,
            "APP_CLIENT_SECRET": f"${{{prefix}_CLIENT_SECRET:-}}",
        },
        "volumes": ["hc:/hc:ro"],
        "depends_on": {
            "hc-tools": {"condition": "service_completed_successfully"},
            "eureka": {"condition": "service_healthy"},
        },
        "healthcheck": {
            "test": ["CMD", "/hc/busybox", "wget", "-q", "--spider",
                     f"http://127.0.0.1:{port + 1}/actuator/health/readiness"],
            "interval": "10s", "timeout": "5s", "retries": 30, "start_period": "60s",
        },
        "networks": {f"tpi-{seg}": {}},
        "deploy": {"resources": {"limits": {"memory": "768M"}}},
    }
    if "users.authz.read" in (e.get("needs") or []):
        # The authz starter asks Users through the gateway: its client appends /internal/authz/...
        svc["environment"]["USERS_AUTHZ_BASE_URL"] = "http://api-gateway:8080/api/users"
        svc["environment"].update({
            "AUTHZ_CATALOG_PATH": "/etc/tpi/permissions.json",
            "AUTHZ_MODE": "${AUTHZ_MODE:-on}",
            "MULTI_ORG_MODE": "${MULTI_ORG_MODE:-on}",
            "AUTHZ_KAFKA_ENABLED": "${AUTHZ_KAFKA_ENABLED:-false}",
            # The starter's Kafka group is <application>-authz-<INSTANCE_ID>: one per replica, so every
            # replica receives the invalidations. Scale a service by overriding it per replica.
            "INSTANCE_ID": f"${{{env_prefix(seg)}_INSTANCE_ID:-{name}-1}}",
            "AUTHZ_CACHE_TTL": "${AUTHZ_CACHE_TTL:-PT60S}",
            "AUTHZ_CACHE_STALE_GRACE": "${AUTHZ_CACHE_STALE_GRACE:-PT5M}",
        })
        svc["volumes"].append("./registry/generated/permissions.json:/etc/tpi/permissions.json:ro")
    if e.get("metrics", True):
        svc["labels"] = {"prometheus.scrape": "true", "prometheus.port": str(port + 1),
                         "prometheus.path": "/actuator/prometheus"}
    engine = e.get("database", "none")
    if engine != "none":
        url = ENGINES[engine]["url"].format(seg=seg)
        password = f"${{{prefix}_DB_PASSWORD:?missing {prefix}_DB_PASSWORD in .env}}"
        svc["environment"].update({
            "DB_URL": url,
            "DB_USER": seg,
            "DB_PASSWORD": password,
            # The org's micros default to the dev profile (H2 in memory) and read their
            # datasource from SPRING_DATASOURCE_* in prod: without these they ignore the
            # database the platform creates (docs/databases.md). No change in the micro.
            "SPRING_PROFILES_ACTIVE": "${SPRING_PROFILES_ACTIVE:-prod}",
            "SPRING_DATASOURCE_URL": url,
            "SPRING_DATASOURCE_USERNAME": seg,
            "SPRING_DATASOURCE_PASSWORD": password,
        })
        svc["networks"][f"tpi-{seg}-db"] = {}
        svc["depends_on"][f"{seg}-db"] = {"condition": "service_healthy"}
    return svc


def render(reg: dict, root: Path = ROOT) -> dict[str, str]:
    platform = reg.get("platform") or {}
    services = reg.get("services") or {}
    entries = [*platform.items(), *services.items()]

    exempt = [e["account_exempt"] for _, e in entries if (e or {}).get("account_exempt")]
    catalog = sorted(f"{scope}:{name}" for name, e in entries for scope in (e or {}).get("offers") or [])
    env_lines = [f"GATEWAY_ALLOWLIST={','.join(name for name, _ in entries)}"]
    organization_services = {}
    for slug, entry in sorted((reg.get("organizations") or {}).items()):
        organization_services[entry["id"]] = sorted(
            services[service]["segment"] if service in services
            else platform[service]["segment"]
            for service in entry.get("services") or []
        )
    default_organization_segments = [
        services[service]["segment"] if service in services else platform[service]["segment"]
        for service in reg.get("default_organization_services") or []
    ]
    if organization_services or "default_organization_services" in reg:
        organization_properties = {}
        if "default_organization_services" in reg:
            organization_properties["default-enabled-services"] = default_organization_segments
        if organization_services:
            organization_properties["enabled-services"] = organization_services
        spring_application = {"gateway": {"organizations": organization_properties}}
        env_lines.append(
            "SPRING_APPLICATION_JSON="
            + json.dumps(spring_application, sort_keys=True, separators=(",", ":"))
        )
    # A service the gateway reaches at a fixed address instead of through Eureka (the MCP: it must not need a
    # path to the registry). The gateway reads <SEGMENT>_SERVICE_URL (MCP_SERVICE_URL) for that serviceId.
    for name, e in services.items():
        if e.get("static_uri"):
            env_lines.append(f"{e['segment'].upper().replace('-', '_')}_SERVICE_URL={e['static_uri']}")
    if exempt:
        env_lines.append(f"GATEWAY_ACCOUNT_EXEMPT={','.join(exempt)}")
    env_lines.append(f"USERS_SCOPE_CATALOG={','.join(catalog)}")

    compose: dict = {"services": {}, "networks": {}, "volumes": {}}
    secrets: list[str] = []
    for name, e in services.items():
        seg = e["segment"]
        net = f"tpi-{seg}"
        compose["networks"][net] = {"name": net}
        # An isolated service shares its network with the gateway only: Eureka (registration, registry),
        # Kafka and Prometheus stay out of its reach, so a compromised service cannot use them.
        for shared in ("api-gateway",) if e.get("isolated") else SHARED:
            compose["services"].setdefault(shared, {"networks": {}})["networks"][net] = {}
        if "image" not in e:
            continue
        compose["services"][name] = _micro_service(name, e)
        prefix = env_prefix(seg)
        if e.get("needs"):
            secrets.append(f"{prefix}_CLIENT_SECRET=")
        engine = e.get("database", "none")
        if engine != "none":
            compose["networks"][f"{net}-db"] = {"name": f"{net}-db"}
            fragment = _db_fragment(root, engine, seg)
            compose["services"].update(fragment.get("services", {}))
            compose["volumes"].update(fragment.get("volumes", {}))
            secrets.append(f"{prefix}_DB_PASSWORD=")
    compose = {k: v for k, v in compose.items() if v}
    micros = HEADER + (yaml.safe_dump(compose, sort_keys=False) if compose else "{}\n")

    clients = []
    for name, entry in entries:
        if not (entry or {}).get("needs"):
            continue
        assertion = entry.get("organization_assert")
        assertion_field = (" organization_assert=" + json.dumps(assertion, sort_keys=True, separators=(",", ":"))
                           if assertion is not None else "")
        clients.append(f"{name} {entry['team']} {','.join(entry['needs'])}{assertion_field}\n")
    return {
        "registry/generated/platform.env": HEADER + "\n".join(env_lines) + "\n",
        "registry/generated/micros.yml": micros,
        "registry/generated/clients.txt": HEADER + "".join(clients),
        "registry/generated/permissions.json": permission_catalogue(entries),
        "registry/generated/permissions.i18n.json": permission_translations(entries),
        ".env.example#block": "\n".join([ENV_BEGIN, *secrets, ENV_END]) + "\n",
    }


def apply_block(text: str, block: str) -> str:
    start = text.find(ENV_BEGIN)
    end = text.find(ENV_END)
    if start == -1 or end == -1:
        return text.rstrip("\n") + "\n\n" + block
    end = text.find("\n", end)
    end = len(text) if end == -1 else end + 1
    return text[:start] + block + text[end:]


def outputs(reg: dict, root: Path) -> dict[str, str]:
    files = render(reg, root)
    block = files.pop(".env.example#block")
    env_path = root / ".env.example"
    files[".env.example"] = apply_block(env_path.read_text() if env_path.exists() else "", block)
    return files


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="diff against the repo, write nothing")
    parser.add_argument("--root", type=Path, default=ROOT)
    args = parser.parse_args(argv)
    root = args.root
    reg = yaml.safe_load((root / "registry/services.yml").read_text(encoding="utf-8"))
    errors = validate(reg)
    if errors:
        print("registry/services.yml is invalid:", file=sys.stderr)
        for error in errors:
            print(f"  - {error}", file=sys.stderr)
        return 2
    files = outputs(reg, root)
    if args.check:
        stale = []
        for rel, content in files.items():
            path = root / rel
            current = path.read_text() if path.exists() else ""
            if current != content:
                stale.append(rel)
                sys.stdout.writelines(difflib.unified_diff(
                    current.splitlines(True), content.splitlines(True), f"a/{rel}", f"b/{rel}"))
        if stale:
            print(f"Out of date: {', '.join(stale)}. Run scripts/render-registry.sh and commit.",
                  file=sys.stderr)
            return 1
        print("registry/generated is up to date")
        return 0
    for rel, content in files.items():
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
    print("rendered: " + ", ".join(files))
    return 0


if __name__ == "__main__":
    sys.exit(main())
