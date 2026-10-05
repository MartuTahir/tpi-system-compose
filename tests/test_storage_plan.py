import sys
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

import storage_plan as sp  # noqa: E402

SERVICES = {"users-service", "course-service"}


def sample():
    return {"buckets": {"users-avatars": {"owner": "users-service", "quota": "10GiB"}}}


class ValidateTest(unittest.TestCase):
    def assertError(self, storage, fragment):
        errors = sp.validate(storage, SERVICES)
        self.assertTrue(any(fragment in e for e in errors), f"{fragment!r} not in {errors}")

    def test_repo_storage_is_valid(self):
        storage = yaml.safe_load((ROOT / "registry/storage.yml").read_text(encoding="utf-8"))
        registry = yaml.safe_load((ROOT / "registry/services.yml").read_text(encoding="utf-8"))
        self.assertEqual(sp.validate(storage, sp.known_services(registry)), [])

    def test_sample_is_valid(self):
        self.assertEqual(sp.validate(sample(), SERVICES), [])

    def test_quota_is_required(self):
        s = sample()
        del s["buckets"]["users-avatars"]["quota"]
        self.assertError(s, "quota is required")

    def test_quota_needs_binary_unit(self):
        s = sample()
        s["buckets"]["users-avatars"]["quota"] = "10G"
        self.assertError(s, "quota is required")

    def test_owner_must_be_registered(self):
        s = sample()
        s["buckets"]["users-avatars"]["owner"] = "ghost-service"
        self.assertError(s, "is not in registry/services.yml")

    def test_invalid_bucket_name(self):
        s = {"buckets": {"Users_Avatars": sample()["buckets"]["users-avatars"]}}
        self.assertError(s, "not a valid S3 bucket name")

    def test_unknown_key(self):
        s = sample()
        s["buckets"]["users-avatars"]["public"] = True
        self.assertError(s, "unknown keys")

    def test_unhashable_owner_is_a_validation_error(self):
        s = sample()
        s["buckets"]["users-avatars"]["owner"] = ["users-service"]
        self.assertError(s, "is not in registry/services.yml")

    def test_unhashable_grant_permission_is_a_validation_error(self):
        s = sample()
        s["buckets"]["users-avatars"]["grants"] = {"course-service": [["read"]]}
        self.assertError(s, "must be a list of read/write")

    def test_grant_cannot_include_owner_permission(self):
        s = sample()
        s["buckets"]["users-avatars"]["grants"] = {"course-service": ["owner"]}
        self.assertError(s, "must be a list of read/write")

    def test_grant_to_the_owner_is_rejected(self):
        s = sample()
        s["buckets"]["users-avatars"]["grants"] = {"users-service": ["read"]}
        self.assertError(s, "must name another registered service")

    def test_top_level_must_be_buckets(self):
        self.assertError({"keys": {}}, "only a 'buckets' key")

    def test_rejects_xn_dash_dash_prefix(self):
        s = {"buckets": {"xn--avatars": sample()["buckets"]["users-avatars"]}}
        self.assertError(s, "not a valid S3 bucket name")

    def test_rejects_s3alias_suffix(self):
        s = {"buckets": {"users-s3alias": sample()["buckets"]["users-avatars"]}}
        self.assertError(s, "not a valid S3 bucket name")

    def test_rejects_trailing_newline(self):
        s = {"buckets": {"users-avatars\n": sample()["buckets"]["users-avatars"]}}
        self.assertError(s, "not a valid S3 bucket name")


class PlanTest(unittest.TestCase):
    def test_owner_gets_read_write_and_admin_gets_owner(self):
        self.assertEqual(sp.plan(sample()), [
            "key users-service",
            "key tpi-admin",
            "bucket users-avatars 10GiB",
            "allow users-avatars users-service read,write",
            "allow users-avatars tpi-admin read,write,owner",
        ])

    def test_explicit_grant_is_scoped(self):
        s = sample()
        s["buckets"]["users-avatars"]["grants"] = {"course-service": ["read"]}
        lines = sp.plan(s)
        self.assertIn("key course-service", lines)
        self.assertIn("allow users-avatars course-service read", lines)


if __name__ == "__main__":
    unittest.main()
