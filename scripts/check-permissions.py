#!/usr/bin/env python3
"""Report differences between the permission matrix, Compose, Users packs, and annotations."""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import yaml


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_REGISTRY = ROOT / "registry/services.yml"
DEFAULT_CATALOGUE = ROOT / "registry/generated/permissions.json"
DEFAULT_KNOWN_GAPS = ROOT / "registry/permission-known-gaps.yml"
SKIP_PARTS = {".git", "target", "build", ".gradle", "node_modules", "test", "tests"}
LITERAL_PATTERNS = (
    re.compile(r'@RequirePermission\s*\(\s*(?:value\s*=\s*)?"([^"\r\n]+)"'),
    re.compile(r'\brequirePermission\s*\(\s*"([^"\r\n]+)"'),
)


@dataclass(frozen=True)
class Row:
    check: str
    status: str
    detail: str


def load_yaml(path: Path) -> dict[str, Any]:
    with path.open(encoding="utf-8") as stream:
        value = yaml.safe_load(stream)
    if not isinstance(value, dict):
        raise ValueError(f"{path}: expected a YAML object")
    return value


def load_matrix(path: Path) -> tuple[list[dict[str, str]], dict[str, set[str]]]:
    data = load_yaml(path)
    entries = data.get("catalogue")
    if not isinstance(entries, list):
        raise ValueError(f"{path}: expected a catalogue list")
    catalogue: list[dict[str, str]] = []
    for index, entry in enumerate(entries):
        if not isinstance(entry, dict) or not all(entry.get(key) for key in ("code", "service", "scope")):
            raise ValueError(f"{path}: catalogue entry {index + 1} needs code, service, and scope")
        catalogue.append({key: str(entry[key]) for key in ("code", "service", "scope")})

    packs: dict[str, set[str]] = {}
    for pack in data.get("packs", []):
        if not isinstance(pack, dict) or not pack.get("key"):
            raise ValueError(f"{path}: each pack needs a key")
        permissions = pack.get("permissions", [])
        if not isinstance(permissions, list):
            raise ValueError(f"{path}: pack {pack['key']} permissions must be a list")
        packs[str(pack["key"])] = {str(code) for code in permissions}
    return catalogue, packs


def load_catalogue(path: Path) -> list[dict[str, str]]:
    with path.open(encoding="utf-8") as stream:
        data = json.load(stream)
    permissions = data.get("permissions") if isinstance(data, dict) else None
    if not isinstance(permissions, list):
        raise ValueError(f"{path}: expected a permissions list")
    result: list[dict[str, str]] = []
    for index, entry in enumerate(permissions):
        if not isinstance(entry, dict) or not all(entry.get(key) for key in ("code", "scope", "service")):
            raise ValueError(f"{path}: permission {index + 1} needs code, scope, and service")
        result.append({key: str(entry[key]) for key in ("code", "scope", "service")})
    return result


def load_registry(path: Path) -> tuple[set[str], dict[str, list[str]]]:
    data = load_yaml(path)
    services: set[str] = set()
    scopes: dict[str, list[str]] = defaultdict(list)
    for section in ("platform", "services"):
        entries = data.get(section, {})
        if not isinstance(entries, dict):
            raise ValueError(f"{path}: {section} must be an object")
        for service, entry in entries.items():
            services.add(str(service))
            if not isinstance(entry, dict):
                continue
            for field in ("offers", "needs"):
                values = entry.get(field, []) or []
                if not isinstance(values, list):
                    raise ValueError(f"{path}: {service}.{field} must be a list")
                for code in values:
                    scopes[str(code)].append(f"{service}.{field}")
    return services, scopes


def load_known_gaps(path: Path) -> set[str]:
    data = load_yaml(path)
    services = data.get("out_of_stack_services", [])
    if not isinstance(services, list):
        raise ValueError(f"{path}: out_of_stack_services must be a list")
    return {str(service) for service in services}


