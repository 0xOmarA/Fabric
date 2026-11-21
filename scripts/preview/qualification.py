#!/usr/bin/python3
"""Qualify a certified release using window rows on a fresh test copy of its source."""

import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import stat
import subprocess
import sys

from certificate import OBJECT_ID, Refusal, is_whole_check, read_json, require, revision, write_json


ROW = r"[A-Z][0-9A-Z]*"
PASS = re.compile(rf"PASS ({ROW}) \(.+\)")
SUMMARY = re.compile(rf"ROW ({ROW}): (\d+) passed, (\d+) failed, (\d+) without a result, of (\d+)(?:\|.*)?")
JOB_ID = r"\d{4}-\d{6}-[0-9a-f]{4}"
BUILD_JOB = re.compile(rf"^  queued build ({JOB_ID})$", re.MULTILINE)
ROW_JOB = re.compile(rf"^  row place ({JOB_ID}) after \d+ s$", re.MULTILINE)
TIME = r"\d\d:\d\d:\d\d"
GATE_TABLE = "== the gate, one line per row"
BUILD_RECEIPT = "FABRIC BUILD ARTIFACT "
FRAME_PROOF = "at every frame"
REPEATS = 11


def sha256(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def file_digest(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def bundle_digest(app):
    if app.is_symlink() or not app.is_dir():
        raise Refusal(f"{app} is not a bundle directory")
    root = app.resolve()
    digest = hashlib.sha256()

    def walk_error(error):
        raise error

    for directory, dirs, files in os.walk(app, onerror=walk_error, followlinks=False):
        for name in sorted(dirs + files):
            path = Path(directory) / name
            mode = path.lstat().st_mode
            if stat.S_ISLNK(mode):
                target = os.readlink(path)
                resolved = path.resolve()
                if os.path.isabs(target) or not resolved.is_relative_to(root):
                    raise Refusal(f"{path} links outside the bundle")
                entry = ("symlink", target)
            elif stat.S_ISREG(mode):
                entry = ("file", file_digest(path))
            elif stat.S_ISDIR(mode):
                entry = ("directory", None)
            else:
                raise Refusal(f"{path} is not a file, directory or symlink")
            digest.update(json.dumps([str(path.relative_to(app)), stat.S_IMODE(mode), *entry]).encode() + b"\n")
        dirs.sort()
    return digest.hexdigest()


def signed_bundle(app):
    """Read the release identity and verify the sealed bundle without launching it."""
    if app.is_symlink():
        raise Refusal(f"{app} is a symlink")
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if info.get("CFBundleIdentifier") != "app.fabric.mac" or "FabricTestSuite" in info:
        raise Refusal(f"{app} is not a release bundle")
    build_id = info.get("FabricBuildID")
    if not re.fullmatch(r"[0-9a-f]{32}", str(build_id)):
        raise Refusal(f"{app} has no valid FabricBuildID")

    # Verify the Apple chain of the main executable and the seal of every nested code object.
    subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict", '-R=anchor apple generic and identifier "app.fabric.mac"', str(app)],
        capture_output=True, text=True, check=True,
    )
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)],
                   capture_output=True, text=True, check=True)
    description = subprocess.run(["/usr/bin/codesign", "-dvvv", str(app)],
                                 capture_output=True, text=True, check=True).stderr
    cdhash = re.search(r"^CDHash=([0-9a-f]{40})$", description, re.MULTILINE)
    if not cdhash:
        raise Refusal(f"{app} has no code hash")
    return {"sha256": bundle_digest(app), "build_id": build_id,
            "signing": {"verified": True, "cdhash": cdhash[1]}}


def artifact(repo, commit, app):
    return {"commit": commit, "tree": revision(repo, commit, "tree"), **signed_bundle(app)}


def plan_rows(plan):
    planned = {}
    for line in plan.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        cells = [cell.strip() for cell in line.split("|", 4)]
        row = cells[0]
        if len(cells) != 5 or not re.fullmatch(ROW, row) or row in planned:
            raise Refusal(f"invalid or repeated row in plan: {line}")
        part = cells[3].removeprefix("PART:").strip() if cells[3].startswith("PART:") else ""
        planned[row] = f"{row} ({part} alone)" if part else row
    if not planned:
        raise Refusal("the row plan is empty")
    return planned


def pass_row(line):
    result = PASS.fullmatch(line)
    if not result:
        raise Refusal(f"invalid passing row result: {line}")
    return result[1]


