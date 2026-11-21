"""Release and delivery controls exercised in a temporary repository with fake receipts."""

from datetime import datetime
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS / "preview"))
import certificate
import qualification

PLAN = "B45 | - | - | - | keeps the row still\nA8 | - | - | - | quits\n"
FRAME_PASS = "PASS B45 (rows read in-app at every frame)"
BASIC_PASS = "PASS A8 (outside driver)"
GATE = f"""== B45 (FIRST): {{checkout}}/scripts/acceptance.sh --only B45 --instance 9{{reuse}}
{{build}}  row place 1121-100003-0001 after 0 s
  - the copy was built from commit {{source}}
{FRAME_PASS}
== A8 (group 1): {{checkout}}/scripts/acceptance.sh --only A8 --instance 9 --no-build
  row place 1121-100004-0002 after 0 s
{BASIC_PASS}
== the gate, one line per row
B45   PASS     as expected
A8    PASS     as expected
"""


class PreviewQualificationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.git("init", "-q")
        self.git("config", "user.name", "Release Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        (self.repo / "source.txt").write_text("A")
        self.git("add", "source.txt")
        self.a = self.git("commit-tree", self.git("write-tree"), "-m", "A")
        (self.repo / "source.txt").write_text("B")
        self.git("add", "source.txt")
        self.b = self.git("commit-tree", self.git("write-tree"), "-p", self.a, "-m", "B")
        self.git("update-ref", "refs/heads/develop", self.b)
        self.git("update-ref", "refs/heads/green", self.a)

        signer = patch.object(qualification, "signed_bundle", side_effect=self.fake_signature)
        signer.start()
        self.addCleanup(signer.stop)
        self.older = self.make_bundle("first build", "a")
        self.newer = self.make_bundle("second build", "b")
        self.house = self.root / "delivery"
        self.house.mkdir()
        self.old_delivery = self.house / "Fabric A.app"
        self.new_delivery = self.house / "Fabric B.app"
        self.record_a = self.root / "qualification-a.json"
        self.record_b = self.root / "qualification-b.json"
        certificate.write_json(self.record_a, self.qualify(self.a, self.older))
        qualification.copy(self.older, self.record_a, self.old_delivery, self.repo)

    def git(self, *args):
        return certificate.git(self.repo, *args).stdout.strip()

    def make_bundle(self, content, build_id):
        app = self.root / f"source-{build_id}" / "Fabric.app"
        app.mkdir(parents=True)
        (app / "binary").write_text(content)
        (app / "build-id").write_text(build_id * 32)
        (app / "link").symlink_to("binary")
        return app

    @staticmethod
    def fake_signature(app):
        return {"sha256": qualification.bundle_digest(app),
                "build_id": (app / "build-id").read_text(),
                "signing": {"verified": True, "cdhash": "0" * 40}}

    def qualify(self, commit, app, *, runs=11, summary=11, gate=GATE, gate_commit=None, gate_tree=None,
                source=None, fresh=True, build_exit=0, build_ended=2):
        identity = qualification.artifact(self.repo, commit, app)
        logs = Path(tempfile.mkdtemp(dir=self.root))
        checkout = str(self.root / "lead-check")
        state = logs / "limiter"
        (state / "jobs" / "done").mkdir(parents=True)
        clock = datetime(2026, 11, 21, 10).timestamp()
        build_id = "1121-100001-0000"
        gate_commit = gate_commit or commit
        gate_tree = gate_tree or self.git("rev-parse", f"{gate_commit}^{{tree}}")

        def job(job_id, kind, seconds, **fields):
            certificate.write_json(state / "jobs" / "done" / f"{job_id}.json", {
                "id": job_id, "class": kind, "cwd": checkout, "status": "done", "exit": 0,
                "submitted": clock + seconds, "started": clock + seconds, **fields,
            })

        job(build_id, "build", 1, exit=build_exit, ended=clock + build_ended,
            cmd=[f"{checkout}/scripts/bundle.sh", "assemble", "--suite", "gui",
                 "--output", f"{checkout}/.build/acceptance/bundle"])
        job("1121-100003-0001", "row", 3, label="acceptance B45 instance 9")
        job("1121-100004-0002", "row", 4, label="acceptance A8 instance 9")
        for index in range(1, runs + 1):
            job_id = f"1121-1001{index:02}-{index:04x}"
            job(job_id, "row", 60 + index, label="acceptance B45 instance 9")
            (logs / f"repeats-B45-{index}.log").write_text(
                f"  row place {job_id} after 0 s\n{FRAME_PASS}\n")
        repeats = (
            f"at {commit[:10]}, started 10:01:00\n"
            f"ROW B45: {summary} passed, 0 failed, 0 without a result, of 11\n"
            "ended 10:02:00\n"
        )
        session = (f"rows started 10:00:00 at {gate_commit} tree {gate_tree} in {checkout}\n"
                   "rows ended 10:00:05 exit 0\n")
        gate = gate.format(checkout=checkout, reuse="" if fresh else " --no-build",
                           build=f"  queued build {build_id}\n" if fresh else "", source=source or gate_commit)
        build = (
            "PASS bundle.sh verify: codesign --verify --deep --strict\n"
            f"all checks passed\ncommit:  {commit}\n"
            f"bundle:  app.fabric.mac 0.1.0 (1), build ID {identity['build_id']}\n"
            f"{qualification.BUILD_RECEIPT}{json.dumps(identity)}\n"
        )
        log_paths = []
        for name, contents in (
            ("plan", PLAN),
            ("gate", gate),
            ("session", session),
            ("repeats", repeats),
            ("build", build),
        ):
            path = logs / f"{name}.log"
            path.write_text(contents)
            log_paths.append(path)
        return qualification.qualify(self.repo, commit, app, *log_paths, state)

    def advance_green(self):
        self.git("update-ref", "refs/heads/green", self.b)

    def assert_older_kept(self):
        self.assertEqual((self.old_delivery / "binary").read_text(), "first build")
        self.assertFalse(self.new_delivery.exists())

    def test_pending_build_cannot_displace_qualified_build(self):
        self.advance_green()
        with self.assertRaises(FileNotFoundError):
            qualification.copy(self.newer, self.record_b, self.new_delivery, self.repo)
        self.assert_older_kept()

        # Show that receiving the complete record allows an independent delivery.
        certificate.write_json(self.record_b, self.qualify(self.b, self.newer))
        qualification.copy(self.newer, self.record_b, self.new_delivery, self.repo)
        self.assertEqual((self.new_delivery / "binary").read_text(), "second build")
        self.assertEqual((self.old_delivery / "binary").read_text(), "first build")

    def test_missing_twelfth_run_is_refused_even_with_a_passing_summary(self):
        self.advance_green()
        with self.assertRaisesRegex(certificate.Refusal, "eleven individually"):
            self.qualify(self.b, self.newer, runs=10)
        with self.assertRaisesRegex(certificate.Refusal, "eleven additional"):
            self.qualify(self.b, self.newer, runs=10, summary=10)

        record = self.qualify(self.b, self.newer)
        record["repeat_runs"]["B45"].pop()
        certificate.write_json(self.record_b, record)
        with self.assertRaisesRegex(certificate.Refusal, "eleven individually"):
            qualification.copy(self.newer, self.record_b, self.new_delivery, self.repo)
        self.assert_older_kept()

    def test_swapped_artifact_is_refused_at_source_and_incoming(self):
        self.advance_green()
        certificate.write_json(self.record_b, self.qualify(self.b, self.newer))
        (self.newer / "binary").write_text("different bundle with the same build ID")
        with self.assertRaisesRegex(certificate.Refusal, "differs from the qualification"):
            qualification.copy(self.newer, self.record_b, self.new_delivery, self.repo)

        incoming = qualification.incoming_path(self.new_delivery)
        incoming.mkdir()
        shutil.copyfile(self.record_b, incoming / "qualification.json")
        shutil.copytree(self.newer, incoming / "Fabric.app", symlinks=True)
        with self.assertRaisesRegex(certificate.Refusal, "differs from the qualification"):
            qualification.publish(self.new_delivery)
        self.assert_older_kept()

    def test_certificate_for_another_commit_stops_release_before_checkout(self):
        self.git("update-ref", "-d", "refs/heads/green")
        report = self.root / "whole-check.log"
        report.write_text("fixture whole check passed\n")
        certificate.certify(self.repo, self.a, report)
        certificate.require(self.repo, self.a)
        fixture_scripts = self.repo / "scripts"
        (fixture_scripts / "preview").mkdir(parents=True)
        shutil.copy(SCRIPTS / "preview.sh", fixture_scripts)
        shutil.copy(SCRIPTS / "preview/certificate.py", fixture_scripts / "preview")
        for flags in ([], ["--proof"]):
            result = subprocess.run(
                ["/bin/bash", str(fixture_scripts / "preview.sh"), "build",
                 "--channel", "release", "--ref", self.b, *flags],
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 1)
            self.assertIn("whole-check certificate does not certify", result.stderr)
            self.assertFalse((self.repo / ".build" / "preview-source").exists())
        self.assert_older_kept()

    def test_green_takes_precedence_and_allows_its_ancestors(self):
        report = self.root / "whole-check.log"
        report.write_text("fixture whole check passed\n")
        certificate.certify(self.repo, self.b, report)
        with self.assertRaisesRegex(certificate.Refusal, "outside green"):
            certificate.require(self.repo, self.b)
        self.advance_green()
        self.assertEqual(certificate.require(self.repo, self.a), {"green": self.b})
        self.assertEqual(certificate.require(self.repo, self.b), {"green": self.b})

    def test_missing_planned_row_is_refused(self):
        self.advance_green()
        with self.assertRaisesRegex(certificate.Refusal, "gate results differ"):
            self.qualify(self.b, self.newer, gate=GATE.replace(BASIC_PASS + "\n", ""))
        self.assert_older_kept()

    def test_gate_copy_from_another_commit_or_tree_is_refused(self):
        self.advance_green()
        with self.assertRaisesRegex(certificate.Refusal, "commit or tree differ"):
            self.qualify(self.b, self.newer, gate_commit=self.a)
        with self.assertRaisesRegex(certificate.Refusal, "commit or tree differ"):
            self.qualify(self.b, self.newer, gate_tree=self.git("rev-parse", f"{self.a}^{{tree}}"))
        with self.assertRaisesRegex(certificate.Refusal, "different or unknown source"):
            self.qualify(self.b, self.newer, source=self.a)
        record = self.qualify(self.b, self.newer)
        record["test_copy"]["tree"] = self.git("rev-parse", f"{self.a}^{{tree}}")
        certificate.write_json(self.record_b, record)
        with self.assertRaisesRegex(certificate.Refusal, "commit or tree differ"):
            qualification.copy(self.newer, self.record_b, self.new_delivery, self.repo)
        self.assert_older_kept()

    def test_first_row_must_build_successfully_before_any_row_runs(self):
        self.advance_green()
        with self.assertRaisesRegex(certificate.Refusal, "first row did not build"):
            self.qualify(self.b, self.newer, fresh=False)
        with self.assertRaisesRegex(certificate.Refusal, "was not a successful build"):
            self.qualify(self.b, self.newer, build_exit=1)
        with self.assertRaisesRegex(certificate.Refusal, "ran out of order"):
            self.qualify(self.b, self.newer, build_ended=4)
        self.assert_older_kept()

    def test_restart_refuses_interrupted_copy_and_partial_payload(self):
        self.advance_green()
        certificate.write_json(self.record_b, self.qualify(self.b, self.newer))

        def interrupt(_source, destination, **_):
            destination.mkdir()
            (destination / "binary").write_text("part of the second build")
            (destination / "build-id").write_text("b" * 32)
            raise KeyboardInterrupt

        with patch.object(qualification.shutil, "copytree", side_effect=interrupt):
            with self.assertRaises(KeyboardInterrupt):
                qualification.copy(self.newer, self.record_b, self.new_delivery, self.repo)
        result = subprocess.run(
            [sys.executable, "-B", str(SCRIPTS / "preview/qualification.py"),
             "--repo", str(self.repo), "copy", "--app", str(self.newer),
             "--record", str(self.record_b), "--destination", str(self.new_delivery)],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn(".incoming already exists", result.stderr)
        with self.assertRaisesRegex(certificate.Refusal, "differs from the qualification"):
            qualification.publish(self.new_delivery)
        self.assert_older_kept()


if __name__ == "__main__":
    unittest.main()
