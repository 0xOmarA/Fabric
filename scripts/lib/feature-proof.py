#!/usr/bin/env python3
"""Run the row geometry and transcript anchoring proof in shadow.

Run inside the limiter, after scripts/prebuild.sh in the same scratch folder.
Use --base to select against the first parent of the merged tree, or omit it
to rehearse all cases. The command never builds or writes admission state.
"""
import argparse
from collections import Counter, defaultdict
from fnmatch import fnmatchcase
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import monotonic


MANIFEST = Path(__file__).with_name("row-geometry-proof.json")
LOCATION = r"/[^/]+:\d+:\d+$"
IDENTITY = re.compile(r"(?P<target>Fabric\w+Tests)(?:\.\w+)+/\w+\((?:\w*:\s*)*\)")
PREBUILT_CHECK = """
REPO_ROOT=$1
source "$REPO_ROOT/scripts/lib/prebuilt.sh" || exit 1
prebuilt_holds "$2"
"""


class ProofError(Exception):
    pass


def read_manifest(path):
    manifest = json.loads(path.read_text())
    paths = manifest["paths"]
    tests = manifest["tests"]
    if not isinstance(paths, list) or not paths or any(
        not isinstance(pattern, str) or not pattern for pattern in paths
    ):
        raise ProofError("the manifest needs at least one path pattern")
    if not isinstance(tests, dict) or not tests:
        raise ProofError("the manifest needs at least one test")
    targets = defaultdict(dict)
    for identity, cases in tests.items():
        match = IDENTITY.fullmatch(identity)
        if not match or type(cases) is not int or cases < 0:
            raise ProofError(f"invalid manifest entry {identity!r}: {cases!r}")
        targets[match["target"]][identity] = cases
    return paths, targets


def changed_paths(repo, base):
    base = subprocess.check_output(
        ["git", "rev-parse", "--verify", "--end-of-options", f"{base}^{{commit}}"],
        cwd=repo, text=True,
    ).strip()
    names = subprocess.check_output(
        ["git", "diff", "--name-only", "--no-renames", "-z", base, "HEAD", "--"], cwd=repo
    )
    return sorted(os.fsdecode(name) for name in names.split(b"\0") if name)


def file_stamp(path):
    stat = path.stat()
    return stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns


def prebuilt_stamp(repo, scratch):
    record = scratch / "prebuilt" / "record"
    before = file_stamp(record) if record.is_file() else None
    receipt = subprocess.run(
        ["/bin/bash", "-c", PREBUILT_CHECK, "feature-proof", str(repo), str(scratch)],
        capture_output=True, text=True,
    )
    if receipt.returncode:
        raise ProofError(f"prebuild record does not hold: {(receipt.stdout + receipt.stderr).strip()}")
    after = file_stamp(record)
    if before != after:
        raise ProofError("prebuild record changed during validation")
    return after


def product_stamps(scratch, products, paths, receipt):
    stamps = {}
    for path in paths:
        resolved = path.resolve(strict=True)
        if not resolved.is_relative_to(products) or not products.is_relative_to(scratch):
            raise ProofError(f"product is outside the recorded build: {path}")
        if not resolved.is_file() or not os.access(resolved, os.X_OK):
            raise ProofError(f"product is not executable: {path}")
        stamp = file_stamp(resolved)
        # Incremental builds legitimately keep older links. A product added or
        # replaced after the receipt has a newer ctime even if it kept its mtime.
        if stamp[-1] > receipt[-2]:
            raise ProofError(f"product changed after the prebuild record: {path}")
        stamps[path] = stamp
    return stamps


def check_events(stream, expected):
    """Require one completed run and each requested test and argument case."""
    problems = []
    runs = Counter()
    events = defaultdict(Counter)
    for line in stream.read_text().splitlines():
        record = json.loads(line)
        if record["kind"] != "event":
            continue
        payload = record["payload"]
        kind = payload["kind"]
        raw_id = payload.get("testID", "")
        identity = re.sub(LOCATION, "", raw_id)
        if kind in ("runStarted", "runEnded"):
            runs[kind] += 1
        elif identity in expected:
            case = (payload.get("_testCase") or {}).get("id")
            events[identity, kind][raw_id, payload.get("iteration"), case] += 1

    if runs["runStarted"] != 1 or runs["runEnded"] != 1:
        problems.append("the event stream did not finish exactly one run")

    for identity, cases in expected.items():
        starts = events[identity, "testStarted"]
        if sum(starts.values()) != 1 or starts != events[identity, "testEnded"] or events[identity, "testSkipped"]:
            problems.append(f"{identity} did not start and finish exactly once without a skip")
        case_starts = events[identity, "testCaseStarted"]
        # Swift Testing emits argument events for parameterized tests. Some
        # versions omit case IDs, so compare their multiplicities as well.
        if sum(case_starts.values()) != cases or case_starts != events[identity, "testCaseEnded"]:
            problems.append(f"{identity} did not finish its {cases} argument cases")
    return problems


