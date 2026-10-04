import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REFS = ROOT / "skills" / "integrate-micro-gateway" / "references"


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


if __name__ == "__main__":
    unittest.main()