def gate_rows(gate, plan):
    body, separator, table = gate.partition(f"\n{GATE_TABLE}\n")
    table = table.split("\n== the owner's reports", 1)[0]
    shown = [line for line in table.splitlines() if line]
    expected = [rf"{re.escape(description)}\s+PASS\s+as expected(?:\s+.*)?"
                for description in plan.values()]
    if not separator or len(shown) != len(expected) or any(
        not re.fullmatch(pattern, line) for pattern, line in zip(expected, shown)
    ):
        raise Refusal("gate summary does not show all planned rows passing, in order")
    if re.search(r"^(?:FAIL |SKIP |NOT RUN |(?:!! )?THE GATE STOPPED|[1-9]\d* surprise\(s\))", body, re.MULTILINE):
        raise Refusal("gate reports a failure, skip or surprise")
    results = [line for line in body.splitlines() if line.startswith("PASS ")]
    if [pass_row(line) for line in results] != list(plan):
        raise Refusal("gate results differ from the row plan")
    return body, results


def seconds(clock):
    hour, minute, second = map(int, clock.split(":"))
    if hour >= 24 or minute >= 60 or second >= 60:
        raise Refusal(f"invalid gate time {clock}")
    return hour * 3600 + minute * 60 + second


def within(timestamp, start, end):
    clock = datetime.fromtimestamp(timestamp).strftime("%H:%M:%S")
    return (seconds(clock) - seconds(start)) % 86400 <= (seconds(end) - seconds(start)) % 86400


def completed_job(state, job_id, kind, checkout):
    path = state / "jobs" / "done" / f"{job_id}.json"
    if not path.is_file():
        path = state / "jobs" / f"{job_id}.json"
    job = read_json(path)
    if (job["id"], job["class"], job["cwd"], job["status"], job["exit"]) != (
        job_id, kind, checkout, "done", 0
    ):
        raise Refusal(f"limiter job {job_id} was not a successful {kind} in {checkout}")
    return job


def row_job(log, row, instance, state, checkout, last_started, start, end):
    jobs = ROW_JOB.findall(log)
    if len(jobs) != 1:
        raise Refusal(f"{row} has no unique limiter row place")
    job = completed_job(state, jobs[0], "row", checkout)
    if (not job["label"].endswith(f"acceptance {row} instance {instance}")
            or not 0 < job["started"] - last_started < 86400 or not within(job["started"], start, end)):
        raise Refusal(f"{row} row job {jobs[0]} is outside its gate or ran out of order")
    return jobs[0], job["started"]


def check_reported_source(log, row, commit):
    for source in re.findall(r"(?m)^  - the copy was built from ([^\n]+)$", log):
        if source.partition(";")[0] != f"commit {commit}":
            raise Refusal(f"{row} reports a test copy from a different or unknown source: {source}")


