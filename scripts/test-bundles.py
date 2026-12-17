"""Run Swift Testing bundles built by test.sh in one bounded pool of processes."""

from __future__ import annotations

import collections
import concurrent.futures
import ctypes
from dataclasses import dataclass, field
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import threading
import time


SCRIPTS = Path(__file__).resolve().parent
SPLITS = {"FabricUITests": 8, "FabricAppRoleTests": 10, "FabricCapabilityTests": 3, "FabricDesignTests": 8}
CALLS = "CallsTests(/|$)"
ORDINARY = ["--skip", "Keychain", "--skip", "Gui", "--skip", CALLS, "--skip", "WireBytes"]
SPECIAL = {
    "integration": ["FabricIntegrationTests", "FabricCapabilityTests"],
    "interop": ["FabricInteropTests"],
    "system": ["FabricSystemTests"],
    "ui": ["FabricUITests", "FabricAppRoleTests"],
    "design": ["FabricDesignTests"],
    "platform": ["FabricPlatformChecks"],
}
STOP = threading.Event()


@dataclass
class Job:
    label: str
    target: str
    include: str = ""
    options: list[str] = field(default_factory=list)
    locale: str = ""


def test_targets():
    graph = json.loads(subprocess.check_output(["swift", "package", "dump-package"]))
    return sorted(t["name"] for t in graph["targets"] if t["type"] == "test")


def plan(suite, targets, shards):
    if suite == "targets":
        for target in dict.fromkeys(targets):
            yield Job(target, target, options=ORDINARY)
    elif suite == "all":
        for part in ("integration", "system", "ui", "unit", "interop", "calls", "locale"):
            yield from plan(part, [], [])
    elif suite == "unit":
        excluded = {t for names in SPECIAL.values() for t in names}
        for target in test_targets():
            if target not in excluded:
                yield Job("unit-" + target, target, options=ORDINARY)
    elif suite == "calls":
        yield Job("calls", "FabricCallMediaTests", CALLS)
    elif suite == "locale":
        for locale in ("tr_TR", "ar_EG", "fa_IR"):
            yield Job("locale-" + locale, "FabricAPITests", "WireBytes", locale=locale)
    elif suite == "design" and shards:
        remaining = set(shards)
        for line in (SCRIPTS / "design-shards.txt").read_text().splitlines():
            if not line.strip() or line.startswith("#"):
                continue
            name, entries = line.split()
            if name in remaining:
                remaining.remove(name)
                yield Job("design-" + name, "FabricDesignTests", group_pattern("FabricDesignTests", entries.split(",")))
        if remaining:
            raise ValueError(f"unknown design shards: {sorted(remaining)}")
    elif suite in SPECIAL:
        for target in SPECIAL[suite]:
            label = suite if len(SPECIAL[suite]) == 1 else f"{suite}-{target}"
            yield Job(label, target, options=["--skip", CALLS] if suite == "interop" else [])
    elif suite in ("keychain", "gui", "report"):
        for target in test_targets():
            if target != "FabricPlatformChecks":
                pattern = {"keychain": "Keychain", "gui": "Gui", "report": "ReportTests(/|$)"}[suite]
                yield Job(suite + "-" + target, target, pattern)


def group_pattern(target, names):
    return "^" + target + r"\.(?:" + "|".join(re.escape(name) for name in names) + r")(?:/|\.|$)"


def batches(job, binary, helper, environment):
    """Split large window suites by their compiled names. Every suite goes into exactly one batch."""
    width = SPLITS[job.target]
    output = subprocess.check_output(command(job.target, binary, helper, ["--list-tests"]), env=environment, text=True, timeout=90)
    groups = collections.Counter()
    for line in output.splitlines():
        if line.startswith(job.target + "."):
            groups[line[len(job.target) + 1:].split("/", 1)[0].split(".", 1)[0]] += 1
    if not groups:
        raise ValueError(f"no suites found in {job.target}")
    loads = [0] * width
    assigned = [[] for _ in loads]
    for name, size in groups.most_common():
        index = loads.index(min(loads))
        loads[index] += size
        assigned[index].append(name)
    for index, names in enumerate(assigned, 1):
        if names:
            yield Job(f"{job.label}-{index}", job.target, group_pattern(job.target, names), job.options)


