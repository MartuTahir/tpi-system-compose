import contextlib
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

import onboarding_from_issue as ob  # noqa: E402

BODY = """### tpi-integration.yml

```yaml
course-service:
  segment: course
  port: 8090
  team: cursos
  database: postgres
  needs: [users.profile.read]
  organization_assert:
    audiences:
      users-service: [users.profile.read]
```

### Team members for Vault (space-separated)

ana beto
"""

REGISTRY = """tailnet: tail767776.ts.net

platform:
  users-service:
    segment: users
    offers: [users.profile.read]
    account_exempt: /api/users/**

services: {}
"""


class OnboardingTest(unittest.TestCase):
    def test_extract_entry(self):
        sid, entry = ob.extract_entry(BODY)
        self.assertEqual(sid, "course-service")
        self.assertEqual(entry["port"], 8090)

    def test_extract_rejects_two_entries(self):
        body = BODY.replace("```\n\n###", "other-service:\n  segment: other\n```\n\n###")
        with self.assertRaisesRegex(ValueError, "exactly one"):
            ob.extract_entry(body)

    def test_extract_rejects_missing_block(self):
        with self.assertRaisesRegex(ValueError, "no ```yaml block"):
            ob.extract_entry("hello")

    def test_extract_rejects_bad_id(self):
        body = BODY.replace("course-service:", "Course_Service:")
        with self.assertRaisesRegex(ValueError, "invalid serviceId"):
            ob.extract_entry(body)

    def test_add_entry_to_empty_services(self):
        sid, entry = ob.extract_entry(BODY)
        text = ob.add_entry(REGISTRY, sid, entry)
        reg = yaml.safe_load(text)
        self.assertEqual(reg["services"]["course-service"]["team"], "cursos")
        self.assertTrue(text.startswith("tailnet:"))

    def test_add_entry_rejects_existing(self):
        sid, entry = ob.extract_entry(BODY)
        once = ob.add_entry(REGISTRY, sid, entry)
        with self.assertRaisesRegex(ValueError, "already registered"):
            ob.add_entry(once, sid, entry)

    def test_members(self):
        self.assertEqual(ob.extract_members(BODY), ["ana", "beto"])

    def test_pr_body_lists_server_steps(self):
        sid, entry = ob.extract_entry(BODY)
        body = ob.pr_body(sid, entry, 12, ["ana", "beto"])
        self.assertIn("Closes #12", body)
        self.assertIn("./scripts/seed-service-client-v2.sh --team cursos course-service users.profile.read", body)
        self.assertIn("./scripts/vault-onboard-team.sh cursos ana beto", body)
        self.assertIn("docker compose up -d", body)
        self.assertIn("./scripts/verify-onboarding.sh course-service course", body)
        self.assertIn("step 2 uses `--legacy-print`", body)

    def test_pr_body_omits_legacy_print_note_without_needs(self):
        body_text = BODY.replace("  needs: [users.profile.read]\n", "")
        sid, entry = ob.extract_entry(body_text)
        body = ob.pr_body(sid, entry, 12, [])
        self.assertNotIn("seed-service-client-v2.sh", body)
        self.assertNotIn("legacy-print", body)


FILE_YAML = """course-service:
  segment: course
  port: 8090
  team: cursos
  database: postgres
  needs: [users.profile.read]
  organization_assert:
    audiences:
      users-service: [users.profile.read]
"""

REGISTRY_OK = """platform:
  users-service:
    segment: users
    offers: [users.profile.read]
    account_exempt: /api/users/**

services: {}
"""


class FileModeTest(unittest.TestCase):
    """The local runner (scripts/onboard-local.sh) feeds the extractor the skill's file."""

    def test_entry_from_yaml(self):
        sid, entry = ob.entry_from_yaml(FILE_YAML)
        self.assertEqual(sid, "course-service")
        self.assertEqual(entry["database"], "postgres")

    def test_entry_from_yaml_rejects_two_entries(self):
        with self.assertRaisesRegex(ValueError, "exactly one"):
            ob.entry_from_yaml(FILE_YAML + "other-service:\n  segment: other\n")

    def test_entry_from_yaml_rejects_bad_id(self):
        with self.assertRaisesRegex(ValueError, "invalid serviceId"):
            ob.entry_from_yaml("Course_Service:\n  segment: course\n")

    def test_pr_body_without_issue_has_no_closes(self):
        sid, entry = ob.entry_from_yaml(FILE_YAML)
        body = ob.pr_body(sid, entry, 0, [])
        self.assertNotIn("Closes #", body)
        self.assertIn("## Server steps", body)

    def test_cli_file_mode_writes_registry_and_body(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "registry").mkdir()
            (root / "registry/services.yml").write_text(REGISTRY_OK)
            yml = root / "tpi-integration.yml"
            yml.write_text(FILE_YAML)
            body = root / "pr-body.md"
            os.environ["PR_BODY_FILE"] = str(body)
            self.addCleanup(os.environ.pop, "PR_BODY_FILE", None)
            with contextlib.redirect_stdout(io.StringIO()):
                rc = ob.main(["--file", str(yml), "--members", "ana beto", "--root", str(root)])
            self.assertEqual(rc, 0)
            self.assertIn("course-service", (root / "registry/services.yml").read_text())
            self.assertIn("vault-onboard-team.sh cursos ana beto", body.read_text())

    def test_cli_dry_run_writes_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "registry").mkdir()
            (root / "registry/services.yml").write_text(REGISTRY_OK)
            yml = root / "tpi-integration.yml"
            yml.write_text(FILE_YAML)
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                rc = ob.main(["--file", str(yml), "--dry-run", "--root", str(root)])
            self.assertEqual(rc, 0)
            self.assertIn("would add course-service", out.getvalue())
            self.assertEqual((root / "registry/services.yml").read_text(), REGISTRY_OK)


if __name__ == "__main__":
    unittest.main()