def gate_copy(repo, identity, session, body, planned, state):
    lines = session.splitlines()
    started = re.fullmatch(rf"rows started ({TIME}) at ([0-9a-f]{{7,64}})(?: tree ([0-9a-f]{{40,64}}))? in (/.+)",
                           lines[0]) if lines else None
    ended = re.fullmatch(rf"rows ended ({TIME}) exit 0", lines[1]) if len(lines) >= 2 else None
    if not started or not ended:
        raise Refusal("gate session lacks a checkout and successful exit")
    start, ref, reported_tree, checkout = started.groups()
    commit = revision(repo, ref)
    tree = revision(repo, commit, "tree")
    if commit != identity["commit"] or tree != identity["tree"] or reported_tree not in (None, tree):
        raise Refusal("gate test copy and release commit or tree differ")

    # The runner waits for the build and refreshes the instance copy before taking a row place.
    # All later calls must reuse the same checkout and instance without building again.
    sections = re.split(r"(?m)^== ", body)
    if sections[0].strip() or len(sections) != len(planned) + 1:
        raise Refusal("gate log does not show each planned runner call")
    jobs = []
    for (row, description), section in zip(planned.items(), sections[1:]):
        header, _, output = section.partition("\n")
        label, _, command = header.partition(": ")
        argv = shlex.split(command)
        part = re.fullmatch(rf"{row} \((.+) alone\)", description)
        if part and argv and argv[0] == f"FABRIC_PARTS={row}:{part[1]}":
            argv = argv[1:]
        elif part:
            raise Refusal(f"{row} did not select the part named in the plan")
        if not (
            label.startswith(f"{description} (")
            and len(argv) >= 5 and argv[:4] == [f"{checkout}/scripts/acceptance.sh", "--only", row, "--instance"]
            and argv[4].isdigit() and set(argv[5:]) <= {"--no-build", "--keep"}
        ):
            raise Refusal(f"gate runner call differs from the plan or checkout for {row}")
        builds = BUILD_JOB.findall(output)
        passes = [line for line in output.splitlines() if line.startswith("PASS ")]
        if len(passes) != 1 or pass_row(passes[0]) != row:
            raise Refusal(f"gate results differ from the runner call for {row}")
        if not jobs:
            if "--no-build" in argv or len(builds) != 1:
                raise Refusal("the gate's first row did not build a fresh test copy")
            instance, build_id = argv[4], builds[0]
            build = completed_job(state, build_id, "build", checkout)
            command = build["cmd"]
            if (
                command[:4] != [f"{checkout}/scripts/bundle.sh", "assemble", "--suite", "gui"]
                or command[-2:] != ["--output", f"{checkout}/.build/acceptance/bundle"]
                or not 0 < build["ended"] - build["submitted"] < 86400
                or not within(build["submitted"], start, ended[1])
                or not within(build["ended"], start, ended[1])
                or not re.search(rf"queued build {build_id}\n.*?^  row place ", output, re.DOTALL | re.MULTILINE)
            ):
                raise Refusal("the first row did not record a successful fresh GUI test build before running")
            last_started = build["ended"]
        elif builds or "--no-build" not in argv or argv[4] != instance:
            raise Refusal(f"{row} did not reuse the first row's test copy")
        check_reported_source(output, row, commit)
        row_id, last_started = row_job(output, row, instance, state, checkout, last_started, start, ended[1])
        jobs.append(row_id)
    return {"commit": commit, "tree": tree, "checkout": checkout, "instance": instance,
            "build_job": build_id, "gate_jobs": jobs}, last_started


def repeat_summaries(repeats, commit, results):
    lines = repeats.splitlines()
    started = re.fullmatch(rf"at ([0-9a-f]{{7,64}}), started ({TIME})", lines[0]) if lines else None
    ended = re.fullmatch(rf"ended ({TIME})", lines[-1]) if lines else None
    if not started or not commit.startswith(started[1]) or not ended:
        raise Refusal("repeat log lacks a complete run of the chosen commit")
    required = {pass_row(line) for line in results if FRAME_PROOF in line}
    planned = set(map(pass_row, results))
    passed = []
    for line in lines[1:-1]:
        summary = SUMMARY.fullmatch(line)
        if not summary or summary[1] not in planned or summary[1] in passed:
            raise Refusal(f"invalid, repeated or unplanned repeat summary: {line}")
        if summary.groups()[1:] != (str(REPEATS), "0", "0", str(REPEATS)):
            raise Refusal(f"{summary[1]} lacks eleven additional passing runs: {line}")
        passed.append(summary[1])
    missing = sorted(required - set(passed))
    if missing:
        raise Refusal(f"missing repeat summaries for {', '.join(missing)}")
    return passed, started[2], ended[1]


def repeat_runs(summary_path, rows, state, test_copy, last_started, start, end):
    runs, jobs = {}, {}
    for row in rows:
        runs[row], jobs[row] = [], []
        for index in range(1, REPEATS + 1):
            path = summary_path.with_name(f"{summary_path.stem}-{row}-{index}.log")
            if not path.is_file():
                raise Refusal(f"{row} lacks eleven individually recorded repeat passes ({path.name} is missing)")
            log = path.read_bytes().decode()
            results = [line for line in log.splitlines() if line.startswith("PASS ")]
            if (BUILD_JOB.search(log) or len(results) != 1 or pass_row(results[0]) != row
                    or re.search(r"^(?:FAIL |SKIP |NOT RUN |[1-9]\d* surprise\(s\))", log, re.MULTILINE)):
                raise Refusal(f"invalid repeat result in {path}")
            check_reported_source(log, row, test_copy["commit"])
            row_id, last_started = row_job(log, row, test_copy["instance"], state, test_copy["checkout"],
                                          last_started, start, end)
            jobs[row].append(row_id)
            runs[row].append(results[0])
    return runs, jobs


