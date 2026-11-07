import os
import re
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "event-bus" / "init-topics.sh"
KAFKA_TOPICS = "/opt/kafka/bin/kafka-topics.sh"

# Stand-in for kafka-topics.sh: --list prints $FAKE_EXISTING (or fails when
# $FAKE_DOWN is set), --create appends the topic name to $FAKE_LOG.
FAKE_KAFKA_TOPICS = """#!/bin/bash
if [[ " $* " == *" --list "* ]]; then
  [[ -n "${FAKE_DOWN:-}" ]] && exit 1
  printf '%s' "${FAKE_EXISTING:-}"
  exit 0
fi
topic=""
while [[ $# -gt 0 ]]; do
  [[ "$1" == "--topic" ]] && topic="$2"
  shift
done
echo "$topic" >> "$FAKE_LOG"
"""


@unittest.skipUnless(shutil.which("bash"), "bash not available")
class InitTopicsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.topics = re.findall(r'^  "([^"]+)"$', SCRIPT.read_text(), re.M)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        fake = self.tmp / "kafka-topics.sh"
        fake.write_text(FAKE_KAFKA_TOPICS, newline="\n")
        fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
        # The script hardcodes the broker image path and sleeps between retries.
        script = SCRIPT.read_text().replace(KAFKA_TOPICS, fake.as_posix()).replace("sleep 2", "true")
        self.script = self.tmp / "init-topics.sh"
        self.script.write_text(script, newline="\n")
        self.log = self.tmp / "created.log"
        self.log.touch()

    def run_script(self, **env):
        return subprocess.run(
            ["bash", str(self.script)],
            env={**os.environ, "FAKE_LOG": self.log.as_posix(), **env},
            capture_output=True,
            text=True,
            timeout=30,
        )

    def created(self):
        return self.log.read_text().split()

    def test_the_privacy_topics_are_declared(self):
        self.assertIn("privacy.events", self.topics)
        self.assertIn("privacy.events.DLT", self.topics)

    def test_the_topic_list_is_parsed(self):
        self.assertGreater(len(self.topics), 0)
        self.assertIn("users.events", self.topics)
        self.assertIn("users.events.DLT", self.topics)

    def test_creates_nothing_when_every_topic_exists(self):
        existing = "\n".join(self.topics + ["__consumer_offsets"]) + "\n"

        result = self.run_script(FAKE_EXISTING=existing)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.created(), [])
        self.assertIn("(0 created)", result.stdout)

    def test_creates_only_the_missing_topics(self):
        missing = [self.topics[0], self.topics[-1]]
        existing = "\n".join(t for t in self.topics if t not in missing) + "\n"

        result = self.run_script(FAKE_EXISTING=existing)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.created(), missing)
        self.assertIn("(2 created)", result.stdout)

    def test_creates_every_topic_on_an_empty_cluster(self):
        result = self.run_script()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.created(), self.topics)

    def test_a_topic_that_only_shares_a_prefix_does_not_count_as_existing(self):
        # "x.events.DLT" listed must not hide "x.events" (exact-line match).
        base = next(t for t in self.topics if t + ".DLT" in self.topics)
        existing = "\n".join(t for t in self.topics if t != base) + "\n"

        result = self.run_script(FAKE_EXISTING=existing)

        self.assertEqual(self.created(), [base])

    def test_fails_when_kafka_is_unreachable(self):
        result = self.run_script(FAKE_DOWN="1")

        self.assertEqual(result.returncode, 1)
        self.assertIn("Kafka not reachable", result.stderr)
        self.assertEqual(self.created(), [])


if __name__ == "__main__":
    unittest.main()
