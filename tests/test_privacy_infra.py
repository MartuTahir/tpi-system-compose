import base64
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parent.parent
SECRET_PATH = "secret/data/tpi/identity/privacy"
KEYS = {
    "privacy-seal-key": ("PRIVACY_SEAL_KEY", "seal_key"),
    "privacy-legajo-pepper": ("PRIVACY_LEGAJO_PEPPER", "legajo_pepper"),
}


class ComposeLoader(yaml.SafeLoader):
    """Compose merge tags (!reset, !override) carry no value we assert on."""


ComposeLoader.add_multi_constructor("!", lambda loader, suffix, node: None)


def agent_templates():
    """The `template { ... }` blocks of the users Agent, as {destination: block-attributes}."""
    text = (ROOT / "vault/agent/users.hcl").read_text()
    blocks = re.findall(r"^template \{\n(.*?)^\}", text, re.M | re.S)
    out = {}
    for block in blocks:
        attrs = dict(re.findall(r'^\s*(\w+)\s*=\s*(.+?)\s*$', block, re.M))
        out[attrs["destination"].strip('"')] = attrs
    return out


class PrivacyVaultTest(unittest.TestCase):
    def test_each_key_has_its_own_template_reading_the_exact_field_of_the_one_record(self):
        templates = agent_templates()
        for name, (_, field) in KEYS.items():
            attrs = templates[f"/run/secrets/config/{name}"]
            self.assertEqual(
                attrs["contents"],
                '"{{ with secret \\"' + SECRET_PATH + '\\" }}{{ .Data.data.' + field + ' }}{{ end }}"',
            )
            self.assertEqual(attrs["error_on_missing_key"], "true")
            self.assertEqual(attrs["perms"], '"0444"')

    def test_the_policy_grants_read_only_on_exactly_that_path(self):
        policy = (ROOT / "vault/policies/identity-users.hcl").read_text()
        self.assertRegex(policy, r'path "' + re.escape(SECRET_PATH) + r'"\s*\{ capabilities = \["read"\] \}')

    def test_the_agent_healthcheck_refuses_missing_or_short_keys(self):
        overlay = yaml.load((ROOT / "docker-compose.vault.yml").read_text(), Loader=ComposeLoader)
        test = overlay["services"]["vault-agent-users"]["healthcheck"]["test"]
        script = test[1]
        self.assertEqual(test[0], "CMD-SHELL")
        for name in KEYS:
            self.assertIn(name, script)
        self.assertIn("-ge 44", script)  # base64 of 32 bytes
        self.assertIn("vault-seed-identity.sh", script)

    def test_the_overlay_drops_the_environment_copies_so_the_config_tree_is_read(self):
        overlay = (ROOT / "docker-compose.vault.yml").read_text()
        for env_name, _ in KEYS.values():
            self.assertIn(f"{env_name}: !reset null", overlay)

    def test_the_seed_writes_both_fields_in_one_put_and_never_overwrites(self):
        seed = (ROOT / "scripts/vault-seed-identity.sh").read_text()
        self.assertIn("if exists tpi/identity/privacy; then kept identity/privacy; else", seed)
        self.assertEqual(seed.count("tpi/identity/privacy -"), 1)
        self.assertIn('"seal_key":"%s","legajo_pepper":"%s"', seed)


class PrivacyKeysComposeTest(unittest.TestCase):
    def test_the_base_compose_does_not_pass_the_keys(self):
        base = yaml.safe_load((ROOT / "docker-compose.yml").read_text())
        users = base["services"]["users-service"]["environment"]
        for env_name, _ in KEYS.values():
            self.assertNotIn(env_name, users)

    def test_the_opt_in_overlay_requires_both_keys(self):
        overlay = yaml.safe_load((ROOT / "docker-compose.privacy.yml").read_text())
        users = overlay["services"]["users-service"]["environment"]
        for env_name, _ in KEYS.values():
            self.assertRegex(users[env_name], r"^\$\{" + env_name + r":\?missing ")

    def test_both_env_examples_declare_the_keys_empty(self):
        for name in (".env.example", ".env.server.example"):
            text = (ROOT / name).read_text()
            for env_name, _ in KEYS.values():
                self.assertRegex(text, rf"(?m)^{env_name}=$")


