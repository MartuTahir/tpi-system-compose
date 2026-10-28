import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import vault_env as ve  # noqa: E402


def run(*argv):
    out, err = io.StringIO(), io.StringIO()
    with redirect_stdout(out), redirect_stderr(err):
        rc = ve.main(list(argv))
    return rc, out.getvalue(), err.getvalue()


class VaultEnvTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, name, text):
        p = self.dir / name
        p.write_text(text, encoding="utf-8")
        return str(p)

    def test_dotenv_handles_comments_quotes_and_export(self):
        env = ve.parse_dotenv("# c\n\nexport A=1\nB='two words'\nC=\"x=y\"\nD=v # note\n")
        self.assertEqual(env, {"A": "1", "B": "two words", "C": "x=y", "D": "v"})

    def test_compose_map_uses_entry_names_and_only_secrets(self):
        compose = self.write("c.yml", "services:\n  app:\n    environment:\n"
                             "      DB_PASSWORD: ${PG_PASSWORD:?missing}\n"
                             "      APP_CLIENT_SECRET: ${APP_SECRET}\n"
                             "      AUTHZ_MODE: ${AUTHZ_MODE:-off}\n"
                             "      LITERAL: plain\n")
        dotenv = self.write(".env", "PG_PASSWORD=p\nAPP_SECRET=s\nAUTHZ_MODE=on\n")
        self.assertEqual(ve.compose_map(compose, "app", dotenv, False),
                         {"DB_PASSWORD": "p", "APP_CLIENT_SECRET": "s"})
        self.assertEqual(ve.compose_map(compose, "app", dotenv, True)["AUTHZ_MODE"], "on")

    def test_merge_keeps_other_keys_and_writes_nothing_when_unchanged(self):
        current = self.write("cur.json", json.dumps({"data": {"data": {"A": "1", "B": "2"}, "metadata": {}}}))
        same = self.write("same.json", json.dumps({"A": "1"}))
        rc, out, err = run("merge", current, same)
        self.assertEqual((rc, out), (0, ""))
        changed = self.write("new.json", json.dumps({"A": "9"}))
        rc, out, err = run("merge", current, changed)
        self.assertEqual(json.loads(out), {"A": "9", "B": "2"})
        self.assertNotIn("9", err)  # a summary names keys, never values

    def test_merge_replace_drops_missing_keys(self):
        current = self.write("cur.json", json.dumps({"A": "1", "B": "2"}))
        new = self.write("new.json", json.dumps({"A": "1"}))
        rc, out, err = run("merge", current, new, "--replace")
        self.assertEqual(json.loads(out), {"A": "1"})
        self.assertIn("removed: B", err)

    def test_merge_into_missing_path_always_writes(self):
        rc, out, _ = run("merge", self.write("empty", ""), self.write("new.json", "{}"))
        self.assertEqual(out, "{}")

    def test_compare_reads_rendered_properties_without_printing_values(self):
        expected = self.write("exp.json", json.dumps({"A": "s3cr3t", "B": "x"}))
        rendered = self.write("app.env", "# header\nA=s3cr3t\nB=y\nspring.extra=z\n")
        rc, out, _ = run("compare", expected, rendered, "--actual-format", "properties")
        self.assertEqual(rc, 1)
        self.assertIn("ok       A", out)
        self.assertIn("DIFFERS  B", out)
        self.assertNotIn("s3cr3t", out)


if __name__ == "__main__":
    unittest.main()
