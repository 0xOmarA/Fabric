#!/usr/bin/env python3
"""Read READY hand-ins, check detached merge candidates and publish by fast-forward.

Run one copy per repository. It owns the lead scratch checkout and publication
while it runs. SIGTERM stops admission after the current stage returns.
"""

import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
from dataclasses import dataclass
from datetime import datetime, timedelta
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
from statistics import median
import subprocess
import sys
import tempfile
import time


HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "lib"))
sys.path.insert(0, str(HERE))
import shadow_selector as selector
from preview.certificate import certificate_path, is_whole_check

PYTHON = "/usr/bin/python3"
DEVELOP = "refs/heads/develop"
GREEN = "refs/heads/green"
AUDIT_INTERVAL = 30 * 60
# A landing waits for at most the whole check already running and then its own; those took 38 to 56 minutes on
# 2026-11-22/23. At 45 minutes the bound froze landings for half of every check cycle.
AUDIT_MAX_HEADS = 16
AUDIT_MAX_AGE = 150 * 60
SUITES = selector.TEST_SUITES
STEPS = (*SUITES, "lint", "build", "lint-graphs")
JOB_ID = r"\d{4}-\d{6}-[0-9a-f]{4}"
STEP = re.compile(fr"^([\w-]+): ({JOB_ID}) done exit=(\d+) took=\d+s", re.MULTILINE)
HEAD = re.compile(r"[0-9a-f]{7,64}", re.ASCII)
PASSED_WHOLE_CHECK = re.compile(
    rf"VERDICT: ([0-9a-f]{{7,64}}) passed(?: \d{{2}}:\d{{2}}:\d{{2}}| after retry {JOB_ID}(?: {JOB_ID})*)?"
)
FORBIDDEN = re.compile(r"co-authored-by|claude|anthropic|codex|openai|chatgpt", re.IGNORECASE)
STOP = False


class Refused(RuntimeError):
    """Evidence rules out a submitted head."""


class Blocked(RuntimeError):
    """The worker must stop modifying refs until the operational problem is resolved."""


class Stopped(BaseException):
    """An operator asked the worker to stop without judging the candidate."""


class GateWaiting(RuntimeError):
    """The hand-in stays eligible for a later check."""

    def __init__(self, detail, *, outside=False):
        super().__init__(detail)
        self.outside = outside


@dataclass(frozen=True)
class Request:
    branch: str
    head: str
    title: str
    tag: str
    ready_at: float


def ready_dates(rows, now):
    """READY stores local times in append order. Walk backward across midnight."""
    upper = now
    for index, fields in enumerate(reversed(rows)):
        stamp = fields[0].split(":")
        try:
            at = upper.replace(hour=int(stamp[0]), minute=int(stamp[1]),
                               second=int(stamp[2]) if len(stamp) == 3 else 0, microsecond=0)
        except ValueError:
            continue
        if at - upper > (timedelta(minutes=5) if index == 0 else timedelta(hours=12)):
            at -= timedelta(days=1)
        upper = min(upper, at)
        yield fields, min(now, at).timestamp()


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


def record_retry_verdict(path, candidate, jobs):
    verdict = f"VERDICT: {candidate[:10]} passed after retry {' '.join(sorted(set(jobs)))}"
    log = path.read_text(errors="replace")
    if verdict not in log.splitlines():
        if not log.endswith("\n"):
            log += "\n"
        atomically(path, log + verdict + "\n")


def load(path, default=None):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return default


def stop(*_):
    global STOP
    STOP = True


def interruptible_sleep(seconds):
    deadline = time.monotonic() + seconds
    while not STOP:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return
        time.sleep(min(0.5, remaining))