def compare_matrix_catalogue(
    matrix: list[dict[str, str]],
    catalogue: list[dict[str, str]],
    declared_services: set[str],
    known_gap_services: set[str],
) -> list[Row]:
    rows: list[Row] = []
    matrix_by_code = {entry["code"]: entry for entry in matrix}
    catalogue_by_code = {entry["code"]: entry for entry in catalogue}
    missing_by_service: dict[str, list[str]] = defaultdict(list)
    undeclared_by_service: dict[str, list[str]] = defaultdict(list)

    for entry in sorted(matrix, key=lambda item: (item["service"], item["code"])):
        service, code = entry["service"], entry["code"]
        if service not in declared_services:
            undeclared_by_service[service].append(code)
        current = catalogue_by_code.get(code)
        if current is None:
            missing_by_service[service].append(code)
        elif current["scope"] != entry["scope"]:
            rows.append(Row("scope mismatch", "DIFF", f"{code}: matrix={entry['scope']}, catalogue={current['scope']}"))

    for service, codes in sorted(undeclared_by_service.items()):
        status = "KNOWN" if service in known_gap_services else "DIFF"
        reason = "allowlisted off-stack service" if status == "KNOWN" else "service is not declared in registry/services.yml"
        rows.append(Row("service declaration", status, f"{service}: {reason}; matrix codes: {', '.join(codes)}"))

    for service, codes in sorted(missing_by_service.items()):
        status = "KNOWN" if service in known_gap_services else "DIFF"
        reason = "allowlisted off-stack gaps" if status == "KNOWN" else "missing from Compose catalogue"
        rows.append(Row("matrix vs catalogue", status, f"{service}: {reason}: {', '.join(codes)}"))

    for entry in sorted(catalogue, key=lambda item: item["code"]):
        if entry["code"] not in matrix_by_code:
            rows.append(Row("catalogue vs matrix", "DIFF", f"{entry['service']}: {entry['code']} is absent from the matrix"))

    return rows


def check_collisions(person_codes: set[str], m2m_scopes: dict[str, list[str]]) -> list[Row]:
    return [
        Row("person vs M2M", "DIFF", f"{code}: person code collides with M2M scope(s) {', '.join(sorted(m2m_scopes[code]))}")
        for code in sorted(person_codes & set(m2m_scopes))
    ]


def check_packs(
    matrix_packs: dict[str, set[str]],
    matrix_catalogue: list[dict[str, str]],
    catalogue_codes: set[str],
    packs_path: Path,
    known_gap_services: set[str],
) -> list[Row]:
    with packs_path.open(encoding="utf-8") as stream:
        data = json.load(stream)
    packs = data.get("packs") if isinstance(data, dict) else None
    mapping = data.get("java_pack_mapping", {}) if isinstance(data, dict) else {}
    if not isinstance(packs, dict) or not isinstance(mapping, dict):
        raise ValueError(f"{packs_path}: expected packs and java_pack_mapping objects")

    service_by_code = {entry["code"]: entry["service"] for entry in matrix_catalogue}
    rows: list[Row] = []
    checked = 0
    for pack_name, actual_values in sorted(packs.items()):
        matrix_key = mapping.get(pack_name)
        if matrix_key not in matrix_packs:
            rows.append(Row("pack mapping", "DIFF", f"{pack_name}: mapped matrix pack {matrix_key!r} does not exist"))
            continue
        if not isinstance(actual_values, list):
            raise ValueError(f"{packs_path}: pack {pack_name} must be a code list")
        checked += 1
        actual = {str(code) for code in actual_values}
        expected = matrix_packs[matrix_key]

        missing = sorted(expected - actual)
        known_missing = [code for code in missing if service_by_code.get(code) in known_gap_services]
        if known_missing:
            rows.append(Row("catalogue vs packs", "KNOWN", f"{pack_name}: matrix-assigned codes absent from this snapshot because their services are off-stack: {', '.join(known_missing)}"))
        unexplained_missing = [code for code in missing if code not in known_missing]
        if unexplained_missing:
            rows.append(Row("catalogue vs packs", "DIFF", f"{pack_name}: missing matrix-assigned codes: {', '.join(unexplained_missing)}"))

        for code in sorted(actual - catalogue_codes):
            rows.append(Row("catalogue vs packs", "DIFF", f"{pack_name}: contains code absent from Compose catalogue: {code}"))
        for code in sorted((actual & catalogue_codes) - expected):
            rows.append(Row("catalogue vs packs", "DIFF", f"{pack_name}: contains catalogue code not assigned by matrix: {code}"))

    if checked == 0:
        rows.append(Row("catalogue vs packs", "SKIP", "no pack entries matched a matrix pack"))
    return rows


