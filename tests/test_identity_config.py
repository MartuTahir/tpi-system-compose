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

    def test_users_defaults_authz_and_multi_org_modes_on(self):
        users = self.compose["services"]["users-service"]["environment"]

        self.assertEqual(users["MULTI_ORG_MODE"], "${MULTI_ORG_MODE:-on}")
        self.assertEqual(users["AUTHZ_MODE"], "${AUTHZ_MODE:-on}")
        self.assertIn("MULTI_ORG_MODE=on", self.env_example)
        self.assertIn("MULTI_ORG_MODE=on", (ROOT / ".env.server.example").read_text())
        self.assertIn("AUTHZ_MODE=on", self.env_example)
        self.assertIn("AUTHZ_MODE=on", (ROOT / ".env.server.example").read_text())
        self.assertEqual(users["AUTHZ_CACHE_TTL"], "${AUTHZ_CACHE_TTL:-PT60S}")
        self.assertEqual(users["AUTHZ_CACHE_STALE_GRACE"], "${AUTHZ_CACHE_STALE_GRACE:-PT5M}")
        self.assertNotIn("COURSE_ORIGIN_ORGANIZATION_ID", users)
        self.assertEqual(users["TUP_ADMIN_BOOTSTRAP_EMAIL"], "${TUP_ADMIN_BOOTSTRAP_EMAIL:-}")
        self.assertEqual(users["TUP_ADMIN_BOOTSTRAP_PASSWORD"], "${TUP_ADMIN_BOOTSTRAP_PASSWORD:-}")
        self.assertIn("TUP_ADMIN_BOOTSTRAP_PASSWORD=", self.env_example)
        self.assertIn("TUP_ADMIN_BOOTSTRAP_PASSWORD=", (ROOT / ".env.server.example").read_text())

    def test_gateway_uses_only_its_supported_organization_configuration(self):
        gateway = self.compose["services"]["api-gateway"]["environment"]

        self.assertNotIn("MULTI_ORG_MODE", gateway)

    def test_active_organizations_use_the_default_service_matrix(self):
        users = self.registry["platform"]["users-service"]
        self.assertIn("users.authz.read", users["offers"])

        gateway = self.compose["services"]["api-gateway"]
        self.assertTrue(any(
            source.get("path") == "registry/generated/platform.env"
            for source in gateway["env_file"]
        ))
        self.assertNotIn("GATEWAY_TUP_ORGANIZATION_ID", self.platform_env)
        # The registry never hard-codes an organization UUID: every organization uses the default matrix.
        self.assertNotIn("00000000-0000-4000-8000-000000000001", self.platform_env)
        line = next(line for line in self.platform_env.splitlines()
                    if line.startswith("SPRING_APPLICATION_JSON="))
        organizations = json.loads(line.split("=", 1)[1])["gateway"]["organizations"]
        self.assertNotIn("enabled-services", organizations)
        entries = {**self.registry["platform"], **self.registry["services"]}
        expected = [entries[service]["segment"]
                    for service in self.registry["default_organization_services"]]
        self.assertEqual(organizations["default-enabled-services"], expected)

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

    def test_privacy_keys_reach_the_service_and_are_read_from_vault(self):
        users = self.compose["services"]["users-service"]["environment"]
        overlay = (ROOT / "docker-compose.vault.yml").read_text()
        template = (ROOT / "vault/agent/users.hcl").read_text()
        for name in ("PRIVACY_SEAL_KEY", "PRIVACY_LEGAJO_PEPPER"):
            self.assertIn(name, users)
            self.assertIn(f"{name}=", self.env_example)
            self.assertIn(f"{name}=", (ROOT / ".env.server.example").read_text())
            self.assertIn(f"{name}: !reset null", overlay)
        self.assertIn("secret/data/tpi/identity/privacy", (ROOT / "vault/policies/identity-users.hcl").read_text())
        self.assertIn("/run/secrets/config/privacy-seal-key", template)
        self.assertIn("/run/secrets/config/privacy-legajo-pepper", template)

    def test_the_platform_mysql_trusts_function_creators_for_flyway_triggers(self):
        command = self.compose["services"]["mysql"]["command"]
        self.assertIn("--log-bin-trust-function-creators=1", command)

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
