import json
import unittest
from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parent.parent


class IdentityConfigTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.compose = yaml.safe_load((ROOT / "docker-compose.yml").read_text())
        cls.env_example = (ROOT / ".env.example").read_text()
        cls.users_env = (ROOT / "config/users-service.env").read_text()
        cls.registry = yaml.safe_load((ROOT / "registry/services.yml").read_text())
        cls.platform_env = (ROOT / "registry/generated/platform.env").read_text()

    def test_users_service_does_not_connect_as_mysql_root(self):
        initializer = self.compose["services"]["mysql-user-init"]
        users = self.compose["services"]["users-service"]["environment"]

        self.assertIn("USERS_DB_PASSWORD", initializer["environment"]["MYSQL_APP_PASSWORD"])
        self.assertIn("CREATE USER IF NOT EXISTS 'users_service'", initializer["command"][0])
        self.assertEqual(users["DB_USER"], "users_service")
        self.assertIn("USERS_DB_PASSWORD", users["DB_PASSWORD"])
        self.assertIn("USERS_DB_PASSWORD=", self.env_example)

    def test_existing_databases_are_migrated_before_users_starts(self):
        users = self.compose["services"]["users-service"]

        self.assertEqual(
            users["depends_on"]["mysql-user-init"]["condition"],
            "service_completed_successfully",
        )

    def test_users_reads_the_permission_catalogue_from_a_read_only_mount(self):
        users = self.compose["services"]["users-service"]
        mount = "./registry/generated/permissions.json:/etc/tpi/permissions.json:ro"

        self.assertIn(mount, users["volumes"])
        self.assertEqual(users["environment"]["USERS_PERMISSIONS_CATALOG_PATH"], "/etc/tpi/permissions.json")
        self.assertTrue((ROOT / "registry/generated/permissions.json").is_file())

    def test_users_gets_closed_rollout_modes_and_the_tup_course_origin(self):
        users = self.compose["services"]["users-service"]["environment"]

        self.assertEqual(users["MULTI_ORG_MODE"], "${MULTI_ORG_MODE:-off}")
        self.assertEqual(users["AUTHZ_MODE"], "${AUTHZ_MODE:-off}")
        self.assertEqual(users["AUTHZ_CACHE_TTL"], "${AUTHZ_CACHE_TTL:-PT60S}")
        self.assertEqual(users["AUTHZ_CACHE_STALE_GRACE"], "${AUTHZ_CACHE_STALE_GRACE:-PT5M}")
        self.assertEqual(
            users["USERS_ORGANIZATIONS_COURSE_ORIGIN_ORGANIZATION_ID"],
            "00000000-0000-4000-8000-000000000001",
        )

    def test_gateway_receives_the_organization_rollout_mode(self):
        gateway = self.compose["services"]["api-gateway"]["environment"]

        self.assertEqual(gateway["MULTI_ORG_MODE"], "${MULTI_ORG_MODE:-off}")

    def test_tup_allowlist_is_generated_for_every_registered_service(self):
        users = self.registry["platform"]["users-service"]
        self.assertIn("users.authz.read", users["offers"])

        gateway = self.compose["services"]["api-gateway"]
        self.assertTrue(any(
            source.get("path") == "registry/generated/platform.env"
            for source in gateway["env_file"]
        ))
        line = next(line for line in self.platform_env.splitlines()
                    if line.startswith("GATEWAY_ORGANIZATION_SERVICE_ALLOWLIST="))
        allowlist = json.loads(line.split("=", 1)[1])
        tup_id = "00000000-0000-4000-8000-000000000001"
        self.assertEqual(
            set(allowlist[tup_id]),
            set(self.registry["platform"]) | set(self.registry["services"]),
        )

    def test_redis_timeouts_are_explicit(self):
        self.assertIn("REDIS_CONNECT_TIMEOUT=PT2S", self.users_env)
        self.assertIn("REDIS_COMMAND_TIMEOUT=PT2S", self.users_env)

    def test_github_linking_configuration_reaches_the_service(self):
        users = self.compose["services"]["users-service"]["environment"]
        expected = {
            "GITHUB_LINK_ENABLED",
            "GITHUB_CLIENT_ID",
            "GITHUB_CLIENT_SECRET",
            "GITHUB_REDIRECT_URI",
            "GITHUB_SCOPE",
            "GITHUB_STATE_TTL",
        }

        self.assertTrue(expected.issubset(users))

    def test_totp_encryption_key_reaches_the_service_and_is_documented(self):
        users = self.compose["services"]["users-service"]["environment"]

        self.assertIn("TOTP_ENCRYPTION_KEY", users)
        self.assertIn("TOTP_ENCRYPTION_KEY=", self.env_example)
        self.assertIn("TOTP_ENCRYPTION_KEY=", (ROOT / ".env.server.example").read_text())

    def test_totp_key_is_read_from_vault_and_not_shadowed_by_the_environment(self):
        # An environment variable wins over the Config Tree file, so with Vault it must be dropped.
        overlay = (ROOT / "docker-compose.vault.yml").read_text()
        self.assertIn("TOTP_ENCRYPTION_KEY: !reset null", overlay)
        self.assertIn("secret/data/tpi/identity/totp", (ROOT / "vault/policies/identity-users.hcl").read_text())
        template = (ROOT / "vault/agent/users.hcl").read_text()
        self.assertIn("secret/data/tpi/identity/totp", template)
        self.assertIn("/run/secrets/config/totp-encryption-key", template)
        self.assertIn("tpi/identity/totp", (ROOT / "scripts/vault-seed-identity.sh").read_text())


if __name__ == "__main__":
    unittest.main()