def command(target, binary, helper, arguments):
    path = str(binary / (target + ".xctest") / "Contents/MacOS" / target)
    if not os.access(path, os.X_OK):
        raise ValueError(f"no test executable at {path}")
    return [helper, "--test-bundle-path", path, *arguments, path, "--testing-library", "swift-testing"]


def options(arguments, report):
    filters, extra = [], []
    words = iter(arguments)
    for arg in words:
        opt, eq, value = arg.partition("=")
        if opt in ("--filter", "--skip", "--repeat-until", "--repetitions", "--maximum-repetitions"):
            operand = value if eq else next(words, None)
            if not operand:
                raise ValueError(f"{opt} needs an argument")
            if opt == "--filter":
                filters.append(operand)
            else:
                extra += ["--repetitions" if opt == "--maximum-repetitions" else opt, operand]
        elif arg == "--no-parallel":
            extra.append(arg)
        elif not report and arg != "--parallel":
            raise ValueError(f"unknown test option {arg}")
    if report:
        extra = ["--no-parallel"]
    elif "--no-parallel" not in extra:
        # Unbounded async tests can open thousands of SQLite connections per process.
        extra += ["--experimental-maximum-parallelization-width", "8"]
    return filters, extra


def selection(job, filters):
    if job.include and filters:
        filters = [f"^(?=.*(?:{job.include}))(?=.*(?:{pattern}))" for pattern in filters]
    elif job.include:
        filters = [job.include]
    return job.options + [part for pattern in filters for part in ("--filter", pattern)]


GB = 1 << 30
try:
    LIBPROC = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
except OSError:
    LIBPROC = None