@unittest.skipUnless(shutil.which("bash") and shutil.which("openssl"), "bash and openssl needed")
class PrivacyKeysScriptTest(unittest.TestCase):
    script = (ROOT / "scripts/privacy-keys.sh").as_posix()

    def run_script(self, *args):
        return subprocess.run(["bash", self.script, *args], capture_output=True, text=True, timeout=30)

    def env_file(self, content):
        tmp = tempfile.NamedTemporaryFile("w", suffix=".env", delete=False, newline="\n")
        tmp.write(content)
        tmp.close()
        self.addCleanup(Path(tmp.name).unlink)
        return Path(tmp.name).as_posix()

    def test_generate_prints_two_distinct_keys_of_32_bytes(self):
        result = self.run_script("generate")
        self.assertEqual(result.returncode, 0, result.stderr)
        values = dict(line.split("=", 1) for line in result.stdout.splitlines())
        self.assertEqual(set(values), {"PRIVACY_SEAL_KEY", "PRIVACY_LEGAJO_PEPPER"})
        self.assertNotEqual(values["PRIVACY_SEAL_KEY"], values["PRIVACY_LEGAJO_PEPPER"])
        for value in values.values():
            self.assertEqual(len(base64.b64decode(value, validate=True)), 32)

    def test_check_accepts_generated_keys(self):
        generated = self.run_script("generate").stdout
        self.assertEqual(self.run_script("check", self.env_file(generated)).returncode, 0)

    def test_check_rejects_an_empty_key(self):
        good = self.run_script("generate").stdout.splitlines()[1]
        result = self.run_script("check", self.env_file(f"PRIVACY_SEAL_KEY=\n{good}\n"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("PRIVACY_SEAL_KEY is empty", result.stderr)

    def test_check_rejects_a_missing_key(self):
        good = self.run_script("generate").stdout.splitlines()[0]
        result = self.run_script("check", self.env_file(good + "\n"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("PRIVACY_LEGAJO_PEPPER is empty", result.stderr)

    def test_check_rejects_a_short_key(self):
        short = base64.b64encode(b"x" * 16).decode()
        good = self.run_script("generate").stdout.splitlines()[1]
        result = self.run_script("check", self.env_file(f"PRIVACY_SEAL_KEY={short}\n{good}\n"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("at least 32 bytes", result.stderr)


class PrivacyStorageTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.buckets = yaml.safe_load((ROOT / "registry/storage.yml").read_text())["buckets"]
        cls.docs = (ROOT / "docs/storage.md").read_text()

    @staticmethod
    def mib(quota):
        value, unit = re.match(r"^(\d+)(MiB|GiB)$", quota).groups()
        return int(value) * (1024 if unit == "GiB" else 1)

    def test_the_three_buckets_belong_to_users_service(self):
        for name in ("users-privacy-exports", "users-privacy-evidence", "users-privacy-ledger"):
            self.assertEqual(self.buckets[name]["owner"], "users-service")

    def test_the_ledger_is_the_largest_privacy_bucket(self):
        quota = {name: self.mib(self.buckets[name]["quota"]) for name in self.buckets}
        self.assertGreater(quota["users-privacy-ledger"], quota["users-privacy-exports"])
        self.assertGreater(quota["users-privacy-ledger"], quota["users-privacy-evidence"])

    def test_the_quotas_fit_the_20g_layout(self):
        total = sum(self.mib(spec["quota"]) for spec in self.buckets.values())
        self.assertLessEqual(total, 20 * 1024)

    def test_expiry_is_documented_for_exports_and_evidence(self):
        self.assertIn('"Prefix": ""}, "Expiration": {"Days": 7}', self.docs)
        self.assertIn('"Prefix": "pending/"}, "Expiration": {"Days": 1}', self.docs)
        self.assertIn("ExportCleanupJob", self.docs)

    def test_the_same_node_risk_of_the_ledger_is_documented(self):
        self.assertIn("same node and disk as MySQL", self.docs)
        self.assertIn("backup outside this node", self.docs)


class PrivacyPermissionsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        registry = yaml.safe_load((ROOT / "registry/services.yml").read_text())
        cls.perms = {p["code"]: p for p in registry["platform"]["users-service"]["permissions"]}

    def test_retention_write_and_privacy_profile_write_do_not_overlap(self):
        retention = self.perms["users.retention.write"]
        profile = self.perms["users.privacy-profile.write"]
        for key in ("description", "description_en"):
            self.assertNotEqual(retention[key], profile[key])
        self.assertNotIn("perfil de privacidad y", retention["description"])
        self.assertIn("sin tocar su perfil de privacidad", retention["description"])
        self.assertIn("without touching its privacy profile", retention["description_en"])
        self.assertIn("únicamente el perfil de privacidad", profile["description"])
        self.assertIn("Edit only", profile["description_en"])

    def test_platform_viewer_only_defaults_on_read_actions(self):
        for code, perm in self.perms.items():
            if "PLATFORM_VIEWER" in perm.get("default_packs", []):
                self.assertEqual(code.split(".")[2], "read", code)

    def test_every_new_third_action_has_a_reason(self):
        for code, perm in self.perms.items():
            if code.split(".")[2] not in ("read", "write"):
                self.assertTrue(perm.get("reason", "").strip(), code)


class PrivacyMysqlTest(unittest.TestCase):
    def test_the_platform_mysql_trusts_function_creators_for_flyway_triggers(self):
        compose = yaml.safe_load((ROOT / "docker-compose.yml").read_text())
        self.assertIn("--log-bin-trust-function-creators=1", compose["services"]["mysql"]["command"])


if __name__ == "__main__":
    unittest.main()
