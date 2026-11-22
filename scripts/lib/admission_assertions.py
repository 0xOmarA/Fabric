"""Read the first failed assertion from this candidate's live test streams."""

import json
import re
from threading import Event, Thread
import time


LOCATION = re.compile(r"/[^/]+\.swift:\d+:\d+$")


def assertion(line):
    try:
        row = json.loads(line)
        event = row["payload"]
        issue = event["issue"]
        identity = event["testID"]
        location = issue.get("sourceLocation") or event.get("_sourceLocation") or {}
        timestamp = event["instant"]["since1970"]
        failed = issue.get("isFailure")
        if not isinstance(failed, bool):
            failed = not issue.get("isKnown") and issue.get("severity") != "warning"
        if (row["kind"] != "event" or event["kind"] != "issueRecorded" or not LOCATION.search(identity)
                or not failed or not isinstance(timestamp, (int, float))):
            return None
        message = next((entry["text"] for entry in event.get("messages", [])
                        if entry.get("symbol") == "fail"), "Assertion failed")
        return {"test": LOCATION.sub("", identity), "at": timestamp, "message": message[:500],
                "file": location.get("fileID"), "line": location.get("line")}
    except (AttributeError, KeyError, TypeError, ValueError):
        return None


class FirstAssertion:
    def __init__(self, repo, checkout, candidate, out, *, each_job=False):
        self.jobs = repo / ".tools/testq/state/jobs"
        self.runs = checkout / ".tools/run"
        self.checkout = str(checkout)
        self.candidate = candidate
        self.output = out / "first-assertion.json"
        self.each_job = each_job
        self.reported_jobs = set()
        self.started = time.time()
        self.offsets = {}
        self.stop = Event()
        self.thread = Thread(target=self.watch)

    def __enter__(self):
        if self.each_job or not self.output.exists():
            self.thread.start()

    def __exit__(self, *_):
        self.stop.set()
        if self.thread.ident is not None:
            self.thread.join()

    def watch(self):
        while True:
            try:
                if self.scan() and not self.each_job:
                    return
            except OSError:
                pass
            if self.stop.wait(0.5):
                # Look once more for a test that failed just before its job exited.
                try:
                    self.scan()
                except OSError:
                    pass
                return

    def scan(self):
        findings = []
        for path in self.jobs.glob("*.json"):
            if path.stem in self.reported_jobs:
                continue
            try:
                job = json.loads(path.read_text())
            except (OSError, ValueError):
                continue
            pid, started = job.get("child_pid"), job.get("started", 0)
            if not pid or job.get("cwd") != self.checkout or started < self.started:
                continue
            if not self.matches(job.get("label", "")):
                continue
            earliest = None
            for run in self.runs.glob(f"*-{pid}"):
                for stream in run.rglob("events-*.jsonl"):
                    try:
                        found = self.read_stream(stream, started)
                    except OSError:
                        continue
                    if found and (earliest is None or found["at"] < earliest["at"]):
                        earliest = {**found, "job": path.stem, "candidate": self.candidate}
            if earliest:
                findings.append(earliest)
        if not findings:
            return False
        if not self.output.exists():
            self.write(self.output, min(findings, key=lambda finding: finding["at"]))
        if self.each_job:
            for finding in findings:
                self.write(self.output.with_name(f"first-assertion-{finding['job']}.json"), finding)
                self.reported_jobs.add(finding["job"])
        return True

    @staticmethod
    def write(output, finding):
        temporary = output.with_suffix(".new")
        temporary.write_text(json.dumps(finding) + "\n")
        temporary.replace(output)

    def matches(self, label):
        owner = label.partition(":")[0]
        if owner == f"admission {self.candidate}" or label.startswith("OWNER speed act selected-"):
            return True
        prefix = owner.removeprefix("merge check ")
        return prefix != owner and len(prefix) >= 7 and self.candidate.startswith(prefix)

    def read_stream(self, path, started):
        with path.open("rb") as stream:
            stream.seek(self.offsets.get(path, 0))
            while line := stream.readline():
                if not line.endswith(b"\n"):
                    break
                self.offsets[path] = stream.tell()
                if b"issueRecorded" not in line:
                    continue
                result = assertion(line)
                if result and result["at"] >= started:
                    return result
        return None