def group_footprints(group):
    """(pid, footprint bytes, resident bytes) of each process of process group `group`, from proc_pid_rusage."""
    if LIBPROC is None:
        return []
    pids = (ctypes.c_int * 4096)()
    size = LIBPROC.proc_listpids(2, group, pids, ctypes.sizeof(pids))  # PROC_PGRP_ONLY
    found = []
    for i in range(max(0, size) // ctypes.sizeof(ctypes.c_int)):
        if pids[i] <= 0:
            continue
        info = ctypes.create_string_buffer(256)
        if LIBPROC.proc_pid_rusage(pids[i], 0, info) != 0:  # RUSAGE_INFO_V0
            continue
        # rusage_info_v0: 16-byte uuid, then user and system time, idle and interrupt wakeups, pageins, wired size,
        # resident size, phys_footprint, ... (sys/resource.h), each 64 bits.
        resident = int.from_bytes(info.raw[16 + 6 * 8:16 + 7 * 8], "little")
        footprint = int.from_bytes(info.raw[16 + 7 * 8:16 + 8 * 8], "little")
        found.append((pids[i], footprint, resident))
    return found


def stop(process, grace):
    """Signal only the private group created for this invocation, including any waiting peer."""
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            break
        try:
            process.wait(timeout=grace)
        except subprocess.TimeoutExpired:
            pass


def run(job, binary, helper, environment, filters, extra, start, run_dir):
    if STOP.is_set():
        return None
    label = job.label
    stream = run_dir / f"events-{label}.jsonl"
    log = run_dir / f"swift-test-{label}.log"
    xunit = run_dir / f"xunit-{label}.xml"
    waits = run_dir / f"waits-{label}.jsonl"
    hang = run_dir / f"hang-{label}.json"
    cold_seed = job.target == "FabricSystemTests" and not any(Path(".tools/templates").glob("large-account-*/manifest.json"))
    default = 1200 if cold_seed else 900 if label.startswith("design") else 300
    timeout = int(os.environ.get("FABRIC_WATCHDOG_SECONDS", default))
    grace = int(os.environ.get("FABRIC_WATCHDOG_GRACE_SECONDS", 10))
    limit = float(os.environ.get("FABRIC_TEST_MEMORY_LIMIT_GB", 8)) * GB
    if timeout < 1 or grace < 1 or not 0 < limit < float("inf"):
        raise ValueError("invalid test watchdog or memory limit")
    env = dict(environment, SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED="1",
               FABRIC_PENDING_WAITS=str(waits), FABRIC_STALL_STACK_SECONDS=str(max(1, 4 * timeout // 5)),
               FABRIC_STALL_VERDICT=str(run_dir / f"stall-{label}.txt"))
    if job.locale:
        env.update(FABRIC_LOCALE=job.locale, LANG=job.locale + ".UTF-8", LC_ALL=job.locale + ".UTF-8")
    args = [*selection(job, filters), *extra, "--event-stream-output-path", str(stream), "--xunit-output", str(xunit)]
    invocation = command(job.target, binary, helper, args)
    began = progress = time.monotonic()
    size = 0
    print(f"Running {label}", flush=True)
    with log.open("wb") as output:
        process = subprocess.Popen(invocation, stdout=output, stderr=subprocess.STDOUT, env=env,
                                   start_new_session=True, pass_fds=(9,))
        try:
            while process.poll() is None and not STOP.is_set():
                try:
                    process.wait(timeout=1)
                    break
                except subprocess.TimeoutExpired:
                    pass
                if stream.exists() and (new_size := stream.stat().st_size) != size:
                    size, progress = new_size, time.monotonic()
                if any(footprint > limit for _, footprint, _ in group_footprints(process.pid)):
                    print(f"{label} exceeded the test process memory limit", file=sys.stderr)
                    os.killpg(process.pid, signal.SIGKILL)
                    break
                if time.monotonic() - progress > timeout:
                    hang.write_text(json.dumps(dict(intervalSeconds=timeout, stoppedWith="SIGTERM", journal=str(waits),
                                                    processes=len(group_footprints(process.pid)))))
                    break
        finally:
            stop(process, grace)
        status = process.wait()
    if status == 69 and ("--filter" in args or job.options) and not hang.exists():
        if not stream.exists() or not any(b'"testStarted"' in line for line in stream.open("rb")):
            return None
    elapsed = time.monotonic() - began
    print(f"{label} exited {status} in {elapsed:.1f}s" + (f" ({log})" if status else ""), flush=True)
    if status:
        for line in log.read_text(errors="replace").splitlines()[-12:]:
            print(line[:320], file=sys.stderr)
    return [label, status, stream, f"{elapsed:.3f}", xunit, hang, f"{began - start:.3f}"]


def main():
    suite, folder, coverage, *args = sys.argv[1:]
    split = args.index("--shards")
    end = args.index("--")
    filters, extra = options(args[end + 1:], suite == "report")
    jobs = list(plan(suite, args[:split], args[split + 1:end]))
    binary = Path(folder)
    run_dir = Path(os.environ["FABRIC_RUN_DIR"])
    swift = Path(subprocess.check_output(["xcrun", "--find", "swift"], text=True).strip())
    helper = swift.parent.parent / "libexec/swift/pm/swiftpm-testing-helper"
    platform = Path(subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-platform-path"], text=True).strip())
    env = dict(os.environ, DYLD_FRAMEWORK_PATH=f"{platform}/Developer/Library/Frameworks:{platform}/Developer/Library/PrivateFrameworks",
               DYLD_LIBRARY_PATH=f"{binary}:{platform}/Developer/usr/lib")
    if coverage == "1":
        env["LLVM_PROFILE_FILE"] = str(run_dir / "%m-%p.profraw")
    if not filters and suite != "targets":
        jobs = [batch for job in jobs for batch in
                (batches(job, binary, helper, env) if job.target in SPLITS and not job.include else [job])]
    width = 1 if suite in ("gui", "platform", "keychain", "report") else int(os.environ.get("FABRIC_TEST_PROCESSES", 4))
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, lambda *_: STOP.set())
    start = time.monotonic()
    with concurrent.futures.ThreadPoolExecutor(width) as pool:
        results = list(pool.map(lambda job: run(job, binary, helper, env, filters, extra, start, run_dir), jobs))
    if STOP.is_set():
        return 130
    records = [result for result in results if result]
    if not records:
        print("No tests matched", file=sys.stderr)
        return 69
    manifest = run_dir / "streams.tsv"
    manifest.write_text("".join("\t".join(map(str, row)) + "\n" for row in records))
    if coverage == "1":
        subprocess.run(["xcrun", "llvm-profdata", "merge", "-sparse", *run_dir.glob("*.profraw"),
                        "-o", run_dir / "coverage.profdata"], check=True)
    reports = Path(os.environ.get("FABRIC_TEST_REPORT_DIR", "build"))
    reports.mkdir(parents=True, exist_ok=True)
    return subprocess.call([sys.executable, "-I", SCRIPTS / "test-report.py", "--manifest", manifest,
                            "--run-seconds", str(time.monotonic() - start), "--expected-skips", SCRIPTS / "expected-skips.txt",
                            "--json", run_dir / "test-report.json", "--markdown", reports / "test-report.md"])


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"test.sh: {error}")
