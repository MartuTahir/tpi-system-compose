"""Tests for the permission consistency report."""

import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/check-permissions.py"
SPEC = importlib.util.spec_from_file_location("check_permissions", SCRIPT)
CHECK = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = CHECK
SPEC.loader.exec_module(CHECK)


class PermissionCheckTests(unittest.TestCase):
    def test_matrix_comparison_reports_missing_extra_scope_and_undeclared_service(self):
        matrix = [
            {"code": "alpha.read", "service": "alpha-service", "scope": "organization"},
            {"code": "beta.read", "service": "beta-service", "scope": "organization"},
            {"code": "new.read", "service": "new-service", "scope": "organization"},
        ]
        catalogue = [
            {"code": "alpha.read", "service": "alpha-service", "scope": "platform"},
            {"code": "stale.read", "service": "alpha-service", "scope": "organization"},
        ]

        rows = CHECK.compare_matrix_catalogue(matrix, catalogue, {"alpha-service"}, {"beta-service"})
        details = {row.detail for row in rows}
        statuses = {row.detail: row.status for row in rows}

        self.assertIn("beta-service: allowlisted off-stack gaps: beta.read", details)
        self.assertEqual("KNOWN", statuses["beta-service: allowlisted off-stack gaps: beta.read"])
        self.assertIn("new-service: missing from Compose catalogue: new.read", details)
        self.assertIn("new-service: service is not declared in registry/services.yml; matrix codes: new.read", details)
        self.assertIn("alpha.read: matrix=organization, catalogue=platform", details)
        self.assertIn("alpha-service: stale.read is absent from the matrix", details)

    def test_collision_report_names_the_service_scope(self):
        rows = CHECK.check_collisions({"person.read", "service.read"}, {"service.read": ["course-service.offers"]})

        self.assertEqual(1, len(rows))
        self.assertEqual("DIFF", rows[0].status)
        self.assertIn("service.read", rows[0].detail)
        self.assertIn("course-service.offers", rows[0].detail)

    def test_packs_report_missing_matrix_codes_and_codes_absent_from_catalogue(self):
        with tempfile.TemporaryDirectory() as temporary_directory:
            path = Path(temporary_directory) / "packs.json"
            path.write_text(json.dumps({
                "java_pack_mapping": {"SAMPLE": "ORG"},
                "packs": {"SAMPLE": ["catalogued.read", "unknown.read"]},
            }), encoding="utf-8")
            rows = CHECK.check_packs(
                {"ORG": {"catalogued.read", "offstack.read", "unknown.read"}},
                [
                    {"code": "catalogued.read", "service": "alpha-service", "scope": "organization"},
                    {"code": "offstack.read", "service": "offstack-service", "scope": "organization"},
                ],
                {"catalogued.read"},
                path,
                {"offstack-service"},
            )

        self.assertTrue(any(row.status == "KNOWN" and "offstack.read" in row.detail for row in rows))
        self.assertTrue(any(row.status == "DIFF" and "absent from Compose catalogue: unknown.read" in row.detail for row in rows))

    def test_annotation_scan_covers_literal_forms_and_skips_tests_and_constants(self):
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = Path(temporary_directory) / "service"
            main_file = root / "src/main/java/Example.java"
            test_file = root / "src/test/java/ExampleTest.java"
            main_file.parent.mkdir(parents=True)
            test_file.parent.mkdir(parents=True)
            main_file.write_text(
                '@RequirePermission("known.read")\n'
                '@RequirePermission(value = "unknown.annotation")\n'
                'requirePermission("unknown.call");\n'
                '@RequirePermission(CONSTANT_PERMISSION)\n',
                encoding="utf-8",
            )
            test_file.write_text('@RequirePermission("test.only")\n', encoding="utf-8")

            rows = CHECK.check_annotations([root], {"known.read"})

        self.assertEqual(2, len(rows))
        self.assertTrue(any("unknown.annotation" in row.detail for row in rows))
        self.assertTrue(any("unknown.call" in row.detail for row in rows))
        self.assertFalse(any("test.only" in row.detail for row in rows))


if __name__ == "__main__":
    unittest.main()
