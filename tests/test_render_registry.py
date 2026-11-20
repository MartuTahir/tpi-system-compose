import copy
import json
import sys
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

import render_registry as rr  # noqa: E402

SAMPLE = yaml.safe_load((ROOT / "tests/fixtures/sample-services.yml").read_text())


def sample():
    return copy.deepcopy(SAMPLE)


def with_permissions():
    reg = sample()
    reg["services"]["course-service"]["permissions"] = [
        {"code": "course.cohort.read", "label": "Curso: ver", "description": "Ver cursos", "scope": "organization"},
        {"code": "course.cohort.write", "label": "Curso: editar", "description": "Editar cursos",
         "scope": "organization"},
    ]
    reg["platform"]["users-service"]["permissions"] = [
        {"code": "users.users.read", "label": "Usuarios: ver", "description": "Ver usuarios", "scope": "organization"},
    ]
    return reg


class ValidateTest(unittest.TestCase):
    def assertError(self, reg, fragment):
        errors = rr.validate(reg)
        self.assertTrue(any(fragment in e for e in errors), f"{fragment!r} not in {errors}")

    def test_sample_is_valid(self):
        self.assertEqual(rr.validate(sample()), [])

    def test_platform_only_scope_satisfies_needs(self):
        reg = sample()
        del reg["services"]["course-service"]["offers"]
        reg["services"].pop("market-service")
        self.assertEqual(rr.validate(reg), [])

    def test_organization_allowlist_rejects_unknown_services(self):
        reg = sample()
        reg["organizations"] = {
            "campus": {"id": "00000000-0000-4000-8000-000000000002", "services": ["missing-service"]},
        }
        self.assertError(reg, "organization 'campus': unknown service 'missing-service'")

    def test_organization_service_allowlist_must_be_explicit(self):
        reg = sample()
        reg["organizations"] = {
            "campus": {"id": "00000000-0000-4000-8000-000000000002", "services": "all"},
        }
        self.assertError(reg, "organization 'campus': services must be a list")

    def test_organization_ids_must_be_unique(self):
        reg = sample()
        reg["organizations"] = {
            "campus": {"id": "00000000-0000-4000-8000-000000000002", "services": []},
            "annex": {"id": "00000000-0000-4000-8000-000000000002", "services": []},
        }
        self.assertError(reg, "organization 'annex': id is already used by campus")

    def test_default_organization_services_reject_unknown_and_duplicate_services(self):
        reg = sample()
        reg["default_organization_services"] = ["missing-service"]
        self.assertError(reg, "default_organization_services: unknown service 'missing-service'")
        reg["default_organization_services"] = ["course-service", "course-service"]
        self.assertError(reg, "default_organization_services: duplicate service 'course-service'")

    def test_default_organization_services_cannot_use_a_wildcard(self):
        reg = sample()
        reg["default_organization_services"] = ["*"]
        self.assertError(reg, "default_organization_services: unknown service '*'")

    def test_default_organization_services_must_be_a_list(self):
        reg = sample()
        reg["default_organization_services"] = "all"
        self.assertError(reg, "default_organization_services must be a list")

    def test_platform_entry_may_declare_needs_with_team(self):
        reg = sample()
        reg["platform"]["users-service"]["team"] = "identity"
        reg["platform"]["users-service"]["needs"] = ["course.enrollment.read"]
        reg["platform"]["users-service"]["organization_exempt"] = ["course.enrollment.read"]
        self.assertEqual(rr.validate(reg), [])

    def test_platform_needs_requires_team(self):
        reg = sample()
        reg["platform"]["users-service"]["needs"] = ["course.enrollment.read"]
        reg["platform"]["users-service"]["organization_exempt"] = ["course.enrollment.read"]
        self.assertError(reg, "users-service: team must match")

    def test_platform_scope_nobody_offers(self):
        reg = sample()
        reg["platform"]["users-service"]["team"] = "identity"
        reg["platform"]["users-service"]["needs"] = ["billing.read"]
        self.assertError(reg, "needs 'billing.read', which nobody offers")

    def test_scope_nobody_offers(self):
        reg = sample()
        reg["services"]["course-service"]["needs"] = ["billing.read"]
        self.assertError(reg, "needs 'billing.read', which nobody offers")

    def test_organization_assert_is_emitted_with_explicit_audience_and_scopes(self):
        reg = sample()
        del reg["services"]["course-service"]["organization_exempt"]
        reg["services"]["course-service"]["organization_assert"] = {
            "audiences": {"users-service": ["users.profile.read"]},
        }
        self.assertEqual(rr.validate(reg), [])
        clients = rr.render(reg, ROOT)["registry/generated/clients.txt"]
        self.assertIn(
            'course-service cursos users.profile.read organization_assert={"audiences":{"users-service":["users.profile.read"]}}',
            clients,
        )

    def test_organization_assert_rejects_unknown_audience(self):
        reg = sample()
        reg["services"]["course-service"]["organization_assert"] = {
            "audiences": {"missing-service": ["users.profile.read"]},
        }
        self.assertError(reg, "organization_assert names unknown audience 'missing-service'")

    def test_organization_assert_audience_must_offer_its_scopes(self):
        reg = sample()
        reg["services"]["course-service"]["organization_assert"] = {
            "audiences": {"course-service": ["users.profile.read"]},
        }
        self.assertError(reg, "is offered by 'users-service', not audience 'course-service'")

    def test_organization_assert_scopes_must_be_in_needs_and_offers(self):
        reg = sample()
        reg["services"]["course-service"]["organization_assert"] = {
            "audiences": {"course-service": ["course.enrollment.read"]},
        }
        self.assertError(reg, "organization_assert scope 'course.enrollment.read' must appear in needs")
        reg["services"]["course-service"]["organization_assert"] = {
            "audiences": {"users-service": ["users.missing.read"]},
        }
        self.assertError(reg, "organization_assert scope 'users.missing.read' must exist in offers")

    def test_organization_assert_rejects_wildcards(self):
        reg = sample()
        reg["services"]["course-service"]["organization_assert"] = {
            "audiences": {"*": ["users.profile.read"]},
        }
        self.assertError(reg, "wildcards are not allowed")
        reg["services"]["course-service"]["organization_assert"] = {
            "audiences": {"users-service": ["users.*.read"]},
        }
        self.assertError(reg, "wildcards are not allowed")

    def test_organization_assert_platform_cross_org_must_be_explicit_true(self):
        reg = sample()
        del reg["services"]["course-service"]["organization_exempt"]
        reg["services"]["course-service"]["organization_assert"] = {
            "audiences": {"users-service": ["users.profile.read"]},
            "platform_cross_org": True,
        }
        self.assertEqual(rr.validate(reg), [])
        reg["services"]["course-service"]["organization_assert"]["platform_cross_org"] = False
        self.assertError(reg, "organization_assert.platform_cross_org must be true when present")

    def test_every_need_is_asserted_or_exempt(self):
        reg = sample()
        reg["services"]["market-service"]["needs"].append("users.profile.read")
        self.assertError(
            reg,
            "needs 'users.profile.read', which is neither in organization_assert nor in organization_exempt",
        )

    def test_exempt_scope_must_appear_in_needs(self):
        reg = sample()
        reg["services"]["market-service"]["organization_exempt"].append("users.profile.read")
        self.assertError(reg, "organization_exempt scope 'users.profile.read' must appear in needs")

    def test_exempt_scope_cannot_repeat(self):
        reg = sample()
        reg["services"]["market-service"]["organization_exempt"].append("course.enrollment.read")
        self.assertError(reg, "organization_exempt repeats a scope")

    def test_exempt_scope_cannot_also_be_asserted(self):
        reg = sample()
        reg["services"]["course-service"]["organization_assert"] = {
            "audiences": {"users-service": ["users.profile.read"]},
        }
        self.assertError(reg, "organization_exempt scope 'users.profile.read' is already asserted")

    def test_exempt_must_be_a_list_of_scopes(self):
        for value in ("users.profile.read", [1], {"users.profile.read": True}):
            reg = sample()
            reg["services"]["market-service"]["organization_exempt"] = value
            self.assertError(reg, "organization_exempt must be a list of scopes")

    def test_exempt_rejects_a_wildcard(self):
        reg = sample()
        reg["services"]["market-service"]["organization_exempt"] = ["*"]
        self.assertError(reg, "organization_exempt scope '*' must be explicit")

    def test_default_organization_matrix_covers_every_registered_service(self):
        reg = sample()
        reg["default_organization_services"] = ["users-service", "course-service"]
        self.assertError(
            reg,
            "market-service: must be in default_organization_services or default_organization_excluded_services",
        )
        reg["default_organization_excluded_services"] = ["market-service"]
        self.assertEqual(rr.validate(reg), [])

    def test_default_organization_excluded_services_reject_unknown_duplicate_and_overlap(self):
        reg = sample()
        reg["default_organization_services"] = ["users-service", "course-service", "market-service"]
        reg["default_organization_excluded_services"] = ["missing-service"]
        self.assertError(reg, "default_organization_excluded_services: unknown service 'missing-service'")
        reg["default_organization_excluded_services"] = ["course-service", "course-service"]
        self.assertError(reg, "default_organization_excluded_services: duplicate service 'course-service'")
        reg["default_organization_excluded_services"] = ["course-service"]
        self.assertError(reg, "course-service: cannot be both enabled and excluded")

    def test_duplicate_management_port(self):
        reg = sample()
        reg["services"]["market-service"]["port"] = 8091
        self.assertError(reg, "port 8091 is already used by course-service")

    def test_duplicate_segment_across_blocks(self):
        reg = sample()
        reg["services"]["course-service"]["segment"] = "users"
        self.assertError(reg, "segment 'users' is already used by users-service")

    def test_unknown_key(self):
        reg = sample()
        reg["services"]["course-service"]["networks"] = ["tpi-data"]
        self.assertError(reg, "unknown keys ['networks']")

    def test_latest_image(self):
        reg = sample()
        reg["services"]["course-service"]["image"] = "ghcr.io/2026-p4-be/tpi-course:latest"
        self.assertError(reg, "never latest")

    def test_untagged_image(self):
        reg = sample()
        reg["services"]["course-service"]["image"] = "ghcr.io/2026-p4-be/tpi-course"
        self.assertError(reg, "never latest")

    def test_account_exempt_outside_own_segment(self):
        reg = sample()
        reg["services"]["course-service"]["account_exempt"] = "/api/users/onboarding"
        self.assertError(reg, "account_exempt must start with /api/course/")

    def test_missing_team(self):
        reg = sample()
        del reg["services"]["course-service"]["team"]
        self.assertError(reg, "team must match")

    def test_unknown_database(self):
        reg = sample()
        reg["services"]["course-service"]["database"] = "mongo"
        self.assertError(reg, "database must be one of")

    def test_reserved_name(self):
        reg = sample()
        reg["services"]["api-gateway"] = reg["services"].pop("market-service")
        self.assertError(reg, "api-gateway: invalid or reserved name")

    def test_segment_must_match_gateway_derivation(self):
        reg = sample()
        reg["services"]["course-service"]["segment"] = "cursos"
        self.assertError(reg, "segment must be 'course': the gateway routes /api/course/**")

    def test_segment_derivation_is_a_global_replace(self):
        reg = sample()
        reg["services"]["self-service-portal-service"] = reg["services"].pop("market-service")
        reg["services"]["self-service-portal-service"]["segment"] = "self-portal"
        self.assertEqual(rr.validate(reg), [])

    def test_env_prefix(self):
        self.assertEqual(rr.env_prefix("engine-challenge"), "ENGINE_CHALLENGE")

    def test_valid_permissions(self):
        self.assertEqual(rr.validate(with_permissions()), [])

    def test_permission_code_needs_three_parts(self):
        for code in ("course.cohort", "course.cohort.write.all", "course.*.read", "course.cohort.*", "*"):
            reg = with_permissions()
            reg["services"]["course-service"]["permissions"][0]["code"] = code
            self.assertError(reg, "invalid permission code")

    def test_permission_code_is_lowercase(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["code"] = "course.Cohort.read"
        self.assertError(reg, "invalid permission code")

    def test_permission_must_use_its_service_segment(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["code"] = "market.cohort.read"
        self.assertError(reg, "must start with one of ['course']")

    def test_platform_space_is_reserved_to_users(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["code"] = "platform.organization.write"
        self.assertError(reg, "must start with one of ['course']")
        reg = with_permissions()
        reg["platform"]["users-service"]["permissions"].append(
            {"code": "platform.organization.write", "label": "l", "description": "d", "scope": "platform"})
        self.assertEqual(rr.validate(reg), [])

    def test_no_service_may_register_the_platform_segment(self):
        reg = sample()
        reg["services"]["market-service"]["segment"] = "platform"
        self.assertError(reg, "segment 'platform' is reserved")

    def test_duplicate_permission(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"].append(
            dict(reg["services"]["course-service"]["permissions"][0]))
        self.assertError(reg, "permission 'course.cohort.read' is already declared by course-service")

    def test_permission_may_not_equal_a_service_scope(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["code"] = "course.enrollment.read"
        self.assertError(reg, "has the same text as a scope offered by course-service")

    def test_permission_scope_is_closed(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["scope"] = "global"
        self.assertError(reg, "scope must be one of ['organization', 'platform']")

    def test_permission_needs_label_and_description(self):
        for key in ("label", "description"):
            reg = with_permissions()
            reg["services"]["course-service"]["permissions"][0][key] = " "
            self.assertError(reg, f"needs a non-empty {key}")

    def test_third_action_needs_a_reason(self):
        reg = with_permissions()
        reg["platform"]["users-service"]["permissions"].append(
            {"code": "users.whitelist-requests.resolve", "label": "l", "description": "d", "scope": "organization"})
        self.assertError(reg, "is a third action and needs a non-empty reason")
        reg["platform"]["users-service"]["permissions"][-1]["reason"] = "  "
        self.assertError(reg, "is a third action and needs a non-empty reason")
        reg["platform"]["users-service"]["permissions"][-1]["reason"] = "GESTOR and ADMIN resolve, PROFESSOR only asks"
        self.assertEqual(rr.validate(reg), [])

    def test_reason_is_optional_on_read_and_write_but_never_empty(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["reason"] = "because"
        self.assertEqual(rr.validate(reg), [])
        reg["services"]["course-service"]["permissions"][0]["reason"] = ""
        self.assertError(reg, "has an empty reason")

    def test_english_texts_are_optional_but_not_blank(self):
        self.assertEqual(json.loads(rr.render(with_permissions(), ROOT)["registry/generated/permissions.i18n.json"])
                         ["permissions"], [])
        for key in ("label_en", "description_en"):
            reg = with_permissions()
            reg["services"]["course-service"]["permissions"][0][key] = " "
            self.assertError(reg, f"has an empty {key}")

    def test_default_packs_are_optional_and_valid_ones_pass(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["default_packs"] = ["PROFESSOR", "GESTOR", "ADMIN"]
        self.assertEqual(rr.validate(reg), [])

    def test_default_packs_must_be_a_non_empty_list_of_keys(self):
        for value in ([], "PROFESSOR", [1], None):
            reg = with_permissions()
            reg["services"]["course-service"]["permissions"][0]["default_packs"] = value
            self.assertError(reg, "default_packs must be a non-empty list of pack keys")

    def test_default_packs_may_not_repeat_a_pack(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["default_packs"] = ["GESTOR", "GESTOR"]
        self.assertError(reg, "repeats a pack in default_packs")

    def test_default_packs_follow_the_scope_of_the_code(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["default_packs"] = ["PLATFORM_SUPER_ADMIN"]
        self.assertError(reg, "default_packs ['PLATFORM_SUPER_ADMIN'] cannot hold its scope")
        reg = with_permissions()
        reg["platform"]["users-service"]["permissions"].append(
            {"code": "platform.base-packs.write", "label": "l", "description": "d", "scope": "platform",
             "default_packs": ["ADMIN"]})
        self.assertError(reg, "default_packs ['ADMIN'] cannot hold its scope")
        reg["platform"]["users-service"]["permissions"][-1]["default_packs"] = ["PLATFORM_SUPER_ADMIN"]
        self.assertEqual(rr.validate(reg), [])

    def test_org_admin_is_not_a_default_pack(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["default_packs"] = ["ORG_ADMIN"]
        self.assertError(reg, "default_packs ['ORG_ADMIN'] cannot hold its scope")

    def test_permission_unknown_key(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"][0]["wildcard"] = True
        self.assertError(reg, "has unknown keys ['wildcard']")

    def test_permissions_must_be_a_list(self):
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"] = {"code": "course.cohort.read"}
        self.assertError(reg, "permissions must be a list")


class RenderTest(unittest.TestCase):
    def setUp(self):
        self.out = rr.render(sample(), ROOT)
        self.micros = yaml.safe_load(self.out["registry/generated/micros.yml"])

    def test_platform_env(self):
        self.assertEqual(
            self.out["registry/generated/platform.env"].splitlines()[1:],
            [
                "GATEWAY_ALLOWLIST=users-service,course-service,market-service",
                "GATEWAY_ACCOUNT_EXEMPT=/api/users/**",
                "USERS_SCOPE_CATALOG=course.enrollment.read:course-service,"
                "users.profile.read:users-service",
            ],
        )

    def test_exempt_omitted_when_empty(self):
        reg = sample()
        del reg["platform"]["users-service"]["account_exempt"]
        env = rr.render(reg, ROOT)["registry/generated/platform.env"]
        self.assertNotIn("GATEWAY_ACCOUNT_EXEMPT", env)

    def test_micro_without_image_gets_network_but_no_service(self):
        self.assertIn("tpi-market", self.micros["networks"])
        self.assertNotIn("market-service", self.micros["services"])
        self.assertNotIn("market-db", self.micros["services"])
        self.assertIn("tpi-market", self.micros["services"]["api-gateway"]["networks"])

    def test_micro_with_postgres(self):
        svc = self.micros["services"]["course-service"]
        self.assertEqual(svc["container_name"], "course-service")
        self.assertEqual(svc["environment"]["DB_URL"], "jdbc:postgresql://course-db:5432/course")
        self.assertEqual(svc["environment"]["DB_USER"], "course")
        self.assertEqual(svc["environment"]["SPRING_PROFILES_ACTIVE"], "${SPRING_PROFILES_ACTIVE:-prod}")
        self.assertEqual(svc["environment"]["SPRING_DATASOURCE_URL"],
                         "jdbc:postgresql://course-db:5432/course")
        self.assertEqual(svc["environment"]["SPRING_DATASOURCE_USERNAME"], "course")
        self.assertIn("${COURSE_DB_PASSWORD:?", svc["environment"]["SPRING_DATASOURCE_PASSWORD"])
        self.assertIn("tpi-course-db", svc["networks"])
        self.assertEqual(svc["labels"]["prometheus.port"], "8091")
        self.assertEqual(svc["healthcheck"]["test"][:3], ["CMD", "/hc/busybox", "wget"])
        self.assertNotIn("ports", svc)
        db = self.micros["services"]["course-db"]
        self.assertEqual(db["networks"], ["tpi-course-db"])
        self.assertIn("${COURSE_DB_PASSWORD:?", db["environment"]["POSTGRES_PASSWORD"])
        self.assertIn("course-db-data", self.micros["volumes"])

    def test_a_service_that_needs_the_authz_scope_gets_the_users_url_through_the_gateway(self):
        reg = sample()
        reg["platform"]["users-service"]["offers"].append("users.authz.read")
        reg["services"]["course-service"]["needs"].append("users.authz.read")
        micros = yaml.safe_load(rr.render(reg, ROOT)["registry/generated/micros.yml"])
        env = micros["services"]["course-service"]["environment"]
        self.assertEqual(env["USERS_AUTHZ_BASE_URL"], "http://api-gateway:8080/api/users")
        self.assertEqual(env["AUTHZ_CATALOG_PATH"], "/etc/tpi/permissions.json")
        self.assertEqual(env["AUTHZ_MODE"], "${AUTHZ_MODE:-on}")
        self.assertEqual(env["MULTI_ORG_MODE"], "${MULTI_ORG_MODE:-on}")
        self.assertEqual(env["AUTHZ_KAFKA_ENABLED"], "${AUTHZ_KAFKA_ENABLED:-false}")
        self.assertEqual(env["INSTANCE_ID"], "${COURSE_INSTANCE_ID:-course-service-1}")
        self.assertEqual(env["AUTHZ_CACHE_TTL"], "${AUTHZ_CACHE_TTL:-PT60S}")
        self.assertEqual(env["AUTHZ_CACHE_STALE_GRACE"], "${AUTHZ_CACHE_STALE_GRACE:-PT5M}")
        self.assertIn(
            "./registry/generated/permissions.json:/etc/tpi/permissions.json:ro",
            micros["services"]["course-service"]["volumes"],
        )
        clients = rr.render(reg, ROOT)["registry/generated/clients.txt"]
        self.assertIn("course-service cursos users.profile.read,users.authz.read", clients)

    def test_organization_service_matrix_uses_gateway_property_and_segments(self):
        reg = sample()
        reg["default_organization_services"] = ["users-service"]
        reg["organizations"] = {
            "dev": {"id": "00000000-0000-4000-8000-000000000003", "services": ["market-service"]},
            "campus": {"id": "00000000-0000-4000-8000-000000000002", "services": ["course-service"]},
        }
        env = rr.render(reg, ROOT)["registry/generated/platform.env"]
        self.assertNotIn("GATEWAY_TUP_ORGANIZATION_ID", env)
        line = next(line for line in env.splitlines() if line.startswith("SPRING_APPLICATION_JSON="))
        properties = json.loads(line.split("=", 1)[1])
        self.assertEqual(properties["gateway"]["organizations"], {
            "default-enabled-services": ["users"],
            "enabled-services": {
                "00000000-0000-4000-8000-000000000003": ["market"],
                "00000000-0000-4000-8000-000000000002": ["course"],
            },
        })
        reg.pop("organizations")
        env = rr.render(reg, ROOT)["registry/generated/platform.env"]
        line = next(line for line in env.splitlines() if line.startswith("SPRING_APPLICATION_JSON="))
        self.assertEqual(json.loads(line.split("=", 1)[1])["gateway"]["organizations"], {
            "default-enabled-services": ["users"],
        })
        self.assertNotIn("GATEWAY_ORGANIZATION_SERVICE_ALLOWLIST", env)

    def test_a_service_without_the_authz_scope_gets_no_users_url(self):
        env = self.micros["services"]["course-service"]["environment"]
        self.assertNotIn("USERS_AUTHZ_BASE_URL", env)
        self.assertNotIn("AUTHZ_CATALOG_PATH", env)
        for key in ("MULTI_ORG_MODE", "AUTHZ_KAFKA_ENABLED", "INSTANCE_ID"):
            self.assertNotIn(key, env)
        self.assertNotIn(
            "./registry/generated/permissions.json:/etc/tpi/permissions.json:ro",
            self.micros["services"]["course-service"]["volumes"],
        )

    def test_shared_services_join_every_micro_network(self):
        for shared in ("api-gateway", "eureka", "prometheus", "event-bus"):
            self.assertEqual(set(self.micros["services"][shared]["networks"]),
                             {"tpi-course", "tpi-market"})

    def test_metrics_false_drops_labels(self):
        reg = sample()
        reg["services"]["course-service"]["metrics"] = False
        micros = yaml.safe_load(rr.render(reg, ROOT)["registry/generated/micros.yml"])
        self.assertNotIn("labels", micros["services"]["course-service"])

    def test_clients_txt_carries_team(self):
        lines = self.out["registry/generated/clients.txt"].splitlines()[1:]
        self.assertEqual(lines, ["course-service cursos users.profile.read",
                                 "market-service mercado course.enrollment.read"])

    def test_client_without_organization_assert_does_not_emit_the_field(self):
        clients = self.out["registry/generated/clients.txt"]
        self.assertNotIn("organization_assert=", clients)

    def test_client_with_only_exemptions_does_not_emit_an_assertion_field(self):
        clients = self.out["registry/generated/clients.txt"]
        self.assertNotIn("organization_exempt=", clients)
        self.assertEqual([line.split()[0] for line in clients.splitlines()[1:]],
                         ["course-service", "market-service"])

    def test_generated_files_do_not_contain_the_legacy_tup_uuid(self):
        generated = "".join(self.out.values())
        self.assertNotIn("00000000-0000-4000-8000-000000000001", generated)

    def test_env_block_lists_secrets_of_services_with_image(self):
        block = self.out[".env.example#block"]
        self.assertIn("COURSE_CLIENT_SECRET=", block)
        self.assertIn("COURSE_DB_PASSWORD=", block)
        self.assertNotIn("MARKET_", block)

    def test_platform_only_renders_empty_compose(self):
        reg = sample()
        reg["services"] = {}
        micros = rr.render(reg, ROOT)["registry/generated/micros.yml"]
        self.assertEqual(yaml.safe_load(micros), {})

    def test_permission_catalogue_is_empty_without_permissions(self):
        catalogue = json.loads(self.out["registry/generated/permissions.json"])
        self.assertEqual(catalogue["permissions"], [])
        self.assertEqual(len(catalogue["revision"]), 64)

    def test_permission_catalogue_is_sorted_and_apart_from_scopes(self):
        out = rr.render(with_permissions(), ROOT)
        catalogue = json.loads(out["registry/generated/permissions.json"])
        self.assertEqual([p["code"] for p in catalogue["permissions"]],
                         ["course.cohort.read", "course.cohort.write", "users.users.read"])
        self.assertEqual(catalogue["permissions"][0]["service"], "course-service")
        self.assertNotIn("cohort", out["registry/generated/platform.env"])

    def test_english_texts_stay_out_of_the_catalogue_and_keep_its_revision(self):
        reg = with_permissions()
        base = json.loads(rr.render(reg, ROOT)["registry/generated/permissions.json"])
        reg["services"]["course-service"]["permissions"][0].update(label_en="Course: view", description_en="View courses")
        out = rr.render(reg, ROOT)
        self.assertEqual(json.loads(out["registry/generated/permissions.json"]), base)
        i18n = json.loads(out["registry/generated/permissions.i18n.json"])
        self.assertEqual(i18n["revision"], base["revision"])
        self.assertEqual(i18n["permissions"],
                         [{"code": "course.cohort.read", "label_en": "Course: view", "description_en": "View courses"}])

    def test_reason_is_in_the_catalogue_only_when_declared(self):
        reg = with_permissions()
        reg["platform"]["users-service"]["permissions"].append(
            {"code": "users.whitelist-requests.resolve", "label": "l", "description": "d", "scope": "organization",
             "reason": "roles differ"})
        by_code = {p["code"]: p for p in
                   json.loads(rr.render(reg, ROOT)["registry/generated/permissions.json"])["permissions"]}
        self.assertEqual(by_code["users.whitelist-requests.resolve"]["reason"], "roles differ")
        self.assertNotIn("reason", by_code["users.users.read"])

    def test_default_packs_reach_the_catalogue_sorted_and_change_its_revision(self):
        reg = with_permissions()
        base = json.loads(rr.render(reg, ROOT)["registry/generated/permissions.json"])
        reg["services"]["course-service"]["permissions"][0]["default_packs"] = ["PROFESSOR", "ADMIN"]
        catalogue = json.loads(rr.render(reg, ROOT)["registry/generated/permissions.json"])
        by_code = {p["code"]: p for p in catalogue["permissions"]}
        self.assertEqual(by_code["course.cohort.read"]["default_packs"], ["ADMIN", "PROFESSOR"])
        self.assertNotIn("default_packs", by_code["course.cohort.write"])
        self.assertNotEqual(catalogue["revision"], base["revision"])

    def test_permission_revision_changes_with_content_and_not_with_order(self):
        base = json.loads(rr.render(with_permissions(), ROOT)["registry/generated/permissions.json"])
        reg = with_permissions()
        reg["services"]["course-service"]["permissions"].reverse()
        same = json.loads(rr.render(reg, ROOT)["registry/generated/permissions.json"])
        self.assertEqual(base["revision"], same["revision"])
        reg["services"]["course-service"]["permissions"][0]["label"] = "otro"
        changed = json.loads(rr.render(reg, ROOT)["registry/generated/permissions.json"])
        self.assertNotEqual(base["revision"], changed["revision"])

    def test_apply_block_is_idempotent(self):
        block = self.out[".env.example#block"]
        once = rr.apply_block("A=1\n", block)
        self.assertEqual(rr.apply_block(once, block), once)


class IsolatedServiceTest(unittest.TestCase):
    def isolated(self):
        reg = sample()
        reg["services"]["market-service"]["isolated"] = True
        reg["services"]["market-service"]["static_uri"] = "http://market-service.example.ts.net:8092"
        return reg

    def test_isolated_service_network_holds_the_gateway_only(self):
        micros = yaml.safe_load(rr.render(self.isolated(), ROOT)["registry/generated/micros.yml"])
        self.assertIn("tpi-market", micros["services"]["api-gateway"]["networks"])
        for shared in ("eureka", "prometheus", "event-bus"):
            self.assertNotIn("tpi-market", micros["services"][shared]["networks"])
            self.assertIn("tpi-course", micros["services"][shared]["networks"])

    def test_other_services_keep_every_shared_service(self):
        micros = yaml.safe_load(rr.render(sample(), ROOT)["registry/generated/micros.yml"])
        for shared in ("api-gateway", "eureka", "prometheus", "event-bus"):
            self.assertIn("tpi-market", micros["services"][shared]["networks"])

    def test_static_uri_becomes_the_gateways_fixed_instance_url(self):
        env = rr.render(self.isolated(), ROOT)["registry/generated/platform.env"]
        self.assertIn("MARKET_SERVICE_URL=http://market-service.example.ts.net:8092", env.splitlines())

    def test_without_static_uri_no_service_url_is_emitted(self):
        env = rr.render(sample(), ROOT)["registry/generated/platform.env"]
        self.assertNotIn("_SERVICE_URL", env)

    def test_static_uri_must_be_a_plain_http_host_and_port(self):
        for bad in ("https://x:8092", "http://x", "http://x:8092/path", "x:8092", 8092):
            reg = self.isolated()
            reg["services"]["market-service"]["static_uri"] = bad
            self.assertTrue(any("static_uri" in e for e in rr.validate(reg)), bad)

    def test_isolated_must_be_boolean(self):
        reg = self.isolated()
        reg["services"]["market-service"]["isolated"] = "yes"
        self.assertTrue(any("isolated must be" in e for e in rr.validate(reg)))


class CheckTest(unittest.TestCase):
    def test_check_detects_stale_and_write_fixes_it(self):
        import shutil
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            shutil.copytree(ROOT / "team" / "db", root / "team" / "db")
            (root / "registry").mkdir()
            shutil.copy(ROOT / "tests/fixtures/sample-services.yml", root / "registry/services.yml")
            (root / ".env.example").write_text("COMPOSE_PROJECT_NAME=tpi-compose\n")
            self.assertEqual(rr.main(["--check", "--root", str(root)]), 1)
            self.assertEqual(rr.main(["--root", str(root)]), 0)
            self.assertEqual(rr.main(["--check", "--root", str(root)]), 0)


class CommunityRoadmapGrantTest(unittest.TestCase):
    """Community reads the challenge window from Roadmap with a roadmap.restrictions.read service token."""

    def test_community_client_may_request_the_roadmap_window_scope(self):
        reg = yaml.safe_load((ROOT / "registry/services.yml").read_text())
        row = next(line for line in rr.render(reg, ROOT)["registry/generated/clients.txt"].splitlines()
                   if line.startswith("community-service "))
        scopes = row.split(" ")[2].split(",")
        asserted = json.loads(row.split("organization_assert=", 1)[1])["audiences"]
        self.assertIn("roadmap.restrictions.read", scopes)
        self.assertEqual(asserted["roadmap-service"], ["roadmap.restrictions.read"])


if __name__ == "__main__":
    unittest.main()
