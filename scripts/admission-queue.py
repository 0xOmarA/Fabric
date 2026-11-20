#!/usr/bin/env python3
"""Read READY hand-ins, check detached merge candidates and publish by fast-forward.

Run one copy per repository. It owns the lead scratch checkout and publication
while it runs. SIGTERM stops admission after the current stage returns.
"""

import argparse
from collections import Counter
from dataclasses import dataclass
from datetime import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time


HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "lib"))
import shadow_selector as selector

PYTHON = "/usr/bin/python3"
DEVELOP = "refs/heads/develop"
SUITES = selector.TEST_SUITES
STEPS = (*SUITES, "lint", "build", "inventory-before-build", "inventory-after-build",
         "inventory-after-build-design", "lint-graphs")
JOB_ID = r"\d{4}-\d{6}-[0-9a-f]{4}"
STEP = re.compile(fr"^([\w-]+): ({JOB_ID}) done exit=(\d+) took=\d+s", re.MULTILINE)
HEAD = re.compile(r"[0-9a-f]{7,64}", re.ASCII)
FORBIDDEN = re.compile(r"co-authored-by|claude|anthropic|codex|openai|chatgpt", re.IGNORECASE)
STOP = False


class Refused(RuntimeError):
    """Evidence rules out a submitted head."""


class Blocked(RuntimeError):
    """The worker must stop modifying refs until the operational problem is resolved."""


@dataclass(frozen=True)
class Request:
    branch: str
    head: str
    title: str
    tag: str


def git(repo, *args, check=True, binary=False):
    remote = args[0] in ("ls-remote", "push")
    try:
        encoding = {} if binary else {"encoding": "utf-8", "errors": "replace"}
        result = subprocess.run(("git", "-C", str(repo), *args), **encoding,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                timeout=120 if remote else None,
                                env={**os.environ, "GIT_TERMINAL_PROMPT": "0"})
    except subprocess.TimeoutExpired as error:
        raise Blocked(f"git {args[0]} timed out") from error
    if check and result.returncode:
        detail = result.stderr.decode(errors="replace") if binary else result.stderr
        raise Blocked(detail.strip() or f"git {args[0]} exited {result.returncode}")
    return result


def atomically(path, contents):
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                     prefix=f".{path.name}-", delete=False) as f:
        temporary = f.name
        f.write(contents)
        f.flush()
        os.fsync(f.fileno())
    os.replace(temporary, path)


def load(path, default=None):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return default


def stop(*_):
    global STOP
    STOP = True


