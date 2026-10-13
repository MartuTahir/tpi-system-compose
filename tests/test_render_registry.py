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

    def test_platform_entry_may_declare_needs_with_team(self):
        reg = sample()
        reg["platform"]["users-service"]["team"] = "identity"
        reg["platform"]["users-service"]["needs"] = ["course.enrollment.read"]
        self.assertEqual(rr.validate(reg), [])

    def test_platform_needs_requires_team(self):
        reg = sample()
        reg["platform"]["users-service"]["needs"] = ["course.enrollment.read"]
        self.assertError(reg, "users-service: team must match")

    def test_platform_scope_nobody_offers(self):
        reg = sample()
        reg["platform"]["users-service"]["team"] = "identity"
        reg["platform"]["users-service"]["needs"] = ["billing.read"]
        self.assertError(reg, "needs 'billing.read', which nobody offers")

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


class RenderTest(unittest.TestCase):
    def setUp(self):
        self.out = rr.render(sample(), ROOT)
        self.micros = yaml.safe_load(self.out["registry/generated/micros.yml"])

    def test_platform_env(self):
        self.assertEqual(
            self.out["registry/generated/platform.env"].splitlines()[1:],
            [
                "GATEWAY_ALLOWLIST=users-service,course-service,market-service",
                "GATEWAY_ACCOUNT_EXEMPT=/api/users/**",
                "USERS_SCOPE_CATALOG=course.enrollment.read:course-service,"
                "users.profile.read:users-service",
            ],
        )

    def test_exempt_omitted_when_empty(self):
        reg = sample()
        del reg["platform"]["users-service"]["account_exempt"]
        env = rr.render(reg, ROOT)["registry/generated/platform.env"]
        self.assertNotIn("GATEWAY_ACCOUNT_EXEMPT", env)

    def test_micro_without_image_gets_network_but_no_service(self):
        self.assertIn("tpi-market", self.micros["networks"])
        self.assertNotIn("market-service", self.micros["services"])
        self.assertNotIn("market-db", self.micros["services"])
        self.assertIn("tpi-market", self.micros["services"]["api-gateway"]["networks"])

    def test_micro_with_postgres(self):
        svc = self.micros["services"]["course-service"]
        self.assertEqual(svc["container_name"], "course-service")
        self.assertEqual(svc["environment"]["DB_URL"], "jdbc:postgresql://course-db:5432/course")
        self.assertEqual(svc["environment"]["DB_USER"], "course")
        self.assertEqual(svc["environment"]["SPRING_PROFILES_ACTIVE"], "${SPRING_PROFILES_ACTIVE:-prod}")
        self.assertEqual(svc["environment"]["SPRING_DATASOURCE_URL"],
                         "jdbc:postgresql://course-db:5432/course")
        self.assertEqual(svc["environment"]["SPRING_DATASOURCE_USERNAME"], "course")
        self.assertIn("${COURSE_DB_PASSWORD:?", svc["environment"]["SPRING_DATASOURCE_PASSWORD"])
        self.assertIn("tpi-course-db", svc["networks"])
        self.assertEqual(svc["labels"]["prometheus.port"], "8091")
        self.assertEqual(svc["healthcheck"]["test"][:3], ["CMD", "/hc/busybox", "wget"])
        self.assertNotIn("ports", svc)
        db = self.micros["services"]["course-db"]
        self.assertEqual(db["networks"], ["tpi-course-db"])
        self.assertIn("${COURSE_DB_PASSWORD:?", db["environment"]["POSTGRES_PASSWORD"])
        self.assertIn("course-db-data", self.micros["volumes"])

    def test_shared_services_join_every_micro_network(self):
        for shared in ("api-gateway", "eureka", "prometheus", "event-bus"):
            self.assertEqual(set(self.micros["services"][shared]["networks"]),
                             {"tpi-course", "tpi-market"})

    def test_metrics_false_drops_labels(self):
        reg = sample()
        reg["services"]["course-service"]["metrics"] = False
        micros = yaml.safe_load(rr.render(reg, ROOT)["registry/generated/micros.yml"])
        self.assertNotIn("labels", micros["services"]["course-service"])

    def test_clients_txt_carries_team(self):
        lines = self.out["registry/generated/clients.txt"].splitlines()[1:]
        self.assertEqual(lines, ["course-service cursos users.profile.read",
                                 "market-service mercado course.enrollment.read"])

    def test_env_block_lists_secrets_of_services_with_image(self):
        block = self.out[".env.example#block"]
        self.assertIn("COURSE_CLIENT_SECRET=", block)
        self.assertIn("COURSE_DB_PASSWORD=", block)
        self.assertNotIn("MARKET_", block)

    def test_platform_only_renders_empty_compose(self):
        reg = sample()
        reg["services"] = {}
        micros = rr.render(reg, ROOT)["registry/generated/micros.yml"]
        self.assertEqual(yaml.safe_load(micros), {})

    def test_apply_block_is_idempotent(self):
        block = self.out[".env.example#block"]
        once = rr.apply_block("A=1\n", block)
        self.assertEqual(rr.apply_block(once, block), once)


class CheckTest(unittest.TestCase):
    def test_check_detects_stale_and_write_fixes_it(self):
        import shutil
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(ROOT / "team" / "db", root / "team" / "db")
            (root / "registry").mkdir()
            shutil.copy(ROOT / "tests/fixtures/sample-services.yml", root / "registry/services.yml")
            (root / ".env.example").write_text("COMPOSE_PROJECT_NAME=tpi-compose\n")
            self.assertEqual(rr.main(["--check", "--root", str(root)]), 1)
            self.assertEqual(rr.main(["--root", str(root)]), 0)
            self.assertEqual(rr.main(["--check", "--root", str(root)]), 0)


if __name__ == "__main__":
    unittest.main()
