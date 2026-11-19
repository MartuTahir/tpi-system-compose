import subprocess
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent


class AuthzModeVerificationTest(unittest.TestCase):
    def test_onboarding_verifier_requires_authz_mode_on(self):
        result = subprocess.run(
            ["bash", str(ROOT / "tests/shell/verify-onboarding-authz-test.sh")],
            capture_output=True,
            text=True,
            check=False,
        )

        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
