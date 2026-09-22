import copy
import sys
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

import render_registry as rr  # noqa: E402

SAMPLE = yaml.safe_load((ROOT / "tests/fixtures/sample-services.yml").read_text())


def sample():
    return copy.deepcopy(SAMPLE)


class ValidateTest(unittest.TestCase):
    def assertError(self, reg, fragment):
        errors = rr.validate(reg)
        self.assertTrue(any(fragment in e for e in errors), f"{fragment!r} not in {errors}")

    def test_sample_is_valid(self):
        self.assertEqual(rr.validate(sample()), [])

    def test_platform_only_scope_satisfies_needs(self):
        reg = sample()
        del reg["services"]["course-service"]["offers"]
        reg["services"].pop("market-service")
        self.assertEqual(rr.validate(reg), [])

    def test_scope_nobody_offers(self):
        reg = sample()
        reg["services"]["course-service"]["needs"] = ["billing.read"]
        self.assertError(reg, "needs 'billing.read', which nobody offers")

    def test_duplicate_management_port(self):
        reg = sample()
        reg["services"]["market-service"]["port"] = 8091
        self.assertError(reg, "port 8091 is already used by course-service")

    def test_duplicate_segment_across_blocks(self):
        reg = sample()
        reg["services"]["course-service"]["segment"] = "users"
        self.assertError(reg, "segment 'users' is already used by users-service")

    def test_unknown_key(self):
        reg = sample()
        reg["services"]["course-service"]["networks"] = ["tpi-data"]
        self.assertError(reg, "unknown keys ['networks']")

    def test_latest_image(self):
        reg = sample()
        reg["services"]["course-service"]["image"] = "ghcr.io/2026-p4-be/tpi-course:latest"
        self.assertError(reg, "never latest")

    def test_untagged_image(self):
        reg = sample()
        reg["services"]["course-service"]["image"] = "ghcr.io/2026-p4-be/tpi-course"
        self.assertError(reg, "never latest")

    def test_account_exempt_outside_own_segment(self):
        reg = sample()
        reg["services"]["course-service"]["account_exempt"] = "/api/users/onboarding"
        self.assertError(reg, "account_exempt must start with /api/course/")

    def test_missing_team(self):
        reg = sample()
        del reg["services"]["course-service"]["team"]
        self.assertError(reg, "team must match")

    def test_unknown_database(self):
        reg = sample()
        reg["services"]["course-service"]["database"] = "mongo"
        self.assertError(reg, "database must be one of")

    def test_reserved_name(self):
        reg = sample()
        reg["services"]["api-gateway"] = reg["services"].pop("market-service")
        self.assertError(reg, "api-gateway: invalid or reserved name")

    def test_missing_tailnet(self):
        reg = sample()
        del reg["tailnet"]
        self.assertError(reg, "tailnet must be set")

    def test_segment_must_match_gateway_derivation(self):
        reg = sample()
        reg["services"]["course-service"]["segment"] = "cursos"
        self.assertError(reg, "segment must be 'course': the gateway routes /api/course/**")

    def test_segment_derivation_is_a_global_replace(self):
        reg = sample()
        reg["services"]["self-service-portal-service"] = reg["services"].pop("market-service")
        reg["services"]["self-service-portal-service"]["segment"] = "self-portal"
        self.assertEqual(rr.validate(reg), [])

    def test_env_prefix(self):
        self.assertEqual(rr.env_prefix("engine-challenge"), "ENGINE_CHALLENGE")


if __name__ == "__main__":
    unittest.main()