def check_rows(plan, rows, runs, repeated):
    if not isinstance(rows, list) or [pass_row(line) for line in rows] != list(plan):
        raise Refusal("record does not contain one passing result for each planned row")
    if (
        not isinstance(runs, dict) or not isinstance(repeated, list)
        or len(repeated) != len(runs) or set(runs) != set(repeated) or set(runs) - set(plan)
    ):
        raise Refusal("per-run results do not match the repeated rows")
    for line in rows:
        row = pass_row(line)
        require_frames = FRAME_PROOF in line
        if not require_frames and row not in runs:
            continue
        entries = runs.get(row, [])
        if (
            not isinstance(entries, list)
            or len(entries) != REPEATS
            or any(pass_row(run) != row or (require_frames and FRAME_PROOF not in run) for run in entries)
        ):
            raise Refusal(f"{row} lacks eleven individually recorded repeat passes")


def split_receipt(log, prefix):
    lines = log.splitlines(keepends=True)
    receipts = [index for index, line in enumerate(lines) if line.startswith(prefix)]
    if not receipts:
        return log, None
    if len(receipts) != 1:
        raise Refusal(f"expected one {prefix.strip()} receipt")
    index = receipts[0]
    line = lines.pop(index)
    return "".join(lines), json.loads(line[len(prefix):])


def qualify(repo, commit, app, plan, gate_log, gate_session, repeat_log, build_log, limiter_state,
            *, legacy_build_log=False):
    plan = plan.read_bytes().decode()
    gate = gate_log.read_bytes().decode()
    session = gate_session.read_bytes().decode()
    repeats = repeat_log.read_bytes().decode()
    build_receipt_log = build_log.read_bytes().decode()
    build, build_receipt = split_receipt(build_receipt_log, BUILD_RECEIPT)
    planned = plan_rows(plan)
    body, results = gate_rows(gate, planned)
    identity = artifact(repo, commit, app)
    test_copy, last_started = gate_copy(repo, identity, session, body, planned, limiter_state)
    repeated, start, end = repeat_summaries(repeats, commit, results)
    runs, jobs = repeat_runs(repeat_log, repeated, limiter_state, test_copy, last_started, start, end)
    check_rows(planned, results, runs, repeated)
    test_copy["repeat_jobs"] = jobs

    expected_build = {
        f"commit:  {commit}",
        "all checks passed",
    }
    if not expected_build <= set(build.splitlines()) or not re.search(
        rf"^bundle: +app\.fabric\.mac .*build ID {identity['build_id']}$", build, re.MULTILINE
    ) or not re.search(r"^PASS bundle\.sh verify: codesign --verify --deep --strict", build, re.MULTILINE):
        raise Refusal("build log does not show a passed release inspection of this commit and build ID")
    # Archived releases predate the digest receipt. Their successful build logs name the unique
    # FabricBuildID sealed into the signed release plist. New logs also carry the digest directly.
    if build_receipt != identity and not (legacy_build_log and build_receipt is None):
        raise Refusal("build log lacks a matching receipt for the signed release artifact")
    certificate = require(repo, commit)
    frame_rows = [pass_row(line) for line in results if FRAME_PROOF in line]
    print(f"Release and test copy share {commit} (tree {identity['tree']}). "
          f"Test copy build job: {test_copy['build_job']}.", flush=True)
    print(f"Window rows: {len(results)}/{len(planned)} passed. "
          f"Eleven additional passes each for {len(repeated)} rows. "
          f"At every frame: {', '.join(frame_rows) or 'none'}.", flush=True)
    return {
        "version": 2,
        "artifact": identity,
        "test_copy": test_copy,
        "whole_check": certificate,
        "row_plan": plan,
        "rows": results,
        "repeated": repeated,
        "repeat_runs": runs,
        "logs": {"build": sha256(build_receipt_log), "gate": sha256(gate), "gate_session": sha256(session),
                 "repeats": sha256(repeats)},
    }


