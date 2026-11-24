"""Test affected-test routing and the comparison against every full-run attempt."""

import json
from pathlib import Path
import unittest

import shadow_selector as selector


RUNNER = '''
RUNTIME_EXECUTABLES=(
    "HostTests:HostTool"
)
'''
CLASSES = """MathTests unit
HostTests system
OtherTests integration
DirectTests integration
FabricAppRoleTests ui
FabricUITests ui
FabricDesignTests design
FabricStringsTests unit
FabricSyncTests unit
FabricToolingTests unit
PlatformChecks platform
"""


def target(name, kind, *dependencies, **settings):
    return {"name": name, "type": kind, "dependencies": [{"target": [item, None]} for item in dependencies],
            **settings}


PACKAGE = {
    "targets": [
        target("Math", "regular"),
        target("Intermediate", "regular", "Math"),
        target("Host", "executable", "Intermediate"),
        target("Support", "regular"),
        target("FabricSync", "regular"),
        target("FabricTestHarness", "regular"),
        target("MathTests", "test", "Intermediate", exclude=["Ignored.swift"],
               resources=[{"path": "RepoInput.swift"}]),
        target("HostTests", "test", "Support", "FabricTestHarness"),
        target("OtherTests", "test", "FabricSync"),
        target("DirectTests", "test", "Math"),
        target("FabricAppRoleTests", "test"),
        target("FabricUITests", "test"),
        target("FabricDesignTests", "test"),
        target("FabricStringsTests", "test"),
        target("FabricSyncTests", "test"),
        target("FabricToolingTests", "test"),
        target("PlatformChecks", "test", "Math", path="Tests/Platform"),
    ],
    "products": [{"name": "HostTool", "targets": ["Host"]}],
}


def change(path, before="100644", after="100644", **description):
    return {"path": path, "modes": [before, after], **description}


def test_result(target, name, file, result="passed", stream="unit-1"):
    return {"id": f"{target}.Spec/{name}()", "file": file, "outcome": result, "suite": stream}


