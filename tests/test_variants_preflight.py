import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

import variants_preflight as vp  # noqa: E402


def apps(*applications):
    return {"applications": {"application": list(applications)}}


def app(name, *instances):
    return {"name": name, "instance": list(instances) if len(instances) != 1 else instances[0]}


def inst(instance_id, **metadata):
    return {"instanceId": instance_id, "metadata": metadata}


class HintedInstancesTest(unittest.TestCase):
    def test_no_hints_means_nothing_to_report(self):
        data = apps(app("X-SERVICE", inst("x:1", **{"management.port": "8091"})))
        self.assertEqual(vp.hinted_instances(data), [])

    def test_reports_app_instance_and_hint(self):
        data = apps(app("X-SERVICE", inst("x:1"), inst("x:ramiro", hint="ramiro")))
        self.assertEqual(vp.hinted_instances(data), [("X-SERVICE", "x:ramiro", "ramiro")])

    def test_a_single_instance_is_an_object_not_a_list(self):
        data = {"applications": {"application": {"name": "Y", "instance": inst("y:1", hint="qa,martina")}}}
        self.assertEqual(vp.hinted_instances(data), [("Y", "y:1", "qa,martina")])

    def test_an_instance_without_metadata(self):
        data = apps(app("Z", {"instanceId": "z:1"}))
        self.assertEqual(vp.hinted_instances(data), [])

    def test_a_blank_hint_is_reported_with_an_empty_value(self):
        data = apps(app("X", inst("x:1", hint="")))
        self.assertEqual(vp.hinted_instances(data), [("X", "x:1", "")])


class MainTest(unittest.TestCase):
    def run_main(self, payload):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
            json.dump(payload, handle)
        return vp.main(["--file", handle.name])

    def test_exit_0_when_clean(self):
        self.assertEqual(self.run_main(apps(app("X", inst("x:1")))), 0)

    def test_exit_1_when_a_hint_exists(self):
        self.assertEqual(self.run_main(apps(app("X", inst("x:r", hint="ramiro")))), 1)

    def test_a_blank_hint_alone_does_not_fail(self):
        self.assertEqual(self.run_main(apps(app("X", inst("x:1", hint="")))), 0)

    def test_exit_2_without_arguments(self):
        self.assertEqual(vp.main([]), 2)


if __name__ == "__main__":
    unittest.main()
