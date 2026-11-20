#!/usr/bin/env python3
"""Read Git and retained limiter data. No builds, checkouts, or tests are started."""

import argparse
from collections import defaultdict
from datetime import datetime
import functools
import json
from pathlib import Path
import re
from statistics import median
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import shadow_selector as selector

JOB_LABEL = re.compile(r"^(?:merge check|fast merge) ([0-9a-f]{8,40})(?:[: ]|$)")
BANNER = re.compile(r"^(?:checked|fast) candidate ([0-9a-f]{8,40}) = (?:develop )?([0-9a-f]{8,40}) \+([^;\n]+)",
                    re.MULTILINE)
TEST_LABELS = frozenset(selector.TEST_SUITES)


class Replay:
    def __init__(self, repo, graphs, until):
        self.repo, self.graphs, self.until = repo, graphs, until
        self.since = until - 96 * 3600
        self.stage_labels = {}
        self.stage_text = {}
        self.heads = {}
        self.jobs = defaultdict(list)
        self.attempt_bases = {}
        self.logs = defaultdict(set)
        self.suite_costs = defaultdict(list)
        self.blob_counts = {}
        self.run_dir = repo / ".tools/run"
        self.job_logs = repo / ".tools/testq/state/logs"
        self.blobs = subprocess.Popen(("git", "cat-file", "--batch"), cwd=repo, stdin=subprocess.PIPE,
                                      stdout=subprocess.PIPE)

    @functools.lru_cache(maxsize=None)
    def git(self, *args):
        return subprocess.run(("git", *args), cwd=self.repo, capture_output=True, check=True).stdout

    @functools.lru_cache(maxsize=None)
    def resolve(self, head):
        try:
            return self.git("rev-parse", "--verify", f"{head}^{{commit}}").decode().strip()
        except subprocess.CalledProcessError:
            return None

    def landings(self):
        entries = [line.split("\t", 1) for line in self.git(
            "reflog", "show", "--date=iso-strict", "--format=%H%x09%gD", "develop").decode().splitlines()]
        result = {}
        for (candidate, ref), (base, _) in zip(entries, entries[1:]):
            timestamp = datetime.fromisoformat(ref.split("@{")[1][:-1]).timestamp()
            if candidate != base and self.since <= timestamp <= self.until:
                result[candidate] = (base, timestamp)
        return result

    def archive(self):
        folder = self.repo / ".build/lead-tools-copy"
        for pattern in ("checked-merge-*.log", "fast-merge-*.log", "finish-*.log"):
            for path in sorted(folder.glob(pattern)):
                log = path.read_text(errors="replace")
                matches = list(BANNER.finditer(log))
                for idx, match in enumerate(matches):
                    candidate, base = map(self.resolve, match.groups()[:2])
                    if not candidate or not base:
                        continue
                    self.attempt_bases[candidate] = base
                    heads = re.findall(r"\b([0-9a-f]{7,64})@", match[3])
                    if heads:
                        self.heads[candidate] = [self.resolve(head) or head for head in heads]
                    self.logs[candidate].add(path.name)
                    part = log[match.end():matches[idx + 1].start() if idx + 1 < len(matches) else None]
                    for (label, job, status, seconds), excerpt in selector.step_logs(part):
                        self.stage_labels[job] = (candidate, label, int(status), int(seconds))
                        self.stage_text[job] = excerpt
        state = self.repo / ".tools/testq/state/jobs"
        seen = set()
        for directory in (state, state / "done"):
            for path in directory.glob("*.json"):
                job_id = path.stem
                if job_id in seen:
                    continue
                seen.add(job_id)
                try:
                    j = json.loads(path.read_text())
                except (OSError, ValueError):
                    continue
                if not j.get("started") or not j.get("ended") or j["ended"] > self.until:
                    continue
                if j["ended"] < self.since - 12 * 3600:
                    continue
                match = JOB_LABEL.match(j.get("label", ""))
                header = self.stage_labels.get(job_id)
                if header:
                    candidate, step, _, seconds = header
                elif match:
                    candidate = self.resolve(match[1])
                    step = j["label"][match.end():].strip()
                    seconds = j["ended"] - j["started"]
                else:
                    continue
                if not candidate:
                    continue
                command = j.get("cmd", [])
                actual_suite = next((command[i + 1] for i, word in enumerate(command[:-1])
                                     if word.endswith("/test.sh") and command[i + 1] in TEST_LABELS), None)
                if actual_suite and step not in TEST_LABELS:
                    if not step.startswith("inventory"):
                        step = actual_suite
                full = step in TEST_LABELS and not any(
                    word == "--filter" or word.startswith("--filter=") or word == "--shard" for word in command)
                j.update(step=step, seconds=seconds, full_suite=full)
                if full and j.get("exit") == 0:
                    self.suite_costs[step].append(seconds)
                self.jobs[candidate].append(j)
        # The wrapper's suite rows can outlive the limiter metadata. Keep their
        # failed job evidence, and leave a missing raw report marked as such.
        for job, (candidate, step, status, seconds) in self.stage_labels.items():
            if job in seen:
                continue
            when = datetime.fromtimestamp(self.until).astimezone()
            try:
                started = datetime.strptime(f"{when.year}-{job[:4]}-{job[5:11]}", "%Y-%m%d-%H%M%S")
                timestamp = started.replace(tzinfo=when.tzinfo).timestamp()
            except ValueError:
                continue
            ended = timestamp + seconds
            if self.since - 12 * 3600 <= ended <= self.until:
                self.jobs[candidate].append(dict(id=job, step=step, exit=status, seconds=seconds,
                                                 started=timestamp, ended=ended, full_suite=step in TEST_LABELS))

    @functools.lru_cache(maxsize=None)
    def job_evidence(self, job_id, pid, started, ended, inventory):
        paths = list(self.run_dir.glob(f"*-{pid}/test-report.json")) if pid else []
        matches = [p for p in paths if started <= p.stat().st_mtime <= ended + 1]
        try:
            report = json.loads(matches[0].read_text()) if len(matches) == 1 else None
        except (OSError, ValueError):
            report = None
        log = ""
        path = self.job_logs / f"{job_id}.log"
        if path.exists():
            with path.open("rb") as handle:
                handle.seek(max(0, path.stat().st_size - 512 * 1024))
                log = handle.read().decode(errors="replace")
        evidence = log + "\n" + self.stage_text.get(job_id, "")
        return report, selector.observed_failures(report, evidence, inventory=inventory), bool(log or report)

    def evidence(self, jobs):
        runs = []
        for job in sorted(jobs, key=lambda row: row["started"]):
            step, job_id = job["step"], job["id"]
            if step not in TEST_LABELS and not step.startswith("inventory"):
                continue
            report, failures, available = self.job_evidence(
                job_id, job.get("child_pid"), job["started"], job["ended"], step.startswith("inventory"))
            # Inventory or narrowed results supply failure evidence, never a full-suite input or cost.
            suite = step if job["full_suite"] else f"partial:{step}"
            runs.append({"suite": suite, "job": job_id, "seconds": job["seconds"],
                         "report": report, "failures": failures,
                         "incomplete": (not available
                                        or selector.incomplete_result(job.get("exit"), report, failures))})
        return runs

    def count_blob(self, sha):
        if sha not in self.blob_counts:
            self.blobs.stdin.write(sha + b"\n")
            self.blobs.stdin.flush()
            header = self.blobs.stdout.readline().split()
            if len(header) != 3 or header[1] != b"blob":
                raise ValueError(f"invalid test blob {sha!r}: {header!r}")
            content = self.blobs.stdout.read(int(header[2]))
            if self.blobs.stdout.read(1) != b"\n":
                raise ValueError("truncated git object stream")
            self.blob_counts[sha] = len(selector.TEST_STAMP.findall(content))
        return self.blob_counts[sha]

    @functools.lru_cache(maxsize=None)
    def source_inventory(self, candidate):
        result = {}
        for record in self.git("ls-tree", "-r", "-z", candidate, "Tests").split(b"\0"):
            if not record:
                continue
            header, _, raw = record.partition(b"\t")
            name = raw.decode(errors="surrogateescape")
            path = Path(name)
            parts = path.parts
            if len(parts) < 3 or path.suffix != ".swift" or any(
                    part.lower() in selector.COMPONENTS for part in parts):
                continue
            mode, kind, blob = header.split()
            if kind == b"blob" and mode != b"120000":
                result[name] = self.count_blob(blob)
        return result

    def assess(self, candidate, base, jobs, alternatives=None):
        changes = selector.changes_from_raw(self.git(
            "diff", "--raw", "-z", "--no-renames", base, candidate, "--"))
        commits = {"base": base, "candidate": candidate}
        selector.describe_changes(changes, lambda name, path: self.git("show", f"{commits[name]}:{path}"))
        sources = self.source_inventory(candidate)
        try:
            manifest = self.git("rev-parse", f"{candidate}:Package.swift").decode().strip()
            package = json.loads((self.graphs / f"{manifest}.json").read_text())
            script = self.git("show", f"{candidate}:scripts/test.sh").decode(errors="replace")
            classes = self.git("show", f"{candidate}:scripts/test-classes.txt").decode(errors="replace")
        except (OSError, ValueError, subprocess.CalledProcessError):
            package, script, classes = {}, "", ""
        plan = selector.select(changes, package, script, classes, sources)
        counts = selector.source_counts(package, sources)
        default_wall = {suite: median(times) for suite, times in self.suite_costs.items() if times}
        runs = self.evidence(jobs)
        selector.recover_failure_sources(self.repo, candidate, plan, runs)
        data = selector.measure(plan, runs, counts, default_wall)
        builds = [j["seconds"] for j in sorted(jobs, key=lambda item: item["started"])
                  if j["step"] == "build" and j.get("exit") == 0]
        if data["estimated_seconds"] is not None and builds:
            data["estimated_tests_plus_build_seconds"] = round(data["estimated_seconds"] + builds[0], 2)
        else:
            data["estimated_tests_plus_build_seconds"] = None
        heads = self.heads.get(candidate)
        if not heads:
            parents = [line.split() for line in self.git("log", "--first-parent", "--format=%P",
                                                        f"{base}..{candidate}").decode().splitlines()]
            heads = [sha for chain in reversed(parents) for sha in chain[1:]] or [candidate]
        return {"candidate": candidate, "base": base, "heads": heads, "related_attempts": alternatives or [],
                "archive_logs": sorted(self.logs[candidate]), "jobs": [j["id"] for j in jobs],
                **plan, **data}

    def run(self, output):
        try:
            self.archive()
            landed = self.landings()
            attempts = {candidate: base for candidate, base in self.attempt_bases.items()
                        if candidate not in landed and self.jobs.get(candidate)}
            for candidate, (base, when) in sorted(landed.items(), key=lambda pair: pair[1][1]):
                exact = self.jobs[candidate]
                related = sorted(sha for sha, prior in attempts.items() if prior == base)
                record = self.assess(candidate, base, exact, related)
                print(json.dumps({"kind": "historical-landing", "published_at": datetime.fromtimestamp(
                    when).astimezone().isoformat(), **record}), file=output)
            for candidate, base in sorted(attempts.items()):
                jobs = self.jobs[candidate]
                if not any(self.since <= job["ended"] <= self.until for job in jobs):
                    continue
                record = self.assess(candidate, base, jobs)
                print(json.dumps({"kind": "historical-attempt", **record}), file=output)
        finally:
            self.blobs.stdin.close()
            self.blobs.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, required=True)
    parser.add_argument("--graphs", type=Path, required=True)
    parser.add_argument("--until", required=True, help="ISO timestamp with timezone")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    with args.out.open("w", encoding="utf-8") as output:
        Replay(args.repo, args.graphs, datetime.fromisoformat(args.until).timestamp()).run(output)


if __name__ == "__main__":
    main()