class Queue:
    def __init__(self, args, lock):
        self.repo, self.scratch, self.state = args.repo, args.scratch, args.state
        self.ready, self.lock, self.args = args.ready, lock, args
        self.status = self.state / "status.txt"
        self.progress = self.state / "state.json"
        self.publication = self.state / "publication.json"
        self.ledger = self.state / "shadow.jsonl"
        self.events = self.state / "events.log"
        self.helper_pause = self.state / "helper-pause.json"
        self.quiet_owner = f"admission queue {self.repo}"
        self.limiter = (PYTHON, str(self.repo / ".tools/testq/q"))
        self.history = load(self.progress, {"resolved": {}, "last": {}})
        if args.from_now and not self.progress.exists():
            snapshot = self.ready.read_bytes()
            complete = snapshot[:snapshot.rfind(b"\n") + 1]
            self.history["ready_prefix"] = [len(complete), hashlib.sha256(complete).hexdigest()]
            atomically(self.progress, json.dumps(self.history) + "\n")
        self.tools = self.prepare_tools()
        self.signers = self.find_signers()
        self.revisions = {}
        # Commits whose signature and message passed. A commit never changes, so each is checked once per run: at 15:27
        # on 2026-11-23 the queue spent 3.5 minutes checking a waiting branch's 1,776 commits one at a time, and every
        # composition of a batch checked every waiting head again.
        self.verified = set()
        self.active = set()
        self.stages = {}
        self.held = []
        self.waiting = 0
        self.waiting_requests = {}
        self.batch_reasons = {}
        self.batch_manifest = None
        self.current = None
        self.status_message = ""
        self.rendered_status = None
        self.hold_tags = set(args.hold_tag)
        self.held_logged = self.history.setdefault("held_logged", {})
        self.superseded = self.history.setdefault("superseded", {})
        self.gate_waiting = self.history.setdefault("gate_waiting", {})
        self.deferred = set()
        self.ready_seen = self.history.setdefault("ready_seen", {})
        self.daily_day = None
        self.daily = {}
        self.audit = DevelopAudit(self) if getattr(args, "follow_develop", False) else None
        if getattr(args, "fast_selector", False) and not (self.audit or args.check_only):
            raise Blocked("--fast-selector needs --follow-develop")

    def daily_event(self, timestamp, kind, detail, metadata=None):
        if timestamp[:10] != self.daily_day or kind not in ("landed", "refused", "gate waiting"):
            return
        if not isinstance(metadata, dict):
            # Read older queue logs too. They have counts but no recorded READY latency.
            if kind == "landed":
                metadata = {name: None for name in detail.split()[1:]}
            else:
                match = re.match(r"\S+ ([0-9a-f]{7,64}):", detail)
                metadata = {match[1] if match else detail: None}
        self.daily[kind].update(metadata)

    def load_today(self):
        day = datetime.now().astimezone().date().isoformat()
        if self.daily_day == day:
            return
        self.daily_day = day
        self.daily = {kind: {} for kind in ("landed", "refused", "gate waiting")}
        if self.events.exists():
            for line in self.events.read_text().splitlines():
                fields = line.split(" | ", 2)
                if len(fields) == 3 and fields[0].startswith(day):
                    detail, separator, encoded = fields[2].rpartition(" | metrics ")
                    try:
                        metadata = json.loads(encoded) if separator else None
                    except ValueError:
                        metadata = None
                    self.daily_event(fields[0], fields[1], detail if separator else fields[2], metadata)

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

    def event(self, kind, detail, heads=(), resolved=None, persist=False, ready_times=None):
        message = " ".join(str(detail).split())
        now = datetime.now().astimezone()
        timestamp = now.isoformat(timespec="seconds")
        self.load_today()
        metrics = None
        if kind in self.daily and heads:
            metrics = {head: max(0, int(now.timestamp() - ready_times[head]))
                       if ready_times and head in ready_times else None for head in heads}
        self.daily_event(timestamp, kind, message, metrics)
        suffix = " | metrics " + json.dumps(metrics, sort_keys=True) if metrics is not None else ""
        with self.events.open("a", encoding="utf-8") as file:
            file.write(f"{timestamp} | {kind} | {message}{suffix}\n")
        if resolved:
            self.history["resolved"].update({head: resolved for head in heads})
            self.history["last"][kind] = message
            for head in heads:
                self.gate_waiting.pop(head, None)
        elif kind in ("MISS", "first assertion"):
            self.history["last"][kind] = message
            persist = True
        if resolved or persist:
            atomically(self.progress, json.dumps(self.history, sort_keys=True) + "\n")
        status_detail = f"{len(heads)} hand-in(s) waiting" if kind == "gate waiting" else message
        self.status_message = f"{timestamp} {kind}: {status_detail}"
        if kind in ("helper break", "preflight", "selecting", "selected check", "checking", "retrying", "publishing",
                    "auditing", "reverting"):
            self.current = (kind, message, time.monotonic())
        elif kind in ("idle", "stopped"):
            self.current = None
        self.write_status()
        print(f"{timestamp} {kind}: {message}", flush=True)

    def write_status(self):
        self.load_today()
        seen = self.history["last"]
        stage = "idle"
        if self.current:
            kind, detail, started = self.current
            stage = f"{kind} for {int(time.monotonic() - started)}s | {detail}"
        held = "".join(f"  {request.branch} | {request.head} | {request.tag}\n" for request in self.held) or "  —\n"
        elapsed = [n for n in self.daily["landed"].values() if n is not None]
        minutes = f"{median(elapsed) / 60:.1f}" if elapsed else "n/a"
        stats = (f"landed today: {len(self.daily['landed'])}, refused: {len(self.daily['refused'])}, "
                 f"blocked: {len(self.daily['gate waiting'])}, median minutes from READY to landed: {minutes}")
        waiting = "".join(f"{detail}\n" for detail in dict.fromkeys(self.gate_waiting.values()))
        outside = "".join(
            f"  {request.branch} | {head[:12]} | {self.batch_reasons.get(head, 'arrived after batch selection')}\n"
            for head, request in self.waiting_requests.items() if head not in self.active
        ) if self.active else ""
        contents = (f"{self.status_message}\nCurrent stage: {stage}\nWaiting heads: {self.waiting}\n"
                    f"{outside}"
                    f"{stats}\n{waiting}"
                    f"Last landed: {seen.get('landed', '—')}\nLast refused: {seen.get('refused', '—')}\n"
                    f"Last reverted: {seen.get('reverted', '—')}\n"
                    f"Last selector miss: {seen.get('MISS', '—')}\n"
                    f"First failing assertion: {seen.get('first assertion', '—')}\n"
                    f"Held:\n{held}")
        if self.audit:
            contents += self.audit.status()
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
        rows = [[part.strip() for part in raw.decode("utf-8", errors="replace").split("|")]
                for raw in snapshot.split(b"\n")[:-1]]
        rows = [fields for fields in rows if len(fields) >= 6 and re.fullmatch(r"\d\d:\d\d(?::\d\d)?", fields[0])]
        dated = list(ready_dates(rows, datetime.now().astimezone()))
        changed = False
        for fields, ready_at in reversed(dated):
            branch, word = fields[1:3]
            title = fields[5] if len(fields) >= 7 else ""
            tag = fields[-1]
            if not HEAD.fullmatch(word) or not branch:
                key = hashlib.sha256("|".join(fields).encode()).hexdigest()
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
            if head not in self.ready_seen:
                self.ready_seen[head] = ready_at
                changed = True
            yield Request(branch, head, title, tag, self.ready_seen[head])
        if changed:
            atomically(self.progress, json.dumps(self.history, sort_keys=True) + "\n")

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
                    self.gate_waiting.pop(request.head, None)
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
        self.waiting_requests = waiting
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
        common = Path(git(self.repo, "rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip())
        guard = common / "history-rewrite/guard.sh"
        if guard.parent.exists():
            result = subprocess.run((guard, "check-range", f"{base}..{request.head}"),
                                    cwd=self.repo, capture_output=True, text=True)
            if result.returncode == 1:
                raise Refused(result.stderr.strip() or "the history rewrite guard rejected the range")
            if result.returncode:
                raise Blocked(result.stderr.strip() or "the history rewrite guard could not check the range")
        commits = [commit for commit in git(self.repo, "rev-list", f"{base}..{request.head}").stdout.splitlines()
                   if commit not in self.verified]
        with ThreadPoolExecutor(max_workers=8) as pool:
            # Each check is its own git process (ssh-keygen verifies one signature); eight run at once.
            results = list(pool.map(self.commit_fault, commits))
        for commit, fault in zip(commits, results):
            if fault:
                raise Refused(fault)
        self.verified.update(commits)

    def commit_fault(self, commit):
        """Why `commit` may not land (an unverified signature or a message rule), or None."""
        try:
            self.require_signature(commit)
        except Refused as error:
            return str(error)
        message = git(self.repo, "show", "-s", "--no-notes", "--format=%B", commit).stdout
        title = message.split("\n", 1)[0]
        if title.lower().startswith("wip") or FORBIDDEN.search(message):
            return f"commit message rule failed for {commit[:12]}"
        return None

    def require_signature(self, commit):
        signed = git(self.repo, "-c", f"gpg.ssh.allowedSignersFile={self.signers}",
                     "verify-commit", commit, check=False)
        if signed.returncode:
            raise Refused(f"signature did not verify for {commit[:12]}")

    def clean(self, path):
        changes = git(path, "status", "--porcelain", "--untracked-files=all").stdout.splitlines()
        if changes:
            raise Blocked(f"checkout is dirty: {path} ({', '.join(changes[:3])})")

    def main_checkout(self):
        self.clean(self.repo)
        if git(self.repo, "symbolic-ref", "--quiet", "HEAD").stdout.strip() != DEVELOP:
            raise Blocked("the main checkout must be on develop")

    def checkout(self, commit, scratch=None):
        scratch = scratch or self.scratch
        self.clean(scratch)
        if git(scratch, "symbolic-ref", "--quiet", "HEAD", check=False).returncode != 1:
            raise Blocked(f"scratch checkout must have a detached HEAD: {scratch}")
        git(scratch, "checkout", "--quiet", "--detach", commit)

    def merge_tree(self, base, request):
        driver = HERE / "lib/merge-component-inventory.py"
        command = shlex.join((PYTHON, str(driver), "%O", "%A", "%B"))
        result = git(self.repo, "-c", f"merge.component-inventory.driver={command}",
                     "merge-tree", "--write-tree", base, request.head, check=False)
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

    @staticmethod
    def assertion_detail(candidate, finding):
        place = f" at {finding['file']}:{finding['line']}" if finding["file"] else ""
        return f"{candidate} {finding['test']}{place} | {finding['message']} | job {finding['job']}"

    def report_first_assertion(self, candidate, folder):
        finding = load(folder / "first-assertion.json")
        if finding and finding.get("candidate") == candidate:
            detail = self.assertion_detail(candidate, finding)
            if " ".join(detail.split()) != self.history["last"].get("first assertion"):
                self.event("first assertion", detail, persist=True)
            return finding

    def selected_assertion_job(self, candidate, finding, scratch=None):
        if not finding or finding.get("candidate") != candidate:
            return None
        job = finding["job"]
        receipt = self.job_metadata(job, scratch)
        label = receipt.get("label", "") if receipt else ""
        for prefix in (f"admission {candidate}: selected-", "OWNER speed act selected-"):
            if label.startswith(prefix) and label[len(prefix):] in SUITES:
                return job
        return None

    def selected_findings(self, candidate, folder, scratch=None):
        findings = {}
        for path in (folder / "first-assertion.json", *sorted(folder.glob("first-assertion-*.json"))):
            finding = load(path)
            job = self.selected_assertion_job(candidate, finding, scratch)
            if job:
                findings[job] = finding
        return findings

    def start_stage(self, stage, candidate, folder, *args, scratch=None):
        scratch = scratch or self.scratch
        log = folder / f"{stage}.log"
        started = time.time()
        with log.open("w", encoding="utf-8") as output:
            process = subprocess.Popen(
                (PYTHON, "-I", "-B", HERE / "lib/admission-queue-stage.py", stage, self.repo, scratch,
                 candidate, folder, self.tools, *args), stdout=output, stderr=subprocess.STDOUT,
                pass_fds=(self.lock,), start_new_session=True)
        self.stages[process] = (candidate, scratch, started)
        return process

    def stage_jobs(self, candidate, scratch, started):
        for path in (self.repo / ".tools/testq/state/jobs").glob("*.json"):
            try:
                job = load(path, {})
            except ValueError:
                continue
            if (job.get("cwd") != str(scratch) or job.get("submitted", job.get("started", 0)) < started
                    or job.get("status") not in ("waiting", "running", "cancelling")):
                continue
            label = job.get("label", "")
            owner = label.partition(":")[0]
            check = owner.removeprefix("merge check ")
            if (owner == f"admission {candidate}"
                    or (check != owner and len(check) >= 7 and candidate.startswith(check))
                    or (self.args.check_only and label.startswith("OWNER speed act "))):
                yield path.stem, job["status"]

    def stop_stage(self, process):
        candidate, scratch, started = self.stages.pop(process)
        jobs = dict(self.stage_jobs(candidate, scratch, started))
        if process.poll() is None:
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait(timeout=1)
        jobs.update(self.stage_jobs(candidate, scratch, started))
        cancel = [job for job, status in jobs.items() if status != "cancelling"]
        if cancel:
            try:
                subprocess.run((*self.limiter, "cancel", *cancel), check=True, timeout=2)
            except (OSError, subprocess.SubprocessError) as error:
                self.event("shutdown pending", f"limiter could not cancel {' '.join(cancel)}: {error}")
                return
        deadline = time.monotonic() + 3
        while jobs and time.monotonic() < deadline:
            time.sleep(0.1)
            jobs = dict(self.stage_jobs(candidate, scratch, started))
        if jobs:
            self.event("shutdown pending", f"limiter is still cancelling {' '.join(jobs)}")

    def shutdown(self):
        for process in list(self.stages):
            self.stop_stage(process)
        if STOP and self.audit and self.audit.running:
            self.audit.running = None
            self.audit.save(active=None, last_start=0)
            self.write_status()

    def stage(self, stage, candidate, folder, *args, scratch=None):
        if STOP:
            raise Stopped()
        process = self.start_stage(stage, candidate, folder, *args, scratch=scratch)
        try:
            next_refresh = time.monotonic() + self.args.poll
            reported = set()
            while not STOP:
                try:
                    code = process.wait(timeout=min(self.args.poll, 1))
                except subprocess.TimeoutExpired:
                    code = None
                first = self.report_first_assertion(candidate, folder)
                if stage == "selected":
                    for job, finding in self.selected_findings(candidate, folder, scratch).items():
                        if job in reported:
                            continue
                        reported.add(job)
                        if not first or first["job"] != job:
                            self.event("selected assertion", self.assertion_detail(candidate, finding))
                        if code is None:
                            subprocess.run((*self.limiter, "cancel", job))
                if code is not None:
                    break
                if time.monotonic() >= next_refresh:
                    if self.args.check_only:
                        self.write_status()
                    else:
                        self.pending()
                    next_refresh = time.monotonic() + self.args.poll
            if STOP:
                raise Stopped()
        finally:
            if STOP or process.poll() is None:
                self.stop_stage(process)
            else:
                self.stages.pop(process)
        return code, (folder / f"{stage}.log").read_text(errors="replace")

    def quiet_command(self, *args):
        result = subprocess.run((*self.limiter, "quiet", *args), capture_output=True, text=True)
        if result.returncode:
            raise Blocked(result.stdout.strip() or result.stderr.strip() or "limiter quiet command failed")
        return result.stdout.strip()

    def owns_quiet(self, status):
        return f" by {self.quiet_owner}, until " in status

    def other_jobs_wait(self):
        jobs = self.repo / ".tools/testq/state/jobs"
        for path in jobs.glob("*.json"):
            job = load(path, {})
            if job.get("status") == "waiting" and job.get("cwd") != str(self.scratch):
                return True
        return False

    def release_quiet(self):
        helpers_waiting = self.other_jobs_wait()
        if self.owns_quiet(self.quiet_command("show")):
            self.quiet_command("off", "--by", self.quiet_owner)
        pause = {"released": time.time(), "helpers_waiting": helpers_waiting or self.other_jobs_wait()}
        atomically(self.helper_pause, json.dumps(pause) + "\n")

    def wait_for_helpers(self):
        pause = load(self.helper_pause)
        if not pause:
            return
        deadline = pause["released"] + self.args.helper_break_seconds
        if time.time() >= deadline or not (pause["helpers_waiting"] or self.other_jobs_wait()):
            return
        self.event("helper break", f"waiting until {datetime.fromtimestamp(deadline).astimezone():%H:%M:%S}")
        while not STOP and time.time() < deadline:
            self.pending()
            interruptible_sleep(max(0, min(self.args.poll, deadline - time.time())))

    def quiet_drained(self, status, wait):
        result = self.quiet_command("wait", "--max", str(wait))
        return "no job below priority 11 runs" in result and self.quiet_command("show") == status

    def drain_quiet(self, status, seconds):
        if not status:
            return None
        started = time.monotonic()
        deadline = started + min(seconds, 900)
        while not STOP and time.monotonic() < deadline:
            if self.quiet_drained(status, 5):
                elapsed = int(time.monotonic() - started)
                if elapsed:
                    self.event("quiet drained", f"{elapsed}s waiting for running jobs")
                return status
            if self.quiet_command("show") != status:
                break
            if self.args.check_only:
                self.write_status()
            else:
                self.pending()
        return None

    @contextmanager
    def quiet(self, seconds, *, drain=True):
        if not seconds:
            yield None
            return
        status = self.quiet_command("show")
        acquired = status == "quiet: off"
        if acquired:
            status = self.quiet_command("on", "--by", self.quiet_owner, "--for", str(seconds))
        try:
            yield self.drain_quiet(status, seconds) if drain else status
        finally:
            if acquired and self.owns_quiet(status):
                self.release_quiet()

    def job_metadata(self, job, scratch=None):
        jobs = self.repo / ".tools/testq/state/jobs"
        record = load(jobs / f"{job}.json") or load(jobs / "done" / f"{job}.json")
        if not record or record.get("cwd") != str(scratch or self.scratch):
            return None
        return record

    def job_report(self, job, scratch=None):
        record = self.job_metadata(job, scratch)
        if not record:
            return None
        pid, started, ended = (record.get(key) for key in ("child_pid", "started", "ended"))
        if not (pid and started and ended):
            return None
        reports = ((scratch or self.scratch) / ".tools/run").glob(f"*-{pid}/test-report.json")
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

    def changed_paths(self, base, candidate):
        raw = git(self.repo, "diff", "--raw", "-z", "--no-renames", base, candidate, "--", binary=True).stdout
        return selector.changes_from_raw(raw)

    def test_sources(self, candidate, paths=("Tests",)):
        if not paths:
            return {}
        source_result = git(self.repo, "grep", "--null", "--count", "-I", "-E",
                            "-e", r"@Test([^[:alnum:]_]|$)", candidate, "--", *paths, check=False, binary=True)
        sources = {}
        if source_result.returncode == 0:
            for name, count in re.findall(rb"([^\0]+)\0(\d+)\n", source_result.stdout):
                if name.startswith(candidate.encode() + b":") and name.endswith(b".swift"):
                    sources[name[len(candidate) + 1:].decode("utf-8", "surrogateescape")] = int(count)
        return sources

    @staticmethod
    def path_rules():
        try:
            return selector.read_paths()
        except (OSError, ValueError):
            return []

    @staticmethod
    def needs_graph(changes, rules):
        return bool(changes) and all(selector.path_rule(change, rules)[0] != "everything" for change in changes)

    def proof_manifest(self, candidate, folder):
        self.event("selecting", f"{candidate[:12]} evaluate the SwiftPM graph")
        mode = ("--rehearsal",) if self.args.check_only and self.args.fast_selector else ()
        code, log = self.stage("manifest", candidate, folder, *mode)
        if code == 0:
            try:
                return load(folder / "manifest.json", {}), log
            except (OSError, ValueError):
                pass
        return {}, log

    def prepare_selection(self, base, candidate, requests, folder):
        changes = self.changed_paths(base, candidate)
        commits = {"base": base, "candidate": candidate}
        selector.describe_changes(changes, lambda key, path: git(
            self.repo, "show", f"{commits[key]}:{path}", binary=True).stdout)
        sources = self.test_sources(candidate)
        package, script, classes = {}, "", ""
        path_rules = self.path_rules()
        if self.needs_graph(changes, path_rules):
            if self.batch_manifest and self.batch_manifest[0] == base:
                _, package, log = self.batch_manifest
                atomically(folder / "manifest.json", json.dumps(package) + "\n")
                atomically(folder / "manifest.log", log)
            else:
                package, _ = self.proof_manifest(candidate, folder)
            try:
                script = (self.scratch / "scripts/test.sh").read_text()
                classes = (self.scratch / "scripts/test-classes.txt").read_text()
            except (OSError, ValueError):
                package, script, classes = {}, "", ""
        selection = selector.select(changes, package, script, classes, sources, path_rules)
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
            jobs = dict(re.findall(rf"^ADMISSION JOB (\w+) ({JOB_ID})$", log, re.MULTILINE))
            for name, job in jobs.items():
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

    def selected_failure(self, candidate, folder, log):
        failures = {job: f"{finding['test']}: {finding['message']} (job {job})"
                    for job, finding in self.selected_findings(candidate, folder).items()}
        jobs = dict(re.findall(rf"^ADMISSION JOB (selected-[\w-]+) ({JOB_ID})$", log, re.MULTILINE))
        for suite in SUITES:
            job = jobs.get(f"selected-{suite}")
            if not job or job in failures:
                continue
            receipt = self.job_metadata(job)
            if receipt and receipt.get("exit") == 1:
                failed = self.assertion_failures(self.job_report(job), require_complete=False)
                if failed:
                    failures[job] = f"{failed[0]['id']} (job {job})"
        if failures:
            return "selected proof failed " + " | ".join(failures.values())

    def full_check_proven(self, log, scratch=None):
        steps = STEP.findall(log)
        if Counter((label, status) for label, _, status in steps) != Counter((label, "0") for label in STEPS):
            return False
        # The shared Markdown report is overwritten by each suite. Its archived
        # copy is useful for review, but only the job's own JSON proves it ran.
        for label, job, _ in steps:
            if label in SUITES:
                report = self.job_report(job, scratch)
                if not report or not report["passed"] or not any(
                        test["outcome"] == "passed" for test in report["tests"]):
                    return False
        return True

    def preflight(self, candidate, folder, detail, lease=None, *, base):
        overlapping_drain = lease and not self.quiet_drained(lease, 0)
        self.event("preflight", f"{candidate[:12]} {detail} ({folder})")
        mode = ("--rehearsal",) if self.args.check_only and self.args.fast_selector else ()
        code, log = self.stage("preflight", candidate, folder, base, *mode)
        self.verify_scratch(candidate)
        if code == 1 and overlapping_drain and not STOP:
            if not self.drain_quiet(lease, self.args.quiet_seconds):
                raise GateWaiting("blocked by inconclusive preflight while helpers were draining")
            (folder / "preflight.log").rename(folder / "preflight-during-drain.log")
            self.preflight(candidate, folder, detail, base=base)
            return
        if code != 0:
            reason = next((line for line in reversed(log.splitlines()) if line.strip()), "no preflight result")
            if code != 1:
                raise Blocked(f"preflight could not run: {reason} ({folder})")
            findings = [line for line in log.splitlines() if re.match(
                r"(?:gen-strings:|rowcheck:|test-read-guard:|check-source:|L\d+ |FAILED \()", line)]
            if findings:
                reason += " | " + findings[-1]
            raise Refused(f"preflight: {reason}")

    def full_check(self, candidate, folder, detail):
        self.event("checking", f"{candidate[:12]} {detail} ({folder})")
        code, log = self.stage("check", candidate, folder)
        self.verify_scratch(candidate)
        return code, log

    def assertion_failures(self, report, *, require_complete=True):
        if not report or report.get("passed") is not False:
            return []
        tests = [test for test in report["tests"] if test["outcome"] == "failed"]
        expected = {(test["id"], test["suite"]) for test in tests}
        runner_exits = {f"{stream}: swift test exited 1" for _, stream in expected}
        observed = set()
        for line in report["failures"]:
            if line in runner_exits:
                continue
            match = re.fullmatch(r"FAILED (.+) \(([^()]+)\): \d+ issue\(s\)", line)
            if match:
                observed.add(match.groups())
            elif require_complete:
                return []
        if not require_complete:
            return [test for test in tests if (test["id"], test["suite"]) in observed]
        return tests if expected == observed else []

    def failed_suites(self, check_log, scratch=None):
        jobs = STEP.findall(check_log)
        if Counter(label for label, _, _ in jobs) != Counter(STEPS):
            if not any(line.startswith(("INVENTORY FAILED", "VERDICT: build failed"))
                       or " at the lint" in line for line in check_log.splitlines()):
                raise GateWaiting("blocked by incomplete merge-check evidence")
            return None
        failures = {}
        for suite, job, status in jobs:
            if suite not in SUITES:
                if status != "0":
                    return None
                continue
            report = self.job_report(job, scratch)
            if status == "0" and report and report["passed"] and any(
                    test["outcome"] == "passed" for test in report["tests"]):
                continue
            tests = self.assertion_failures(report) if status == "1" else []
            if not tests:
                raise GateWaiting(f"blocked by incomplete {suite} evidence (job {job})")
            failures[suite] = (job, report, tests)
        tests = [test for _, _, group in failures.values() for test in group]
        if not tests:
            raise GateWaiting("blocked by a red merge verdict without a failed test")
        return failures

    def retry(self, check_log, candidate, folder, selection):
        failures = self.failed_suites(check_log)
        if not failures:
            return None
        tests = [test for _, _, group in failures.values() for test in group]
        # A file filter alone cannot rule out sibling tests in the same target.
        # Accept older plans that omitted empty collections.
        reached = set(selection.get("targets", ())) | set(selection.get("files", {}))
        outside = False
        if selection["scope"] == "affected":
            manifest = load(folder / "manifest.json", {})
            known = {target["name"] for target in manifest.get("targets", []) if target["type"] == "test"}
            failed_targets = {test["id"].partition(".")[0] for test in tests}
            if any("." not in test["id"] for test in tests):
                raise GateWaiting("blocked by a failed test without a module-qualified identity")
            if not failed_targets <= known:
                unknown = ", ".join(sorted(failed_targets - known))
                raise GateWaiting(f"blocked by failures in unclassified test targets: {unknown}")
            outside = not failed_targets & reached
        if not outside and len(tests) != 1:
            return None
        identities = ", ".join(dict.fromkeys(test["id"] for test in tests))
        detail = f"blocked by failures outside the head's reach: {identities}"
        self.event("retrying", f"{candidate[:12]} {identities} after {' '.join(job for job, _, _ in failures.values())}")
        with self.quiet(self.args.quiet_seconds or 3600, drain=False) as quiet:
            if not quiet or STOP:
                raise GateWaiting(detail if outside else "blocked waiting for quiet to retry " + identities,
                                  outside=outside)
            rc, log = self.stage("retry", candidate, folder, "--quiet-held", *failures)
            self.verify_scratch(candidate)
            if self.quiet_command("show") != quiet or rc == 2:
                raise GateWaiting(detail if outside else "blocked by interrupted quiet retry: " + identities,
                                  outside=outside)
        repeats = dict(re.findall(rf"^ADMISSION JOB (\w+) ({JOB_ID})$", log, re.MULTILINE))
        findings = []
        if not rc and repeats.keys() == failures.keys():
            for suite, (first_job, report, failed) in failures.items():
                second_job = repeats[suite]
                second = self.job_report(second_job)
                before = {test["id"] for test in report["tests"] if test["outcome"] != "not run"}
                after = {test["id"] for test in second["tests"] if test["outcome"] == "passed"} if second else set()
                if not second or not second["passed"] or not before <= after:
                    break
                findings.extend({"suite": suite, "test": test["id"], "failed_job": first_job,
                                 "retry_job": second_job} for test in failed)
            else:
                return findings
        if outside:
            new_failures = set()
            for job in repeats.values():
                new_failures.update(selector.observed_failures(self.job_report(job), self.job_log(job)))
            new_failures.difference_update(test["id"] for test in tests)
            if new_failures:
                detail += " | retry also reported " + ", ".join(sorted(new_failures))
            raise GateWaiting(detail, outside=True)
        return None

    def remote(self):
        result = git(self.repo, "ls-remote", "--exit-code", "origin", DEVELOP)
        return result.stdout.split()[0]

    def local(self):
        return git(self.repo, "rev-parse", DEVELOP).stdout.strip()

    def advance_develop(self, before, after, local, remote):
        if local == before:
            git(self.repo, "merge", "--ff-only", "--quiet", after)
        if remote == before:
            # Push this exact object without forcing. Git refuses a divergent origin.
            git(self.repo, "push", "origin", f"{after}:{DEVELOP}")
        if self.local() != after or self.remote() != after:
            raise Blocked(f"published develop could not be verified at {after}")

    def publish(self, record):
        if self.args.check_only:
            raise Blocked("a rehearsal cannot publish")
        base, candidate, heads = (record[key] for key in ("base", "candidate", "heads"))
        self.main_checkout()
        remote, local = self.remote(), self.local()
        if not self.ancestor(base, candidate) or not all(self.ancestor(head, candidate) for head in heads):
            raise Blocked("publication would omit the tested base or a requested head")
        reached = local == remote and self.ancestor(candidate, local)
        if self.audit and (local not in (base, candidate) or remote not in (base, candidate)):
            self.audit.halt(f"foreign develop tip during publication: local {local}, origin {remote}")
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
        if not reached:
            self.advance_develop(base, candidate, local, remote)
        findings = record.get("findings") or ([record["finding"]] if record.get("finding") else [])
        if findings:
            if retry_run := record.get("retry_run"):
                record_retry_verdict(self.state / retry_run / "check.log", candidate,
                                     (finding["retry_job"] for finding in findings))
            file = self.state / "findings.jsonl"
            current = file.read_text() if file.exists() else ""
            added = [json.dumps({"candidate": candidate, **finding}, sort_keys=True) for finding in findings]
            known = set(current.splitlines())
            fresh = [line for line in dict.fromkeys(added) if line not in known]
            if fresh:
                atomically(file, current + "\n".join(fresh) + "\n")
        if any(self.history["resolved"].get(head) != "landed" for head in heads):
            self.event("landed", f"{candidate} {' '.join(record['branches'])}", heads, "landed",
                       ready_times=record.get("ready_times"))
        return True

    def audited_publication(self, record):
        if self.audit:
            self.audit.publish(record)
            return
        if "revert" in record:
            self.revert_publication(record)
            return
        if "audit_run" in record:
            # Written by the retired mode that published a short proof and then ran a blocking whole check of the
            # published tree. A watcher stopped those checks, and two landings were reverted on 2026-11-23 for
            # faults nobody had checked. A short proof now publishes only with --follow-develop.
            raise Blocked(f"publication journal {record['candidate']} comes from the retired published-tree audit; "
                          "restart with --follow-develop or archive the state folder")
        if self.publish(record):
            # Without the follower every landing passed the whole check of exactly this commit.
            checked = {"checked": record["candidate"], "develop": record["candidate"], "unchecked": [],
                       "red": None, "hold": None,
                       "updated": datetime.now().astimezone().isoformat(timespec="seconds")}
            atomically(self.state / "checked.json", json.dumps(checked, indent=1, sort_keys=True) + "\n")
        if self.publication.exists():
            self.publication.unlink()

    def tree(self, commit):
        return git(self.repo, "rev-parse", f"{commit}^{{tree}}").stdout.strip()

    def revert_publication(self, record):
        if self.args.check_only:
            raise Blocked("a rehearsal cannot revert")
        base, candidate, revert = (record[key] for key in ("base", "candidate", "revert"))
        parents = git(self.repo, "show", "-s", "--format=%P", revert).stdout.split()
        if parents != [candidate] or self.tree(revert) != self.tree(base):
            raise Blocked("the recorded revert is not the inverse of the landing")
        self.main_checkout()
        local, remote = self.local(), self.remote()
        if local not in (candidate, revert) or remote not in (candidate, revert):
            raise Blocked(f"develop moved before reverting {candidate}; receipt retained")
        self.event("reverting", f"{candidate} with {revert}")
        self.advance_develop(candidate, revert, local, remote)
        if any(self.history["resolved"].get(head) != "reverted" for head in record["heads"]):
            self.event("reverted", f"{candidate} reverted by {revert} {' '.join(record['branches'])}",
                       record["heads"], "reverted")
        self.publication.unlink()

    def verify_scratch(self, candidate, scratch=None):
        scratch = scratch or self.scratch
        self.clean(scratch)
        if git(scratch, "rev-parse", "HEAD").stdout.strip() != candidate:
            raise Blocked("scratch HEAD changed during candidate check")

    def refuse_candidate_fault(self, requests, error):
        lines = str(error).rstrip().splitlines()
        summary = f"{type(error).__name__}: {lines[-1]}" if lines else type(error).__name__
        members = ", ".join(f"{request.branch} {request.head}" for request in requests)
        heads = [request.head for request in requests]
        self.event("refused", f"{members}: candidate check raised {summary}", heads, "refused")

    def attempt(self, requests):
        if STOP:
            return
        self.active = {request.head for request in requests}
        try:
            split = self.check_candidate(requests)
        except Blocked:
            raise
        except Exception as error:
            if self.publication.exists() or any(
                    self.history["resolved"].get(request.head) == "landed" for request in requests):
                raise
            self.refuse_candidate_fault(requests, error)
            return
        finally:
            self.active.clear()
            self.current = None
        if split:
            middle = len(split) // 2
            first, second = split[:middle], split[middle:]
            self.batch_reasons.update((request.head, "waiting for the other half of the split batch")
                                      for request in second)
            self.attempt(first)
            self.attempt(second)

    def check_candidate(self, requests):
        if STOP:
            return
        base = self.local()
        pending = {request.head for request in self.pending()}
        requests = [request for request in requests if request.head in pending
                    and (request.head, base) not in self.deferred and not self.includes_hold(base, request.head)]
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
        quiet_scope = ExitStack()
        try:
            candidate = self.candidate(base, requests)
            if not all(self.ancestor(request.head, candidate) for request in requests):
                raise Blocked("candidate is missing a requested head")
            if STOP or not self.eligible(heads, base):
                return
            self.wait_for_helpers()
            if STOP or self.local() != base or not self.eligible(heads, base):
                return
            self.checkout(candidate)
            lease = quiet_scope.enter_context(self.quiet(self.args.quiet_seconds, drain=False))
            try:
                self.preflight(candidate, folder, " ".join(branches), lease, base=base)
            except Refused:
                if not STOP and self.eligible(heads, base):
                    self.prepare_selection(base, candidate, requests, folder)
                    self.record_shadow(folder, disposition="preflight-red")
                    raise
                return
            if STOP or not self.eligible(heads, base):
                return
            selection = self.prepare_selection(base, candidate, requests, folder)
            self.verify_scratch(candidate)
            if not STOP and self.eligible(heads, base):
                self.drain_quiet(lease, self.args.quiet_seconds)
            if STOP or not self.eligible(heads, base):
                self.record_shadow(folder, disposition="cancelled-before-full-check")
                return
            record = {"base": base, "candidate": candidate, "heads": [r.head for r in requests],
                      "branches": branches, "ready_times": {r.head: r.ready_at for r in requests}}
            if self.args.fast_selector and selection["scope"] == "affected":
                self.event("selected check", f"{candidate[:12]} {' '.join(branches)} ({folder})")
                code, log = self.stage("selected", candidate, folder)
                self.verify_scratch(candidate)
                if STOP or not self.eligible(heads, base):
                    self.record_shadow(folder, disposition="cancelled-before-full-check")
                    return
                failure = self.selected_failure(candidate, folder, log)
                if failure:
                    raise Refused(failure)
                if code == 0 and self.verify_selected(selection, log):
                    atomically(self.publication, json.dumps(record) + "\n")
                    self.audited_publication(record)
                    landed = self.ancestor(candidate, self.local())
                    self.record_shadow(folder, disposition="published-before-whole-check" if landed
                                       else "publication-paused", audit=landed)
                    return
                self.event("selected fallback", f"{candidate[:12]} selected proof had incomplete evidence ({folder})")
            code, check = self.full_check(candidate, folder, " ".join(branches))
            eligible = not STOP and self.eligible(heads, base)
            proved = code == 0 and self.full_check_proven(check)
            findings, waiting = None, False
            try:
                if code and eligible:
                    findings = self.retry(check, candidate, folder, selection["retry"])
            except GateWaiting:
                waiting = True
                raise
            finally:
                self.record_shadow(folder, check=check, check_status=code, disposition=(
                    "full-green" if proved else "quiet-retry-green" if findings else
                    "gate-waiting" if waiting else "full-red"))
            if code == 0 and not proved:
                raise Blocked(f"full merge check returned green with missing step evidence ({folder})")
            if not eligible or STOP or not self.eligible(heads, base):
                return
            if code and not findings:
                summary = next((line for line in check.splitlines()
                                if line.startswith(("INVENTORY FAILED", "test-report:"))),
                               "full merge check was red or incomplete")
                raise Refused(summary)
            self.verify_scratch(candidate)
            record["findings"] = findings
            if findings:
                record["retry_run"] = folder.name
            atomically(self.publication, json.dumps(record) + "\n")
            self.audited_publication(record)
        except (Refused, GateWaiting) as error:
            if STOP:
                return
            if isinstance(error, GateWaiting) and (error.outside or len(requests) == 1):
                if not self.eligible(heads, base):
                    return
                detail = f"{error} | {' '.join(branches)} ({folder})"
                self.gate_waiting.update({head: detail for head in heads})
                self.deferred.update((head, base) for head in heads)
                self.event("gate waiting", detail, heads, persist=True)
                return
            if len(requests) == 1:
                (request,) = requests
                self.event("refused", f"{request.branch} {request.head}: {error} ({folder})",
                           (request.head,), "refused")
            else:
                self.event("splitting", f"{' '.join(branches)}: {error} ({folder})")
                return requests
        finally:
            quiet_scope.close()

    def batch_candidates(self, base, requests):
        for request in requests:
            if STOP:
                return
            if (request.head, base) in self.deferred:
                self.batch_reasons[request.head] = self.gate_waiting.get(request.head, "gate waiting")
                continue
            if self.ancestor(request.head, base):
                self.event("already landed", f"{request.branch} {request.head} in {base}",
                           (request.head,), "landed")
                continue
            if self.includes_hold(base, request.head):
                self.batch_reasons[request.head] = "includes a held head"
                continue
            try:
                self.verify(base, request)
                tree = self.merge_tree(base, request)
                changes = self.changed_paths(base, tree) if self.args.fast_selector else []
            except Refused as error:
                self.event("refused", f"{request.branch} {request.head}: {error}",
                           (request.head,), "refused")
                continue
            except Blocked:
                raise
            except Exception as error:
                self.refuse_candidate_fault([request], error)
                continue
            yield request, tree, changes

    def batch_scope(self, candidate, changes, rules, package):
        if not self.needs_graph(changes, rules):
            return "everything"
        if not package:
            return "unavailable"
        script = git(self.repo, "show", f"{candidate}:scripts/test.sh", check=False).stdout
        classes = git(self.repo, "show", f"{candidate}:scripts/test-classes.txt", check=False).stdout
        paths = [change["path"] for change in changes if selector.path_rule(change, rules)[0] == "tests"]
        sources = self.test_sources(candidate, paths)
        return selector.select(changes, package, script, classes, sources, rules)["scope"]

    def group(self, requests, capacity=None):
        self.batch_reasons = {}
        self.batch_manifest = None
        if not requests:
            return []
        base = self.local()
        limit = min(capacity, self.args.max_batch) if capacity is not None else self.args.max_batch
        owners = [request for request in requests if request.tag == "owner-1121"]
        ordinary = [request for request in requests if request.tag != "owner-1121"]
        candidates = list(self.batch_candidates(base, owners))
        if candidates:
            self.batch_reasons.update((request.head, "owner-1121 priority") for request in ordinary)
        else:
            candidates = list(self.batch_candidates(base, ordinary))
        if not candidates:
            return []

        rules, package = self.path_rules(), {}
        if self.args.fast_selector and any(self.needs_graph(changes, rules) for _, _, changes in candidates):
            self.wait_for_helpers()
            if STOP:
                return []
            self.checkout(base)
            with tempfile.TemporaryDirectory(prefix="batch-plan-", dir=self.state) as directory:
                package, log = self.proof_manifest(base, Path(directory))
            self.verify_scratch(base)
            # An affected path cannot change Package.swift. Reuse this graph for
            # the batch and evaluate file ownership and routing on each merged tree.
            if package:
                self.batch_manifest = base, package, log
        scopes = {}
        for request, tree, changes in candidates:
            if STOP:
                return []
            try:
                scopes[request.head] = (self.batch_scope(tree, changes, rules, package)
                                        if self.args.fast_selector else "everything")
            except Blocked:
                raise
            except Exception as error:
                self.refuse_candidate_fault([request], error)
        family = next((scope for scope in ("affected", "unavailable") if scope in scopes.values()), "everything")
        if family == "unavailable":
            limit = min(limit, 1)
        selected, tip = [], base
        for request, tree, _ in candidates:
            if STOP:
                return []
            if request.head not in scopes:
                continue
            if scopes[request.head] != family:
                self.batch_reasons[request.head] = ("whole-plan head, short proof first" if family == "affected"
                                                   else "whole-plan head, verifying the preceding plan")
                continue
            if len(selected) >= limit:
                self.batch_reasons[request.head] = f"batch limit {limit}"
                continue
            try:
                if not self.ancestor(request.head, tip):
                    if tip != base:
                        tree = self.merge_tree(tip, request)
                        if family == "affected" and self.batch_scope(
                                tree, self.changed_paths(base, tree), rules, package) != family:
                            self.batch_reasons[request.head] = "combined plan would require a whole check"
                            continue
                    # Preserve both parents for the next three-way merge.
                    tip = git(self.repo, "commit-tree", "--no-gpg-sign", tree, "-p", tip,
                              "-p", request.head, "-m", "Trial batch merge").stdout.strip()
            except Refused:
                self.batch_reasons[request.head] = "conflict with the trial merge"
                continue
            except Blocked:
                raise
            except Exception as error:
                self.refuse_candidate_fault([request], error)
                continue
            selected.append(request)
        if not selected:
            self.current = None
        return selected

    def check_scratch_available(self, scratch=None):
        scratch = scratch or self.scratch
        def common_dir(path):
            return git(path, "rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip()

        if common_dir(self.repo) != common_dir(scratch):
            raise Blocked("scratch must share the main checkout's Git repository")
        self.clean(scratch)
        jobs = self.repo / ".tools/testq/state/jobs"
        for path in jobs.glob("*.json"):
            job = load(path)
            if job and job.get("cwd") == str(scratch) and job.get("status") in (
                    "waiting", "running", "cancelling"):
                raise Blocked(f"limiter job {path.stem} already owns the scratch checkout")

    def rehearse(self, revision):
        self.check_scratch_available()
        base = self.local()
        head = (base if revision in ("develop", DEVELOP) else git(
            self.repo, "rev-parse", "--verify", "--end-of-options", f"{revision}^{{commit}}").stdout.strip())
        request = Request("rehearsal", head, "", "", time.time())
        folder = Path(tempfile.mkdtemp(prefix="run-", dir=self.state))
        candidate = None
        result, reason = "FAILED", "rehearsal stopped"
        try:
            with self.quiet(self.args.quiet_seconds, drain=False) as lease:
                self.verify(base, request)
                candidate = self.candidate(base, [request])
                self.checkout(candidate)
                self.preflight(candidate, folder, "rehearsal", lease, base=base)
                if not STOP:
                    selection = self.prepare_selection(base, candidate, [request], folder)
                    self.drain_quiet(lease, self.args.quiet_seconds)
                if not STOP and self.args.fast_selector:
                    print("Selected plan " + json.dumps(selection, sort_keys=True), flush=True)
                    if selection["scope"] == "affected":
                        code, log = self.stage("selected", candidate, folder, "--rehearsal")
                        self.verify_scratch(candidate)
                        failure = self.selected_failure(candidate, folder, log)
                        if failure:
                            reason = failure
                        elif code == 0 and self.verify_selected(selection, log):
                            result, reason = "PASSED", "preflight and the selected check passed"
                        else:
                            reason = "selected check had missing job evidence"
                    else:
                        reason = "path rules require the full check"
                elif not STOP:
                    code, log = self.full_check(candidate, folder, "rehearsal")
                    if code == 0 and self.full_check_proven(log):
                        result, reason = "PASSED", "preflight and the full check passed"
                    else:
                        reason = next((line for line in reversed(log.splitlines()) if line.startswith("VERDICT:")),
                                      "full check was red or had missing job evidence")
                        if code == 0:
                            reason = "full check had missing job evidence"
        except Stopped:
            reason = "rehearsal stopped"
        except (Refused, GateWaiting, Blocked, OSError, ValueError) as error:
            reason = str(error)
        jobs = {}
        for stage in ("preflight", "manifest", "selected", "check"):
            path = folder / f"{stage}.log"
            if path.exists():
                log = path.read_text(errors="replace")
                jobs.update(re.findall(rf"^ADMISSION JOB ([\w-]+) ({JOB_ID})$", log, re.MULTILINE))
                jobs.update((name, job) for name, job, _ in STEP.findall(log))
        verdict = {"result": result, "reason": reason, "base": base, "head": head,
                   "candidate": candidate, "jobs": jobs}
        atomically(folder / "verdict.json", json.dumps(verdict, sort_keys=True) + "\n")
        self.event("rehearsal", f"{result} {candidate or head} | {reason} | {folder / 'verdict.json'}")
        return 0 if result == "PASSED" else 1

    def serve(self):
        self.check_scratch_available()
        if self.audit:
            self.audit.open()
        elif (self.state / "develop-audit.json").exists():
            raise Blocked("this queue state requires --follow-develop")
        if self.owns_quiet(self.quiet_command("show")):
            self.release_quiet()
        requeued = self.history.setdefault("requeued_refusals", [])
        for head in self.args.requeue_refused:
            if self.history["resolved"].get(head) == "refused" and head not in requeued:
                del self.history["resolved"][head]
                requeued.append(head)
                self.event("requeued", f"{head} returned to READY by the lead", persist=True)
        record = load(self.publication)
        if record:
            self.audited_publication(record)
        self.event("idle", "watching READY")
        while not STOP:
            capacity = self.audit.tick() if self.audit else self.args.max_batch
            waiting = self.pending()
            group = self.group(waiting, capacity) if capacity else []
            if group:
                self.attempt(group)
                continue
            if self.args.once and not (self.audit and self.audit.running):
                return
            self.write_status()
            interruptible_sleep(self.args.poll)


class DevelopAudit:
    """Follow published first-parent landings and certify only a proved snapshot."""

    def __init__(self, queue):
        self.q = queue
        self.scratch = queue.args.audit_scratch
        self.path = queue.state / "develop-audit.json"
        self.data = load(self.path)
        self.running = None

    def ref(self, name, *, remote=False):
        args = ("ls-remote", "origin", name) if remote else ("rev-parse", "--verify", "--quiet", name)
        result = git(self.q.repo, *args, check=remote)
        if not remote and result.returncode not in (0, 1):
            raise Blocked(f"cannot read {name}")
        return next(iter(result.stdout.split()), None)

    def save(self, **fields):
        self.data.update(fields)
        atomically(self.path, json.dumps(self.data, sort_keys=True) + "\n")
        self.write_checked()

    def write_checked(self):
        """The commit a build may take, and every landing a whole check has not yet passed."""
        data = self.data
        rows = [row for row in data.get("landings", ()) if "head" in row or "restoration" in row]
        red = data.get("red")
        record = {
            "checked": data.get("checkpoint"),
            "develop": data.get("tip"),
            "unchecked": [{"commit": row["commit"], "branch": row.get("branch", "restoration"),
                           "head": row.get("head"), "landed_at": int(row["at"])} for row in rows],
            "red": red and {"candidate": red["candidate"], "tests": red["tests"]},
            "hold": data.get("hold"),
            "updated": datetime.now().astimezone().isoformat(timespec="seconds"),
        }
        atomically(self.q.state / "checked.json", json.dumps(record, indent=1, sort_keys=True) + "\n")

    def pairs(self, name):
        return self.ref(name), self.ref(name, remote=True)

    def halt(self, reason):
        self.save(hold=reason)
        self.q.event("audit hold", reason)
        raise Blocked(reason)

    def defer_check(self, reason):
        active = self.data.get("active")
        candidate = active["candidate"] if active else self.data["tip"]
        self.save(hold=None, active=None, evidence_hold={"candidate": candidate, "reason": reason})
        self.q.event("audit hold", reason)

    def open(self):
        self.q.check_scratch_available(self.scratch)
        if self.data is None:
            if self.q.publication.exists():
                raise Blocked("finish the previous queue's publication before enabling --follow-develop")
            tip, remote = self.pairs(DEVELOP)
            green, origin_green = self.pairs(GREEN)
            self.data = {}
            self.save(tip=tip, checkpoint=green, landings=[], last_start=0, scratch=str(self.scratch))
            if (not tip or tip != remote or green != origin_green
                    or (green and green != tip and green not in self.first_parents(tip))):
                self.halt("foreign tip at audit activation; origin and local refs need a lead review")
            if green and green != tip:
                self.save(landings=self.prior_landings(green, tip))
        if self.data["scratch"] != str(self.scratch):
            raise Blocked("use the audit checkout recorded in the journal")
        if reason := self.data.get("hold"):
            if not reason.startswith(("missing full-check evidence", "missing or incomplete full-check evidence",
                                      "missing quiet retry evidence", "missing quiet retry report",
                                      "missing verdict for interrupted whole check")):
                raise Blocked(reason)
            self.defer_check(reason)
        if self.data.get("active") and not self.data.get("advance"):
            self.defer_check(f"missing verdict for interrupted whole check {self.data['active']['candidate']}")
        if self.data.get("advance"):
            self.advance_green()
        elif not self.data["checkpoint"] and not self.data.get("red"):
            self.bootstrap(self.data["tip"])

    def first_parents(self, tip):
        return git(self.q.repo, "rev-list", "--first-parent", tip).stdout.split()

    def prior_landings(self, checkpoint, tip):
        if checkpoint == tip:
            return []
        repo = self.q.repo
        commits = git(repo, "log", "--first-parent", "--reverse", "--format=%H%x09%P%x09%ct%x09%s",
                      f"{checkpoint}..{tip}").stdout.splitlines()
        reflog = git(repo, "reflog", "show", "--date=unix", "--format=%gD%x09%H", DEVELOP).stdout.splitlines()
        published = {}
        for line in reversed(reflog):
            match = re.search(r"@\{(\d+)\}\t([0-9a-f]+)$", line)
            if match:
                published[match[2]] = int(match[1])
        rows, waiting = [], []
        for line in commits:
            commit, parents, at, subject = line.split("\t", 3)
            parents = parents.split()
            merge = re.match(r"Merge (\S+)(?: \(|$)", subject)
            head, branch = (parents[1], merge[1]) if len(parents) == 2 and merge else (commit, commit[:12])
            row = dict(commit=commit, parent=parents[0], head=head, branch=branch, at=int(at))
            rows.append(row)
            waiting.append(row)
            # A batch advances develop only at its last merge. Its earlier
            # merges share that timestamp, rather than their preflight dates.
            if commit in published:
                for row in waiting:
                    row["at"] = published[commit]
                waiting.clear()
        return rows

    def bootstrap(self, tip):
        repo = self.q.repo
        manual = certificate_path(repo)
        try:
            attestation = load(manual)
        except (OSError, ValueError):
            attestation = None
        checks = {}
        folders = {*((repo / ".build").glob("admission-queue*")), self.q.state}
        for folder in sorted(folders):
            for log in (*folder.glob("run-*/check.log"), *folder.glob("audit-*/check.log")):
                try:
                    lines = log.read_text(errors="replace").splitlines()
                except OSError:
                    continue
                verdict = next((line for line in reversed(lines) if line.startswith("VERDICT:")), "")
                match = PASSED_WHOLE_CHECK.fullmatch(verdict)
                if match:
                    checks[match[1]] = log
        lengths = sorted({len(head) for head in checks}, reverse=True)
        for commit in self.first_parents(tip):
            if isinstance(attestation, dict) and attestation.get("commit") == commit:
                tree = git(repo, "rev-parse", f"{commit}^{{tree}}").stdout.strip()
                if is_whole_check(attestation, commit, tree):
                    self.import_certificate(commit, tip, manual)
                    return
            for length in lengths:
                head = commit[:length]
                if head not in checks:
                    continue
                resolved = git(repo, "rev-parse", "--verify", "--end-of-options", f"{head}^{{commit}}", check=False)
                if resolved.returncode == 0 and resolved.stdout.strip() == commit:
                    self.import_certificate(commit, tip, checks[head])
                    return

    def import_certificate(self, commit, tip, source):
        folder = Path(tempfile.mkdtemp(prefix="audit-", dir=self.q.state))
        receipt = {"candidate": commit, "source": str(source),
                   "sha256": hashlib.sha256(source.read_bytes()).hexdigest()}
        atomically(folder / "certificate.json", json.dumps(receipt, sort_keys=True) + "\n")
        self.save(active={"candidate": commit, "folder": folder.name},
                  landings=self.prior_landings(commit, tip), advance={"before": None, "after": commit})
        self.advance_green()

    def require_refs(self, name, *allowed):
        refs = self.pairs(name)
        if any(ref not in allowed for ref in refs):
            self.halt(f"foreign tip for {name}: local {refs[0]}, origin {refs[1]}")
        return refs

    def limit(self):
        rows = [row for row in self.data["landings"] if "head" in row]
        if not self.data["checkpoint"] or self.data.get("red") or self.data.get("hold"):
            return 0
        if rows and time.time() - rows[0]["at"] >= AUDIT_MAX_AGE:
            return 0
        return max(0, AUDIT_MAX_HEADS - len(rows))

    def status(self):
        if not self.data:
            return ""
        rows = [row for row in self.data["landings"] if "head" in row]
        oldest = int(max(0, time.time() - rows[0]["at"])) if rows else 0
        active = self.data.get("active")
        running = active["candidate"] if active else "idle"
        red = self.data.get("red")
        notes = []
        if red:
            notes.append("develop is red: " + ", ".join(test for tests in red["tests"].values() for test in tests))
        if evidence := self.data.get("evidence_hold"):
            notes.append("Audit evidence pending: " + evidence["reason"])
        if self.data.get("hold"):
            notes.append("Publication frozen: " + self.data["hold"])
        elif self.data.get("advance"):
            notes.append("Publication frozen: green ref update pending")
        elif self.q.publication.exists() and not self.q.current:
            notes.append("Publication frozen: unfinished develop ref update")
        elif not self.limit():
            notes.append("Publication frozen: " + ("waiting for a whole-check certificate" if not self.data["checkpoint"]
                         else "develop is red" if red else "uncertified head or age limit reached"))
        detail = "".join(f"{note}\n" for note in notes)
        now = time.time()
        unchecked = "".join(f"Unchecked: {row['commit'][:12]} {row.get('branch', 'restoration')} "
                            f"landed {int(max(0, now - row['at']))}s ago\n"
                            for row in self.data["landings"] if "head" in row or "restoration" in row)
        return (f"Green: {self.data['checkpoint'] or 'none'} | Whole check: {running}\n"
                f"Checked: {self.data['checkpoint'] or 'none'} (builds take this commit; "
                f"{self.q.state / 'checked.json'})\n"
                f"Uncertified heads: {len(rows)} | Oldest: {oldest}s\n{unchecked}{detail}")

    def tick(self):
        if STOP:
            return 0
        self.collect()
        repair = self.data.get("repair")
        if self.data.get("red") and not (repair and repair.get("published")):
            self.repair()
        tip = self.data["tip"]
        for ref, expected in ((DEVELOP, tip), (GREEN, self.data["checkpoint"])):
            actual = self.ref(ref)
            if actual != expected:
                self.halt(f"foreign tip for local {ref}: {actual}; journal expects {expected}")
        now = time.time()
        needs_check = self.data["checkpoint"] != tip or self.data.get("evidence_hold")
        if not self.running and needs_check and now - self.data["last_start"] >= AUDIT_INTERVAL:
            self.require_refs(DEVELOP, tip)
            self.require_refs(GREEN, self.data["checkpoint"])
            self.q.checkout(tip, self.scratch)
            folder = Path(tempfile.mkdtemp(prefix="audit-", dir=self.q.state))
            self.save(active={"candidate": tip, "folder": folder.name}, last_start=now)
            self.q.event("whole check", f"{tip} ({folder})")
            self.running = self.q.start_stage("check", tip, folder, scratch=self.scratch)
        return self.limit()

    def collect(self):
        if not self.running:
            return
        active = self.data["active"]
        tip, folder = active["candidate"], self.q.state / active["folder"]
        self.q.report_first_assertion(tip, folder)
        code = self.running.poll()
        if code is None:
            return
        self.q.stages.pop(self.running)
        self.running = None
        self.q.verify_scratch(tip, self.scratch)
        self.require_refs(DEVELOP, self.data["tip"])
        try:
            log = (folder / "check.log").read_text(errors="replace")
        except OSError:
            return self.defer_check(f"missing whole-check log for {tip} ({folder})")
        if "retry" in active:
            return self.finish_retry(tip, folder, log, code, active["retry"])
        if code == 0:
            if not self.q.full_check_proven(log, self.scratch):
                return self.defer_check(f"missing full-check evidence for {tip} ({folder})")
            self.certify(tip, log)
            return
        try:
            failures = self.q.failed_suites(log, self.scratch)
        except GateWaiting as error:
            return self.defer_check(f"missing or incomplete full-check evidence for {tip}: {error} ({folder})")
        if not failures:
            return self.defer_check(f"whole check has no attributable assertions for {tip} ({folder})")
        tests = {suite: sorted({test["id"] for test in group}) for suite, (_, _, group) in failures.items()}
        jobs = {suite: job for suite, (job, _, _) in failures.items()}
        self.q.event("whole check retry", f"{tip} {tests} ({folder})")
        self.save(active={**active, "retry": {"tests": tests, "jobs": jobs}})
        self.running = self.q.start_stage("audit-retry", tip, folder, json.dumps(tests), scratch=self.scratch)

    def retry_result(self, code, log, tests):
        jobs = self.jobs(log)
        jobs.pop("retry-build", None)
        if code not in (0, 1) or jobs.keys() != tests.keys():
            return None
        found = {}
        for suite, job in jobs.items():
            report = self.q.job_report(job, self.scratch)
            failed = sorted({test["id"] for test in self.q.assertion_failures(report)})
            if (not report or self.executed(report) != set(tests[suite])
                    or report.get("passed") is not (not failed)):
                return None
            if failed:
                found[suite] = failed
        return (jobs, found) if bool(code) == bool(found) else None

    def finish_retry(self, tip, folder, log, code, retry):
        tests = retry["tests"]
        try:
            retry_log = (folder / "audit-retry.log").read_text(errors="replace")
        except OSError:
            return self.defer_check(f"missing shared retry log for {tip} ({folder})")
        shared = self.retry_result(code, retry_log, tests)
        if shared is None:
            return self.defer_check(f"missing shared retry evidence for {tip} ({folder})")
        shared_jobs, found = shared
        quiet_jobs = {}
        if found:
            self.q.event("whole check quiet retry", f"{tip} {found} ({folder})")
            with self.q.quiet(self.q.args.quiet_seconds or 3600, drain=False) as quiet:
                if not quiet or STOP:
                    return self.defer_check(f"whole-check quiet retry interrupted for {tip} ({folder})")
                rc, quiet_log = self.q.stage("audit-quiet-retry", tip, folder, json.dumps(found), scratch=self.scratch)
                self.q.verify_scratch(tip, self.scratch)
                if self.q.quiet_command("show") != quiet:
                    return self.defer_check(f"whole-check quiet retry lost quiet for {tip} ({folder})")
            result = self.retry_result(rc, quiet_log, found)
            if result is None:
                return self.defer_check(f"missing quiet retry evidence for {tip} ({folder})")
            quiet_jobs, found = result
        for suite, identities in tests.items():
            for identity in identities:
                self.finding(tip, suite, [identity], first_job=retry["jobs"][suite],
                             retry_job=quiet_jobs.get(suite, shared_jobs[suite]),
                             shared_retry_job=shared_jobs[suite], repeated=identity in found.get(suite, ()))
        if not found:
            self.certify(tip, log, retries=quiet_jobs, shared_retries=shared_jobs)
            return
        self.save(active=None, red={"candidate": tip, "folder": folder.name, "tests": found})
        self.q.event("develop is red", f"{tip} {found} ({folder})")

    @staticmethod
    def jobs(log):
        return dict(re.findall(rf"^ADMISSION JOB ([\w-]+) ({JOB_ID})$", log, re.MULTILINE))

    @staticmethod
    def executed(report):
        return {test["id"] for test in (report or {}).get("tests", ())
                if test["outcome"] in ("passed", "failed")}

    def finding(self, candidate, suite, tests, **evidence):
        with (self.q.state / "findings.jsonl").open("a", encoding="utf-8") as file:
            for test in tests:
                print(json.dumps({"candidate": candidate, "suite": suite, "test": test, **evidence}), file=file)

    def certify(self, candidate, log, retries=None, shared_retries=None):
        folder = self.q.state / self.data["active"]["folder"]
        result = {"candidate": candidate, "jobs": STEP.findall(log),
                  "shared_retries": shared_retries or {}, "quiet_retries": retries or {}}
        atomically(folder / "certificate.json", json.dumps(result, sort_keys=True) + "\n")
        self.save(advance={"before": self.data["checkpoint"], "after": candidate})
        self.advance_green()

    def advance_green(self):
        receipt = self.data["advance"]
        before, after = receipt["before"], receipt["after"]
        active = self.data["active"]
        folder = self.q.state / active["folder"]
        result = load(folder / "certificate.json", {})
        if active["candidate"] != after or result.get("candidate") != after:
            self.halt("green update has no matching full-check certificate")
        self.require_refs(DEVELOP, self.data["tip"])
        if not self.q.ancestor(after, self.data["tip"]) or (before and not self.q.ancestor(before, after)):
            self.halt("green update would leave the certified first-parent history")
        local, remote = self.require_refs(GREEN, before, after)
        if local == before:
            worktrees = git(self.q.repo, "worktree", "list", "--porcelain").stdout.splitlines()
            if f"branch {GREEN}" in worktrees:
                self.halt("green must not be checked out as a branch")
            zero = "0" * len(after)
            git(self.q.repo, "update-ref", GREEN, after, before or zero)
        if remote == before:
            git(self.q.repo, "push", "origin", f"{after}:{GREEN}")
        if self.require_refs(GREEN, after) != (after, after):
            self.halt(f"could not verify green at {after}")
        retries = {**result.get("shared_retries", {}), **result.get("quiet_retries", {})}
        if retries:
            record_retry_verdict(folder / "check.log", after, retries.values())
        rows = [row for row in self.data["landings"] if not self.q.ancestor(row["commit"], after)]
        repair = self.data.get("repair")
        fixed = repair and repair.get("published") and self.q.ancestor(repair["commit"], after)
        evidence = self.data.get("evidence_hold")
        recovered = evidence and "source" not in result and self.q.ancestor(evidence["candidate"], after)
        self.save(checkpoint=after, landings=rows, advance=None, active=None,
                  evidence_hold=None if recovered else evidence,
                  red=None if fixed else self.data.get("red"), repair=None if fixed else repair)
        self.q.event("certified", f"green {after}; {len(rows)} later heads still uncertified")

        if recovered:
            self.q.event("audit resumed", f"{after} supplied the missing evidence")

    def publish(self, record):
        base, candidate = record["base"], record["candidate"]
        tip = self.data["tip"]
        if self.data.get("hold") or record.get("revert"):
            raise Blocked("publication frozen by the develop audit")
        self.require_refs(GREEN, self.data["checkpoint"])
        if tip == candidate:  # The publication journal was still present when the queue stopped.
            self.require_refs(DEVELOP, candidate)
            self.q.publication.unlink()
            return
        if tip != base:
            self.halt(f"foreign publication base {base}; journal ends at {tip}")
        refs = self.require_refs(DEVELOP, base, candidate)
        if refs == (base, base):
            self.collect()
            if STOP or len(record["heads"]) > self.limit():
                self.q.publication.unlink()
                self.q.event("publication paused", f"{candidate} waits for the next whole-check certificate")
                return
        elif self.data.get("red"):
            self.halt(f"partially published {candidate} needs lead review")
        rows = self.landing_rows(record)
        if self.q.publish(record):
            self.save(tip=candidate, landings=[*self.data["landings"], *rows])
            self.q.publication.unlink()

    def landing_rows(self, record):
        names = dict(zip(record["heads"], record["branches"]))
        base, candidate = record["base"], record["candidate"]
        commits = git(self.q.repo, "rev-list", "--first-parent", "--reverse", f"{base}..{candidate}").stdout.split()
        rows = []
        at = record.get("published_at", time.time())
        if "published_at" not in record:
            record["published_at"] = at
            atomically(self.q.publication, json.dumps(record) + "\n")
        parent = base
        for commit in commits:
            parents = git(self.q.repo, "show", "-s", "--format=%P", commit).stdout.split()
            if len(parents) != 2 or parents[0] != parent or parents[1] not in names:
                self.halt(f"cannot associate {commit} with a submitted head")
            head = parents[1]
            rows.append(dict(commit=commit, parent=parent, head=head, branch=names[head], at=at))
            parent = commit
        if parent != candidate or not rows:
            self.halt(f"publication {candidate} has no recorded first-parent landings")
        return rows

    def present(self, commit, tests):
        """`tests` without the ones whose test function the commit's test target does not hold: a test a later landing
        added cannot fail before it. A target outside Tests/<name> finds nothing and fails safe (no landing is charged)."""
        kept = {}
        for suite, identities in tests.items():
            for identity in identities:
                target, _, rest = identity.partition(".")
                name = rest.rpartition("/")[2].partition("(")[0]
                found = git(self.q.repo, "grep", "-q", "-w", "-e", name, commit, "--", f"Tests/{target}", check=False)
                if found.returncode not in (0, 1):
                    self.halt(f"cannot read the tests of {commit}")
                if found.returncode == 0:
                    kept.setdefault(suite, []).append(identity)
        return kept

    def focused(self, commit, tests, folder):
        tests = self.present(commit, tests)
        if not tests:
            return set()
        folder = folder / f"focused-{commit}"
        folder.mkdir(exist_ok=True)
        self.q.checkout(commit, self.scratch)
        code, log = self.q.stage("audit-tests", commit, folder, json.dumps(tests), scratch=self.scratch)
        self.q.verify_scratch(commit, self.scratch)
        jobs = self.jobs(log)
        if code not in (0, 1) or jobs.keys() != {f"audit-{suite}" for suite in tests} | {"audit-build"}:
            self.halt(f"cannot reproduce tests with complete evidence on {commit} ({folder})")
        failed = set()
        for suite, expected in tests.items():
            report = self.q.job_report(jobs[f"audit-{suite}"], self.scratch)
            signatures = {test["id"] for test in self.q.assertion_failures(report)}
            if (not report or self.executed(report) != set(expected)
                    or (not report.get("passed") and not signatures)):
                self.halt(f"missing focused {suite} evidence on {commit} ({folder})")
            failed.update((suite, test) for test in signatures)
        if bool(code) != bool(failed):
            self.halt(f"focused verdict disagrees with reports on {commit} ({folder})")
        return failed

    def attribute(self, tests, folder):
        """Charge each failing test to the first landing since green whose tip fails it.

        The failing tests rerun at green, then at every landing's tip oldest
        first, and the search ends once every test has its landing. Nothing
        drains or holds the Mac: the jobs start at the queue's priority beside
        whatever runs (2026-11-23: a revert took back the newest batch for a
        fault of the landing before it).
        """
        def plan(pairs):
            grouped = {}
            for suite, name in sorted(pairs):
                grouped.setdefault(suite, []).append(name)
            return grouped

        remaining = {(suite, name) for suite, names in tests.items() for name in names}
        tip = self.data["tip"]
        if tip != self.data["red"]["candidate"]:
            # A later landing may have repaired the tree; only what still fails is charged.
            remaining = self.focused(tip, plan(remaining), folder) & remaining
            if not remaining and not STOP:
                self.q.event("red resolved", f"{tip[:12]} no longer fails the whole check's tests of "
                             f"{self.data['red']['candidate'][:12]}")
                self.save(red=None)
                return None
        if STOP:
            return None
        baseline = self.focused(self.data["checkpoint"], plan(remaining), folder)
        if baseline:
            for suite, test in sorted(baseline):
                self.finding(self.data["checkpoint"], suite, [test], also_failed_on_green=True,
                             audit=self.data["red"]["candidate"])
            self.halt("develop is red; a failed test also fails on green")
        charged = []
        for row in self.data["landings"]:
            if not remaining or STOP:
                break
            hits = self.focused(row["commit"], plan(remaining), folder) & remaining
            if hits:
                charged.append({**row, "tests": [f"{suite} {name}" for suite, name in sorted(hits)]})
                remaining -= hits
                self.q.event("attributed", f"{row['branch']} {row['commit'][:12]} introduced "
                             + ", ".join(name for _, name in sorted(hits)))
        if STOP:
            return None
        if remaining:
            self.halt("develop is red; no landing since green reproduces "
                      + ", ".join(name for _, name in sorted(remaining)))
        return charged

    def repair(self):
        receipt = self.data.get("repair")
        if receipt:
            self.finish_repair(receipt)
            return
        red = self.data["red"]
        tip, base = self.data["tip"], self.data["checkpoint"]
        if not base:
            self.halt("develop is red and there is no green baseline")
        self.require_refs(DEVELOP, tip)
        self.require_refs(GREEN, base)
        folder = self.q.state / red["folder"]
        tests = red["tests"]
        rows = self.data["landings"]
        if not rows or any("restoration" in row for row in rows):
            self.halt("develop is red without an unrepaired landing range")
        culprits = self.attribute(tests, folder)
        if culprits is None:
            return
        for row in culprits:
            self.q.event("MISS", f"{row['commit']} {row['branch']} missed {' / '.join(row['tests'])} | "
                         f"found by the whole check of {red['candidate'][:12]}")
        self.require_refs(DEVELOP, tip)
        self.q.checkout(tip, self.scratch)
        try:
            # Newest first, so each inverse patch applies to the tree it changed last.
            for culprit in reversed(culprits):
                patch = git(self.q.repo, "diff", "--no-ext-diff", "--binary", culprit["parent"], culprit["commit"],
                            binary=True).stdout
                result = subprocess.run(("git", "-C", str(self.scratch), "apply", "--reverse", "--index", "--3way",
                                         "-"), input=patch, capture_output=True)
                if result.returncode:
                    self.halt(f"develop is red; cannot invert {culprit['branch']} {culprit['head']} cleanly")
            tree = git(self.scratch, "write-tree").stdout.strip()
        finally:
            git(self.scratch, "reset", "--hard", tip)
        names = " ".join(culprit["commit"][:12] for culprit in culprits)
        revert = git(self.q.repo, "commit-tree", "-S", tree, "-p", tip,
                     "-m", f"Revert landing {names}").stdout.strip()
        proof = Path(tempfile.mkdtemp(prefix="repair-", dir=self.q.state))
        self.q.checkout(revert)
        try:
            self.q.verify(tip, Request("restoration", revert, "", "", time.time()))
            self.q.preflight(revert, proof, "restoration", base=tip)
        except Refused as error:
            self.halt(f"develop is red; restoration proof failed: {error} ({proof})")
        if self.focused(revert, tests, proof):
            self.halt(f"develop is red; restoration still fails the original tests ({proof})")
        selection = self.q.prepare_selection(tip, revert, [], proof)
        if selection["scope"] == "affected":
            code, log = self.q.stage("selected", revert, proof)
            passed = (not self.q.selected_failure(revert, proof, log)
                      and not code and self.q.verify_selected(selection, log))
        else:
            code, log = self.q.full_check(revert, proof, "restoration proof")
            passed = not code and self.q.full_check_proven(log)
        self.q.verify_scratch(revert)
        if not passed or STOP:
            self.halt(f"develop is red; restoration proof failed or was interrupted ({proof})")
        receipt = {"base": tip, "commit": revert, "culprits": culprits, "proof": proof.name}
        atomically(proof / "proved.json", json.dumps(receipt, sort_keys=True) + "\n")
        self.save(repair=receipt)
        self.finish_repair(receipt)

    def finish_repair(self, receipt):
        base, revert = receipt["base"], receipt["commit"]
        culprits = receipt.get("culprits") or [receipt["culprit"]]
        if (load(self.q.state / receipt["proof"] / "proved.json") != receipt
                or git(self.q.repo, "show", "-s", "--format=%P", revert).stdout.strip() != base):
            self.halt("restoration has an unexpected parent or missing proof receipt")
        try:
            self.q.require_signature(revert)
        except Refused as error:
            self.halt(str(error))
        self.q.main_checkout()
        self.require_refs(GREEN, self.data["checkpoint"])
        local, remote = self.require_refs(DEVELOP, base, revert)
        names = " ".join(f"{culprit['branch']} {culprit['head']}" for culprit in culprits)
        self.q.event("reverting", f"{names} with {revert}")
        self.q.advance_develop(base, revert, local, remote)
        for culprit in culprits:
            head = culprit["head"]
            if self.q.history["resolved"].get(head) != "reverted":
                self.q.event("reverted", f"{culprit['branch']} READY head {head} reverted by {revert}",
                             (head,), "reverted")
        self.save(tip=revert, repair={**receipt, "published": True},
                  landings=[*self.data["landings"], {"commit": revert, "at": time.time(), "restoration": True}])


def main():
    home = Path.home()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=HERE.parent)
    parser.add_argument("--scratch", type=Path, default=HERE.parent / ".build/admission-scratch")
    parser.add_argument("--follow-develop", action="store_true",
                        help="audit published develop snapshots in a second checkout and advance green")
    parser.add_argument("--audit-scratch", type=Path, default=HERE.parent / ".build/admission-audit")
    parser.add_argument("--ready", type=Path)
    parser.add_argument("--state", type=Path)
    parser.add_argument("--allowed-signers", type=Path)
    parser.add_argument("--check-only", metavar="HEAD",
                        help="rehearse a landing check on HEAD in scratch, without publishing")
    parser.add_argument("--max-batch", type=int, default=4)
    parser.add_argument("--hold-tag", action="append", default=[], metavar="TAG",
                        help="hold this READY tag until the head is submitted with an unheld tag")
    parser.add_argument("--fast-selector", action="store_true",
                        help="run the selected proof for a batch before publishing, or rehearse it with --check-only")
    parser.add_argument("--quiet-seconds", type=int, default=0,
                        help="limiter quiet lease per check, in seconds (0 uses quiet only for retries)")
    parser.add_argument("--helper-break-seconds", type=float, default=300,
                        help="minimum break between owned quiet checks when other jobs are waiting")
    parser.add_argument("--requeue-refused", action="append", default=[], metavar="FULL_HEAD",
                        help="return a previously refused head to READY once, preserving the historical refusal")
    parser.add_argument("--poll", type=float, default=2)
    parser.add_argument("--from-now", action="store_true",
                        help="on first start, watch only lines appended after the current READY history")
    parser.add_argument("--once", action="store_true", help="process available requests and exit")
    args = parser.parse_args()
    args.repo = args.repo.resolve()
    args.scratch = args.scratch.resolve()
    args.audit_scratch = args.audit_scratch.resolve()
    args.ready = (args.ready or args.repo / ".build/hand-ins/READY.txt").resolve()
    state = "admission-rehearsals" if args.check_only else "admission-queue"
    args.state = (args.state or args.repo / ".build" / state).resolve()
    if args.max_batch < 1 or args.poll <= 0:
        parser.error("batch size and poll interval must be positive")
    if args.quiet_seconds < 0 or not (0 < args.helper_break_seconds < float("inf")):
        parser.error("quiet duration must be nonnegative and helper break must be positive and finite")
    if any(not re.fullmatch(r"(?:[0-9a-f]{40}|[0-9a-f]{64})", head) for head in args.requeue_refused):
        parser.error("--requeue-refused requires a full commit hash")
    if args.scratch == args.repo:
        parser.error("scratch must be a different checkout")
    if args.fast_selector and not (args.follow_develop or args.check_only):
        parser.error("--fast-selector publishes before the whole check and needs --follow-develop, which checks "
                     "every landing in its own checkout and reverts only the landing that broke a test")
    if args.follow_develop and args.audit_scratch in (args.repo, args.scratch):
        parser.error("audit scratch must be separate from the main and admission checkouts")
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
            if args.check_only:
                return queue.rehearse(args.check_only)
            queue.serve()
            queue.event("stopped", "queue stopped" if STOP else "pending hand-ins are waiting" if queue.waiting
                        else "no pending hand-ins")
        except (Blocked, OSError, ValueError) as error:
            if queue:
                queue.event("blocked", error)
            else:
                print(f"admission: {error}", file=sys.stderr)
            return 1
        except Stopped:
            queue.event("stopped", "queue stopped")
        finally:
            if queue:
                queue.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