class SelectorTests(unittest.TestCase):
    def select(self, *changes, sources=None, package=PACKAGE, runner=RUNNER, classes=CLASSES):
        return selector.select(changes, package, runner, classes, sources or {})

    def test_source_runs_its_own_target_and_every_target_that_reaches_it(self):
        plan = self.select(change("Sources/FabricSync/x.swift"))
        self.assertEqual(plan["filters"], {"unit": {"FabricSyncTests": None}, "integration": {"OtherTests": None}})
        self.assertIn("OtherTests", plan["retry"]["targets"])

    def test_source_reaches_tests_through_an_intermediate_module_and_a_launched_executable(self):
        plan = self.select(change("Sources/Math/x.swift"))
        self.assertEqual(plan["filters"], {"unit": {"MathTests": None}, "integration": {"DirectTests": None},
                                           "system": {"HostTests": None}})

    def test_timeline_model_runs_the_targets_that_missed_the_live_proof(self):
        package = {**PACKAGE, "targets": PACKAGE["targets"] + [
            target("FabricPresentation", "regular"),
            target("FabricPresentationTests", "test", "FabricPresentation"),
            target("FabricRuntimeTests", "test"),
            target("FabricSystemTests", "test"),
            target("FabricCapabilityTests", "test"),
        ]}
        classes = (CLASSES + "FabricPresentationTests unit\nFabricRuntimeTests unit\n"
                   "FabricSystemTests system\nFabricCapabilityTests integration\n")
        path = "Sources/FabricPresentation/Timeline/"
        plan = self.select(change(path + "TimelineModel.swift"), package=package, classes=classes)
        self.assertEqual(plan["scope"], "affected")
        self.assertEqual(plan["filters"], {
            "unit": {"FabricPresentationTests": None, "FabricRuntimeTests": None},
            "system": {"FabricSystemTests": None},
            "integration": {"FabricCapabilityTests": None},
        })
        missed = (
            "FabricRuntimeTests.FillHistoryRuntimeTests/fillHistoryRunsInWhicheverProcessOwns(role:)",
            "FabricSystemTests.PlacementRaceSystemTests/evictedAndRepaginatedHistoryNeverNotifies()",
            "FabricCapabilityTests.OwnPictureCapabilityTests/ownPictureSetElsewhereShowsOnTheRailAndInTheMenus(on:)",
            "FabricCapabilityTests.OwnDeviceSecretsCapabilityTests/aVerifiedOwnDeviceGetsTheSecretAndAnUnverifiedOneGetsNone(on:)",
        )
        for identity in missed:
            with self.subTest(identity=identity):
                self.assertTrue(selector.includes(plan, {"id": identity}))
        sibling = self.select(change(path + "TimelineDefinition.swift"), package=package, classes=classes)
        self.assertEqual(sibling["filters"], {"unit": {"FabricPresentationTests": None}})

    def test_source_without_own_target_runs_every_test_dependent(self):
        plan = self.select(change("Sources/Intermediate/Value.swift"))
        self.assertEqual(plan["filters"], {"unit": {"MathTests": None}, "system": {"HostTests": None}})
        self.assertIn("HostTests", plan["retry"]["targets"])

    def test_localization_and_generated_strings_run_strings(self):
        for path in ("Localization/en.stringsdict", "Sources/FabricStrings/Generated/L10n.generated.swift",
                     "Sources/FabricNotify/Generated/L10n.generated.swift", "scripts/gen-strings.rb"):
            with self.subTest(path=path):
                self.assertEqual(self.select(change(path))["filters"], {"unit": {"FabricStringsTests": None}})

    def test_document_and_inventory_inputs_run_the_named_tests(self):
        for path in ("docs/design/DESIGN.md", "docs/design/component-inventory.json", "scripts/allow/L7.txt",
                     "scripts/design-shards.txt", "scripts/suite-launch-arguments"):
            with self.subTest(path=path):
                plan = self.select(change(path))
                self.assertEqual(plan["scope"], "affected")
                self.assertEqual(plan["filters"], {
                    "unit": {"FabricToolingTests": None},
                    "ui": {"FabricUITests": ["FirstClickInventoryTests.swift"],
                           "FabricAppRoleTests": ["LaunchPathTests.swift"]},
                    "design": {"FabricDesignTests": ["RenderMatrixTests.swift"]},
                })

    def test_acceptance_and_lint_inputs_run_tooling(self):
        for path in ("scripts/acceptance/rows/api.py", "scripts/lib/reader.py", "scripts/debt/L7.txt",
                     "scripts/lint/rules/L7.pm"):
            with self.subTest(path=path):
                self.assertEqual(self.select(change(path))["filters"], {"unit": {"FabricToolingTests": None}})

    def test_harness_change_adds_its_test_consumers_and_expands_changed_files(self):
        path = "Tests/MathTests/Contract.swift"
        for harness in ("Sources/FabricTestHarness/Example.swift", "Tests/Peers/harness/scripted_peer.py"):
            with self.subTest(harness=harness):
                plan = self.select(change(harness), change(path), sources={path: 1})
                self.assertEqual(plan["targets"], ["HostTests", "MathTests"])
                self.assertEqual(plan["files"], {})

    def test_peer_paths_add_each_named_consumer_and_expand_changed_files(self):
        path = "Tests/MathTests/Contract.swift"
        peers = {
            "EI": "FabricCapabilityTests FabricIntegrationTests FabricInteropTests FabricRuntimeTests FabricSystemTests",
            "calls": "FabricCallMediaTests FabricCapabilityTests FabricSystemTests",
            "capability": "FabricCapabilityTests",
            "media": "FabricCapabilityTests FabricIntegrationTests",
            "mcp": "FabricSystemTests",
            "net": "FabricIntegrationTests FabricNetTests",
            "nio": "FabricCapabilityTests FabricIntegrationTests FabricInteropTests FabricSystemTests",
            "proxy": "FabricAPITests FabricCapabilityTests FabricIntegrationTests FabricInteropTests FabricSyncTests "
                     "FabricSystemTests FabricToolingTests",
            "seed": "FabricCapabilityTests FabricIntegrationTests FabricSystemTests",
            "send": "FabricCapabilityTests FabricIntegrationTests FabricSystemTests",
            "soak": "FabricSystemTests",
            "sso": "FabricCapabilityTests FabricIntegrationTests FabricSystemTests",
            "sync": "FabricCapabilityTests FabricIntegrationTests FabricSystemTests",
        }
        existing = {node["name"] for node in PACKAGE["targets"]}
        added = set(" ".join(peers.values()).split()) - existing
        package = {**PACKAGE, "targets": PACKAGE["targets"] + [target(name, "test") for name in sorted(added)]}
        classes = CLASSES + "".join(f"{name} integration\n" for name in sorted(added))
        for folder, names in peers.items():
            with self.subTest(folder=folder):
                plan = self.select(change(f"Tests/Peers/{folder}/peer.py"), change(path), sources={path: 1},
                                   package=package, classes=classes)
                self.assertEqual(plan["targets"], sorted(["MathTests", *names.split()]))
                self.assertEqual(plan["files"], {})

    def test_narrowed_file_filter_keeps_target_and_matches_canonical_source_location(self):
        path = "Tests/MathTests/Contract+Checks.swift"
        plan = self.select(change(path), sources={path: 2})
        self.assertEqual(plan["files"], {"MathTests": ["Contract+Checks.swift"]})
        self.assertEqual(plan["suites"], ["unit"])
        original = "MathTests.Contract/returnsFour()/Contract+Checks.swift:12:3"
        pattern, = selector.filter_for(plan["filters"]["unit"])
        self.assertRegex(original, pattern)
        self.assertNotRegex(original.replace("MathTests", "HostTests"), pattern)
        self.assertNotRegex(original.replace("+", ""), pattern)
        self.assertTrue(selector.includes(plan, {"fullID": original}))
        self.assertIsNone(selector.includes(plan, {"id": "MathTests.Contract/noSource()"}))
        self.assertFalse(selector.includes(plan, {"fullID": original.replace("+", "")}))

    def test_test_support_and_multilane_targets_keep_the_whole_target(self):
        possibilities = [
            (change("Tests/MathTests/Support/Fake.swift"), 1, CLASSES),
            (change("Tests/MathTests/Fixtures/test.json"), 0, CLASSES),
            (change("Tests/MathTests/RepoInput.swift"), 0, CLASSES),
            (change("Tests/MathTests/Removed.swift", after="000000"), 0, CLASSES),
            (change("Tests/MathTests/Contract.swift"), 2, CLASSES + "MathTests.Calls calls\n"),
        ]
        for changed, count, classes in possibilities:
            with self.subTest(path=changed["path"], classes=classes):
                plan = self.select(changed, sources={changed["path"]: count}, classes=classes)
                self.assertEqual(plan["targets"], ["MathTests"])
                self.assertEqual(plan["files"], {})

    def test_global_unclassifiable_and_ambiguous_inputs_fall_back_to_the_full_gate(self):
        paths = ["Package.swift", "Packaging/Info.plist", "scripts/test.sh", "scripts/prebuild.sh",
                 "scripts/lib/prebuilt.sh", "scripts/test-paths.txt", "mystery.txt", "Build/Debug.xcconfig",
                 "Tests/MathTests/Ignored.swift", "Tests/Peers/unknown/source.py",
                 "Tests/Platform/Smoke.swift", "Sources/Unknown/Thing.swift"]
        for path in paths:
            with self.subTest(path=path):
                self.assertEqual(self.select(change(path))["scope"], "everything")
        self.assertEqual(self.select(change("Sources/Math/Link.swift", before="120000"))["scope"], "everything")
        self.assertEqual(self.select(change("Sources/Math/Value.swift"), package={})["scope"], "everything")
        self.assertEqual(self.select(change("Sources/Math/Value.swift"), runner="")["scope"], "everything")

    def test_generated_banner_in_preimage_keeps_the_full_check_retry_conservative(self):
        path = "Sources/Math/GeneratedResponse.swift"
        changes = [change(path)]
        selector.describe_changes(changes, lambda version, _: (
            b"// Generated by the specification. Do not edit.\n" if version == "base" else b"let x = 4"))
        plan = self.select(*changes)
        self.assertEqual(plan["targets"], ["DirectTests", "HostTests", "MathTests"])
        self.assertEqual(plan["retry"], {"scope": "everything", "targets": [], "files": {}})

    def test_file_filter_requires_witnesses_and_allows_named_expected_skips(self):
        plan = self.select(change("Tests/MathTests/Four.swift"), sources={"Tests/MathTests/Four.swift": 2})
        path = "Tests/MathTests/Four.swift"
        witness = test_result("MathTests", "assertion", path)
        skip = {**test_result("MathTests", "oldPlatform", path, "not run"), "notRunBecause": "Unavailable"}
        for tests, expected in (([], False), ([skip], False), ([skip, witness], True),
                                ([{**witness, "file": "Tests/MathTests/Sibling.swift"}], False)):
            with self.subTest(tests=tests):
                self.assertEqual(selector.selected_set_passed(plan, "unit", {"passed": True, "tests": tests}),
                                 expected)

    def test_full_evidence_checks_both_attempts_and_uses_original_inventory_to_resolve_files(self):
        path = "Tests/MathTests/Four.swift"
        plan = self.select(change(path), sources={path: 1})
        inside = test_result("MathTests", "four", path, "failed", "math-a")
        outside = test_result("MathTests", "sibling", "Sibling.swift", "passed", "math-b")

        def run(suite, job, tests, log="", wall=50):
            report = {"tests": tests, "streams": [{"label": "math-a", "seconds": 5},
                                                  {"label": "math-b", "seconds": 40}]}
            return {"suite": suite, "job": job, "report": report, "seconds": wall,
                    "failures": selector.observed_failures(report, log)}

        full = [run("unit", "first-job", [inside, outside])]
        full.extend(run(suite, suite, []) for suite in selector.TEST_SUITES if suite != "unit")
        full.append(run("unit", "retry-job", [], f"test-report: FAILED {outside['id']} (math-b)"))
        result = selector.measure(plan, full)
        self.assertEqual(result["verdict"], "MISS")
        self.assertEqual((result["selected"], result["total"], result["failures_seen"]), (1, 2, 2))
        self.assertEqual(result["estimated_seconds"], 10)
        self.assertEqual(result["misses"], [{"test": outside["id"], "file": "Sibling.swift", "outcome": "failed",
                                            "jobs": ["retry-job"]}])

    def test_missing_failure_identity_is_incomplete(self):
        path = "Tests/MathTests/Four.swift"
        plan = self.select(change(path), sources={path: 1})
        findings = selector.observed_failures(None, "􀢄 Test ambiguous() recorded an issue", inventory=True)
        result = selector.measure(plan, [{"suite": "inventory-before-build", "job": "1", "failures": findings}])
        self.assertEqual(result["verdict"], "INCOMPLETE")
        self.assertEqual(result["unresolved_failures"][0]["test"], "ambiguous()")
        self.assertEqual(result["missing_suites"], sorted(selector.TEST_SUITES))

    def test_an_interrupted_run_cannot_vouch_for_the_remainder_after_a_named_failure(self):
        finding = {"MathTests.Spec/assertion()": test_result("MathTests", "assertion", "Four.swift", "failed")}
        for status in (None, -15, 124):
            with self.subTest(status=status):
                self.assertTrue(selector.incomplete_result(status, None, finding))
        self.assertFalse(selector.incomplete_result(1, None, finding))


class LedgerReplayTests(unittest.TestCase):
    def test_replay_changed_paths_against_recorded_failures(self):
        cases = json.loads((Path(__file__).parent / "fixtures/proof-plans.json").read_text())
        for case in cases:
            with self.subTest(path=case["path"]):
                plan = selector.select([change(case["path"])], PACKAGE, RUNNER, CLASSES, {})
                self.assertEqual(plan["scope"], case["scope"])
                outcome = selector.includes(plan, {"id": case["test"], "file": "Spec.swift"})
                self.assertEqual(outcome, case["included"])
if __name__ == "__main__":
    unittest.main()
