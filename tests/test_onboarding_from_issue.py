import sys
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


if __name__ == "__main__":
    unittest.main()
