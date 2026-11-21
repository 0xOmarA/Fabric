"""Checks for the shadow proof's receipts and named Swift Testing cases."""
import importlib.util
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location(
    "feature_proof", Path(__file__).with_name("feature-proof.py")
)
proof = importlib.util.module_from_spec(spec)
spec.loader.exec_module(proof)

NAME = "FabricComponentsTests.StandardRowGeometryTests/pitchTracksDrawnPreviewLines(_:)"
FULL_ID = NAME + "/StandardRowGeometryTests.swift:10:6"


def event(kind, test=None, case=None):
    payload = {"kind": kind}
    if test is not None:
        payload.update(testID=test, iteration=1)
    if case is not None:
        payload["_testCase"] = {"id": case}
    return {"kind": "event", "payload": payload}


class FeatureProofTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()

    def events(self, *events):
        stream = self.root / "events.jsonl"
        stream.write_text("\n".join(map(json.dumps, events)))
        return stream

    def completed_test(self):
        return [
            event("testStarted", FULL_ID),
            event("testCaseStarted", FULL_ID, "0"),
            event("testCaseEnded", FULL_ID, "0"),
            event("testCaseStarted", FULL_ID, "1"),
            event("testCaseEnded", FULL_ID, "1"),
            event("testCaseStarted", FULL_ID, "2"),
            event("testCaseEnded", FULL_ID, "2"),
            event("testEnded", FULL_ID),
        ]

    def test_uses_exact_identity_without_source_coordinates(self):
        stream = self.events(event("runStarted"), *self.completed_test(), event("runEnded"))
        self.assertEqual(proof.check_events(stream, {NAME: 3}), [])

    def test_successful_run_cannot_cover_a_missing_test(self):
        stream = self.events(event("runStarted"), *self.completed_test(), event("runEnded"))
        missing = NAME.replace("pitchTracks", "missing")
        self.assertEqual(len(proof.check_events(stream, {NAME: 3, missing: 0})), 1)
        self.assertIn(missing, proof.check_events(stream, {NAME: 3, missing: 0})[0])

    def test_skip_cannot_cover_a_manifest_entry(self):
        stream = self.events(event("runStarted"), event("testSkipped", FULL_ID), event("runEnded"))
        self.assertTrue(proof.check_events(stream, {NAME: 0}))

    def test_missing_argument_case_and_mismatched_case_are_refused(self):
        for case_events in (
            self.completed_test()[:-3] + [event("testEnded", FULL_ID)],
            self.completed_test()[:-2] + [event("testCaseEnded", FULL_ID, "wrong"), event("testEnded", FULL_ID)],
        ):
            with self.subTest(case_events=case_events):
                stream = self.events(event("runStarted"), *case_events, event("runEnded"))
                self.assertEqual(
                    proof.check_events(stream, {NAME: 3}),
                    [f"{NAME} did not finish its 3 argument cases"],
                )

    def test_missing_run_completion_is_refused(self):
        stream = self.events(event("runStarted"), *self.completed_test())
        self.assertEqual(
            proof.check_events(stream, {NAME: 3}),
            ["the event stream did not finish exactly one run"],
        )

    def test_stale_receipt_does_not_fall_back_to_a_build(self):
        with patch.object(proof.subprocess, "run") as command:
            command.return_value.returncode = 1
            command.return_value.stdout = "HEAD's tree is new, the build was made from old"
            command.return_value.stderr = ""
            with self.assertRaisesRegex(proof.ProofError, "prebuild record does not hold"):
                proof.run_proof(self.root, self.root, {})
        command.assert_called_once()

    def test_replaced_product_with_preserved_mtime_is_refused(self):
        products = self.root / "products"
        products.mkdir()
        binary = products / "FabricComponentsTests"
        binary.write_text("executable")
        binary.chmod(0o755)
        first = proof.file_stamp(binary)
        receipt = (*first[:3], first[4] + 1, first[4] + 1)
        self.assertEqual(proof.product_stamps(self.root, products, [binary], receipt), {binary: first})
        modified = (*first[:4], first[4] + 2)
        with patch.object(proof, "file_stamp", return_value=modified):
            with self.assertRaisesRegex(proof.ProofError, "product changed after the prebuild record"):
                proof.product_stamps(self.root, products, [binary], receipt)


if __name__ == "__main__":
    unittest.main()