def verify(app, record_path, repo=None):
    record = read_json(record_path)
    identity = record["artifact"]
    if record["version"] != 2 or any(not OBJECT_ID.fullmatch(identity[field]) for field in ("commit", "tree")):
        raise Refusal("invalid qualification version or commit and tree")
    check_rows(plan_rows(record["row_plan"]), record["rows"], record["repeat_runs"], record["repeated"])
    test_copy = record["test_copy"]
    if any(test_copy.get(field) != identity[field] for field in ("commit", "tree")):
        raise Refusal("gate test copy and release commit or tree differ")
    gate_jobs, repeat_jobs = test_copy["gate_jobs"], test_copy["repeat_jobs"]
    if (not Path(test_copy["checkout"]).is_absolute() or not test_copy["instance"].isdigit()
            or not isinstance(gate_jobs, list) or len(gate_jobs) != len(record["rows"])
            or set(repeat_jobs) != set(record["repeated"])
            or any(not isinstance(jobs, list) or len(jobs) != REPEATS for jobs in repeat_jobs.values())):
        raise Refusal("incomplete test copy evidence")
    jobs = [test_copy["build_job"], *gate_jobs, *(job for row in repeat_jobs.values() for job in row)]
    if len(set(jobs)) != len(jobs) or any(not re.fullmatch(JOB_ID, job) for job in jobs):
        raise Refusal("missing or repeated test copy job IDs")
    certificate = record["whole_check"]
    green = isinstance(certificate, dict) and set(certificate) == {"green"} and OBJECT_ID.fullmatch(certificate["green"])
    if not green and not is_whole_check(certificate, identity["commit"], identity["tree"]):
        raise Refusal("record lacks whole-check certification for its commit and tree")
    logs = record["logs"]
    if set(logs) != {"build", "gate", "gate_session", "repeats"} or any(
        not re.fullmatch(r"[0-9a-f]{64}", digest) for digest in logs.values()
    ):
        raise Refusal("record lacks log digests")
    if repo is not None:
        require(repo, identity["commit"])
        if identity["tree"] != revision(repo, identity["commit"], "tree"):
            raise Refusal("the record's tree is not the commit's tree")
    if {key: identity[key] for key in ("sha256", "signing", "build_id")} != signed_bundle(app):
        raise Refusal("bundle digest, build ID or signature differs from the qualification record")
    return record


def require_vacant(destination):
    if os.path.lexists(destination):
        raise Refusal(f"{destination} already exists")


def incoming_path(destination):
    return destination.parent / f".{destination.name}.incoming"


def publish(destination, repo=None):
    """Publish only a verified staged app. The staged path is specific to the final app name."""
    incoming = incoming_path(destination)
    require_vacant(destination)
    if incoming.is_symlink() or not incoming.is_dir():
        raise Refusal(f"{incoming} is not a staging directory")
    app = incoming / "Fabric.app"
    verify(app, incoming / "qualification.json", repo)
    require_vacant(destination)
    app.rename(destination)


def copy(app, record, destination, repo):
    require_vacant(destination)
    incoming = incoming_path(destination)
    require_vacant(incoming)
    verify(app, record, repo)
    incoming.mkdir(mode=0o700)
    shipped = incoming / "qualification.json"
    shutil.copyfile(record, shipped)
    shutil.copytree(app, incoming / "Fabric.app", symlinks=True)
    publish(destination, repo)
    shipped.unlink()
    incoming.rmdir()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path.cwd())
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("seal-build", "qualify", "verify", "copy", "publish"):
        command = commands.add_parser(name)
        if name != "publish":
            command.add_argument("--app", type=Path, required=True)
        if name in ("seal-build", "qualify"):
            command.add_argument("--commit", required=True)
        if name in ("qualify", "verify", "copy"):
            command.add_argument("--record", required=True, type=Path)
        if name in ("copy", "publish"):
            command.add_argument("--destination", type=Path, required=True)
        if name == "qualify":
            for option in ("plan", "gate-log", "gate-session", "repeat-log", "build-log"):
                command.add_argument(f"--{option}", type=Path, required=True)
            command.add_argument("--limiter-state", type=Path,
                                 help="archived limiter job records (default: REPO/.tools/testq/state)")
            command.add_argument("--legacy-build-log", action="store_true",
                                 help="allow a pre-receipt release log with a matching signed build ID")
    args = parser.parse_args()
    try:
        if args.command == "publish":
            publish(args.destination)
        elif args.command == "copy":
            copy(args.app, args.record, args.destination, args.repo)
        elif args.command == "verify":
            verify(args.app, args.record, args.repo)
        else:
            commit = revision(args.repo, args.commit)
            if args.command == "seal-build":
                require(args.repo, commit)
                print(BUILD_RECEIPT + json.dumps(artifact(args.repo, commit, args.app), sort_keys=True))
            else:
                state = args.limiter_state or args.repo / ".tools/testq/state"
                record = qualify(args.repo, commit, args.app, args.plan, args.gate_log, args.gate_session,
                                 args.repeat_log, args.build_log, state, legacy_build_log=args.legacy_build_log)
                write_json(args.record, record)
                print(f"Qualified {commit}: {args.record}")
    except (OSError, ValueError, subprocess.CalledProcessError, AttributeError, KeyError, TypeError) as error:
        print(f"qualification: {error}", file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr.rstrip(), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
