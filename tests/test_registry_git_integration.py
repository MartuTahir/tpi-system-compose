"""The Git integration catalogue: one institution-scoped scope and permission."""

import json
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
OLD_SCOPE = "backoffice.git.global-repository.read"
NEW_SCOPE = "backoffice.git.organization-repository.read"


class GitIntegrationRegistryTest(unittest.TestCase):
    def setUp(self):
        self.registry = yaml.safe_load((ROOT / "registry/services.yml").read_text(encoding="utf-8"))

    def test_person_permission_is_organization_scoped_and_defaults_to_admin(self):
        permissions = self.registry["services"]["backoffice-service"]["permissions"]
        git_write = next(item for item in permissions if item["code"] == "backoffice.git.write")

        self.assertEqual(git_write["scope"], "organization")
        self.assertEqual(git_write["default_packs"], ["ADMIN"])
        self.assertIn("organización", git_write["description"])
        self.assertIn("organization", git_write["description_en"])

    def test_the_old_scope_is_absent_from_every_offer_and_need(self):
        for entry in [*self.registry["platform"].values(), *self.registry["services"].values()]:
            self.assertNotIn(OLD_SCOPE, (entry or {}).get("offers") or [])
            self.assertNotIn(OLD_SCOPE, (entry or {}).get("needs") or [])

    def test_backoffice_offers_the_new_scope_to_practicos(self):
        services = self.registry["services"]

        self.assertIn(NEW_SCOPE, services["backoffice-service"]["offers"])
        self.assertIn(NEW_SCOPE, services["practical-challenge-service"]["needs"])

    def test_generated_catalogues_carry_the_new_scope(self):
        platform_env = (ROOT / "registry/generated/platform.env").read_text(encoding="utf-8")
        clients = (ROOT / "registry/generated/clients.txt").read_text(encoding="utf-8")

        self.assertIn(f"{NEW_SCOPE}:backoffice-service", platform_env)
        self.assertNotIn(OLD_SCOPE, platform_env)
        self.assertNotIn(OLD_SCOPE, clients)
        practical = next(line for line in clients.splitlines()
                         if line.startswith("practical-challenge-service "))
        self.assertIn(NEW_SCOPE, practical.split(" ", 2)[2].split(","))

    def test_generated_permission_entry_is_organization_scoped(self):
        catalogue = json.loads((ROOT / "registry/generated/permissions.json").read_text(encoding="utf-8"))
        git_write = next(item for item in catalogue["permissions"] if item["code"] == "backoffice.git.write")

        self.assertEqual(git_write["scope"], "organization")
        self.assertEqual(git_write["default_packs"], ["ADMIN"])
        self.assertEqual(git_write["service"], "backoffice-service")

    def test_no_generated_output_carries_the_old_scope(self):
        paths = [*(ROOT / "registry/generated").iterdir(), ROOT / ".env.example"]
        for path in paths:
            if path.is_file():
                self.assertNotIn(OLD_SCOPE, path.read_text(encoding="utf-8"), path.name)

    def test_generated_translation_matches_the_registry_description(self):
        permissions = self.registry["services"]["backoffice-service"]["permissions"]
        git_write = next(item for item in permissions if item["code"] == "backoffice.git.write")
        translations = json.loads(
            (ROOT / "registry/generated/permissions.i18n.json").read_text(encoding="utf-8"))
        generated = next(item for item in translations["permissions"] if item["code"] == "backoffice.git.write")

        self.assertEqual(generated["description_en"], git_write["description_en"])


if __name__ == "__main__":
    unittest.main()
