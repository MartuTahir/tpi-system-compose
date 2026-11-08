import base64
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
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


def healthcheck_test():
    overlay = yaml.load((ROOT / "docker-compose.vault.yml").read_text(), Loader=ComposeLoader)
    return overlay["services"]["vault-agent-users"]["healthcheck"]["test"]


def b64(n):
    return base64.b64encode(bytes(range(n))).decode()


@unittest.skipUnless(shutil.which("bash") and shutil.which("base64"), "bash and base64 needed")
class AgentHealthcheckBehaviourTest(unittest.TestCase):
    """Runs the real healthcheck script against a directory standing in for /run/secrets."""

    def run_check(self, seal, pepper):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp)
        (tmp / "config").mkdir()
        (tmp / "jwks").mkdir()
        for rel in ("config/db-password", "config/admin-bootstrap-password", "jwt-private.pem", "jwks/dev.pem"):
            (tmp / rel).write_text("x")
        for name, value in (("privacy-seal-key", seal), ("privacy-legajo-pepper", pepper)):
            if value is not None:
                (tmp / "config" / name).write_text(value, newline="")
        script = healthcheck_test()[1].replace("$$", "$").replace("/run/secrets", tmp.as_posix())
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=30)

    def test_two_valid_32_byte_keys_pass_silently(self):
        result = self.run_check(b64(32), base64.b64encode(b"\xff" * 32).decode())
        self.assertEqual((result.returncode, result.stderr), (0, ""))

    def test_a_missing_file_fails_with_our_message_and_no_shell_error(self):
        result = self.run_check(b64(32), None)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr.count("\n"), 1, result.stderr)
        self.assertIn("privacy key privacy-legajo-pepper missing or not base64 of exactly 32 bytes", result.stderr)
        self.assertNotIn("No such file", result.stderr)

    def test_a_wrong_length_fails_even_when_it_is_valid_base64(self):
        for bad in (b64(16), b64(33), b64(48), "a" * 44):  # 44 characters decode to 33 bytes
            with self.subTest(bad=bad):
                self.assertEqual(self.run_check(bad, b64(32)).returncode, 1)

    def test_text_that_is_not_base64_fails(self):
        for bad in ("!" * 44, "not a key, but it is forty-four chars!!!!", ""):
            with self.subTest(bad=bad):
                self.assertEqual(self.run_check(b64(32), bad).returncode, 1)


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

    def test_the_agent_healthcheck_names_both_keys_and_the_seed_script(self):
        test = healthcheck_test()
        self.assertEqual(test[0], "CMD-SHELL")
        for name in KEYS:
            self.assertIn(name, test[1])
        self.assertIn("vault-seed-identity.sh", test[1])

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


@unittest.skipUnless(shutil.which("bash") and shutil.which("python3"), "bash and python3 needed")
class PrivacyKeysGuardTest(unittest.TestCase):
    """`guard` reads `docker compose config --format json`; a stub docker prints a canned project."""

    script = (ROOT / "scripts/privacy-keys.sh").as_posix()

    def run_guard(self, users):
        import json
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp)
        (tmp / "project.json").write_text(json.dumps({"services": {"users-service": users}}))
        stub = tmp / "docker"
        stub.write_text(f'#!/bin/sh\ncat "{(tmp / "project.json").as_posix()}"\n', newline="\n")
        stub.chmod(0o755)
        env = {**os.environ, "PATH": f"{tmp.as_posix()}:{os.environ['PATH']}"}
        return subprocess.run(["bash", self.script, "guard"], capture_output=True, text=True, timeout=30, env=env)

    def test_passes_when_the_privacy_overlay_gives_both_keys(self):
        result = self.run_guard({"environment": {"PRIVACY_SEAL_KEY": "a", "PRIVACY_LEGAJO_PEPPER": "b"}})
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_passes_when_users_service_waits_on_the_vault_agent(self):
        result = self.run_guard({"environment": {}, "depends_on": {"vault-agent-users": {"condition": "service_healthy"}}})
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_fails_when_neither_the_overlay_nor_vault_is_loaded(self):
        result = self.run_guard({"environment": {"SPRING_PROFILES_ACTIVE": "x"}})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("docker-compose.privacy.yml", result.stderr)

    def test_fails_when_only_one_key_is_present_or_one_is_empty(self):
        for env in ({"PRIVACY_SEAL_KEY": "a"}, {"PRIVACY_SEAL_KEY": "a", "PRIVACY_LEGAJO_PEPPER": ""}):
            with self.subTest(env=env):
                self.assertNotEqual(self.run_guard({"environment": env}).returncode, 0)


class PrivacyKeysDocsTest(unittest.TestCase):
    def test_the_without_vault_section_has_the_real_compose_command(self):
        text = (ROOT / "docs/privacy-keys.md").read_text()
        section = text.split("## Without Vault")[1].split("## With Vault")[0]
        for block in re.findall(r"```bash\n(.*?)```", section, re.S):
            self.assertTrue(block.strip(), "empty bash block")
        self.assertIn("docker compose -f docker-compose.yml -f docker-compose.privacy.yml config", section)
        self.assertIn("scripts/privacy-keys.sh guard", section)

    def test_the_readme_says_the_overlay_is_not_optional_for_a_privacy_image(self):
        readme = (ROOT / "README.md").read_text()
        self.assertIn("docker-compose.privacy.yml", readme)
        self.assertIn("privacy-keys.sh guard", readme)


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

    def test_expiry_is_declared_in_the_registry_and_documented_with_the_same_values(self):
        self.assertEqual(self.buckets["users-privacy-exports"]["expire"], {"prefix": "", "days": 7})
        self.assertEqual(self.buckets["users-privacy-evidence"]["expire"], {"prefix": "pending/", "days": 1})
        self.assertNotIn("expire", self.buckets["users-privacy-ledger"])
        self.assertIn('"Filter": {"Prefix": ""}, "Expiration": {"Days": 7}', self.docs)
        self.assertIn('"Filter": {"Prefix": "pending/"}, "Expiration": {"Days": 1}', self.docs)
        self.assertIn("ExportCleanupJob", self.docs)

    def test_the_documented_lifecycle_files_are_the_ones_the_commands_read(self):
        written = set(re.findall(r"cat > (/tmp/lifecycle-[\w.-]+\.json)", self.docs))
        self.assertEqual(written, {"/tmp/lifecycle-users-privacy-exports.json",
                                   "/tmp/lifecycle-users-privacy-evidence.json"})
        self.assertIn("-v /tmp/lifecycle-$bucket.json:/lifecycle.json:ro", self.docs)
        self.assertIn("get-bucket-lifecycle-configuration", self.docs)
        self.assertNotIn("/tmp/lifecycle-exports.json", self.docs)

    def test_the_plan_carries_the_expiry_for_the_provisioning_scripts(self):
        import storage_plan
        lines = storage_plan.plan({"buckets": self.buckets})
        self.assertIn("expire users-privacy-exports - 7", lines)
        self.assertIn("expire users-privacy-evidence pending/ 1", lines)
        self.assertEqual(sum(line.startswith("expire ") for line in lines), 2)

    def test_the_privacy_quotas_use_units_garage_and_the_plan_accept(self):
        import storage_plan
        for name in ("users-privacy-exports", "users-privacy-evidence", "users-privacy-ledger"):
            self.assertRegex(self.buckets[name]["quota"], storage_plan.QUOTA)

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
