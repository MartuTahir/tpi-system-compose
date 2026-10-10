import hashlib
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
JAR = ROOT / "team" / "agent" / "variant-agent.jar"
CHECKSUM = ROOT / "team" / "agent" / "variant-agent.jar.sha256"


class VariantAgentDistributionTest(unittest.TestCase):
    def test_bundled_agent_matches_its_sha256(self):
        self.assertTrue(JAR.is_file(), "build and commit team/agent/variant-agent.jar")
        expected = CHECKSUM.read_text().split()[0]
        self.assertRegex(expected, r"^[0-9a-f]{64}$")
        self.assertEqual(hashlib.sha256(JAR.read_bytes()).hexdigest(), expected)

    def test_bundled_agent_has_a_premain_manifest(self):
        with zipfile.ZipFile(JAR) as archive:
            manifest = archive.read("META-INF/MANIFEST.MF").decode("utf-8")
        self.assertIn("Premain-Class: org.tpi.variant.Agent", manifest)
        self.assertIn("Can-Retransform-Classes: true", manifest)


if __name__ == "__main__":
    unittest.main()
