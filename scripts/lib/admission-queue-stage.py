"""Run a stage to completion while holding the admission queue's inherited lock."""

from concurrent.futures import ThreadPoolExecutor, as_completed
from contextlib import nullcontext
import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from admission_assertions import FirstAssertion
from shadow_selector import filter_for


PYTHON = "/usr/bin/python3"
JOB_ID = re.compile(r"\d{4}-\d{6}-[0-9a-f]{4}")
# Preferred share when all seven suites run on sixteen processors, and the
# useful upper bound when there are fewer competing suites.
SELECTED_WIDTHS = {"design": (5, 8), "ui": (4, 8), "integration": (3, 4), "unit": (1, 4)}


def run(*args, capture=False, env=None):
    return subprocess.run(
        args, check=True, text=True, stdout=subprocess.PIPE if capture else None, env=env
    ).stdout


class Limiter:
    def __init__(self, repo, checkout, candidate, *, rehearsal=False):
        self.command = (PYTHON, str(repo / ".tools/testq/q"))
        self.checkout = str(checkout)
        self.candidate = candidate
        self.rehearsal = rehearsal

    def job(self, kind, name, *command, group=None):
        scheduling = ("--class", kind, "--label", f"OWNER speed act {name}") if self.rehearsal else (
            "--class", kind, "--priority", "11", "--label", f"admission {self.candidate}: {name}")
        output = run(
            *self.command, "submit", *scheduling, "--cwd", self.checkout,
            "--group", str(group or Path(self.checkout) / ".build/b"), "--", *command, capture=True,
        )
        job = output.strip().rsplit("\n", 1)[-1]
        if not JOB_ID.fullmatch(job):
            raise ValueError(f"invalid limiter job ID: {job}")
        print(f"ADMISSION JOB {name} {job}", flush=True)
        while True:
            status = subprocess.run((*self.command, "wait", "--max", "3000", job)).returncode
            if status != 3:
                break
        if status:
            transcript = run(*self.command, "log", job, "--tail", "100", capture=True)
            print(transcript, end="")
            final = run(*self.command, "status", job, capture=True)
            if re.search(r"\bdone exit=[1-9]\d*\b", final):
                raise CheckFailed(f"{name} failed (job {job})", transcript)
            raise RuntimeError(f"limiter did not finish {name} (job {job}): {final.strip()}")


class CheckFailed(RuntimeError):
    def __init__(self, message, transcript=""):
        super().__init__(message)
        self.transcript = transcript

    def missing_products(self):
        return re.search(r"^test\.sh: (.*test targets without a bundle in |--prebuilt-only: the record does not hold )",
                         self.transcript, re.MULTILINE) is not None


def retry_suite(limiter, suite, identities):
    command = ("scripts/test.sh", suite, "--prebuilt-only", "--scratch-path", ".build/b")
    if identities:
        filters = [value for identity in identities
                   for value in ("--filter", rf"^{re.escape(identity)}(?:/[^/]+:[0-9]+:[0-9]+)?$")]
        command = ("/usr/bin/env", "FABRIC_TEST_PROCESS_LIMIT=1", *command, "--", *filters)
    limiter.job("test", suite, *command)


def retry_suites(limiter, suites, selections=None):
    red = False
    for suite in suites:
        identities = selections[suite] if selections else ()
        try:
            retry_suite(limiter, suite, identities)
        except CheckFailed as error:
            if not error.missing_products():
                red = True
                continue
            limiter.job("build", "retry-build", "scripts/prebuild.sh", "--scratch-path", ".build/b")
            try:
                retry_suite(limiter, suite, identities)
            except CheckFailed:
                red = True
    if red:
        raise CheckFailed("one or more retry suites failed")


def runner_inputs_changed(checkout, base, candidate):
    command = ("git", "-C", str(checkout), "diff", "--quiet", "--no-renames", base, candidate,
               "--", "scripts/acceptance/", "scripts/lib/")
    result = subprocess.run(command)
    if result.returncode not in (0, 1):
        result.check_returncode()
    return result.returncode == 1


def build_and_lint(limiter):
    # Static lint uses a separate scratch directory for its package dump.
    # Graph rules depend on the completed build and run immediately afterward.
    limiter.job("build", "selected-build", "/bin/sh", "-c", """
        FABRIC_SCRATCH_PATH=$PWD/.build/admission-lint scripts/lint.sh --skip-rules L6,L49 &
        lint=$!
        build_status=0
        scripts/prebuild.sh --scratch-path .build/b || build_status=$?
        wait "$lint" || exit $?
        exit "$build_status"
    """)


def selected_waves(suites, processors):
    suites = list(suites)
    for start in range(0, len(suites), processors):
        widths = dict.fromkeys(suites[start:start + processors], 1)
        for preference in (0, 1):
            caps = {suite: SELECTED_WIDTHS.get(suite, (1, 1))[preference] for suite in widths}
            for _ in range(processors - sum(widths.values())):
                eligible = [suite for suite in widths if widths[suite] < caps[suite]]
                if not eligible:
                    break
                suite = max(eligible, key=lambda item: caps[item] / widths[item])
                widths[suite] += 1
        yield widths


