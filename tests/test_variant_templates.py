import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REFS = ROOT / "skills" / "integrate-micro-gateway" / "references"
# Retired skill name, split so this file keeps no grep-visible reference to it.
RETIRED_SKILL = "levantar" + "-variante"
VARIANT_SKILL = ROOT / "skills" / "levantar-segunda-instancia" / "SKILL.md"
OLD_VARIANT_SKILL = ROOT / "skills" / RETIRED_SKILL / "SKILL.md"


class VariantTemplatesTest(unittest.TestCase):
    def test_http_client_forwards_the_variant_header(self):
        text = (REFS / "HttpClientConfig.java").read_text()
        self.assertIn('copy(incoming, request, "X-Tpi-Variant");', text)

    def test_the_group_guard_exists_and_names_the_suffix(self):
        text = (REFS / "VariantGroupGuard.java").read_text()
        self.assertIn("APP_VARIANT_GROUP_SUFFIX", text)
        self.assertIn("spring.kafka.consumer.group-id", text)
        self.assertIn("IllegalStateException", text)

    def test_the_contract_mentions_the_header(self):
        self.assertIn("X-Tpi-Variant", (REFS / "header-contract.md").read_text())

    def test_the_skill_lists_the_guard(self):
        self.assertIn("VariantGroupGuard", (ROOT / "skills" / "integrate-micro-gateway" / "SKILL.md").read_text())


class SecondInstanceSkillTest(unittest.TestCase):
    def setUp(self):
        self.text = VARIANT_SKILL.read_text()

    def test_the_skill_file_and_its_frontmatter_use_the_new_name(self):
        self.assertTrue(VARIANT_SKILL.is_file())
        self.assertTrue(self.text.startswith("---\n"))
        self.assertIn("\nname: levantar-segunda-instancia\n", self.text)

    def test_the_skill_covers_the_whole_flow(self):
        for needle in ("variant_suggest_name", "front-variant.sh", "verify.sh", "up.sh", "--down"):
            self.assertIn(needle, self.text)

    def test_the_skill_has_no_allowlist_step(self):
        lowered = self.text.lower()
        self.assertNotIn("allowlist", lowered)
        self.assertNotIn("identity", lowered)
        self.assertNotIn("GATEWAY_VARIANTS_HINTS", self.text)

    def test_the_skill_keeps_every_key_out_of_the_output(self):
        self.assertIn("never print", self.text)
        self.assertNotIn("tsk" "ey", self.text.lower())

    def test_the_renamed_skill_is_the_only_one(self):
        self.assertFalse(OLD_VARIANT_SKILL.exists())


class VariantCopyTest(unittest.TestCase):
    # The gateway selects any hint an instance declares when GATEWAY_VARIANTS_HINTS=*, so no file may
    # keep sending the dev to an admin for a list entry, and none may point at the old skill.
    LIVE_FILES = (
        "docs/variants.md",
        "docs/onboarding.md",
        "config/api-gateway.env",
        "team/up.sh",
        "team/verify.sh",
        "team/.env.example",
        "skills/levantar-micro/SKILL.md",
        "skills/levantar-segunda-instancia/SKILL.md",
    )

    def test_no_live_file_points_at_the_old_skill(self):
        for relative in self.LIVE_FILES:
            self.assertNotIn(RETIRED_SKILL, (ROOT / relative).read_text(), relative)

    def test_no_live_file_sends_the_dev_to_an_admin_for_the_hint(self):
        for relative in self.LIVE_FILES:
            lowered = (ROOT / relative).read_text().lower()
            self.assertNotIn("ask identity to add", lowered, relative)
            self.assertNotIn("gateway allowlist", lowered, relative)

    def test_the_gateway_scripts_name_the_switch_and_the_star(self):
        for relative in ("team/up.sh", "team/verify.sh"):
            text = (ROOT / relative).read_text()
            self.assertIn("GATEWAY_VARIANTS_HINTS", text, relative)
            self.assertIn("set it to * to let any declared hint select", text, relative)


class MigrationCopyTest(unittest.TestCase):
    # The template applies the micro's migrations when it does not embed Flyway: both skills say so.
    def test_the_skills_document_the_automatic_migrations(self):
        for relative in ("skills/levantar-micro/SKILL.md", "skills/levantar-segunda-instancia/SKILL.md"):
            text = (ROOT / relative).read_text()
            self.assertIn("MIGRATIONS", text, relative)

    def test_databases_explains_the_rule_and_the_switches(self):
        text = (ROOT / "docs" / "databases.md").read_text()
        for needle in ("MIGRATIONS=auto", "MIGRATIONS=off", "MIGRATIONS_DIR", "flyway_schema_history"):
            self.assertIn(needle, text)


class AuthzTemplateTest(unittest.TestCase):
    def test_team_template_defaults_authz_mode_to_on(self):
        compose = (ROOT / "team" / "docker-compose.yml").read_text()
        env_example = (ROOT / "team" / ".env.example").read_text()

        self.assertIn("AUTHZ_MODE: ${AUTHZ_MODE:-on}", compose)
        self.assertIn("AUTHZ_MODE=on", env_example)

    def test_team_verify_requires_authz_mode_on_and_documents_image_requirement(self):
        verify = (ROOT / "team" / "verify.sh").read_text()
        skill = (ROOT / "skills" / "levantar-micro" / "SKILL.md").read_text()

        self.assertIn("runs with AUTHZ_MODE=on", verify)
        self.assertIn("set AUTHZ_MODE=on", verify)
        self.assertIn("compatible authz starter", skill)


class MultiOrgTemplateTest(unittest.TestCase):
    def test_team_template_defaults_multi_org_mode_to_on(self):
        compose = (ROOT / "team" / "docker-compose.yml").read_text()
        env_example = (ROOT / "team" / ".env.example").read_text()

        self.assertIn("MULTI_ORG_MODE: ${MULTI_ORG_MODE:-on}", compose)
        self.assertIn("MULTI_ORG_MODE=on", env_example)

    def test_team_verify_requires_multi_org_mode_on(self):
        verify = (ROOT / "team" / "verify.sh").read_text()
        skill = (ROOT / "skills" / "levantar-micro" / "SKILL.md").read_text()

        self.assertIn("runs with MULTI_ORG_MODE=on", verify)
        self.assertIn("set MULTI_ORG_MODE=on", verify)
        self.assertIn("Keep `MULTI_ORG_MODE=on`", skill)


if __name__ == "__main__":
    unittest.main()
