"""Integration tests for the admission queue using the lead scripts and an isolated origin."""

import argparse
from contextlib import contextmanager
import fcntl
from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

import shadow_selector as selector


SCRIPTS = Path(__file__).resolve().parent.parent
QUEUE = Path(os.environ.get("FABRIC_ADMISSION_TEST_QUEUE", SCRIPTS / "admission-queue.py"))
LEAD = Path(os.environ.get("FABRIC_ADMISSION_TEST_TOOLS", SCRIPTS.parent / ".build"))
PYTHON = "/usr/bin/python3"

LIMITER = r"""import fcntl, json, os, signal, subprocess, sys, time
from pathlib import Path

root = Path(__file__).parent / 'state'
jobs, logs = root / 'jobs', root / 'logs'
jobs.mkdir(parents=True, exist_ok=True)
logs.mkdir(exist_ok=True)

def save(path, record):
    temporary = path.with_suffix(f'.{os.getpid()}.new')
    temporary.write_text(json.dumps(record))
    temporary.replace(path)

verb, *args = sys.argv[1:]
if verb == 'submit':
    boundary = args.index('--')
    opts = dict(zip(args[:boundary:2], args[1:boundary:2]))
    if opts.get('--label', '').endswith(': source'):
        with (root / 'quiet-trace').open('a') as out:
            print(json.dumps(['preflight-source', time.time()]), file=out)
    with (root / 'sequence').open('a+') as sequence:
        fcntl.flock(sequence, fcntl.LOCK_EX)
        sequence.seek(0)
        number = int(sequence.read() or '0')
        sequence.seek(0)
        sequence.truncate()
        sequence.write(str(number + 1))
    id = f'1120-170000-{number:04x}'
    cwd = opts['--cwd']
    call = args[boundary + 1:]
    label = opts.get('--label', '')
    rehearsal = label.startswith('OWNER speed act ')
    step = label.removeprefix('OWNER speed act ') if rehearsal else label.rpartition(': ')[2]
    if (root / 'watch-retry').exists() and (root / 'quiet').exists():
        with (root / 'quiet-trace').open('a') as out:
            print(json.dumps(['retry-job', opts.get('--priority'), (root / 'retry-helper').exists()]), file=out)
    if step == 'manifest':
        call = [sys.executable, '-c',
                "import shutil,sys; shutil.copyfile('Package.swift', sys.argv[1])", call[-1]]
    start = time.time()
    if Path(cwd).name == 'audit' and opts.get('--label', '').endswith(': unit'):
        (root / 'audit-at-unit').touch()
        deadline = time.monotonic() + 90
        while (root / 'pause-audit').exists() and time.monotonic() < deadline:
            time.sleep(0.05)
    if Path(cwd).name == 'audit' and step == 'integration' and '--filter' in call and not (root / 'quiet').exists():
        (root / 'audit-at-retry').touch()
        deadline = time.monotonic() + 90
        while (root / 'pause-retry').exists() and time.monotonic() < deadline:
            time.sleep(0.05)
    if opts.get('--label', '').endswith(': source'):
        deadline = time.monotonic() + 30
        while (root / 'pause-source').exists() and time.monotonic() < deadline:
            time.sleep(0.05)
    pause = root / 'pause-job'
    independent = pause.exists() and pause.read_text().strip() == step
    if independent:
        call = [sys.executable, '-c', 'import time; time.sleep(40)']
    with (logs / (id + '.log')).open('wb') as log:
        child = subprocess.Popen(call, cwd=cwd, stdout=log, stderr=subprocess.STDOUT,
                                 start_new_session=independent,
                                 env={**os.environ, 'TOY_LIMITER_LABEL': f'admission rehearsal: {step}' if rehearsal else label})
        fields = dict(child_pid=child.pid, cwd=cwd, started=start, status='running', cmd=call, label=label,
                      group=opts.get('--group'), klass=opts.get('--class'),
                      independent=independent, stage_group=os.getpgrp())
        metadata = jobs / (id + '.json')
        save(metadata, fields)
        status = child.wait()
    final = 'cancelled' if independent and status == -signal.SIGTERM else 'done'
    save(metadata, {**fields, 'status': final, 'ended': time.time(), 'exit': status})
    print(id)
elif verb == 'cancel':
    for id in args:
        record = json.loads((jobs / (id + '.json')).read_text())
        if record['status'] == 'running':
            with (root / 'cancelled').open('a') as output:
                print(id, file=output)
            os.kill(record['child_pid'], signal.SIGTERM)
            if record['independent']:
                save(jobs / (id + '.json'), {**record, 'status': 'cancelled', 'exit': -15, 'ended': time.time()})
elif verb in ('wait', 'status', 'log'):
    id = args[-1] if verb == 'wait' else args[0]
    record = json.loads((jobs / (id + '.json')).read_text())
    if verb == 'log':
        print((logs / (id + '.log')).read_text(), end='')
    else:
        print(f'{id} done exit={record["exit"]} took=0s [test]')
        if verb == 'wait':
            sys.exit(bool(record['exit']))
elif verb == 'quiet':
    state = root / 'quiet'
    action = args[0]
    with (root / 'quiet-events').open('a') as out:
        print(action, file=out)
    with (root / 'quiet-trace').open('a') as out:
        traced = 'probe' if action == 'wait' and args[-1] == '0' else action
        print(json.dumps([traced, time.time()]), file=out)
    if action == 'on':
        state.write_text(args[args.index('--by') + 1])
    if action == 'off':
        if state.exists() and state.read_text() != args[args.index('--by') + 1]:
            sys.exit('quiet owner differs')
        state.unlink(missing_ok=True)
    elif action == 'wait':
        if traced == 'probe' and (root / 'draining-helper').exists():
            print('quiet: still running: helper')
        else:
            (root / 'retry-helper').unlink(missing_ok=True)
            print('quiet: waited 0s; no job below priority 11 runs')
    elif action in ('show', 'on'):
        print(f'quiet: ON since 17:00:00 by {state.read_text()}, until 18:00' if state.exists() else 'quiet: off')
else:
    sys.exit('unknown limiter command')
"""

SUITE = r"""#!/usr/bin/python3
import json, os, subprocess, sys
from pathlib import Path

suite = sys.argv[1]
if '--filter' in sys.argv:
    for name in sys.argv[sys.argv.index('--filter') + 1].split('|'):
        print(f'Suite {name} passed')
    sys.exit(0)
# Like the runner's Swift tooling fixtures, a nested run reads its own default
# output directory. A queue-provided override would leak into that run.
if 'FABRIC_TEST_REPORT_DIR' in os.environ:
    sys.exit('outer report directory leaked into the suite')
identity = 'Toy.Contract/twoPlusTwoIsFour()'
stream = suite + '-toy'
problems = []
try:
    mode = Path('Sources/math.txt').read_text().strip()
    if suite == 'unit':
        actual = 4 if mode == 'missing-report' else int(mode) if mode != 'quiet' else (
            4 if Path('.tools/testq/state/quiet').exists() else 5)
        assert actual == 4, 'two plus two must equal four'
except AssertionError:
    problems = [f'{stream}: swift test exited 1', f'FAILED {identity} ({stream}): 1 issue(s)']

outcome = 'failed' if problems else 'passed'
run = Path('.tools/run') / f'run-{os.getpid()}'
run.mkdir(parents=True)
if suite != 'unit' or mode != 'missing-report':
    run.joinpath('test-report.json').write_text(json.dumps(dict(
        passed=not problems, failures=problems, tests=[dict(id=identity, suite=stream, outcome=outcome)])))
reports = Path(os.environ.get('FABRIC_TEST_REPORT_DIR', 'build'))
reports.mkdir(parents=True, exist_ok=True)
result = '**FAILED**' if problems else 'passed'
counts = '1 failed' if problems else '1 passed'
(reports / 'test-report.md').write_text(f'Result: {result}\nTests: {counts}\n')
for problem in problems:
    print('test-report:', problem)
print(f'test-report: 1 tests, {int(not problems)} passed; {result}')
sys.exit(bool(problems))
"""

SELECTOR_SUITE = r"""#!/usr/bin/python3
import json, os, re, subprocess, sys, time
from pathlib import Path

suite = sys.argv[1]
reports = Path(os.environ.get('FABRIC_TEST_REPORT_DIR', 'build'))
label = os.environ.get('TOY_LIMITER_LABEL', '')
narrow = ': selected-' in label
focused = label.endswith(': audit-' + suite)
repeat = label.startswith('admission ') and label.endswith(': ' + suite)
patterns = [sys.argv[i + 1] for i, word in enumerate(sys.argv[:-1]) if word == '--filter']
filtered = narrow or focused or (repeat and bool(patterns))
if patterns and not filtered:
    for pattern in patterns:
        for name in pattern.split('|'):
            print(f'Suite {name} passed')
    sys.exit(0)
if not narrow and 'FABRIC_TEST_REPORT_DIR' in os.environ:
    sys.exit('outer report directory leaked into the suite')

def git(*arguments):
    return subprocess.check_output(['git', *arguments]).decode().strip()

root = Path(git('rev-parse', '--path-format=absolute', '--git-common-dir')).parent
candidate = git('rev-parse', 'HEAD')
plans = [json.loads(plan.read_text()) for plan in root.glob('.build/admission-*/run-*/selection.json')]
stage = f'selected-{suite}' if narrow else f'audit-{suite}' if focused else (
    f'retry-report-{suite}' if repeat else reports.name)
quiet = Path('.tools/testq/state/quiet').exists()
trace = dict(suite=suite, stage=stage, main=git('rev-parse', 'develop'),
             origin=git('ls-remote', 'origin', 'refs/heads/develop').split()[0], candidate=candidate,
             checkout=Path.cwd().name, quiet=quiet, filters=patterns,
             planned=any(plan['candidate'] == candidate for plan in plans))
with Path('.tools/testq/state/selector-trace').open('a') as trace_file:
    print(json.dumps(trace), file=trace_file)

target, test, location = {
    'unit': ('MathTests', 'four', 'Four.swift'),
    'integration': ('OtherTests', 'unrelated', 'Other.swift'),
}.get(suite, (suite.title() + 'FixtureTests', suite, 'Gate.swift'))
identity = f'{target}.Contract/{test}()'
full_id = f'{identity}/{location}:3:5'
mode = Path('Sources/Math/Answer.swift').read_text().strip()
if mode == '// dropped retry bundle' and suite == 'integration':
    products = Path('.build/toy-test-products')
    if repeat and not products.exists():
        sys.exit('test.sh: integration: test targets without a bundle in .build/b: OtherTests')
    if not (repeat or focused or narrow):
        products.unlink()
chosen = not filtered or (mode != '// empty filter' and any(re.search(p, full_id) for p in patterns))
stream = suite + '-fixture'
failures = {
    '// permanent failure': suite == 'integration',
    '// first run only': suite == 'integration' and not quiet,
    '// dropped retry bundle': suite == 'integration' and not repeat,
    '// fails once': suite == 'integration' and not repeat,
    '// outside several': suite in ('integration', 'system') and not repeat,
    '// outside stays red': suite == 'integration',
    '// mixed reach': suite in ('unit', 'integration'),
    '// sibling tests': suite == 'unit',
    '// watchdog stopped': suite == 'integration',
    '// also fails on green': suite == 'integration' and Path.cwd().name == 'audit',
}
parallel_failure = narrow and mode == '// parallel assertions' and suite in ('design', 'system')
selected_failure = parallel_failure or (mode in ('// selected assertion', '// live selected assertion')
                                        and narrow and suite == 'unit')
system_break = suite == 'system' and Path('Sources/Math/SystemBreak.swift').exists()
failed = selected_failure or (not narrow and (failures.get(mode, False) or system_break))
identities = [identity]
if (mode in ('// outside several', '// outside stays red', '// mixed reach', '// sibling tests')
        and suite in ('unit', 'integration', 'system')):
    identities.append(f'{target}.Contract/{test}Again()')
problems = ([f'{stream}: swift test exited 1'] +
            [f'FAILED {name} ({stream}): 1 issue(s)' for name in identities]) if failed else []
if failed and mode == '// watchdog stopped':
    problems = [f'{stream}: HANG: no test ended']
tests = [dict(id=name, fullID=f'{name}/{location}:3:5', file=location, suite=stream,
              outcome=('unfinished' if mode == '// watchdog stopped' else 'failed') if failed else 'passed')
         for name in identities] if chosen else []
if focused and suite == 'system' and not Path('Tests/SystemFixtureTests/Gate.swift').exists():
    tests = []  # A filtered run finds no test a commit does not hold.
run = Path('.tools/run') / f'run-{os.getpid()}'
run.mkdir(parents=True)
if parallel_failure:
    other = 'system' if suite == 'design' else 'design'
    Path('.build').mkdir(exist_ok=True)
    Path(f'.build/selected-{suite}-started').touch()
    deadline = time.monotonic() + 5
    while not Path(f'.build/selected-{other}-started').exists():
        if time.monotonic() >= deadline:
            sys.exit('the other selected suite did not start')
        time.sleep(0.01)
if parallel_failure or (selected_failure and mode == '// live selected assertion'):
    event = dict(kind='issueRecorded', testID=full_id, issue=dict(
        isFailure=True, sourceLocation=dict(fileID=location, line=3)),
        instant=dict(since1970=time.time()), messages=[dict(symbol='fail', text='Selected assertion failed')])
    (run / f'events-{suite}.jsonl').write_text(json.dumps(dict(kind='event', payload=event)) + '\n')
    time.sleep(8)
replay = root / '.tools/testq/state/noon-first-assertion.jsonl'
if failed and suite == 'integration' and mode == '// first run only' and replay.exists():
    stream_path = run / 'events-integration.jsonl'
    with stream_path.open('w') as events:
        for raw in replay.read_text().splitlines():
            entry = json.loads(raw)
            entry['payload']['instant']['since1970'] = time.time()
            print(json.dumps(entry), file=events, flush=True)
    # Full-suite evidence stays pending until the test releases this stand-in.
    release = replay.with_suffix('.release')
    deadline = time.monotonic() + 20
    while not release.exists() and time.monotonic() < deadline:
        time.sleep(0.05)
if not (mode == '// missing audit report' and suite == 'unit' and Path.cwd().name == 'audit'):
    run.joinpath('test-report.json').write_text(json.dumps(dict(
        passed=not problems, failures=problems, tests=tests, streams=[dict(label=stream, seconds=16)])))
reports.mkdir(parents=True, exist_ok=True)
result = '**FAILED**' if problems else 'passed'
(reports / 'test-report.md').write_text(f'Result: {result}\nTests: {len(tests)} passed\n')
for problem in problems:
    print('test-report:', problem)
print(f'test-report: {len(tests)} tests; {result}')
sys.exit(bool(problems))
"""


class AdmissionQueueTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="admission-toy-",
                                          dir=os.environ.get("FABRIC_ADMISSION_TEST_ROOT"))
        self.addCleanup(tmp.cleanup)
        folder = Path(tmp.name).resolve()
        self.repo, self.origin, self.scratch = (folder / name for name in ("repo", "origin.git", "scratch"))
        self.repo.mkdir()
        self.signers = folder / "signers"
        key = folder / "signing-key"
        self.run_checked("/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(key))
        self.signers.write_text("test-signer " + key.with_suffix(".pub").read_text())
        self.git("init", "-q", "-b", "develop")
        self.git("init", "-q", "--bare", "-b", "develop", self.origin)
        for setting, value in {
            "user.name": "Toy maintainer", "user.email": "toy@example.invalid", "gpg.format": "ssh",
            "gpg.ssh.program": "/usr/bin/ssh-keygen", "user.signingkey": str(key),
            "commit.gpgsign": "true", "gpg.ssh.allowedSignersFile": str(self.signers),
            "core.hooksPath": str(folder / "empty-hooks"),
        }.items():
            self.git("config", setting, value)
        self.git("remote", "add", "origin", self.origin)
        self.write(".gitignore", ".build/\n.tools\nbuild/\n")
        self.write("Sources/math.txt", "4\n")
        self.write("scripts/acceptance/rowcheck.py", 'print("Toy rows are clean")\n')
        self.write("scripts/acceptance/test_smoke.py",
                   "import unittest\nclass Smoke(unittest.TestCase):\n def test_acceptance(self): self.assertEqual(2+2,4)\n")
        self.write("scripts/gen-strings.rb", "#!/usr/bin/ruby\nexit(0)\n", executable=True)
        self.write("scripts/lint.sh", "#!/bin/sh\nexit 0\n", executable=True)
        self.write("scripts/prebuild.sh", "#!/bin/sh\nmkdir -p .build && touch .build/toy-test-products\n", executable=True)
        self.write("scripts/test-target.sh", """#!/bin/sh
while [ "$#" -gt 0 ]; do
    if [ "$1" = --filter ]; then shift; echo "Suite $1 passed"; fi
    shift
done
""", executable=True)
        self.write("scripts/test.sh", SUITE, executable=True)
        self.copy(SCRIPTS / "check-source.sh", "scripts/check-source.sh")
        self.copy(SCRIPTS / "lib/test-read-guard.py", "scripts/lib/test-read-guard.py")
        self.write("scripts/lib/test-read-guard.ceiling", "0\n")
        self.write(".tools/testq/q", LIMITER)
        for tool in ("checked-merge.sh", "merge-check-at.sh"):
            self.copy(LEAD / tool, f".build/{tool}")
        self.ready = self.repo / ".build/hand-ins/READY.txt"
        self.ready.parent.mkdir()
        self.ready.write_text("")
        self.state = self.repo / ".build/admission-queue"
        self.base = self.commit("Set up the fixture")
        self.git("push", "-q", "origin", "develop")
        self.git("worktree", "add", "-q", "--detach", self.scratch, "develop")
        (self.scratch / ".tools").symlink_to(self.repo / ".tools", target_is_directory=True)

    def run_checked(self, *args, check=True):
        result = subprocess.run(args, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if check:
            self.assertEqual(result.returncode, 0, result.stdout)
        return result

    def git(self, *args):
        return self.run_checked("git", "-C", self.repo, *args).stdout.strip()

    def write(self, name, text, executable=False):
        dest = self.repo / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(text)
        if executable:
            dest.chmod(0o755)

    def copy(self, source, name):
        target = self.repo / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)

    def commit(self, message, *args):
        self.git("add", ".")
        self.git("commit", "-q", "-m", message, *args)
        return self.git("rev-parse", "HEAD")

    def submit(self, name, path, content, message="Write the change", *args, base="develop",
               tag="speed-1120", ready_branch=None):
        self.git("switch", "-q", "-c", name, base)
        self.write(path, content)
        commit = self.commit(message, *args)
        self.git("switch", "-q", "develop")
        self.append_ready(ready_branch or name, commit[:10], tag, message)
        return commit

    def append_ready(self, name, head, tag, title="Release the change"):
        description = f" | {title}" if title else ""
        with self.ready.open("a") as file:
            file.write(f"17:00 | {name} | {head} | released | fixture proof{description} | {tag}\n")

    def queue(self, *options, check=True):
        if "--fast-selector" in options and not {"--check-only", "--follow-develop"} & set(options):
            options = (*options, "--follow-develop", "--audit-scratch", self.prepare_follower())
        return self.run_checked(PYTHON, "-B", QUEUE, "--repo", self.repo, "--scratch", self.scratch,
                                "--once", *options, check=check)

    def prepare_follower(self):
        """A short proof publishes only beside the follower; give it a checkout and a green develop tip."""
        if getattr(self, "audit_scratch", None) is None:
            self.audit_scratch = self.repo.parent / "audit"
            self.git("worktree", "add", "-q", "--detach", self.audit_scratch, "develop")
            (self.audit_scratch / ".tools").symlink_to(self.repo / ".tools", target_is_directory=True)
            self.audit_journal = self.state / "develop-audit.json"
            self.git("branch", "green", "develop")
            self.git("push", "-q", "origin", "green")
        return self.audit_scratch

    @contextmanager
    def open_worker(self, *, fast_selector=False, max_batch=1, follow_develop=False):
        if fast_selector:
            follow_develop = True
            self.prepare_follower()
        self.state.mkdir()
        module = runpy.run_path(str(QUEUE))
        args = argparse.Namespace(repo=self.repo, scratch=self.scratch, state=self.state, ready=self.ready,
                                  allowed_signers=self.signers, from_now=False, hold_tag=[], requeue_refused=[],
                                  quiet_seconds=0, helper_break_seconds=0.05, poll=0.05,
                                  check_only=None, once=True, max_batch=max_batch, fast_selector=fast_selector,
                                  follow_develop=follow_develop, audit_scratch=getattr(self, "audit_scratch", None))
        with (self.state / "fixture.lock").open("w") as lock:
            yield module["Queue"](args, lock.fileno())

    def gate_logs(self):
        logs = sorted(self.state.glob("run-*/check.log"))
        return "\n".join(log.read_text() for log in logs)

    def rehearsal_verdict(self):
        (path,) = (self.repo / ".build/admission-rehearsals").glob("run-*/verdict.json")
        return json.loads(path.read_text())

    def test_check_only_uses_the_current_develop_object_and_ignores_intake_state(self):
        self.state.mkdir()
        journal = self.state / "publication.json"
        journal.write_text("a rehearsal must not read this file\n")
        refs = self.git("for-each-ref", "--format=%(refname) %(objectname)")
        remote = self.git("ls-remote", "origin")
        self.queue("--check-only", "develop")
        verdict = self.rehearsal_verdict()
        self.assertEqual(verdict["result"], "PASSED", verdict)
        self.assertEqual(verdict["head"], self.base)
        self.assertEqual(verdict["candidate"], self.base)
        self.assertIn("unit", verdict["jobs"])
        self.assertIn("source", verdict["jobs"])
        self.assertEqual(self.git("ls-remote", "origin"), remote)
        self.assertEqual(self.git("for-each-ref", "--format=%(refname) %(objectname)"), refs)
        self.assertEqual(journal.read_text(), "a rehearsal must not read this file\n")

    def test_check_only_dry_merges_a_red_head_and_leaves_every_ref_alone(self):
        head = self.submit("red-preview", "Sources/math.txt", "5\n")
        refs = self.git("for-each-ref", "--format=%(refname) %(objectname)")
        remote = self.git("ls-remote", "origin")
        result = self.queue("--check-only", head, check=False)
        self.assertEqual(result.returncode, 1, result.stdout)
        verdict = self.rehearsal_verdict()
        self.assertEqual(verdict["result"], "FAILED", verdict)
        self.assertEqual(verdict["head"], head)
        self.assertEqual(self.git("rev-parse", verdict["candidate"] + "^2"), head)
        self.assertEqual(self.git("rev-parse", verdict["candidate"] + "^1"), self.base)
        self.assertIn("design", verdict["jobs"])
        self.assertEqual(self.git("ls-remote", "origin"), remote)
        self.assertEqual(self.git("for-each-ref", "--format=%(refname) %(objectname)"), refs)
        self.assertFalse(self.state.exists())

    def test_check_only_rejects_green_markdown_without_the_units_own_report(self):
        head = self.submit("preview", "Sources/math.txt", "missing-report\n")
        result = self.queue("--check-only", head, check=False)
        self.assertEqual(result.returncode, 1, result.stdout)
        verdict = self.rehearsal_verdict()
        self.assertEqual(verdict["reason"], "full check had missing job evidence")
        self.assertEqual(self.git("rev-parse", "develop"), self.base)

    def selector_setup(self):
        self.write("Package.swift", json.dumps({"targets": [
            {"name": "Math", "type": "regular"},
            {"name": "MathTests", "type": "test", "dependencies": [{"target": ["Math", None]}]},
            {"name": "OtherTests", "type": "test"},
            {"name": "SystemFixtureTests", "type": "test"},
        ]}))
        self.write("Sources/Math/Answer.swift", "// four\n")
        self.write("Tests/MathTests/Four.swift", "@Test func four() {}\n")
        self.write("Tests/OtherTests/Other.swift", "@Test func unrelated() {}\n")
        self.write("scripts/test.sh", SELECTOR_SUITE + '\n"""\nRUNTIME_EXECUTABLES=(\n)\n"""\n', executable=True)
        self.write("scripts/test-classes.txt", "MathTests unit\nOtherTests integration\nSystemFixtureTests system\n")
        self.base = self.commit("Add the package graph fixture")
        self.git("push", "-q", "origin", "develop")

    def shadow_rows(self):
        return [json.loads(line) for line in (self.state / "shadow.jsonl").read_text().splitlines()]

    def selector_trace(self):
        trace = self.repo / ".tools/testq/state/selector-trace"
        return [json.loads(line) for line in trace.read_text().splitlines()]


    def follower_setup(self, *, baseline_fault=False, seed_green=True):
        self.selector_setup()
        if baseline_fault:
            self.write("Sources/Math/Answer.swift", "// also fails on green\n")
            self.base = self.commit("Set up the baseline failure")
            self.git("push", "-q", "origin", "develop")
        self.audit_scratch = self.repo.parent / "audit"
        self.git("worktree", "add", "-q", "--detach", self.audit_scratch, "develop")
        (self.audit_scratch / ".tools").symlink_to(self.repo / ".tools", target_is_directory=True)
        self.audit_journal = self.state / "develop-audit.json"
        if seed_green:
            self.git("branch", "green", self.base)
            self.git("push", "-q", "origin", "green")
            self.follow()

    def follow_command(self):
        return (PYTHON, "-B", QUEUE, "--repo", self.repo, "--scratch", self.scratch, "--once",
                "--follow-develop", "--audit-scratch", self.audit_scratch, "--fast-selector",
                "--poll", "0.05", "--max-batch", "1")

    def follow(self, *options, check=True):
        return self.run_checked(*self.follow_command(), *options, check=check)

    def test_follower_bootstraps_from_a_passed_audit_of_the_tip(self):
        self.follower_setup(seed_green=False)
        self.write(".build/admission-queue-stopped-yesterday/audit-baseline/check.log",
                   f"VERDICT: {self.base[:10]} passed 19:24:59\n")

        result = self.follow()

        self.assertEqual(self.remote_ref("green"), self.base)
        self.assertEqual(self.git("rev-parse", "green"), self.base)
        self.assertEqual(self.audit_state()["landings"], [])
        self.assertIn(f"certified: green {self.base}", result.stdout)
        self.assertNotIn("whole check:", result.stdout)

    def test_follower_bootstraps_from_the_newest_first_parent_evidence(self):
        self.follower_setup(seed_green=False)
        first = self.submit("first", "Sources/Math/First.swift", "first\n")
        self.git("merge", "-q", "--no-ff", "-m", "Merge first (First landing)", first)
        checked = self.git("rev-parse", "develop")
        second = self.submit("second", "Sources/Math/Second.swift", "second\n")
        self.git("merge", "-q", "--no-ff", "-m", "Merge second (Second landing)", second)
        tip = self.git("rev-parse", "develop")
        self.git("push", "-q", "origin", "develop")
        self.write(".build/admission-queue-stopped-yesterday/run-passed/check.log",
                   f"VERDICT: {checked[:10]} FAILED 19:24:40\n"
                   f"VERDICT: {checked[:10]} passed after retry 1120-170000-0001 1120-170000-0002\n")
        self.write(".build/admission-queue-stopped-yesterday/run-side/check.log",
                   f"VERDICT: {second[:10]} passed 19:25:00\n")
        self.write(".build/admission-queue-stopped-yesterday/run-red/check.log",
                   f"VERDICT: {tip[:10]} passed 19:25:00\nVERDICT: {tip[:10]} FAILED 19:26:00\n")

        worker_module = runpy.run_path(str(QUEUE))
        with self.open_worker(follow_develop=True) as worker:
            worker.audit.open()
            self.assertEqual(worker.audit.limit(), worker_module["AUDIT_MAX_HEADS"] - 1)

        self.assertEqual(self.remote_ref("green"), checked)
        self.assertEqual(self.git("rev-parse", "green"), checked)
        self.assertEqual(self.audit_state()["landings"][0]["commit"], tip)
        self.assertEqual(self.audit_state()["landings"][0]["head"], second)

    def test_follower_bootstraps_from_the_manual_whole_check_certificate(self):
        self.follower_setup(seed_green=False)
        report = self.repo / ".build/whole-check.txt"
        report.write_text("Passed whole check\n")
        self.run_checked(PYTHON, SCRIPTS / "preview/certificate.py", "--repo", self.repo,
                         "certify", "--commit", self.base, "--passed-whole-check", report)

        result = self.follow()

        self.assertIn(f"certified: green {self.base}", result.stdout)
        self.assertNotIn("whole check:", result.stdout)

    def test_follower_ignores_a_manual_certificate_for_the_wrong_tree(self):
        self.follower_setup(seed_green=False)
        self.write(".build/preview-whole-check.json", json.dumps({
            "version": 1, "whole_check": "passed", "commit": self.base,
            "tree": "0" * 40, "report_sha256": "f" * 64,
        }))

        with self.open_worker(follow_develop=True) as worker:
            worker.audit.open()
            self.assertEqual(worker.audit.limit(), 0)

        self.assertIsNone(self.audit_state()["checkpoint"])
        self.assertFalse(self.git("ls-remote", "origin", "refs/heads/green"))

    def audit_state(self):
        return json.loads(self.audit_journal.read_text())

    def change_audit_state(self, **fields):
        self.audit_journal.write_text(json.dumps({**self.audit_state(), **fields}))

    def remote_ref(self, name):
        return self.git("ls-remote", "origin", f"refs/heads/{name}").split()[0]

    def advance_fixture_clock(self):
        self.change_audit_state(last_start=0)

    def stage_three_landings(self):
        self.change_audit_state(last_start=time.time())
        first = self.submit("first", "Sources/Math/First.swift", "first\n")
        bad = self.submit("second", "Sources/Math/Answer.swift", "// permanent failure\n")
        third = self.submit("third", "Sources/Math/Third.swift", "third\n")
        self.follow()
        self.assertEqual([row["head"] for row in self.audit_state()["landings"]], [first, bad, third])
        self.advance_fixture_clock()
        return first, bad, third

    def assert_three_landings_repaired(self, heads, old_tip):
        revert = self.git("rev-parse", "develop")
        self.assertNotEqual(revert, old_tip)
        self.assertEqual(self.remote_ref("develop"), revert)
        self.assertEqual(self.git("show", "-s", "--format=%P", revert), old_tip)
        self.git("verify-commit", revert)
        self.assertEqual(self.git("show", "develop:Sources/Math/Answer.swift"), "// four")
        self.assertEqual(self.git("show", "develop:Sources/Math/First.swift"), "first")
        self.assertEqual(self.git("show", "develop:Sources/Math/Third.swift"), "third")
        for head in heads:
            self.git("merge-base", "--is-ancestor", head, revert)
        self.assertIn(f"second READY head {heads[1]}", (self.state / "events.log").read_text())
        self.assertIn("develop is red", (self.state / "status.txt").read_text())
        self.assertEqual(self.remote_ref("green"), self.base)
        self.assertEqual(self.git("rev-parse", "green"), self.base)
        return revert

    def wait_for_fixture(self, condition, description):
        deadline = time.monotonic() + 55
        while time.monotonic() < deadline:
            if condition():
                return
            time.sleep(0.05)
        self.fail(description)

    def land_while_audit_is_paused(self, a, b, first_ready, exit_code=0, *, phase="unit"):
        self.ready.write_text(first_ready)
        limiter = self.repo / ".tools/testq/state"
        pause = limiter / ("pause-audit" if phase == "unit" else "pause-retry")
        pause.touch()
        with subprocess.Popen(self.follow_command(), text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT) as process:
            try:
                self.wait_for_fixture((limiter / f"audit-at-{phase}").exists, "audit never reached its pause")
                checked = self.audit_state()["active"]["candidate"]
                self.assertEqual(self.git("rev-parse", "develop"), checked)
                self.assertEqual(self.git("merge-base", checked, a), a)
                self.append_ready("second", b[:10], "speed-1120")
                self.wait_for_fixture(lambda: self.git("merge-base", self.remote_ref("develop"), b) == b,
                                      "second publication waited for the whole check")
                self.assertEqual(self.remote_ref("green"), self.base)
                self.assertEqual(self.git("rev-parse", "green"), self.base)
            finally:
                pause.unlink()
            output, _ = process.communicate(timeout=90)
        self.assertEqual(process.returncode, exit_code, output)
        return checked

    def test_following_lands_a_hand_in_during_an_immutable_audit(self):
        # Arrange
        self.follower_setup()
        a = self.submit("first", "Sources/Math/First.swift", "first\n")
        first_ready = self.ready.read_text()
        b = self.submit("second", "Sources/Math/Second.swift", "second\n")

        # Act
        checked = self.land_while_audit_is_paused(a, b, first_ready)

        # Assert
        self.assertEqual(self.git("rev-parse", "green"), checked)
        self.assertEqual(self.remote_ref("green"), checked)
        self.assertNotEqual(self.remote_ref("develop"), checked)
        audit = [trace for trace in self.selector_trace() if trace["checkout"] == "audit"]
        self.assertEqual({trace["candidate"] for trace in audit}, {checked})
        self.assertEqual([row["head"] for row in self.audit_state()["landings"]], [b])
        self.follow()
        self.assertEqual(len(list(self.state.glob("audit-*"))), 1, "started again inside 30 minutes")

    def test_following_repairs_a_red_audit_that_overlapped_later_publication(self):
        # Arrange
        self.follower_setup()
        a = self.submit("first", "Sources/Math/Answer.swift", "// permanent failure\n")
        first_ready = self.ready.read_text()
        b = self.submit("second", "Sources/Math/Second.swift", "second\n")

        # Act
        checked = self.land_while_audit_is_paused(a, b, first_ready)

        # Assert
        revert = self.remote_ref("develop")
        self.git("verify-commit", revert)
        self.assertEqual(self.git("rev-list", "--first-parent", "--count", f"{checked}..{revert}"), "2")
        self.assertEqual(self.git("show", "develop:Sources/Math/Second.swift"), "second")
        self.assertEqual(self.git("show", "develop:Sources/Math/Answer.swift"), "// four")
        self.assertEqual(self.audit_state()["red"]["candidate"], checked)
        self.assertEqual(self.remote_ref("green"), self.base)

    def test_following_reverts_nothing_when_a_later_landing_already_repaired_the_failure(self):
        # Arrange
        self.follower_setup()
        a = self.submit("first", "Sources/Math/Answer.swift", "// permanent failure\n")
        first_ready = self.ready.read_text()
        b = self.submit("second", "Sources/Math/Answer.swift", "// four\n", base=a)

        # Act
        checked = self.land_while_audit_is_paused(a, b, first_ready)

        # Assert
        events = (self.state / "events.log").read_text()
        self.assertIn(" | red resolved | ", events)
        self.assertNotIn(" | reverted | ", events)
        self.assertIsNone(self.audit_state()["red"])
        self.assertIsNone(self.audit_state().get("hold"))
        self.assertEqual(self.git("rev-list", "--first-parent", "--count", f"{checked}..develop"), "1")
        self.assertEqual(self.remote_ref("green"), self.base)
        self.advance_fixture_clock()
        self.follow()
        self.assertEqual(self.remote_ref("green"), self.remote_ref("develop"))

    def test_following_reverts_only_the_middle_landing_then_certifies_the_revert(self):
        # Arrange
        self.follower_setup()
        heads = self.stage_three_landings()
        old_tip = self.remote_ref("develop")

        # Act
        self.follow()

        # Assert
        revert = self.assert_three_landings_repaired(heads, old_tip)
        landings = {row["head"]: row["commit"] for row in self.audit_state()["landings"] if "head" in row}
        focused = {path.name.removeprefix("focused-") for path in self.state.glob("audit-*/focused-*")}
        self.assertEqual(focused, {self.base, landings[heads[0]], landings[heads[1]]})
        events = (self.state / "events.log").read_text()
        self.assertIn(f" | attributed | second {landings[heads[1]][:12]} introduced OtherTests.", events)
        self.assertIn(f" | MISS | {landings[heads[1]]} second missed integration OtherTests.", events)
        self.advance_fixture_clock()
        self.follow()
        self.assertEqual(self.remote_ref("green"), revert)
        self.assertEqual(self.git("rev-parse", "green"), revert)
        self.assertFalse(self.audit_state()["landings"])
        self.assertNotIn("develop is red", (self.state / "status.txt").read_text())

    def test_following_reverts_the_earlier_landing_and_keeps_the_newer_batch(self):
        # 2026-11-23 06:14: a whole check failed on a fault of the landing before the batch it was checking, and
        # the newest batch (five innocent fixes) was reverted.
        self.follower_setup()
        self.change_audit_state(last_start=time.time())
        bad = self.submit("earlier", "Sources/Math/Answer.swift", "// permanent failure\n")
        self.follow()
        innocent = [self.submit(f"innocent-{n}", f"Sources/Math/Innocent{n}.swift", f"{n}\n") for n in range(2)]
        self.follow("--max-batch", "2")
        rows = self.audit_state()["landings"]
        self.assertEqual([row["head"] for row in rows], [bad, *innocent])
        self.advance_fixture_clock()

        self.follow()

        self.assertEqual(self.git("show", "develop:Sources/Math/Answer.swift"), "// four")
        for n in range(2):
            self.assertEqual(self.git("show", f"develop:Sources/Math/Innocent{n}.swift"), str(n))
        events = (self.state / "events.log").read_text()
        self.assertEqual(events.count(" | reverted | "), 1, events)
        self.assertIn(f"earlier READY head {bad} reverted", events)
        self.assertEqual({path.name.removeprefix("focused-") for path in self.state.glob("audit-*/focused-*")},
                         {self.base, rows[0]["commit"]}, "the newer landings were tested after the culprit")

    def test_following_charges_a_failing_test_to_the_landing_that_added_it(self):
        # A test a landing added does not exist at green or at the landings before it; its absence there is not missing
        # evidence (it used to hold publication for the lead).
        self.follower_setup()
        self.change_audit_state(last_start=time.time())
        kept = self.submit("kept", "Sources/Math/Kept.swift", "kept\n")
        self.git("switch", "-q", "-c", "adds-a-failing-test", "develop")
        self.write("Tests/SystemFixtureTests/Gate.swift", "@Test func system() {}\n")
        self.write("Sources/Math/SystemBreak.swift", "break\n")
        added = self.commit("Add a system test that fails")
        self.git("switch", "-q", "develop")
        self.append_ready("adds-a-failing-test", added[:10], "speed-1120")
        self.follow()
        self.assertEqual([row["head"] for row in self.audit_state()["landings"]], [kept, added])
        self.advance_fixture_clock()

        self.follow()

        self.assertIsNone(self.audit_state().get("hold"))
        self.assertNotIn("SystemBreak.swift", self.git("ls-tree", "--name-only", "develop", "Sources/Math/"))
        self.assertEqual(self.git("show", "develop:Sources/Math/Kept.swift"), "kept")
        events = (self.state / "events.log").read_text()
        self.assertIn(f"adds-a-failing-test READY head {added} reverted", events)
        self.assertNotIn(f"kept READY head {kept} reverted", events)

    def test_following_reverts_each_landing_that_introduced_a_failure_and_nothing_else(self):
        self.write("Tests/SystemFixtureTests/Gate.swift", "@Test func system() {}\n")
        self.follower_setup()
        self.change_audit_state(last_start=time.time())
        first = self.submit("integration-break", "Sources/Math/Answer.swift", "// permanent failure\n")
        kept = self.submit("kept", "Sources/Math/Kept.swift", "kept\n")
        second = self.submit("system-break", "Sources/Math/SystemBreak.swift", "break\n")
        self.follow()
        self.assertEqual([row["head"] for row in self.audit_state()["landings"]], [first, kept, second])
        old_tip = self.remote_ref("develop")
        self.advance_fixture_clock()

        self.follow()

        revert = self.remote_ref("develop")
        self.assertEqual(self.git("show", "-s", "--format=%P", revert), old_tip)
        self.git("verify-commit", revert)
        self.assertEqual(self.git("show", "develop:Sources/Math/Answer.swift"), "// four")
        self.assertEqual(self.git("show", "develop:Sources/Math/Kept.swift"), "kept")
        self.assertNotIn("SystemBreak.swift", self.git("ls-tree", "--name-only", "develop", "Sources/Math/"))
        events = (self.state / "events.log").read_text()
        self.assertIn(f"integration-break READY head {first} reverted by {revert}", events)
        self.assertIn(f"system-break READY head {second} reverted by {revert}", events)
        self.assertNotIn(f"kept READY head {kept} reverted", events)
        checked = json.loads((self.state / "checked.json").read_text())
        self.assertEqual(checked["checked"], self.base)
        self.assertEqual([row["head"] for row in checked["unchecked"]], [first, kept, second, None])

    def test_following_marks_every_landing_unchecked_until_a_whole_check_contains_it(self):
        self.follower_setup()
        self.change_audit_state(last_start=time.time())
        head = self.submit("first", "Sources/Math/First.swift", "first\n")

        self.follow()

        landing = self.remote_ref("develop")
        checked = json.loads((self.state / "checked.json").read_text())
        self.assertEqual(checked["checked"], self.base)
        self.assertEqual(checked["develop"], landing)
        self.assertEqual([(row["commit"], row["branch"], row["head"]) for row in checked["unchecked"]],
                         [(landing, "first", head)])
        status = (self.state / "status.txt").read_text()
        self.assertIn(f"Checked: {self.base} (builds take this commit;", status)
        self.assertRegex(status, rf"Unchecked: {landing[:12]} first landed \d+s ago")
        self.advance_fixture_clock()
        self.follow()
        checked = json.loads((self.state / "checked.json").read_text())
        self.assertEqual((checked["checked"], checked["unchecked"]), (landing, []))
        self.assertNotIn("Unchecked:", (self.state / "status.txt").read_text())

    def test_a_short_proof_never_publishes_without_the_follower(self):
        self.selector_setup()
        self.submit("narrow", "Tests/MathTests/Four.swift", "@Test func four() {} // check\n")

        result = self.run_checked(PYTHON, "-B", QUEUE, "--repo", self.repo, "--scratch", self.scratch, "--once",
                                  "--fast-selector", check=False)

        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("--fast-selector publishes before the whole check and needs --follow-develop", result.stdout)
        self.assertEqual(self.remote_ref("develop"), self.base)

    def test_following_restarts_the_same_signed_revert_after_the_local_step(self):
        # Arrange
        self.follower_setup()
        heads = self.stage_three_landings()
        old_tip = self.remote_ref("develop")
        hook = self.origin / "hooks/update"
        hook.write_text('#!/bin/sh\ncase "$(git show -s --format=%s "$3")" in "Revert landing "*) exit 1;; esac\n')
        hook.chmod(0o755)

        # Act
        failed = self.follow(check=False)
        repair = self.audit_state()["repair"]
        self.assertEqual(failed.returncode, 1, failed.stdout)
        self.assertEqual(self.git("rev-parse", "develop"), repair["commit"])
        self.assertEqual(self.remote_ref("develop"), old_tip)
        hook.unlink()
        self.follow()

        # Assert
        self.assertEqual(self.assert_three_landings_repaired(heads, old_tip), repair["commit"])
        self.assertEqual(self.git("rev-list", "--count", f"{old_tip}..develop"), "1")

    def test_following_restarts_green_push_to_the_same_checked_commit(self):
        # Arrange
        self.follower_setup()
        self.submit("first", "Sources/Math/First.swift", "first\n")
        hook = self.origin / "hooks/update"
        hook.write_text('#!/bin/sh\ntest "$1" != refs/heads/green\n')
        hook.chmod(0o755)

        # Act
        failed = self.follow(check=False)
        checked = self.audit_state()["advance"]["after"]
        self.assertEqual(failed.returncode, 1, failed.stdout)
        self.assertEqual(self.git("rev-parse", "green"), checked)
        self.assertEqual(self.remote_ref("green"), self.base)
        hook.unlink()
        self.follow()

        # Assert
        self.assertEqual(self.remote_ref("green"), checked)
        self.assertEqual(self.audit_state()["checkpoint"], checked)
        self.assertEqual(len(list(self.state.glob("audit-*"))), 1)

    def test_following_freezes_at_the_uncertified_head_limit(self):
        # Arrange
        limit = runpy.run_path(str(QUEUE))["AUDIT_MAX_HEADS"]
        self.follower_setup()
        self.change_audit_state(last_start=time.time())
        heads = [self.submit(f"change-{n}", f"Sources/Math/Change{n}.swift", f"{n}\n") for n in range(limit + 1)]

        # Act
        self.follow()

        # Assert
        self.assertEqual([row["head"] for row in self.audit_state()["landings"]], heads[:limit])
        self.assertNotEqual(self.git("merge-base", "develop", heads[-1]), heads[-1])
        self.assertEqual(self.remote_ref("green"), self.base)
        self.assertIn("Publication frozen", (self.state / "status.txt").read_text())

    def test_following_freezes_at_the_age_limit_and_keeps_the_age_across_restart(self):
        # Arrange
        self.follower_setup()
        self.change_audit_state(last_start=time.time())
        self.submit("first", "Sources/Math/First.swift", "first\n")
        self.follow()
        tip = self.remote_ref("develop")
        rows = self.audit_state()["landings"]
        rows[0]["at"] = time.time() - runpy.run_path(str(QUEUE))["AUDIT_MAX_AGE"]
        self.change_audit_state(landings=rows)
        self.submit("second", "Sources/Math/Second.swift", "second\n")

        # Act
        self.follow()

        # Assert
        self.assertEqual(self.remote_ref("develop"), tip)
        self.assertEqual(self.audit_state()["landings"], rows)
        self.assertIn("Publication frozen", (self.state / "status.txt").read_text())

    def test_following_keeps_admitting_while_a_report_is_missing_and_recovers(self):
        # Arrange
        self.follower_setup()
        self.submit("first", "Sources/Math/Answer.swift", "// missing audit report\n")

        # Act
        self.follow()
        first_tip = self.remote_ref("develop")
        second = self.submit("second", "Sources/Math/Answer.swift", "// four\n")
        self.follow()
        tip = self.remote_ref("develop")

        # Assert
        self.assertIn("missing full-check evidence", self.audit_state()["evidence_hold"]["reason"])
        self.assertEqual(self.audit_state()["evidence_hold"]["candidate"], first_tip)
        self.assertEqual(self.git("merge-base", tip, second), second)
        self.assertEqual(self.remote_ref("green"), self.base)
        self.advance_fixture_clock()
        self.follow()
        self.assertIsNone(self.audit_state()["evidence_hold"])
        self.assertEqual(self.remote_ref("green"), tip)

    def test_following_recovers_an_old_missing_retry_report_on_the_same_tip(self):
        self.follower_setup()
        self.change_audit_state(hold="missing quiet retry report for integration 1122-202030-cf00",
                                active={"candidate": self.base, "folder": "audit-old"}, last_start=0)

        output = self.follow().stdout

        self.assertIn("audit resumed:", output)
        self.assertIsNone(self.audit_state()["evidence_hold"])
        self.assertIsNone(self.audit_state()["hold"])
        self.assertEqual(self.remote_ref("green"), self.base)

    def test_following_rebuilds_missing_retry_bundles_before_running(self):
        self.follower_setup()
        self.submit("first", "Sources/Math/Answer.swift", "// dropped retry bundle\n")

        self.follow()

        folder, = self.state.glob("audit-*")
        retry = (folder / "audit-retry.log").read_text()
        self.assertIn("test targets without a bundle", retry)
        self.assertRegex(retry, r"ADMISSION JOB retry-build \S+")
        self.assertEqual(retry.count("ADMISSION JOB integration "), 2)
        self.assertEqual(self.remote_ref("green"), self.remote_ref("develop"))
        self.assertFalse(self.audit_state().get("evidence_hold"))

    def test_following_shared_shard_retries_without_quiet_and_keeps_admitting(self):
        self.follower_setup()
        first = self.submit("first", "Sources/Math/Answer.swift", "// fails once\n")
        first_ready = self.ready.read_text()
        second = self.submit("second", "Sources/Math/Second.swift", "second\n")

        checked = self.land_while_audit_is_paused(first, second, first_ready, phase="retry")

        self.assertEqual(self.remote_ref("green"), checked)
        repeats = [row for row in self.selector_trace() if row["stage"] == "retry-report-integration"]
        self.assertEqual(len(repeats), 1)
        self.assertFalse(repeats[0]["quiet"])
        pattern, = repeats[0]["filters"]
        self.assertRegex("OtherTests.Contract/unrelated()/Other.swift:3:5", pattern)
        self.assertNotRegex("OtherTests.Contract/another()/Other.swift:3:5", pattern)
        calls = (self.repo / ".tools/testq/state/quiet-events").read_text().splitlines()
        self.assertNotIn("on", calls)

    def test_following_only_takes_quiet_after_a_repeated_assertion(self):
        self.follower_setup()
        self.submit("first", "Sources/Math/Answer.swift", "// first run only\n")
        limiter = self.plant_retry_helper()

        self.follow()

        repeats = [row for row in self.selector_trace() if row["stage"] == "retry-report-integration"]
        self.assertEqual([row["quiet"] for row in repeats], [False, True])
        self.assertEqual(repeats[0]["filters"], repeats[1]["filters"])
        checked = self.remote_ref("green")
        self.assertEqual(checked, self.remote_ref("develop"))
        self.assert_retry_overlapped_helper(limiter)
        folder, = self.state.glob("audit-*")
        certificate = json.loads((folder / "certificate.json").read_text())
        retry = certificate["quiet_retries"]["integration"]
        log = (folder / "check.log").read_text().splitlines()
        self.assertEqual(log[-1], f"VERDICT: {checked[:10]} passed after retry {retry}")

    def test_following_records_a_failure_already_on_green_without_reverting(self):
        # Arrange
        self.follower_setup(baseline_fault=True)
        self.submit("later", "Sources/Math/later.txt", "later\n")

        # Act
        failed = self.follow(check=False)

        # Assert
        self.assertEqual(failed.returncode, 1, failed.stdout)
        self.assertIn("also fails on green", self.audit_state()["hold"])
        findings = (self.state / "findings.jsonl").read_text()
        self.assertIn('"also_failed_on_green": true', findings)
        self.assertEqual(self.git("rev-list", "--count", "--first-parent", "green..develop"), "1")
        self.assertEqual(self.remote_ref("green"), self.base)

    def test_following_stops_for_a_foreign_tip_and_persists_the_hold(self):
        # Arrange
        self.follower_setup()
        self.write("Sources/Math/foreign.txt", "foreign\n")
        foreign = self.commit("Publish outside the queue")
        self.git("push", "-q", "origin", "develop")

        # Act
        failed = self.follow(check=False)
        restarted = self.follow(check=False)

        # Assert
        self.assertEqual(failed.returncode, 1, failed.stdout)
        self.assertEqual(restarted.returncode, 1, restarted.stdout)
        self.assertIn("foreign tip", self.audit_state()["hold"])
        self.assertEqual(self.remote_ref("develop"), foreign)
        self.assertEqual(self.remote_ref("green"), self.base)

    def test_shadow_freezes_plan_and_records_first_run_miss_after_a_green_retry(self):
        self.selector_setup()
        head = self.submit("narrow", "Sources/Math/Answer.swift", "// first run only\n")
        self.queue()
        landing = self.git("rev-parse", "develop")
        self.assertEqual(self.git("merge-base", head, landing), head, self.gate_logs())
        traces = self.selector_trace()
        self.assertTrue(all(trace["planned"] and trace["origin"] == self.base for trace in traces))
        self.assertFalse(any(trace["stage"].startswith("selected-") for trace in traces))
        row, = self.shadow_rows()
        self.assertEqual(row["candidate"], landing)
        self.assertEqual(row["targets"], ["MathTests"])
        self.assertEqual((row["selected"], row["total"]), (1, 7))
        self.assertEqual(row["disposition"], "quiet-retry-green")
        self.assertEqual(row["verdict"], "MISS")
        self.assertEqual(row["misses"][0]["test"], "OtherTests.Contract/unrelated()")
        self.assertEqual(len([step for step in row["job_steps"] if step[0] == "integration"]), 2)
        self.assertIn("MISS", (self.state / "events.log").read_text())

    def test_first_assertion_reaches_status_and_events_before_a_green_retry(self):
        self.selector_setup()
        head = self.submit("narrow", "Sources/Math/Answer.swift", "// first run only\n")
        replay = self.repo / ".tools/testq/state/noon-first-assertion.jsonl"
        replay.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(SCRIPTS / "lib/fixtures/noon-first-assertion.jsonl", replay)
        event_log, status = self.state / "events.log", self.state / "status.txt"
        command = (PYTHON, "-B", QUEUE, "--repo", self.repo, "--scratch", self.scratch, "--once")
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) as queue:
            try:
                deadline = time.monotonic() + 30
                first = None
                while time.monotonic() < deadline and queue.poll() is None:
                    if event_log.exists() and status.exists():
                        first = next((line for line in event_log.read_text().splitlines()
                                      if " | first assertion | " in line), None)
                        if first and "Expectation failed: firstValue" in status.read_text():
                            break
                    time.sleep(0.05)
                self.assertIsNotNone(first, self.gate_logs())
                folders = list(self.state.glob("run-*/first-assertion.json"))
                finding = json.loads(folders[0].read_text())
                latency = time.time() - finding["at"]
                print(f"First assertion reached status and events in {latency:.3f}s")
                self.assertLessEqual(latency, 5)
                self.assertIn(finding["candidate"], first)
                self.assertIn("comparesValues()", status.read_text())
                self.assertIn("Expectation failed: firstValue", first)
                self.assertNotIn("Expectation failed: secondValue", first)
                self.assertIsNone(queue.poll())
            finally:
                replay.with_suffix(".release").touch()
                out, _ = queue.communicate(timeout=40)
        self.assertEqual(queue.returncode, 0, out)
        self.assertIn(finding["candidate"], status.read_text())
        self.assertIn("Expectation failed: firstValue", status.read_text())
        self.assertEqual(event_log.read_text().count(" | first assertion | "), 1)
        self.assertEqual(self.git("merge-base", head, self.git("rev-parse", "develop")), head)

    def test_all_outside_failures_retry_each_red_suite_once_and_record_every_test(self):
        self.selector_setup()
        head = self.submit("narrow", "Sources/Math/Answer.swift", "// outside several\n")
        self.queue()
        landing = self.git("rev-parse", "develop")
        self.assertEqual(self.git("merge-base", head, landing), head, self.gate_logs())
        report = [json.loads(line) for line in (self.state / "findings.jsonl").read_text().splitlines()]
        self.assertEqual(len(report), 4)
        self.assertEqual({row["suite"] for row in report}, {"integration", "system"})
        jobs = sorted({row["retry_job"] for row in report})
        self.assertEqual(len(jobs), 2)
        self.assertTrue(all(row["candidate"] == landing and row["failed_job"] != row["retry_job"]
                            for row in report))
        folder, = self.state.glob("run-*")
        log = (folder / "check.log").read_text().splitlines()
        self.assertEqual(log[-1], f"VERDICT: {landing[:10]} passed after retry {' '.join(jobs)}")

    def test_red_full_check_retries_each_plan_shape(self):
        self.selector_setup()
        self.write("Sources/Math/Answer.swift", "// first run only\n")
        self.base = self.commit("Make the first integration run red")
        self.git("push", "-q", "origin", "develop")
        heads = [
            self.submit("bare", "Packaging/First.txt", "first\n"),
            self.submit("everything", "Packaging/Second.txt", "second\n"),
            self.submit("targets", "Sources/Math/More.swift", "let more = 5\n"),
            self.submit("files", "Tests/MathTests/Four.swift", "@Test func four() { }\n"),
        ]
        expected_plans = [
            {"scope": "everything"},
            {"scope": "everything", "targets": [], "files": {}},
            {"scope": "affected", "targets": ["MathTests"]},
            {"scope": "affected", "files": {"MathTests": ["Four.swift"]}},
        ]
        retried, selected = [], []
        with self.open_worker(fast_selector=True) as worker:
            prepare, retry, verify = worker.prepare_selection, worker.retry, worker.verify_selected

            def prepare_with_legacy_reach(base, candidate, requests, folder):
                plan = prepare(base, candidate, requests, folder)
                (request,) = requests
                # Exercise the legacy forms at the retry boundary. The real plan still
                # drives the selected stage and is recorded and measured in the ledger.
                if request.branch == "bare":
                    plan["retry"] = {"scope": "everything"}
                elif request.branch == "targets":
                    plan["retry"] = {"scope": "affected", "targets": plan["retry"]["targets"]}
                elif request.branch == "files":
                    plan["retry"] = {"scope": "affected", "files": plan["files"]}
                return plan

            def verify_before_full_check(plan, log):
                self.assertTrue(verify(plan, log), log)
                selected.append(plan["filters"])
                return False  # Require the full check and its retry for this fixture.

            def capture_retry(log, candidate, folder, plan):
                retried.append(plan)
                return retry(log, candidate, folder, plan)

            with patch.object(worker, "prepare_selection", prepare_with_legacy_reach), \
                    patch.object(worker, "verify_selected", verify_before_full_check), \
                    patch.object(worker, "retry", capture_retry):
                worker.serve()

        self.assertEqual(worker.history["resolved"], dict.fromkeys(heads, "landed"), worker.events.read_text())
        self.assertCountEqual(retried, expected_plans)
        self.assertEqual(selected, [{"unit": {"MathTests": None}}, {"unit": {"MathTests": ["Four.swift"]}}])
        rows = self.shadow_rows()
        self.assertEqual([row["disposition"] for row in rows], ["quiet-retry-green"] * 4)
        self.assertEqual({row["branches"][0]: (row["scope"], len(row["misses"])) for row in rows}, {
            "bare": ("everything", 0),
            "everything": ("everything", 0),
            "targets": ("affected", 1),
            "files": ("affected", 1),
        })
        for row in rows:
            self.assertEqual(set(row["retry"]), {"scope", "targets", "files"})

    def test_candidate_exception_refuses_the_batch_and_next_candidate_lands(self):
        self.selector_setup()
        broken = self.submit("broken", "Sources/Math/Answer.swift", "// first run only\n")
        partner = self.submit("partner", "Packaging/Partner.txt", "same batch\n")
        ready = self.submit("healthy", "Packaging/Ready.txt", "ready\n")
        with self.open_worker(max_batch=2) as worker:
            def broken_retry(*args):
                raise RuntimeError("Internal detail\nPlanted retry fault")

            with patch.object(worker, "retry", broken_retry):
                worker.serve()

        history = json.loads(worker.progress.read_text())
        self.assertEqual(history["resolved"], {broken: "refused", partner: "refused", ready: "landed"})
        self.assertEqual(history["gate_waiting"], {})
        self.assertIn("RuntimeError: Planted retry fault", history["last"]["refused"])
        self.assertIn(history["last"]["refused"], worker.status.read_text())
        events = worker.events.read_text()
        self.assertNotIn("Internal detail", events)
        self.assertLess(events.index(" | refused | "), events.index(" | landed | "))
        self.assertIn(f"broken {broken}", events)
        self.assertIn(f"partner {partner}", events)
        self.assertEqual(self.git("rev-parse", "develop^2"), ready)
        self.assertEqual(self.remote_ref("develop"), self.git("rev-parse", "develop"))
        self.assertEqual(self.shadow_rows()[0]["disposition"], "full-red")

    def test_outside_retry_red_stays_waiting_and_status_survives_idle(self):
        self.selector_setup()
        head = self.submit("narrow", "Sources/Math/Answer.swift", "// outside stays red\n")
        self.queue()
        self.assertEqual(self.git("rev-parse", "develop"), self.base)
        state = json.loads((self.state / "state.json").read_text())
        self.assertNotIn(head, state["resolved"])
        status = (self.state / "status.txt").read_text()
        self.assertIn("Waiting heads: 1", status)
        self.assertIn("landed today: 0, refused: 0, blocked: 1", status)
        self.assertIn("blocked by failures outside the head's reach: OtherTests.Contract/unrelated()", status)
        self.assertIn("OtherTests.Contract/unrelatedAgain()", status)
        self.assertEqual(len(list(self.state.glob("run-*/retry.log"))), 1)
        folder, = self.state.glob("run-*")
        self.assertNotIn("passed after retry", (folder / "check.log").read_text())
        self.assertFalse((self.state / "findings.jsonl").exists())

    def test_any_inside_failure_keeps_the_single_test_retry_limit(self):
        self.selector_setup()
        head = self.submit("mixed", "Sources/Math/Answer.swift", "// mixed reach\n")
        self.queue()
        state = json.loads((self.state / "state.json").read_text())
        self.assertEqual(state["resolved"][head], "refused")
        self.assertFalse(list(self.state.glob("run-*/retry.log")))

    def test_an_unfinished_suite_cannot_be_retried_as_an_outside_assertion(self):
        self.selector_setup()
        head = self.submit("watchdog", "Sources/Math/Answer.swift", "// watchdog stopped\n")
        self.queue()
        state = json.loads((self.state / "state.json").read_text())
        self.assertNotIn(head, state["resolved"])
        self.assertIn("blocked by incomplete integration evidence", (self.state / "status.txt").read_text())
        self.assertFalse(list(self.state.glob("run-*/retry.log")))

    def test_sibling_test_failures_are_in_reach_of_a_test_file_edit(self):
        self.selector_setup()
        self.write("Sources/Math/Answer.swift", "// sibling tests\n")
        self.base = self.commit("Set up independent sibling failures")
        self.git("push", "-q", "origin", "develop")
        path = "Tests/MathTests/New.swift"
        head = self.submit("same-target", path, "@Test func edited() {}\n")
        self.queue()
        state = json.loads((self.state / "state.json").read_text())
        self.assertEqual(state["resolved"][head], "refused")
        self.assertFalse(list(self.state.glob("run-*/retry.log")))

    def test_external_quiet_can_back_a_retry_without_transferring_ownership(self):
        self.selector_setup()
        self.submit("borrow-quiet", "Sources/Math/Answer.swift", "// outside several\n")
        limiter = self.repo / ".tools/testq/state"
        limiter.mkdir(parents=True, exist_ok=True)
        (limiter / "quiet").write_text("the lead")
        self.queue("--quiet-seconds", "60")
        quiet = (limiter / "quiet-events").read_text().splitlines()
        self.assertIn("wait", quiet)
        self.assertNotIn("on", quiet)
        self.assertNotIn("off", quiet)
        self.assertEqual((limiter / "quiet").read_text(), "the lead")
        self.assertEqual(self.shadow_rows()[0]["disposition"], "quiet-retry-green")

    def test_owned_quiet_covers_the_check_and_pauses_between_checks_for_helpers(self):
        self.submit("first", "Sources/math.txt", "quiet\n")
        self.submit("second", "Sources/another.txt", "another\n")
        limiter = self.repo / ".tools/testq/state"
        (limiter / "jobs").mkdir(parents=True)
        (limiter / "jobs/helper.json").write_text(json.dumps({"status": "waiting", "cwd": "/helpers"}))
        self.queue("--quiet-seconds", "60", "--helper-break-seconds", "1", "--poll", "0.1", "--max-batch", "1")
        trace = [json.loads(line) for line in (limiter / "quiet-trace").read_text().splitlines()]
        boundaries = [(action, stamp) for action, stamp in trace if action in ("on", "off")]
        self.assertEqual([action for action, _ in boundaries], ["on", "off", "on", "off"])
        self.assertGreaterEqual(boundaries[2][1] - boundaries[1][1], 0.98)
        self.assertFalse(list(self.state.glob("run-*/retry.log")))
        self.assertIn("landed today: 2, refused: 0, blocked: 0", (self.state / "status.txt").read_text())

    def test_daily_status_recovers_event_counts_and_ready_latency_after_restart(self):
        head = self.submit("ready", "Sources/math.txt", "04\n")
        at = (datetime.now().astimezone() - timedelta(minutes=5)).strftime("%H:%M:%S")
        self.ready.write_text(re.sub(r"^17:00", at, self.ready.read_text()))
        self.state.mkdir()
        now = datetime.now().astimezone().isoformat(timespec="seconds")
        (self.state / "events.log").write_text(f"{now} | refused | ready {head}: previous refusal\n")
        (self.state / "state.json").write_text(json.dumps({"resolved": {head: "refused"}, "last": {}}))
        self.queue("--requeue-refused", head)
        self.queue("--requeue-refused", head)
        status = (self.state / "status.txt").read_text()
        self.assertRegex(status, r"landed today: 1, refused: 1, blocked: 0, median minutes from READY to landed: 5\.\d")
        self.assertEqual((self.state / "events.log").read_text().count("| requeued |"), 1)

    def test_fast_green_lands_and_the_follower_checks_the_exact_published_tree(self):
        self.selector_setup()
        head = self.submit("narrow", "Tests/MathTests/Four.swift", "@Test func four() {} // check\n")
        self.queue("--fast-selector")
        traces = self.selector_trace()
        landing = self.git("rev-parse", "develop")
        self.assertEqual(self.git("merge-base", head, landing), head)
        selected = [trace for trace in traces if trace["checkout"] == "scratch"]
        self.assertEqual([(trace["stage"], trace["origin"]) for trace in selected], [("selected-unit", self.base)])
        audit = [trace for trace in traces if trace["checkout"] == "audit"]
        self.assertTrue(audit and all(trace["candidate"] == landing for trace in audit), traces)
        self.assertEqual(self.remote_ref("green"), landing)
        row, = self.shadow_rows()
        self.assertEqual(row["files"], {"MathTests": ["Four.swift"]})
        self.assertEqual(row["disposition"], "published-before-whole-check")
        self.assertTrue(row["published_before_full_check"])

    def test_fast_selector_proves_a_batch_before_either_head_lands(self):
        self.selector_setup()
        first = self.submit("first", "Tests/MathTests/Four.swift", "@Test func four() {} // check\n")
        second = self.submit("second", "Tests/OtherTests/Other.swift", "@Test func unrelated() {} // check\n")
        self.queue("--fast-selector")
        row, = self.shadow_rows()
        self.assertEqual(set(row["heads"]), {first, second})
        self.assertEqual(row["files"], {"MathTests": ["Four.swift"], "OtherTests": ["Other.swift"]})
        traces = self.selector_trace()
        self.assertEqual({trace["stage"] for trace in traces if trace["origin"] == self.base},
                         {"selected-integration", "selected-unit"})
        self.assertEqual(self.git("rev-parse", "develop"), row["candidate"])

    def test_short_heads_land_before_the_whole_plan_batch(self):
        self.selector_setup()
        packaging = self.submit("packaging", "Packaging/Flags.txt", "whole check\n")
        unmapped = self.submit("unmapped-target", "Sources/Unmapped/Source.swift", "// no consumer\n")
        math = self.submit("math", "Tests/MathTests/Four.swift", "@Test func four() {} // edited\n")
        integration = self.submit("integration", "Tests/OtherTests/Other.swift", "@Test func unrelated() {} // edited\n")

        self.queue("--fast-selector")

        rows = self.shadow_rows()
        self.assertEqual([row["heads"] for row in rows], [[math, integration], [packaging, unmapped]])
        self.assertEqual([row["scope"] for row in rows], ["affected", "everything"])
        self.assertTrue(rows[0]["published_before_full_check"])

    def test_owner_heads_get_the_first_batches_to_themselves(self):
        self.selector_setup()
        ordinary = self.submit("ordinary", "Sources/Math/Extra.swift", "// ordinary\n")
        whole = self.submit("owner-whole", "Packaging/Flags.txt", "whole check\n", tag="owner-1121")
        math = self.submit("owner-math", "Tests/MathTests/Four.swift", "@Test func four() {} // edited\n",
                           tag="owner-1121")
        integration = self.submit("owner-integration", "Tests/OtherTests/Other.swift",
                                  "@Test func unrelated() {} // edited\n", tag="owner-1121")

        self.queue("--fast-selector")

        self.assertEqual([row["heads"] for row in self.shadow_rows()], [[math, integration], [whole], [ordinary]])

    def test_a_missing_batch_manifest_keeps_unclassified_heads_separate(self):
        self.selector_setup()
        whole = self.submit("whole", "Packaging/Flags.txt", "whole check\n")
        short = self.submit("short", "Tests/MathTests/Four.swift", "@Test func four() {} // edited\n")
        with self.open_worker(fast_selector=True, max_batch=2) as worker:
            original = worker.proof_manifest
            packages = iter(({},))

            def manifest(candidate, folder):
                empty = next(packages, None)
                return (empty, "temporarily missing") if empty is not None else original(candidate, folder)

            worker.proof_manifest = manifest
            worker.serve()

        rows = self.shadow_rows()
        self.assertEqual([row["heads"] for row in rows], [[short], [whole]])
        self.assertEqual([row["scope"] for row in rows], ["affected", "everything"])

    def test_status_names_why_each_head_waits_outside_a_batch(self):
        self.selector_setup()
        whole = self.submit("whole", "Packaging/Flags.txt", "whole check\n")
        path = "Tests/MathTests/Four.swift"
        first = self.submit("first", path, "@Test func four() {} // first\n")
        conflict = self.submit("conflict", path, "@Test func four() {} // competing change\n")
        second = self.submit("second", "Tests/OtherTests/Other.swift", "@Test func unrelated() {} // edited\n")
        overflow = self.submit("overflow", "Sources/Math/Extra.swift", "// another short proof\n")
        snapshots = []
        with self.open_worker(fast_selector=True, max_batch=2) as worker:
            original = worker.stage

            def stage(kind, *args, **options):
                if kind == "preflight":
                    snapshots.append((self.state / "status.txt").read_text())
                return original(kind, *args, **options)

            worker.stage = stage
            worker.serve()

        self.assertEqual(self.shadow_rows()[0]["heads"], [first, second])
        self.assertIn("Waiting heads: 3", snapshots[0])
        self.assertIn(f"whole | {whole[:12]} | whole-plan head, short proof first", snapshots[0])
        self.assertIn(f"conflict | {conflict[:12]} | conflict with the trial merge", snapshots[0])
        self.assertIn(f"overflow | {overflow[:12]} | batch limit 2", snapshots[0])

    def test_fast_rehearsal_prints_changed_test_file_and_never_publishes(self):
        self.selector_setup()
        paired_job = """#!/usr/bin/python3
from pathlib import Path
import time
Path('.build').mkdir(exist_ok=True)
Path('.build/{launched}').touch()
until = time.monotonic() + 5
while not Path('.build/{other}').exists() and time.monotonic() < until:
    time.sleep(0.01)
assert Path('.build/{other}').exists(), 'static lint and the build must overlap'
"""
        self.write("scripts/prebuild.sh", paired_job.format(launched="building", other="linting"), executable=True)
        self.write("scripts/lint.sh", paired_job.format(launched="linting", other="building"), executable=True)
        self.base = self.commit("Require static lint to overlap the build")
        self.git("push", "-q", "origin", "develop")
        head = self.submit("narrow", "Tests/MathTests/Four.swift", "@Test func four() {} // check\n")
        result = self.queue("--check-only", head, "--fast-selector")
        printed, = (line.removeprefix("Selected plan ") for line in result.stdout.splitlines()
                    if line.startswith("Selected plan "))
        self.assertEqual(json.loads(printed)["filters"], {"unit": {"MathTests": ["Four.swift"]}})
        verdict = self.rehearsal_verdict()
        self.assertEqual(verdict["result"], "PASSED")
        self.assertEqual(set(verdict["jobs"]), {"source", "manifest", "selected-build", "selected-graphs",
                                               "selected-unit"})
        self.assertEqual(self.git("rev-parse", "develop"), self.base)
        self.assertEqual(self.git("ls-remote", "origin", "develop").split()[0], self.base)

    def test_each_commit_is_verified_once_and_a_bad_one_still_refuses(self):
        self.write("Sources/one.txt", "1\n")
        self.commit("Write one")
        self.write("Sources/two.txt", "2\n")
        head = self.commit("Write two")
        self.git("reset", "-q", "--hard", self.base)
        self.state.mkdir()
        module = runpy.run_path(str(QUEUE))
        args = argparse.Namespace(repo=self.repo, scratch=self.scratch, state=self.state, ready=self.ready,
                                  allowed_signers=self.signers, from_now=False, hold_tag=[], requeue_refused=[],
                                  quiet_seconds=0, helper_break_seconds=0.05, poll=0.05, check_only=None, once=True,
                                  max_batch=1, fast_selector=False, follow_develop=False, audit_scratch=None)
        with (self.state / "fixture.lock").open("w") as lock:
            worker = module["Queue"](args, lock.fileno())
            calls = []
            original = worker.require_signature
            worker.require_signature = lambda commit: (calls.append(commit), original(commit))[1]
            request = module["Request"]("two", head, "", "", time.time())
            worker.verify(self.base, request)
            worker.verify(self.base, request)
            self.assertEqual(sorted(calls), sorted(self.git("rev-list", f"{self.base}..{head}").split()))
            self.git("-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "Unsigned")
            unsigned = self.git("rev-parse", "HEAD")
            self.git("reset", "-q", "--hard", self.base)
            with self.assertRaisesRegex(module["Refused"], "signature did not verify"):
                worker.verify(self.base, module["Request"]("unsigned", unsigned, "", "", time.time()))

    def test_the_source_check_takes_a_lint_place_and_never_a_test_place(self):
        # 2026-11-23 06:57: the 20-second source check, a test job, waited 637 s for a test place.
        head = self.submit("source", "Sources/guide.txt", "first\n")
        self.queue("--check-only", head)
        job = self.rehearsal_verdict()["jobs"]["source"]
        record = json.loads((self.repo / f".tools/testq/state/jobs/{job}.json").read_text())
        self.assertEqual(record["klass"], "lint")

    def test_the_plan_takes_a_lint_place_and_never_a_build_place(self):
        # 2026-11-23 17:06: the 3-second manifest job waited 322 s for a build place before a whole check.
        self.selector_setup()
        head = self.submit("plan", "Tests/MathTests/Four.swift", "@Test func four() {} // check\n")
        self.queue("--check-only", head, "--fast-selector")
        job = self.rehearsal_verdict()["jobs"]["manifest"]
        record = json.loads((self.repo / f".tools/testq/state/jobs/{job}.json").read_text())
        self.assertEqual(record["klass"], "lint")

    def test_preflight_runs_python_runner_only_for_the_two_input_families(self):
        for family in ("acceptance", "lib"):
            with self.subTest(family=family):
                head = self.submit(family, f"scripts/{family}/extra.py", "# Changed runner input\n")
                self.queue("--check-only", head)
                directory, = (self.repo / ".build/admission-rehearsals").glob("run-*")
                self.assertIn("runner", self.rehearsal_verdict()["jobs"])
                shutil.rmtree(directory)

    def test_fast_red_landing_is_attributed_reverted_and_recorded_as_a_miss(self):
        self.selector_setup()
        head = self.submit("narrow", "Sources/Math/Answer.swift", "// permanent failure\n")

        self.queue("--fast-selector")

        revert = self.remote_ref("develop")
        landing = self.git("rev-parse", f"{revert}^")
        self.assertEqual(self.git("rev-parse", f"{landing}^2"), head)
        self.assertEqual(self.audit_state()["red"]["candidate"], landing)
        self.assertEqual(self.git("show", "-s", "--format=%P", revert), landing)
        self.assertEqual(self.git("rev-parse", f"{revert}^{{tree}}"), self.git("rev-parse", f"{self.base}^{{tree}}"))
        self.git("verify-commit", revert)
        events = (self.state / "events.log").read_text()
        self.assertIn(f" | MISS | {landing} narrow missed integration OtherTests.Contract/unrelated()", events)
        self.assertIn(f"narrow READY head {head} reverted by {revert}", events)
        self.assertEqual(self.remote_ref("green"), self.base)

    def test_fast_filter_with_no_test_evidence_falls_back_before_publishing(self):
        self.selector_setup()
        self.submit("narrow", "Sources/Math/Answer.swift", "// empty filter\n")
        self.queue("--fast-selector")
        before_landing = [trace for trace in self.selector_trace() if trace["checkout"] == "scratch"]
        self.assertTrue(before_landing and all(trace["origin"] == self.base for trace in before_landing))
        row, = self.shadow_rows()
        self.assertEqual(row["disposition"], "full-green", self.gate_logs())
        self.assertFalse(row["published_before_full_check"])

    def test_fast_proof_refuses_a_completed_assertion_without_the_whole_check(self):
        self.selector_setup()
        head = self.submit("red-selected", "Sources/Math/Answer.swift", "// selected assertion\n")
        self.queue("--fast-selector")
        state = json.loads((self.state / "state.json").read_text())
        self.assertEqual(state["resolved"][head], "refused")
        self.assertIn("selected proof failed MathTests.Contract/four()", state["last"]["refused"])
        self.assertEqual(self.git("rev-parse", "develop"), self.base)
        self.assertEqual(self.gate_logs(), "")
        self.assertNotIn("selected fallback", (self.state / "events.log").read_text())

    def test_fast_proof_cancels_the_active_test_on_a_live_assertion(self):
        self.selector_setup()
        head = self.submit("red-live", "Sources/Math/Answer.swift", "// live selected assertion\n")
        self.queue("--fast-selector")
        folder, = self.state.glob("run-*")
        finding = json.loads((folder / "first-assertion.json").read_text())
        cancelled = self.repo / ".tools/testq/state/cancelled"
        self.assertEqual(cancelled.read_text().splitlines(), [finding["job"]])
        state = json.loads((self.state / "state.json").read_text())
        self.assertEqual(state["resolved"][head], "refused")
        self.assertIn("Selected assertion failed", state["last"]["refused"])
        self.assertEqual(self.gate_logs(), "")

    def test_selected_suites_share_the_processor_budget(self):
        stage = runpy.run_path(str(SCRIPTS / "lib/admission-queue-stage.py"))
        suites = ("calls", "design", "integration", "interop", "system", "ui", "unit")
        for capacity in (1, 3, 8, 16, 32):
            with self.subTest(capacity=capacity):
                waves = list(stage["selected_waves"](suites, capacity))
                self.assertEqual([suite for wave in waves for suite in wave], list(suites))
                self.assertTrue(all(sum(wave.values()) <= capacity for wave in waves), waves)
                self.assertTrue(all(width >= 1 for wave in waves for width in wave.values()), waves)
        (wide,) = stage["selected_waves"](suites, 16)
        self.assertGreater(wide["design"], 1)
        self.assertGreater(wide["ui"], 1)

    def test_parallel_selected_assertions_are_both_reported_without_fallback(self):
        self.selector_setup()
        manifest = self.repo / "Package.swift"
        package = json.loads(manifest.read_text())
        package["targets"].extend((
            {"name": "Surface", "type": "regular"},
            {"name": "DesignFixtureTests", "type": "test"},
        ))
        for target in package["targets"]:
            if target["name"] in ("DesignFixtureTests", "SystemFixtureTests"):
                target["dependencies"] = [{"target": ["Surface", None]}]
        manifest.write_text(json.dumps(package))
        classes = self.repo / "scripts/test-classes.txt"
        classes.write_text(classes.read_text() + "DesignFixtureTests design\n")
        for suite in ("design", "system"):
            self.write(f"Tests/{suite.title()}FixtureTests/Gate.swift", f"@Test func {suite}() {{}}\n")
        self.write("Sources/Math/Answer.swift", "// parallel assertions\n")
        self.write("Sources/Surface/Change.swift", "// current\n")
        self.base = self.commit("Allow both selected fixtures to reach the change")
        self.git("push", "-q", "origin", "develop")
        head = self.submit("parallel-red", "Sources/Surface/Change.swift", "// changed\n")

        result = self.queue("--fast-selector")

        state = json.loads((self.state / "state.json").read_text())
        self.assertEqual(state["resolved"][head], "refused", result.stdout)
        events = (self.state / "events.log").read_text()
        self.assertEqual(events.count(" | first assertion | "), 1, events)
        self.assertEqual(events.count(" | selected assertion | "), 1, events)
        for suite in ("design", "system"):
            self.assertIn(f"{suite.title()}FixtureTests.Contract/{suite}()", state["last"]["refused"])
        folder, = self.state.glob("run-*")
        findings = [json.loads(path.read_text()) for path in folder.glob("first-assertion-*.json")]
        jobs = self.repo / ".tools/testq/state/jobs"
        records = [json.loads((jobs / f"{finding['job']}.json").read_text()) for finding in findings]
        self.assertEqual(len({record["group"] for record in records}), 2)
        self.assertEqual(
            set((jobs.parent / "cancelled").read_text().splitlines()), {finding["job"] for finding in findings}
        )
        self.assertEqual(self.gate_logs(), "")
        self.assertNotIn("selected fallback", events)

    def test_history_rewrite_guard_refuses_a_range_before_candidate_preflight(self):
        head = self.submit("stale-history", "Sources/math.txt", "4 and a removed path\n")
        self.write(".git/history-rewrite/guard.sh", """#!/bin/sh
printf '%s\\n' "$@" > .git/history-rewrite/checked-range
printf '%s\\n' 'history-guard: the range holds a replaced commit' >&2
exit 1
""", executable=True)
        self.queue()
        state = json.loads((self.state / "state.json").read_text())
        self.assertEqual(state["resolved"][head], "refused")
        self.assertIn("history-guard: the range holds a replaced commit", state["last"]["refused"])
        checked = self.repo / ".git/history-rewrite/checked-range"
        self.assertEqual(checked.read_text().splitlines(), ["check-range", f"{self.base}..{head}"])
        self.assertFalse(list(self.state.glob("run-*")))

    def assert_term_stops_stage(self, label, *options, checkout=None):
        limiter = self.repo / ".tools/testq/state"
        limiter.mkdir(exist_ok=True)
        pause = limiter / "pause-job"
        pause.write_text(label)
        checkout = str(checkout or self.scratch)
        command = (PYTHON, "-B", QUEUE, "--repo", self.repo, "--scratch", self.scratch,
                   "--once", "--poll", "0.05", *options)
        running = {}

        def active_job():
            for path in (limiter / "jobs").glob("*.json"):
                try:
                    row = json.loads(path.read_text())
                except ValueError:
                    continue
                if row["cwd"] == checkout and row["independent"] and row["status"] == "running":
                    running["path"] = path
                    return True
            return False

        with subprocess.Popen(command, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT) as worker:
            try:
                self.wait_for_fixture(active_job, f"{label} never got a running job")
                submitted = time.monotonic()
                worker.terminate()
                output, _ = worker.communicate(timeout=8)
                self.assertLess(time.monotonic() - submitted, 6, output)
            finally:
                if worker.poll() is None:
                    worker.kill()
                    if "path" in running:
                        job = json.loads(running["path"].read_text())
                        for group in (job["stage_group"], job["child_pid"]):
                            try:
                                os.killpg(group, signal.SIGKILL)
                            except ProcessLookupError:
                                pass
        self.assertEqual(worker.returncode, 0, output)
        self.assertIn("stopped: queue stopped", output)
        receipt = json.loads(running["path"].read_text())
        self.assertEqual(receipt["status"], "cancelled", f"{output}\n{receipt}")
        self.assertEqual((limiter / "cancelled").read_text().splitlines(), [running["path"].stem])
        with (self.repo / ".build/admission-queue.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        pause.unlink()

    def test_sigterm_stops_preflight_jobs_and_releases_the_lock(self):
        head = self.submit("ready", "Sources/guide.txt", "first\n")
        self.assert_term_stops_stage("source")
        state = json.loads((self.state / "state.json").read_text())
        self.assertNotIn(head, state["resolved"])
        self.assertEqual(self.git("rev-parse", "develop"), self.base)

    def test_sigterm_stops_a_selected_test_and_releases_the_lock(self):
        self.selector_setup()
        head = self.submit("ready", "Sources/Math/Answer.swift", "// changed\n")
        self.assert_term_stops_stage("selected-unit", "--fast-selector", "--follow-develop",
                                     "--audit-scratch", self.prepare_follower())
        state = json.loads((self.state / "state.json").read_text())
        self.assertNotIn(head, state["resolved"])
        self.assertEqual(self.gate_logs(), "")

    def test_sigterm_stops_whole_check_jobs_and_releases_the_lock(self):
        head = self.submit("ready", "Sources/guide.txt", "first\n")
        self.assert_term_stops_stage("unit")
        state = json.loads((self.state / "state.json").read_text())
        self.assertNotIn(head, state["resolved"])
        self.assertEqual(self.git("rev-parse", "develop"), self.base)

    def test_sigterm_stops_a_whole_audit_and_allows_a_restart(self):
        self.follower_setup()
        head = self.submit("ready", "Sources/Math/Answer.swift", "// changed\n")
        self.assert_term_stops_stage("unit", "--fast-selector", "--follow-develop",
                                     "--audit-scratch", self.audit_scratch, checkout=self.audit_scratch)
        landed = self.remote_ref("develop")
        self.assertEqual(self.git("merge-base", head, landed), head)
        self.assertEqual(self.remote_ref("green"), self.base)
        self.assertIsNone(self.audit_state()["active"])
        self.follow()
        self.assertEqual(self.remote_ref("green"), landed)

    def test_console_only_failure_is_located_in_the_exact_candidate(self):
        self.selector_setup()
        path = "Tests/MathTests/Other.swift"
        self.write(path, "struct Other { @Test func missing() {} }\n")
        candidate = self.commit("Add another test file")
        plan = {"scope": "affected", "targets": [], "files": {"MathTests": ["Four.swift"]},
                "file_roots": {"MathTests": "Tests/MathTests"}, "suites": ["unit"]}
        identity = "MathTests.Other/missing()"
        run = {"suite": "unit", "job": "toy", "failures": {identity: {"id": identity, "outcome": "failed"}}}
        selector.recover_failure_sources(self.repo, self.base, plan, [run])
        self.assertIsNone(selector.includes(plan, run["failures"][identity]))
        selector.recover_failure_sources(self.repo, candidate, plan, [run])
        row = selector.measure(plan, [run])
        self.assertEqual(row["verdict"], "MISS")
        self.assertEqual(row["misses"][0]["file"], "Other.swift")

    def test_red_group_splits_and_only_the_green_head_lands(self):
        green = self.submit("green", "Sources/guide.txt", "Update guide\n")
        red = self.submit("red", "Sources/math.txt", "5\n")
        known = self.repo / ".build/known-intermittent.txt"
        before = "twoPlusTwoIsFour()  Toy contract\n"
        known.write_text(before)
        result = self.queue().stdout
        self.assertIn("splitting:", result)
        self.assertIn(f"refused: red {red}", result)
        self.assertIn("twoPlusTwoIsFour", result, self.gate_logs())
        self.assertIn("retrying:", result)
        tip = self.git("rev-parse", "develop")
        self.assertEqual(self.git("rev-parse", f"{tip}^2"), green)
        self.assertIn(tip, self.git("ls-remote", "origin", "refs/heads/develop"))
        self.assertEqual(self.git("rev-parse", "red"), red)
        self.assertEqual(self.git("rev-parse", "green"), green)
        self.assertEqual(self.run_checked("git", "-C", self.scratch, "status", "--porcelain").stdout, "")
        quiet = (self.repo / ".tools/testq/state/quiet-events").read_text()
        self.assertEqual(quiet.count("on\n"), 2)
        self.assertEqual(quiet.count("off\n"), 2)
        self.assertFalse((self.state / "findings.jsonl").exists())
        self.assertEqual(known.read_text(), before)
        self.assertNotIn("checking:", self.queue().stdout)

    def test_batch_accepts_disjoint_edits_in_one_file_and_defers_the_conflicting_head(self):
        # Arrange
        path = "Sources/shared.txt"
        original = "first\n" + "".join(f"line {i}\n" for i in range(20)) + "last\n"
        self.write(path, original)
        self.base = self.commit("Add the shared file")
        self.git("push", "-q", "origin", "develop")
        first = self.submit("first-edit", path, original.replace("first", "left"))
        second = self.submit("second-edit", path, original.replace("last", "right"))
        conflict = self.submit("conflicting-edit", path, original.replace("first", "different"))

        # Act
        self.queue()

        # Assert
        row, = self.shadow_rows()
        self.assertEqual(row["heads"], [first, second])
        self.assertEqual(self.git("show", f"develop:{path}"), original.replace("first", "left")
                         .replace("last", "right").strip())
        state = json.loads((self.state / "state.json").read_text())
        self.assertEqual(state["resolved"][conflict], "refused")
        events = (self.state / "events.log").read_text()
        self.assertLess(events.index("| landed |"), events.index("| refused | conflicting-edit "))

    def test_red_six_head_batch_checks_halves_and_only_refuses_the_red_single(self):
        # Arrange
        red = self.submit("red-first", "Sources/math.txt", "5\n")
        green = [self.submit(f"green-{i}", f"Sources/green-{i}.txt", str(i)) for i in range(5)]

        # Act
        self.queue("--max-batch", "6")

        # Assert
        rows = self.shadow_rows()
        self.assertEqual([row["heads"] for row in rows],
                         [[red, *green], [red, *green[:2]], [red], green[:2], green[2:]])
        history = json.loads((self.state / "state.json").read_text())
        self.assertEqual(history["resolved"], {red: "refused", **{head: "landed" for head in green}})
        tip = self.git("rev-parse", "develop")
        self.assertEqual(rows[-1]["base"], rows[-2]["candidate"])
        self.assertEqual(self.git("ls-remote", "origin", "refs/heads/develop").split()[0], tip)
        self.assertEqual(self.git("merge-base", "develop", red), self.base)

    def test_stale_split_leaf_does_not_take_quiet_or_reset_the_helper_break(self):
        # Arrange
        stale = self.submit("stale", "Sources/obsolete.txt", "old\n")
        self.ready.write_text("")
        self.state.mkdir()
        pause = self.state / "helper-pause.json"
        previous = json.dumps({"released": time.time(), "helpers_waiting": True})
        pause.write_text(previous)
        module = runpy.run_path(str(QUEUE))
        args = argparse.Namespace(repo=self.repo, scratch=self.scratch, state=self.state, ready=self.ready,
                                  allowed_signers=self.signers, from_now=False, hold_tag=[],
                                  quiet_seconds=60, helper_break_seconds=300, poll=0.05)

        # Act
        with (self.state / "fixture.lock").open("w") as lock:
            worker = module["Queue"](args, lock.fileno())
            worker.attempt([module["Request"]("stale", stale, "", "speed-1120", time.time())])

        # Assert
        self.assertEqual(pause.read_text(), previous)
        self.assertFalse((self.repo / ".tools/testq/state/quiet-events").exists())
        self.assertFalse((self.state / "shadow.jsonl").exists())

    def test_preflight_starts_before_the_full_quiet_drain(self):
        # Arrange
        self.submit("ready", "Sources/ready.txt", "ready\n")
        trace = self.repo / ".tools/testq/state/quiet-trace"
        trace.parent.mkdir(parents=True)
        (trace.parent / "draining-helper").touch()

        # Act
        self.queue("--quiet-seconds", "60")

        # Assert
        actions = [json.loads(line)[0] for line in trace.read_text().splitlines()]
        self.assertLess(actions.index("on"), actions.index("probe"))
        self.assertLess(actions.index("probe"), actions.index("preflight-source"))
        self.assertLess(actions.index("preflight-source"), actions.index("wait"))
        self.assertEqual(self.shadow_rows()[0]["disposition"], "full-green")

    def test_quiet_retry_records_the_two_jobs_and_exact_candidate(self):
        head = self.submit("needs-quiet", "Sources/math.txt", "quiet\n")
        limiter = self.plant_retry_helper()
        self.queue()
        findings = self.state / "findings.jsonl"
        self.assertTrue(findings.exists(), self.gate_logs())
        finding, = map(json.loads, findings.read_text().splitlines())
        self.assertEqual(finding["test"], "Toy.Contract/twoPlusTwoIsFour()")
        self.assertNotEqual(finding["failed_job"], finding["retry_job"])
        self.assertEqual(self.git("rev-parse", "develop"), finding["candidate"])
        self.assertEqual(self.git("rev-parse", "develop^2"), head)
        folder, = self.state.glob("run-*")
        log = (folder / "check.log").read_text().splitlines()
        retry = finding["retry_job"]
        self.assertEqual(log[-1], f"VERDICT: {finding['candidate'][:10]} passed after retry {retry}")
        self.assert_retry_overlapped_helper(limiter)
        self.assertFalse((self.repo / ".build/known-intermittent.txt").exists())
        self.assertNotIn("checking:", self.queue().stdout)

    def plant_retry_helper(self):
        limiter = self.repo / ".tools/testq/state"
        limiter.mkdir(parents=True, exist_ok=True)
        (limiter / "watch-retry").touch()
        (limiter / "retry-helper").touch()
        return limiter

    def assert_retry_overlapped_helper(self, limiter):
        rows = [json.loads(line) for line in (limiter / "quiet-trace").read_text().splitlines()]
        self.assertEqual([row for row in rows if row[0] == "retry-job"], [["retry-job", "11", True]])
        actions = [row[0] for row in rows if row[0] != "show" and row[0] != "preflight-source"]
        self.assertEqual(actions, ["on", "retry-job", "off"])
        self.assertTrue((limiter / "retry-helper").exists())
        self.assertFalse((limiter / "quiet").exists())

    def test_refusals_precede_suite_jobs(self):
        unsigned = self.submit("unsigned", "Sources/unsigned.txt", "x", "Unsigned test input", "--no-gpg-sign")
        wip = self.submit("unfinished", "Sources/unfinished.txt", "x", "wip: first pass")
        forbidden = self.submit("forbidden", "Sources/forbidden.txt", "x", "Plain title",
                                "-m", "Co-authored-by: Person <person@example.invalid>")
        first = self.submit("first", "Sources/math.txt", "04\n")
        self.queue()
        conflict = self.submit("conflict", "Sources/math.txt", "6\n", base=self.base)
        log = self.queue().stdout
        self.assertIn("merge-tree conflict", log)
        verdicts = json.loads((self.state / "state.json").read_text())["resolved"]
        for head in (unsigned, wip, forbidden, conflict):
            self.assertEqual(verdicts[head], "refused")
        self.assertEqual(verdicts[first], "landed")

    def test_a_source_count_stops_before_the_merge_check(self):
        head = self.submit("count", "Tests/Toy.swift", "let value = rows[0]\n")
        log = self.queue().stdout
        self.assertIn(f"refused: count {head}", log)
        self.assertIn("1 reads by a bare name (ceiling 0)", log)
        self.assertNotIn("checking:", log)
        self.assertEqual(self.git("rev-parse", "develop"), self.base)

    def test_push_failure_leaves_receipt_and_restart_only_publishes(self):
        self.submit("green", "Sources/guide.txt", "Update guide\n")
        hook = self.origin / "hooks/pre-receive"
        hook.write_text("#!/bin/sh\nexit 1\n")
        hook.chmod(0o755)
        result = self.queue(check=False)
        self.assertEqual(result.returncode, 1, result.stdout + self.gate_logs())
        tip = self.git("rev-parse", "develop")
        self.assertIn(self.base, self.git("ls-remote", "origin", "refs/heads/develop"))
        self.assertTrue((self.state / "publication.json").exists())
        hook.unlink()
        result = self.queue().stdout
        self.assertIn(f"landed: {tip}", result)
        self.assertNotIn("checking:", result)
        self.assertIn(tip, self.git("ls-remote", "origin", "refs/heads/develop"))
        self.assertFalse((self.state / "publication.json").exists())

    def test_a_second_daemon_refuses_to_enter(self):
        self.state.mkdir()
        with (self.repo / ".build/admission-queue.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            result = self.queue(check=False)
            self.assertEqual(result.returncode, 2, result.stdout)
            self.assertIn("already running", result.stdout)

    def test_held_tags_persist_and_a_later_line_releases_only_its_head(self):
        options = ("--hold-tag", "test-audit-1120", "--hold-tag", "components-1120")
        audit = self.submit("audit", "Sources/audit.txt", "Audit\n", tag="test-audit-1120")
        other = self.submit("component", "Sources/component.txt", "Component\n", tag="components-1120")
        for args in (options, ()):
            self.assertNotIn("checking:", self.queue(*args).stdout)
        status = (self.state / "status.txt").read_text()
        self.assertIn(f"  audit | {audit} | test-audit-1120", status)
        self.assertIn(f"  component | {other} | components-1120", status)
        self.assertIn("Waiting heads: 0", status)
        self.assertEqual(self.git("rev-parse", "develop"), self.base)
        events = self.state / "events.log"
        self.assertEqual(events.read_text().count("held for the lead"), 2)
        self.append_ready("audit", audit, "released-by-lead", title=None)
        self.queue(*options)
        self.assertEqual(self.git("rev-parse", "develop^2"), audit)
        status = (self.state / "status.txt").read_text()
        self.assertNotIn(f"  audit | {audit}", status)
        self.assertIn(f"  component | {other}", status)
        self.assertEqual(events.read_text().count("held for the lead"), 2)

    def test_a_newer_held_head_supersedes_an_older_unheld_head(self):
        old = self.submit("first", "Sources/old.txt", "Old\n", ready_branch="change")
        new = self.submit("second", "Sources/new.txt", "New\n", ready_branch="change", tag="test-audit-1120")
        options = ("--hold-tag", "test-audit-1120")
        self.append_ready("change", old, "released-by-lead")
        self.assertNotIn("checking:", self.queue(*options).stdout)
        self.assertIn(f"superseded | change {old} by {new}", (self.state / "events.log").read_text())
        self.assertIn(f"  change | {new} | test-audit-1120", (self.state / "status.txt").read_text())
        self.append_ready("change", new, "released-by-lead")
        self.queue(*options)
        self.assertEqual(self.git("rev-parse", "develop^2"), new)
        self.assertEqual(self.git("ls-tree", "develop", "Sources/old.txt"), "")

    def test_status_updates_while_a_candidate_is_superseded_in_preflight(self):
        old = self.submit("first", "Sources/old.txt", "Old\n", ready_branch="change")
        limiter = self.repo / ".tools/testq/state"
        limiter.mkdir()
        pause = limiter / "pause-source"
        pause.touch()
        status = self.state / "status.txt"
        command = (PYTHON, "-B", QUEUE, "--repo", self.repo, "--scratch", self.scratch, "--poll", "0.05", "--once")
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) as worker:
            try:
                deadline = time.monotonic() + 20
                while time.monotonic() < deadline:
                    if status.exists() and "Current stage: preflight" in status.read_text():
                        break
                    time.sleep(0.05)
                self.assertTrue(status.exists())
                self.assertIn("Current stage: preflight", status.read_text())
                self.assertIn("Waiting heads: 0", status.read_text())
                new = self.submit("second", "Sources/new.txt", "New\n", ready_branch="change")
                deadline = time.monotonic() + 20
                while time.monotonic() < deadline:
                    snapshot = status.read_text()
                    if "Waiting heads: 1" in snapshot and "Current stage: preflight for 0s" not in snapshot:
                        break
                    time.sleep(0.05)
                self.assertRegex(snapshot, r"Current stage: preflight for [1-9]\d*s")
                self.assertIn("Waiting heads: 1", snapshot)
            finally:
                pause.unlink()
                output, _ = worker.communicate(timeout=60)
        self.assertEqual(worker.returncode, 0, output + self.gate_logs())
        self.assertIn(f"superseded: change {old} by {new}", output)
        self.assertEqual(output.count("checking:"), 1)
        self.assertEqual(self.git("rev-parse", "develop^2"), new)
        self.assertEqual(self.git("ls-tree", "develop", "Sources/old.txt"), "")

    def test_watcher_picks_up_a_hand_in_appended_while_idle(self):
        old = self.submit("legacy", "Sources/other.txt", "Before queue commissioning\n")
        with subprocess.Popen((PYTHON, "-B", QUEUE, "--repo", self.repo, "--scratch", self.scratch,
                               "--poll", "0.05", "--from-now"),
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True) as worker:
            try:
                deadline = time.monotonic() + 45
                status = self.state / "status.txt"
                while not status.exists() and worker.poll() is None and time.monotonic() < deadline:
                    time.sleep(0.05)
                self.assertTrue(status.exists(), "watcher did not start")
                head = self.submit("late", "Sources/guide.txt", "Arrived while the worker was idle\n")
                while worker.poll() is None and time.monotonic() < deadline:
                    if any(line.startswith("Last landed: ") and line.endswith(" late")
                           for line in status.read_text().splitlines()):
                        break
                    time.sleep(0.05)
            finally:
                if worker.poll() is None:
                    worker.terminate()
                output, _ = worker.communicate(timeout=60)
        self.assertIn("landed:", output, self.gate_logs())
        self.assertIn("stopped:", output)
        self.assertEqual(self.git("rev-parse", "develop^2"), head)
        self.assertEqual(self.git("rev-parse", "legacy"), old)
        self.assertNotIn(" legacy", output)


if __name__ == "__main__":
    unittest.main()