class Queue:
    def __init__(self, args, lock):
        self.repo, self.scratch, self.state = args.repo, args.scratch, args.state
        self.ready, self.lock, self.args = args.ready, lock, args
        self.status = self.state / "status.txt"
        self.progress = self.state / "state.json"
        self.publication = self.state / "publication.json"
        self.ledger = self.state / "shadow.jsonl"
        self.history = load(self.progress, {"resolved": {}, "last": {}})
        if args.from_now and not self.progress.exists():
            snapshot = self.ready.read_bytes()
            complete = snapshot[:snapshot.rfind(b"\n") + 1]
            self.history["ready_prefix"] = [len(complete), hashlib.sha256(complete).hexdigest()]
            atomically(self.progress, json.dumps(self.history) + "\n")
        self.tools = self.prepare_tools()
        self.signers = self.find_signers()
        self.revisions = {}
        self.active = set()
        self.held = []
        self.waiting = 0
        self.current = None
        self.status_message = ""
        self.rendered_status = None
        self.hold_tags = set(args.hold_tag)
        self.held_logged = self.history.setdefault("held_logged", {})
        self.superseded = self.history.setdefault("superseded", {})

    def prepare_tools(self):
        # Patch private copies. A changed lead script must still accept the proof-only patch.
        folder = Path(tempfile.mkdtemp(prefix="tools-", dir=self.state))
        scripts = folder / ".build"
        scripts.mkdir()
        for name in ("checked-merge.sh", "merge-check-at.sh"):
            shutil.copy2(self.repo / ".build" / name, scripts / name)
            copy = scripts / name
            source = copy.read_text()
            source = re.sub(r"(?m)^R=.*$", 'R="$ADMISSION_QUEUE_ROOT"', source, count=1)
            if name == "merge-check-at.sh":
                source = re.sub(r"(?m)^W=.*$", 'W="$MERGE_CHECK_W"', source, count=1)
            copy.write_text(source)
        patch = HERE / "lib/admission-queue-tools.patch"
        result = subprocess.run(("/usr/bin/patch", "-p1", "-F", "0", "--batch", "--forward", "-i", str(patch)),
                                cwd=folder, capture_output=True, text=True)
        if result.returncode:
            raise Blocked(f"lead tools no longer match the admission patch: {result.stdout.strip()}")
        return scripts

    def find_signers(self):
        if self.args.allowed_signers:
            return self.args.allowed_signers
        configured = git(self.repo, "config", "--path", "--get", "gpg.ssh.allowedSignersFile", check=False)
        if configured.returncode == 0:
            return (self.repo / configured.stdout.strip()).resolve()
        key = git(self.repo, "config", "--get", "user.signingkey").stdout.strip()
        if not re.fullmatch(r"(?:ssh-ed25519|ssh-rsa|ecdsa-sha2-[\w-]+) [A-Za-z0-9+/=]+", key):
            raise Blocked("configure an allowed signers file or an SSH public key for this checkout")
        signers = self.state / "allowed-signers"
        atomically(signers, f"local-signer {key}\n")
        return signers

    def event(self, kind, detail, heads=(), resolved=None, persist=False):
        message = " ".join(str(detail).split())
        timestamp = datetime.now().astimezone().isoformat(timespec="seconds")
        with (self.state / "events.log").open("a", encoding="utf-8") as file:
            file.write(f"{timestamp} | {kind} | {message}\n")
        if resolved:
            self.history["resolved"].update({head: resolved for head in heads})
            self.history["last"][kind] = message
        elif kind == "MISS":
            self.history["last"][kind] = message
            persist = True
        if resolved or persist:
            atomically(self.progress, json.dumps(self.history, sort_keys=True) + "\n")
        self.status_message = f"{timestamp} {kind}: {message}"
        if kind in ("preflight", "selecting", "selected check", "checking", "retrying", "publishing",
                    "auditing", "reverting"):
            self.current = (kind, message, time.monotonic())
        elif kind in ("idle", "stopped"):
            self.current = None
        self.write_status()
        print(self.status_message, flush=True)

    def write_status(self):
        seen = self.history["last"]
        stage = "idle"
        if self.current:
            kind, detail, started = self.current
            stage = f"{kind} for {int(time.monotonic() - started)}s | {detail}"
        held = "".join(f"  {request.branch} | {request.head} | {request.tag}\n" for request in self.held) or "  —\n"
        contents = (f"{self.status_message}\nCurrent stage: {stage}\nWaiting heads: {self.waiting}\n"
                    f"Last landed: {seen.get('landed', '—')}\nLast refused: {seen.get('refused', '—')}\n"
                    f"Last reverted: {seen.get('reverted', '—')}\n"
                    f"Last selector miss: {seen.get('MISS', '—')}\n"
                    f"Held:\n{held}")
        if contents != self.rendered_status:
            atomically(self.status, contents)
            self.rendered_status = contents

    def read_requests(self):
        resolved = self.history["resolved"]
        # A concurrent writer may still be writing the last line.
        snapshot = self.ready.read_bytes()
        if "ready_prefix" in self.history:
            length, digest = self.history["ready_prefix"]
            if hashlib.sha256(snapshot[:length]).hexdigest() != digest:
                raise Blocked("the READY file's recorded starting prefix changed")
            snapshot = snapshot[length:]
        for raw in snapshot.split(b"\n")[:-1]:
            line = raw.decode("utf-8", errors="replace")
            fields = [field.strip() for field in line.split("|")]
            if len(fields) < 6 or not re.fullmatch(r"\d\d:\d\d(?::\d\d)?", fields[0]):
                continue
            branch, word = fields[1:3]
            title = fields[5] if len(fields) >= 7 else ""
            tag = fields[-1]
            if not HEAD.fullmatch(word) or not branch:
                key = hashlib.sha256(line.encode()).hexdigest()
                if key not in resolved:
                    self.event("refused", f"{branch or '(unnamed)'}: malformed READY head {word!r}",
                               (key,), "refused")
                continue
            head = self.revisions.get(word)
            if not head:
                result = git(self.repo, "rev-parse", "--verify", f"{word}^{{commit}}", check=False)
                if not result.returncode:
                    head = result.stdout.strip()
                    self.revisions[word] = head
            if not head:
                if word not in resolved:
                    self.event("refused", f"{branch}: cannot resolve {word} to one commit", (word,), "refused")
                continue
            yield Request(branch, head, title, tag)

    def pending(self):
        by_branch, latest_head = {}, {}
        resolved = self.history["resolved"]
        requests = list(self.read_requests())
        for request in requests:
            if request.head in self.superseded.get(request.branch, ()):
                continue
            # Another line for the same hash can release it, but isn't a newer revision.
            by_branch.setdefault(request.branch, {})[request.head] = request
            latest_head[request.head] = request
            if request.head not in resolved and request.tag in self.hold_tags:
                holds = self.held_logged.setdefault(request.head, [])
                label = [request.branch, request.tag]
                if label not in holds:
                    holds.append(label)
                    self.event("held", f"{request.branch} {request.head} {request.tag} held for the lead",
                               persist=True)

        latest_branch = {branch: revisions[next(reversed(revisions))]
                         for branch, revisions in by_branch.items()}
        for request in requests:
            newer = latest_branch.get(request.branch)
            if newer and request.head != newer.head and resolved.get(request.head) != "landed":
                older = self.superseded.setdefault(request.branch, [])
                if request.head not in older:
                    older.append(request.head)
                    self.event("superseded", f"{request.branch} {request.head} by {newer.head}", persist=True)

        waiting, held = {}, {}
        for request in latest_branch.values():
            if request.head in resolved or request.head in self.superseded.get(request.branch, ()):
                continue
            latest = latest_head[request.head]
            if ([latest.branch, latest.tag] in self.held_logged.get(request.head, ())
                    or latest.tag in self.hold_tags):
                held[request.head] = latest
            else:
                waiting.setdefault(request.head, request)
        self.held = list(held.values())
        self.waiting = len(waiting.keys() - self.active)
        self.write_status()
        return list(waiting.values())

    def includes_hold(self, base, head):
        return any(self.ancestor(request.head, head) and not self.ancestor(request.head, base)
                   for request in self.held)

    def eligible(self, heads, base):
        waiting = {request.head for request in self.pending()}
        return waiting.issuperset(heads) and not any(self.includes_hold(base, head) for head in heads)

    def ancestor(self, first, second):
        result = git(self.repo, "merge-base", "--is-ancestor", first, second, check=False)
        if result.returncode not in (0, 1):
            raise Blocked(result.stderr.strip())
        return result.returncode == 0

    def verify(self, base, request):
        for commit in git(self.repo, "rev-list", f"{base}..{request.head}").stdout.splitlines():
            signed = git(self.repo, "-c", f"gpg.ssh.allowedSignersFile={self.signers}",
                         "verify-commit", commit, check=False)
            if signed.returncode:
                raise Refused(f"signature did not verify for {commit[:12]}")
            message = git(self.repo, "show", "-s", "--no-notes", "--format=%B", commit).stdout
            title = message.split("\n", 1)[0]
            if title.lower().startswith("wip") or FORBIDDEN.search(message):
                raise Refused(f"commit message rule failed for {commit[:12]}")

    def clean(self, path):
        changes = git(path, "status", "--porcelain", "--untracked-files=all").stdout.splitlines()
        if changes:
            raise Blocked(f"checkout is dirty: {path} ({', '.join(changes[:3])})")

    def main_checkout(self):
        self.clean(self.repo)
        if git(self.repo, "symbolic-ref", "--quiet", "HEAD").stdout.strip() != DEVELOP:
            raise Blocked("the main checkout must be on develop")

    def checkout(self, commit):
        self.clean(self.scratch)
        if git(self.scratch, "symbolic-ref", "--quiet", "HEAD", check=False).returncode != 1:
            raise Blocked(f"scratch checkout must have a detached HEAD: {self.scratch}")
        git(self.scratch, "checkout", "--quiet", "--detach", commit)

    def merge_tree(self, base, request):
        result = git(self.repo, "merge-tree", "--write-tree", base, request.head, check=False)
        if result.returncode == 1:
            conflicts = [line for line in result.stdout.splitlines() if "CONFLICT" in line]
            raise Refused("merge-tree conflict: " + (" ".join(conflicts) or result.stdout[:300]))
        if result.returncode:
            raise Blocked(result.stderr.strip() or "merge-tree failed")
        tree = result.stdout.splitlines()[0]
        if not HEAD.fullmatch(tree):
            raise Blocked("merge-tree produced no tree")
        return tree

    def candidate(self, base, requests):
        current = base
        for request in requests:
            if self.ancestor(request.head, current):
                continue
            tree = self.merge_tree(current, request)
            branch = request.branch if not FORBIDDEN.search(request.branch) else request.head[:12]
            title = f"Merge {branch}"
            if request.title and not FORBIDDEN.search(request.title):
                title += f" ({request.title})"
            current = git(self.repo, "commit-tree", "-S", tree, "-p", current,
                          "-p", request.head, "-m", title).stdout.strip()
        return current

    def stage(self, stage, candidate, folder, *args):
        log = folder / f"{stage}.log"
        with log.open("w", encoding="utf-8") as output:
            with subprocess.Popen(
                (PYTHON, "-I", "-B", HERE / "lib/admission-queue-stage.py", stage, self.repo, self.scratch,
                 candidate, folder, self.tools, *args), stdout=output, stderr=subprocess.STDOUT,
                pass_fds=(self.lock,), start_new_session=True,
            ) as process:
                while True:
                    try:
                        code = process.wait(timeout=self.args.poll)
                        break
                    except subprocess.TimeoutExpired:
                        self.pending()
        return code, log.read_text(errors="replace")

    def job_metadata(self, job):
        jobs = self.repo / ".tools/testq/state/jobs"
        record = load(jobs / f"{job}.json") or load(jobs / "done" / f"{job}.json")
        if not record or record.get("cwd") != str(self.scratch):
            return None
        return record

    def job_report(self, job):
        record = self.job_metadata(job)
        if not record:
            return None
        pid, started, ended = (record.get(key) for key in ("child_pid", "started", "ended"))
        if not (pid and started and ended):
            return None
        reports = (self.scratch / ".tools/run").glob(f"*-{pid}/test-report.json")
        matches = [path for path in reports if started <= path.stat().st_mtime <= ended]
        return load(matches[0]) if len(matches) == 1 else None

    def job_log(self, job):
        path = self.repo / ".tools/testq/state/logs" / f"{job}.log"
        try:
            with path.open("rb") as file:
                file.seek(max(0, path.stat().st_size - 512 * 1024))
                return file.read().decode(errors="replace")
        except FileNotFoundError:
            return ""

    def prepare_selection(self, base, candidate, requests, folder):
        raw = git(self.repo, "diff", "--raw", "-z", "--no-renames", base, candidate, "--", binary=True).stdout
        changes = selector.changes_from_raw(raw)
        commits = {"base": base, "candidate": candidate}
        selector.describe_changes(changes, lambda key, path: git(
            self.repo, "show", f"{commits[key]}:{path}", binary=True).stdout)
        source_result = git(self.repo, "grep", "--null", "--count", "-I", "-E",
                            "-e", r"@Test([^[:alnum:]_]|$)", candidate, "--", "Tests", check=False, binary=True)
        sources = {}
        if source_result.returncode == 0:
            for name, count in re.findall(rb"([^\0]+)\0(\d+)\n", source_result.stdout):
                if name.startswith(candidate.encode() + b":") and name.endswith(b".swift"):
                    sources[name[len(candidate) + 1:].decode("utf-8", "surrogateescape")] = int(count)
        package, script, classes = {}, "", ""
        if changes and not any(selector.needs_everything(change) for change in changes):
            self.event("selecting", f"{candidate[:12]} evaluate the SwiftPM graph")
            code, _ = self.stage("manifest", candidate, folder)
            try:
                if not code:
                    package = load(folder / "manifest.json", {})
                    script = (self.scratch / "scripts/test.sh").read_text()
                    classes = (self.scratch / "scripts/test-classes.txt").read_text()
            except (OSError, ValueError):
                package, script, classes = {}, "", ""
        selection = selector.select(changes, package, script, classes, sources)
        counts = selector.source_counts(package, sources)
        receipt = {"kind": "live", "run": folder.name, "candidate": candidate, "base": base,
                   "heads": [r.head for r in requests], "branches": [r.branch for r in requests],
                   "planned_at": datetime.now().astimezone().isoformat(timespec="seconds"),
                   "selection": selection,
                   "source_counts": [[target, file, n] for (target, file), n in sorted(counts.items())]}
        atomically(folder / "selection.json", json.dumps(receipt, sort_keys=True) + "\n")
        return selection

    def record_shadow(self, folder, *, check="", check_status=None, disposition, audit=False):
        receipt = load(folder / "selection.json")
        if not receipt:
            raise Blocked(f"missing pre-check selection receipt ({folder})")
        if (folder / "shadow-recorded").exists():
            return
        retry = folder / "retry.log"
        steps, transcripts = [], {}
        for (name, job, status, seconds), excerpt in selector.step_logs(check):
            steps.append((name, job, int(status), int(seconds)))
            transcripts[job] = excerpt
        if retry.exists():
            log = retry.read_text()
            for name, job in re.findall(rf"^ADMISSION JOB (\w+) ({JOB_ID})$", log, re.MULTILINE):
                metadata = self.job_metadata(job)
                seconds = metadata["ended"] - metadata["started"] if metadata and (
                    metadata.get("ended") and metadata.get("started")) else None
                steps.append((name, job, metadata.get("exit") if metadata else None, seconds))
                transcripts[job] = log
        runs = []
        for name, job, status, seconds in steps:
            inventory = name.startswith("inventory")
            if name not in SUITES and not inventory:
                continue
            report, log = self.job_report(job), self.job_log(job)
            failures = selector.observed_failures(report, log + "\n" + transcripts[job], inventory=inventory)
            runs.append({"suite": name, "job": job, "report": report, "seconds": seconds,
                         "failures": failures, "incomplete": selector.incomplete_result(status, report, failures)
                         or not (report or log)})
        counts = {(target, file): n for target, file, n in receipt.pop("source_counts")}
        selection = receipt.pop("selection")
        selector.recover_failure_sources(self.repo, receipt["candidate"], selection, runs)
        row = {**receipt, **selection, **selector.measure(selection, runs, counts),
               "finished_at": datetime.now().astimezone().isoformat(timespec="seconds"),
               "disposition": disposition, "full_check_exit": check_status,
               "job_steps": steps, "published_before_full_check": audit}
        if audit and disposition == "audit-red" and row["verdict"] != "MISS":
            row["verdict"] = "AUDIT RED"
        existing = self.ledger.read_text() if self.ledger.exists() else ""
        if not any(json.loads(line).get("run") == receipt["run"] for line in existing.splitlines() if line):
            atomically(self.ledger, existing + json.dumps(row, sort_keys=True) + "\n")
        if row["misses"]:
            for finding in row["misses"]:
                self.event("MISS", f"{receipt['candidate']} {' '.join(receipt['branches'])} "
                           f"missed {finding['test']} ({', '.join(finding['jobs'])}) | "
                           f"{' / '.join(selection['rules'])}")
        atomically(folder / "shadow-recorded", "\n")

    def verify_selected(self, selection, log):
        jobs = dict(re.findall(rf"^ADMISSION JOB (selected-[\w-]+) ({JOB_ID})$", log, re.MULTILINE))
        if set(jobs) != {"selected-build", "selected-graphs", *(f"selected-{suite}" for suite in selection["suites"])}:
            return False
        return all(selector.selected_set_passed(selection, suite, self.job_report(jobs[f"selected-{suite}"]))
                   for suite in selection["suites"])

    def full_check_proven(self, log):
        return Counter((label, status) for label, _, status in STEP.findall(log)) == Counter(
            (label, "0") for label in STEPS)

    def retry(self, check_log, candidate, folder):
        jobs = STEP.findall(check_log)
        if Counter(label for label, _, _ in jobs) != Counter(STEPS):
            return None
        failed = [(suite, job, status) for suite, job, status in jobs if status != "0"]
        if len(failed) != 1:
            return None
        suite, first_job, status = failed[0]
        if suite not in SUITES or status != "1":
            return None
        report = self.job_report(first_job)
        if not report or report["passed"]:
            return None
        failed_tests = [test for test in report["tests"] if test["outcome"] == "failed"]
        if len(failed_tests) != 1:
            return None
        identity, stream = (failed_tests[0][field] for field in ("id", "suite"))
        lines = [line for line in report["failures"] if line != f"{stream}: swift test exited 1"]
        if len(lines) != 1 or not re.fullmatch(
                rf"FAILED {re.escape(identity)} \({re.escape(stream)}\): \d+ issue\(s\)", lines[0]):
            return None
        # The other rows must have valid reports as well as successful limiter exits.
        for label, job, _ in jobs:
            if label in SUITES and label != suite:
                other = self.job_report(job)
                if not other or not other["passed"] or not any(
                        test["outcome"] == "passed" for test in other["tests"]):
                    return None
        self.event("retrying", f"{candidate[:12]} {suite} {identity} after job {first_job}")
        rc, log = self.stage("retry", candidate, folder, suite)
        if rc == 2:
            raise Blocked(f"quiet retry could not run ({folder / 'retry.log'})")
        match = re.search(rf"^ADMISSION JOB {suite} ({JOB_ID})$", log, re.MULTILINE)
        if rc or not match:
            return None
        second_job = match[1]
        second = self.job_report(second_job)
        if not second or not second["passed"]:
            return None
        before = {test["id"] for test in report["tests"] if test["outcome"] != "not run"}
        after = {test["id"] for test in second["tests"] if test["outcome"] == "passed"}
        if not before <= after or identity not in after:
            return None
        return {"suite": suite, "test": identity, "failed_job": first_job, "retry_job": second_job}

    def remote(self):
        result = git(self.repo, "ls-remote", "--exit-code", "origin", DEVELOP)
        return result.stdout.split()[0]

    def local(self):
        return git(self.repo, "rev-parse", DEVELOP).stdout.strip()

    def publish(self, record):
        base, candidate, heads = (record[key] for key in ("base", "candidate", "heads"))
        self.main_checkout()
        remote, local = self.remote(), self.local()
        if not self.ancestor(base, candidate) or not all(self.ancestor(head, candidate) for head in heads):
            raise Blocked("publication would omit the tested base or a requested head")
        reached = local == remote and self.ancestor(candidate, local)
        if local == remote and local not in (base, candidate) and not reached:
            if not self.ancestor(base, local):
                raise Blocked("develop history changed during publication")
            self.event("stale", f"{candidate} was tested on {base}, develop advanced to {local}")
            self.publication.unlink()
            return False
        if not reached and (remote not in (base, candidate) or local not in (base, candidate)):
            raise Blocked("develop moved during publication; publication receipt retained for inspection")
        if not reached and not self.eligible(heads, base):
            if local != base or remote != base:
                raise Blocked("a partially published candidate now contains a held or superseded hand-in")
            self.event("stale", f"{candidate} contains a held or superseded hand-in")
            self.publication.unlink()
            return False
        self.event("publishing", f"{candidate[:12]} {' '.join(record['branches'])}")
        if local == base:
            git(self.repo, "merge", "--ff-only", "--quiet", candidate)
        if remote == base:
            # An ordinary non-forced push of this exact tested object. A divergent remote is refused by Git.
            git(self.repo, "push", "origin", f"{candidate}:{DEVELOP}")
        if not reached and (self.remote() != candidate or self.local() != candidate):
            raise Blocked("published develop could not be verified")
        if record["finding"]:
            finding = json.dumps({"candidate": candidate, **record["finding"]}, sort_keys=True)
            file = self.state / "findings.jsonl"
            current = file.read_text() if file.exists() else ""
            if finding not in current.splitlines():
                atomically(file, current + finding + "\n")
        if any(self.history["resolved"].get(head) != "landed" for head in heads):
            self.event("landed", f"{candidate} {' '.join(record['branches'])}", heads, "landed")
        return True

    def audited_publication(self, record):
        if "revert" in record:
            self.revert_publication(record)
            return
        if not self.publish(record):
            return
        if "audit_run" not in record:
            self.publication.unlink()
            return
        base, candidate = record["base"], record["candidate"]
        folder = self.state / record["audit_run"]
        receipt = load(folder / "selection.json")
        if not receipt or receipt["candidate"] != candidate or receipt["base"] != base:
            raise Blocked("the published selection receipt does not match the landing")
        proof_path = folder / "audit-result.json"
        proof = load(proof_path)
        if proof is None:
            if self.local() != candidate or self.remote() != candidate:
                raise Blocked(f"develop moved before the audit of {candidate}; receipt retained")
            self.checkout(candidate)
            self.event("auditing", f"{candidate[:12]} published tree ({folder})")
            code, check = self.stage("check", candidate, folder)
            self.verify_scratch(candidate)
            proof = {"exit": code, "passed": code == 0 and self.full_check_proven(check)}
            atomically(proof_path, json.dumps(proof) + "\n")
        self.record_shadow(folder, check=(folder / "check.log").read_text(), check_status=proof["exit"],
                           disposition="audit-green" if proof["passed"] else "audit-red", audit=True)
        if proof["passed"]:
            self.event("audited", f"{candidate} passed the full check after publication")
            self.publication.unlink()
            return
        # One publication has one original base. Using its tree exactly avoids
        # guessing the mainline parent or reapplying any parts of a merge.
        revert = git(self.repo, "commit-tree", "-S", self.tree(base), "-p", candidate,
                     "-m", f"Revert landing {candidate[:12]}").stdout.strip()
        record["revert"] = revert
        atomically(self.publication, json.dumps(record) + "\n")
        self.revert_publication(record)

    def tree(self, commit):
        return git(self.repo, "rev-parse", f"{commit}^{{tree}}").stdout.strip()

    def revert_publication(self, record):
        base, candidate, revert = (record[key] for key in ("base", "candidate", "revert"))
        parents = git(self.repo, "show", "-s", "--format=%P", revert).stdout.split()
        if parents != [candidate] or self.tree(revert) != self.tree(base):
            raise Blocked("the recorded revert is not the inverse of the landing")
        self.main_checkout()
        local, remote = self.local(), self.remote()
        if local not in (candidate, revert) or remote not in (candidate, revert):
            raise Blocked(f"develop moved before reverting {candidate}; receipt retained")
        self.event("reverting", f"{candidate} with {revert}")
        if local == candidate:
            git(self.repo, "merge", "--ff-only", "--quiet", revert)
        if remote == candidate:
            git(self.repo, "push", "origin", f"{revert}:{DEVELOP}")
        if self.local() != revert or self.remote() != revert:
            raise Blocked("published revert could not be verified")
        if any(self.history["resolved"].get(head) != "reverted" for head in record["heads"]):
            self.event("reverted", f"{candidate} reverted by {revert} {' '.join(record['branches'])}",
                       record["heads"], "reverted")
        self.publication.unlink()

    def verify_scratch(self, candidate):
        self.clean(self.scratch)
        if git(self.scratch, "rev-parse", "HEAD").stdout.strip() != candidate:
            raise Blocked("scratch HEAD changed during candidate check")

    def attempt(self, requests):
        self.active = {request.head for request in requests}
        try:
            self.check_candidate(requests)
        finally:
            self.active.clear()
            self.current = None

    def check_candidate(self, requests):
        if STOP:
            return
        base = self.local()
        requests = [request for request in requests if request.head not in self.history["resolved"]]
        if not requests:
            return
        self.main_checkout()
        if self.remote() != base:
            raise Blocked("local develop and origin/develop disagree")
        for request in requests:
            if self.ancestor(request.head, base):
                self.event("already landed", f"{request.branch} {request.head} in {base}",
                           (request.head,), "landed")
        requests = [request for request in requests if request.head not in self.history["resolved"]]
        if not requests:
            return
        heads = {request.head for request in requests}
        if not self.eligible(heads, base):
            return
        folder = Path(tempfile.mkdtemp(prefix="run-", dir=self.state))
        branches = [request.branch for request in requests]
        candidate = None
        try:
            candidate = self.candidate(base, requests)
            if not all(self.ancestor(request.head, candidate) for request in requests):
                raise Blocked("candidate is missing a requested head")
            if STOP or not self.eligible(heads, base):
                return
            self.checkout(candidate)
            self.event("preflight", f"{candidate[:12]} {' '.join(branches)} ({folder})")
            code, preflight = self.stage("preflight", candidate, folder)
            self.clean(self.scratch)
            if STOP or not self.eligible(heads, base):
                return
            selection = self.prepare_selection(base, candidate, requests, folder)
            self.verify_scratch(candidate)
            if STOP or not self.eligible(heads, base):
                self.record_shadow(folder, disposition="cancelled-before-full-check")
                return
            if code:
                self.record_shadow(folder, disposition="preflight-red")
                reason = next((line for line in reversed(preflight.splitlines()) if line.strip()),
                              "no preflight result")
                if code != 1:
                    raise Blocked(f"preflight could not run: {reason} ({folder})")
                findings = [line for line in preflight.splitlines() if re.match(
                    r"(?:gen-strings:|rowcheck:|test-read-guard:|check-source:|L\d+ |FAILED \()", line)]
                if findings:
                    reason += " | " + findings[-1]
                raise Refused(f"preflight: {reason}")
            record = {"base": base, "candidate": candidate, "heads": [r.head for r in requests],
                      "branches": branches, "finding": None}
            if self.args.fast_selector and selection["scope"] == "affected":
                self.event("selected check", f"{candidate[:12]} {' '.join(branches)} ({folder})")
                code, log = self.stage("selected", candidate, folder)
                self.verify_scratch(candidate)
                if STOP or not self.eligible(heads, base):
                    self.record_shadow(folder, disposition="cancelled-before-full-check")
                    return
                if code == 0 and self.verify_selected(selection, log):
                    record["audit_run"] = folder.name
                    atomically(self.publication, json.dumps(record) + "\n")
                    self.audited_publication(record)
                    return
                self.event("selected fallback", f"{candidate[:12]} selected proof was red or incomplete ({folder})")
            self.event("checking", f"{candidate[:12]} {' '.join(branches)} ({folder})")
            code, check = self.stage("check", candidate, folder)
            self.verify_scratch(candidate)
            eligible = not STOP and self.eligible(heads, base)
            proved = code == 0 and self.full_check_proven(check)
            finding = None
            try:
                if code and eligible:
                    finding = self.retry(check, candidate, folder)
            finally:
                self.record_shadow(folder, check=check, check_status=code, disposition=(
                    "full-green" if proved else "quiet-retry-green" if finding else "full-red"))
            if code == 0 and not proved:
                raise Blocked(f"full merge check returned green with missing step evidence ({folder})")
            if not eligible or STOP or not self.eligible(heads, base):
                return
            if code and finding is None:
                summary = next((line for line in check.splitlines()
                                if line.startswith(("INVENTORY FAILED", "test-report:"))),
                               "full merge check was red or incomplete")
                raise Refused(summary)
            self.verify_scratch(candidate)
            record["finding"] = finding
            atomically(self.publication, json.dumps(record) + "\n")
            self.audited_publication(record)
        except Refused as error:
            if len(requests) == 1:
                (request,) = requests
                self.event("refused", f"{request.branch} {request.head}: {error} ({folder})",
                           (request.head,), "refused")
            else:
                self.event("splitting", f"{' '.join(branches)}: {error} ({folder})")
                for request in requests:
                    self.attempt([request])

    def group(self, requests):
        base = self.local()
        selected, paths = [], set()
        for request in requests:
            if self.ancestor(request.head, base):
                self.event("already landed", f"{request.branch} {request.head} in {base}",
                           (request.head,), "landed")
                continue
            if self.includes_hold(base, request.head):
                continue
            try:
                self.verify(base, request)
                self.merge_tree(base, request)
            except Refused as error:
                self.event("refused", f"{request.branch} {request.head}: {error}",
                           (request.head,), "refused")
                continue
            # --no-renames includes both paths of a rename. NUL separates names with whitespace.
            changed = set(git(self.repo, "diff", "--name-only", "-z", "--no-renames",
                              f"{base}...{request.head}").stdout.rstrip("\0").split("\0"))
            if paths & changed:
                continue
            paths.update(changed)
            selected.append(request)
            if self.args.fast_selector or len(selected) >= self.args.max_batch:
                break
        return selected

    def serve(self):
        def common_dir(path):
            return git(path, "rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip()

        if common_dir(self.repo) != common_dir(self.scratch):
            raise Blocked("scratch must share the main checkout's Git repository")
        self.clean(self.scratch)
        jobs = self.repo / ".tools/testq/state/jobs"
        for path in jobs.glob("*.json"):
            job = load(path)
            if job and job.get("cwd") == str(self.scratch) and job.get("status") in (
                    "waiting", "running", "cancelling"):
                raise Blocked(f"limiter job {path.stem} already owns the scratch checkout")
        record = load(self.publication)
        if record:
            self.audited_publication(record)
        self.event("idle", "watching READY")
        while not STOP:
            group = self.group(self.pending())
            if group:
                self.attempt(group)
                continue
            if self.args.once:
                return
            self.write_status()
            time.sleep(self.args.poll)


def main():
    home = Path.home()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=HERE.parent)
    parser.add_argument("--scratch", type=Path, default=HERE.parent / ".build/admission-scratch")
    parser.add_argument("--ready", type=Path)
    parser.add_argument("--state", type=Path)
    parser.add_argument("--allowed-signers", type=Path)
    parser.add_argument("--max-batch", type=int, default=4)
    parser.add_argument("--hold-tag", action="append", default=[], metavar="TAG",
                        help="hold this READY tag until the head is submitted with an unheld tag")
    parser.add_argument("--fast-selector", action="store_true",
                        help="for a single affected-test hand-in, publish before the full audit and revert on red")
    parser.add_argument("--poll", type=float, default=2)
    parser.add_argument("--from-now", action="store_true",
                        help="on first start, watch only lines appended after the current READY history")
    parser.add_argument("--once", action="store_true", help="process available requests and exit")
    args = parser.parse_args()
    args.repo = args.repo.resolve()
    args.scratch = args.scratch.resolve()
    args.ready = (args.ready or args.repo / ".build/hand-ins/READY.txt").resolve()
    args.state = (args.state or args.repo / ".build/admission-queue").resolve()
    if args.max_batch < 1 or args.poll <= 0:
        parser.error("batch size and poll interval must be positive")
    if args.scratch == args.repo:
        parser.error("scratch must be a different checkout")
    args.state.mkdir(parents=True, exist_ok=True)
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    lock_path = args.repo / ".build/admission-queue.lock"
    with lock_path.open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.error(f"admission queue already running: {lock_path}")
        queue = None
        try:
            queue = Queue(args, lock.fileno())
            queue.serve()
            queue.event("stopped", "queue stopped" if STOP else "no pending hand-ins")
        except (Blocked, OSError, ValueError) as error:
            if queue:
                queue.event("blocked", error)
            else:
                print(f"admission: {error}", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