def testing_environment(repo, products, temp):
    env = os.environ.copy()
    env.pop("SDKROOT", None)

    def xcrun(*args):
        return subprocess.check_output(["xcrun", *args], env=env, text=True).strip()

    sdk = xcrun("--sdk", "macosx", "--show-sdk-path")
    developer = Path(xcrun("--sdk", "macosx", "--show-sdk-platform-path")) / "Developer"
    helper = env.get("FABRIC_TESTING_HELPER")
    if not helper:
        helper = Path(xcrun("--find", "swift")).parent.parent / "libexec/swift/pm/swiftpm-testing-helper"
    env.update(
        SDKROOT=sdk,
        DYLD_FRAMEWORK_PATH=f"{developer}/Library/Frameworks:{developer}/Library/PrivateFrameworks",
        DYLD_LIBRARY_PATH=f"{products}:{developer}/usr/lib",
        FABRIC_REPO_ROOT=str(repo),
        FABRIC_HOST_BIN=str(products / "FabricHost"),
        FABRIC_RUN_DIR=str(temp),
        FABRIC_TEST_SCRATCH_ROOT=str(temp / "test-scratch"),
        TMPDIR=str(temp / "tmp"),
    )
    for key in ("FABRIC_TEST_SCRATCH_ROOT", "TMPDIR"):
        Path(env[key]).mkdir()
    return helper, env


def run_proof(repo, scratch, targets):
    receipt = prebuilt_stamp(repo, scratch)
    products = (scratch / "debug").resolve(strict=True)
    executables = {
        target: products / f"{target}.xctest/Contents/MacOS/{target}" for target in targets
    }
    paths = list(executables.values())
    if "FabricCapabilityTests" in targets:
        paths.append(products / "FabricHost")
    stamps = product_stamps(scratch, products, paths, receipt)
    failed = False
    with TemporaryDirectory(prefix="feature-proof-", dir=scratch) as folder:
        temp = Path(folder)
        helper, env = testing_environment(repo, products, temp)
        for target, expected in targets.items():
            start = monotonic()
            stream = temp / f"{target}.jsonl"
            executable = executables[target]
            pattern = "^(?:" + "|".join(re.escape(test) for test in expected) + ")" + LOCATION
            result = subprocess.run(
                [helper, "--test-bundle-path", executable, "--filter", pattern,
                 "--event-stream-output-path", stream, executable, "--testing-library", "swift-testing"],
                cwd=repo, env=env,
            )
            problems = check_events(stream, expected) if stream.is_file() else ["no event stream"]
            if result.returncode:
                problems.append(f"test process exited {result.returncode}")
            for problem in problems:
                print(f"feature-proof: {target}: {problem}", file=sys.stderr)
            state = "FAILED" if problems else "PASSED"
            print(f"feature-proof: {target} {state} ({monotonic() - start:.2f} s)", flush=True)
            failed |= bool(problems)

    if prebuilt_stamp(repo, scratch) != receipt or product_stamps(
        scratch, products, paths, receipt
    ) != stamps or (scratch / "debug").resolve() != products:
        raise ProofError("prebuild products changed during the proof")
    return not failed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path.cwd())
    parser.add_argument("--scratch-path", type=Path, default=os.environ.get("FABRIC_SCRATCH_PATH") or ".build")
    parser.add_argument("--base", help="compare HEAD with this commit to select the family")
    parser.add_argument("--manifest", type=Path, default=MANIFEST)
    parser.add_argument("--plan", action="store_true", help="print the selection without running tests")
    args = parser.parse_args()

    start = monotonic()
    try:
        repo = args.repo.resolve()
        scratch = (repo / args.scratch_path).resolve()
        patterns, targets = read_manifest(args.manifest)
        if args.base:
            matching = [
                path for path in changed_paths(repo, args.base)
                if any(fnmatchcase(path, pattern) for pattern in patterns)
            ]
            if not matching:
                print("feature-proof: row geometry and transcript anchoring NOT SELECTED")
                return 0
            print("feature-proof: matched " + ", ".join(matching), flush=True)
        if args.plan:
            for tests in targets.values():
                for identity in tests:
                    print(identity)
            return 0
        passed = run_proof(repo, scratch, targets)
        print(f"feature-proof: {'PASSED' if passed else 'FAILED'} ({monotonic() - start:.2f} s)", flush=True)
        return 0 if passed else 1
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError, ProofError) as error:
        print(f"feature-proof: REFUSED ({monotonic() - start:.2f} s): {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