def annotation_literals(root: Path) -> list[tuple[str, int]]:
    findings: list[tuple[str, int]] = []
    if not root.exists():
        raise ValueError(f"annotation root does not exist: {root}")
    files = [root] if root.is_file() else sorted(root.rglob("*.java"))
    for path in files:
        if any(part in SKIP_PARTS for part in path.parts):
            continue
        try:
            source = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        for pattern in LITERAL_PATTERNS:
            for match in pattern.finditer(source):
                line = source.count("\n", 0, match.start()) + 1
                findings.append((match.group(1), line))
    return findings


def check_annotations(roots: list[Path], catalogue_codes: set[str]) -> list[Row]:
    rows: list[Row] = []
    for root in roots:
        display_root = str(root)
        unknown = sorted(
            (code, line)
            for code, line in annotation_literals(root)
            if code not in catalogue_codes
        )
        if not unknown:
            rows.append(Row("annotations vs catalogue", "OK", f"{display_root}: no unknown permission literals"))
        for code, line in unknown:
            rows.append(Row("annotations vs catalogue", "DIFF", f"{display_root}:{line}: {code} is absent from Compose catalogue"))
    return rows


def print_table(rows: list[Row]) -> None:
    if not rows:
        rows = [Row("permission consistency", "OK", "no checks selected")]
    rows = sorted(rows, key=lambda row: (row.check, row.status, row.detail))
    print("Check | Status | Difference")
    print("--- | --- | ---")
    for row in rows:
        values = (row.check, row.status, row.detail.replace("|", "\\|"))
        print(" | ".join(values))


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--matrix", type=Path, default=Path(os.environ["TPI_PERMISSION_MATRIX"]) if os.environ.get("TPI_PERMISSION_MATRIX") else None,
                        help="path to equipos/paquetes-base.yml (or set TPI_PERMISSION_MATRIX)")
    parser.add_argument("--registry", type=Path, default=DEFAULT_REGISTRY)
    parser.add_argument("--catalogue", type=Path, default=DEFAULT_CATALOGUE)
    parser.add_argument("--known-gaps", type=Path, default=DEFAULT_KNOWN_GAPS)
    parser.add_argument("--packs", type=Path, help="Users factory-packs-compose-matrix.json")
    parser.add_argument("--annotation-root", type=Path, action="append", default=[],
                        help="service worktree root to scan for permission string literals; repeatable")
    parser.add_argument("--strict", action="store_true", help="exit non-zero when any unallowlisted difference is found")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    try:
        catalogue = load_catalogue(args.catalogue)
        catalogue_codes = {entry["code"] for entry in catalogue}
        declared_services, m2m_scopes = load_registry(args.registry)
        known_gap_services = load_known_gaps(args.known_gaps)
        rows: list[Row] = []

        if args.matrix is None:
            rows.append(Row("matrix vs catalogue", "SKIP", "no matrix supplied; pass --matrix or set TPI_PERMISSION_MATRIX"))
            person_codes = catalogue_codes
            matrix_catalogue: list[dict[str, str]] = []
            matrix_packs: dict[str, set[str]] = {}
        else:
            matrix_catalogue, matrix_packs = load_matrix(args.matrix)
            rows.extend(compare_matrix_catalogue(matrix_catalogue, catalogue, declared_services, known_gap_services))
            person_codes = {entry["code"] for entry in matrix_catalogue}

        collision_rows = check_collisions(person_codes, m2m_scopes)
        rows.extend(collision_rows or [Row("person vs M2M", "OK", "no person-code/M2M-scope collisions")])

        if args.packs:
            if args.matrix is None:
                rows.append(Row("catalogue vs packs", "SKIP", "a matrix is required to compare pack assignments"))
            else:
                rows.extend(check_packs(matrix_packs, matrix_catalogue, catalogue_codes, args.packs, known_gap_services))

        if args.annotation_root:
            rows.extend(check_annotations(args.annotation_root, catalogue_codes))

        print_table(rows)
        if args.strict and any(row.status == "DIFF" for row in rows):
            return 1
        if args.strict and args.matrix is None:
            return 2
        return 0
    except (OSError, json.JSONDecodeError, yaml.YAMLError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