def selected_tests(limiter, checkout, out, filters):
    processors = os.cpu_count() or 1
    errors = []
    for wave in selected_waves(filters, processors):
        print("ADMISSION TEST PLACES " + json.dumps(wave, sort_keys=True), flush=True)
        with ThreadPoolExecutor(max_workers=len(wave)) as lanes:
            jobs = []
            for suite, width in wave.items():
                arguments = [value for pattern in filter_for(filters[suite]) for value in ("--filter", pattern)]
                jobs.append(lanes.submit(
                    limiter.job, "test", f"selected-{suite}", "/usr/bin/env",
                    f"FABRIC_TEST_PROCESS_LIMIT={width}", f"FABRIC_TEST_REPORT_DIR={out / 'selected-reports' / suite}",
                    "scripts/test.sh", suite, "--prebuilt-only", "--scratch-path", ".build/b", "--", *arguments,
                    group=checkout / ".build" / f"admission-selected-{suite}",
                ))
            for job in as_completed(jobs):
                try:
                    job.result()
                except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
                    errors.append(error)
    for error in errors:
        if not isinstance(error, CheckFailed):
            raise error
    if errors:
        raise CheckFailed(" | ".join(str(error) for error in errors))


def main():
    stage, root, worktree, candidate, directory, tools, *extra = sys.argv[1:]
    env = {key: value for key, value in os.environ.items()
           if not key.startswith(("MERGE_CHECK_", "ADMISSION_QUEUE_"))
           and key not in ("FABRIC_TEST_REPORT_DIR", "TESTQ_JOB")}
    os.environ.clear()
    os.environ.update(env)
    repo, checkout, out = Path(root), Path(worktree), Path(directory)
    rehearsal = "--rehearsal" in extra
    if rehearsal:
        extra.remove("--rehearsal")
    limiter = Limiter(repo, checkout, candidate, rehearsal=rehearsal)
    monitor = (FirstAssertion(repo, checkout, candidate, out, each_job=stage == "selected")
               if stage in {"check", "selected", "retry"} else nullcontext())
    with monitor:
        run_stage(stage, repo, checkout, candidate, out, tools, extra, env, limiter)


def run_stage(stage, repo, checkout, candidate, out, tools, extra, env, limiter):
    if stage == "preflight":
        # It reads files and compiles nothing: a lint place, never a test place (2026-11-23: 637 s in line for 20 s).
        limiter.job("lint", "source", "scripts/check-source.sh")
        base = extra[0] if extra else None
        if base is None or runner_inputs_changed(checkout, base, candidate):
            limiter.job("test", "runner", PYTHON, "-I", "-B", "-m", "unittest",
                        "discover", "-s", "scripts/acceptance", "-t", "scripts/acceptance", "-p", "test_*.py")
    elif stage == "check":
        checked = Path(tools) / "checked-merge.sh"
        run("/bin/zsh", str(checked), candidate, str(checkout),
            "inventory ui integration system unit interop calls design",
            env={**env, "ADMISSION_QUEUE_ROOT": str(repo), "ADMISSION_QUEUE_PROOF_ONLY": "1",
                 "ADMISSION_QUEUE_CHECK_AT": str(checked.with_name("merge-check-at.sh"))})
    elif stage == "manifest":
        targets = Path(__file__).resolve().parent.parent / "test-targets.py"
        # It reads the package's manifest for three seconds and builds nothing: a lint place, never a build place
        # (2026-11-23 17:06: 322 s in line for a build place before a whole check of the owner's fixes).
        limiter.job("lint", "manifest", "/bin/sh", "-ec",
                    'exec /usr/bin/python3 -I -B "$1" --repo . --dump > "$2"',
                    "dump-package", str(targets), str(out / "manifest.json"))
    elif stage == "selected":
        selection = json.loads((out / "selection.json").read_text())["selection"]
        build_and_lint(limiter)
        limiter.job("lint", "selected-graphs", "/usr/bin/env", f"FABRIC_SCRATCH_PATH={checkout / '.build/b'}",
                    "scripts/lint.sh", "--rules", "L6,L49", "--symbol-graphs", str(checkout / ".build/symbolgraphs"))
        selected_tests(limiter, checkout, out, selection["filters"])
    elif stage == "retry":
        if extra and extra[0] == "--quiet-held":
            retry_suites(limiter, extra[1:])
        else:
            # A running queue can see the new stage file before the lead restarts it.
            suite, = extra
            command, owner = limiter.command, f"admission queue {repo}"
            if run(*command, "quiet", "show", capture=True).strip() != "quiet: off":
                raise RuntimeError("limiter quiet switch already held")
            run(*command, "quiet", "on", "--by", owner, "--for", "3600")
            try:
                retry_suites(limiter, [suite])
            finally:
                run(*command, "quiet", "off", "--by", owner)
    elif stage in {"audit-retry", "audit-quiet-retry"}:
        (plan,) = extra
        selections = json.loads(plan)
        retry_suites(limiter, selections, selections=selections)
    elif stage == "audit-tests":
        (plan,) = extra
        limiter.job("build", "audit-build", "scripts/prebuild.sh", "--scratch-path", ".build/b")
        failed = False
        for suite, identities in json.loads(plan).items():
            alternatives = "|".join(re.escape(identity) for identity in identities)
            pattern = rf"^(?:{alternatives})(?:/[^/]+:[0-9]+:[0-9]+)?$"
            try:
                limiter.job("test", f"audit-{suite}", "scripts/test.sh", suite, "--prebuilt-only",
                            "--scratch-path", ".build/b", "--", "--filter", pattern)
            except CheckFailed:
                failed = True
        if failed:
            raise CheckFailed("one or more audit tests failed")
    else:
        raise ValueError(f"unknown stage {stage}")


if __name__ == "__main__":
    try:
        main()
    except CheckFailed as error:
        print(f"admission: {error}", file=sys.stderr)
        sys.exit(1)
    except subprocess.CalledProcessError as error:
        print(f"admission: {error}", file=sys.stderr)
        sys.exit(1 if len(sys.argv) > 1 and sys.argv[1] == "check" else 2)
    except (OSError, RuntimeError, ValueError) as error:
        print(f"admission: {error}", file=sys.stderr)
        sys.exit(2)
