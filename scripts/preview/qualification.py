#!/usr/bin/python3
"""Bind passed window rows to a certified release bundle and verify before publishing a copy."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys

from certificate import OBJECT_ID, Refusal, is_whole_check, read_json, require, revision, write_json


ROW = r"[A-Z][0-9A-Z]*"
PASS = re.compile(rf"PASS ({ROW}) \(.+\)")
SUMMARY = re.compile(rf"ROW ({ROW}): (\d+) passed, (\d+) failed, (\d+) without a result, of (\d+)(?:\|.*)?")
RUN = re.compile(rf"RUN ({ROW}) (\d+) (PASS {ROW} \(.+\))")
GATE_TABLE = "== the gate, one line per row"
BUILD_RECEIPT = "FABRIC BUILD ARTIFACT "
GATE_RECEIPT = "FABRIC GATE ARTIFACT "
REPEAT_RECEIPT = "FABRIC REPEAT ARTIFACT "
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
    return results


def repeat_summaries(repeats, commit, results):
    lines = repeats.splitlines()
    started = re.fullmatch(r"at ([0-9a-f]{7,64}), started \d\d:\d\d:\d\d", lines[0]) if lines else None
    if not started or not commit.startswith(started[1]) or not re.fullmatch(r"ended \d\d:\d\d:\d\d", lines[-1]):
        raise Refusal("repeat log lacks a complete run of the chosen commit")
    required = {pass_row(line) for line in results if FRAME_PROOF in line}
    planned = set(map(pass_row, results))
    passed = []
    for line in lines[1:-1]:
        if RUN.fullmatch(line):
            continue
        summary = SUMMARY.fullmatch(line)
        if not summary or summary[1] not in planned or summary[1] in passed:
            raise Refusal(f"invalid, repeated or unplanned repeat summary: {line}")
        if summary.groups()[1:] != (str(REPEATS), "0", "0", str(REPEATS)):
            raise Refusal(f"{summary[1]} lacks eleven additional passing runs: {line}")
        passed.append(summary[1])
    missing = sorted(required - set(passed))
    if missing:
        raise Refusal(f"missing repeat summaries for {', '.join(missing)}")
    return passed


def repeat_runs(repeats):
    runs = {}
    for line in repeats.splitlines():
        match = RUN.fullmatch(line)
        if match:
            row, index, result = match.groups()
            entries = runs.setdefault(row, [])
            if index != str(len(entries) + 1) or pass_row(result) != row:
                raise Refusal(f"invalid or out-of-order repeat result: {line}")
            entries.append(result)
    return runs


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
    if prefix != BUILD_RECEIPT and index != len(lines) - 1:
        raise Refusal(f"{prefix.strip()} must follow the complete log")
    line = lines.pop(index)
    return "".join(lines), json.loads(line[len(prefix):])


def qualify(repo, commit, app, plan, gate_log, repeat_log, build_log):
    plan = plan.read_bytes().decode()
    gate, gate_receipt = split_receipt(gate_log.read_bytes().decode(), GATE_RECEIPT)
    repeats, repeats_receipt = split_receipt(repeat_log.read_bytes().decode(), REPEAT_RECEIPT)
    build, build_receipt = split_receipt(build_log.read_bytes().decode(), BUILD_RECEIPT)
    planned = plan_rows(plan)
    results = gate_rows(gate, planned)
    repeated = repeat_summaries(repeats, commit, results)
    frame_rows = [pass_row(line) for line in results if FRAME_PROOF in line]
    print(f"Window log: {len(results)}/{len(planned)} passed. "
          f"Repeat log: {len(repeated)} rows report {REPEATS} extra passes. "
          f"At every frame: {', '.join(frame_rows) or 'none'}.", flush=True)

    identity = artifact(repo, commit, app)
    expected_build = {
        f"commit:  {commit}",
        "all checks passed",
    }
    if not expected_build <= set(build.splitlines()) or not re.search(
        rf"^bundle: +app\.fabric\.mac .*build ID {identity['build_id']}$", build, re.MULTILINE
    ) or not re.search(r"^PASS bundle\.sh verify: codesign --verify --deep --strict", build, re.MULTILINE):
        raise Refusal("build log does not show a passed release inspection of this commit and build ID")
    print(f"Release log and signed bundle agree on commit {commit} and build ID {identity['build_id']}. "
          f"Tree {identity['tree']}. Bundle SHA-256 {identity['sha256']}.",
          flush=True)

    problems = []
    try:
        certificate = require(repo, commit)
    except Refusal as error:
        problems.append(str(error))
    if build_receipt != identity:
        problems.append("build log lacks a matching artifact receipt")
    for name, receipt, body in (("window gate", gate_receipt, gate), ("repeats", repeats_receipt, repeats)):
        if receipt != {"artifact": identity, "plan_sha256": sha256(plan), "log_sha256": sha256(body)}:
            problems.append(f"{name} log does not bind its results to the exact release artifact and plan")
    if problems:
        raise Refusal("\n".join(problems))

    runs = repeat_runs(repeats)
    check_rows(planned, results, runs, repeated)
    return {
        "version": 1,
        "artifact": identity,
        "whole_check": certificate,
        "row_plan": plan,
        "rows": results,
        "repeated": repeated,
        "repeat_runs": runs,
        "logs": {"build": sha256(build), "gate": sha256(gate), "repeats": sha256(repeats)},
    }


def verify(app, record_path, repo=None):
    record = read_json(record_path)
    identity = record["artifact"]
    if record["version"] != 1 or any(not OBJECT_ID.fullmatch(identity[field]) for field in ("commit", "tree")):
        raise Refusal("invalid qualification version or commit and tree")
    check_rows(plan_rows(record["row_plan"]), record["rows"], record["repeat_runs"], record["repeated"])
    certificate = record["whole_check"]
    green = isinstance(certificate, dict) and set(certificate) == {"green"} and OBJECT_ID.fullmatch(certificate["green"])
    if not green and not is_whole_check(certificate, identity["commit"], identity["tree"]):
        raise Refusal("record lacks whole-check certification for its commit and tree")
    logs = record["logs"]
    if set(logs) != {"build", "gate", "repeats"} or any(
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
            for option in ("plan", "gate-log", "repeat-log", "build-log"):
                command.add_argument(f"--{option}", type=Path, required=True)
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
                record = qualify(args.repo, commit, args.app, args.plan, args.gate_log, args.repeat_log, args.build_log)
                write_json(args.record, record)
                print(f"Qualified {commit}: {args.record}")
    except (OSError, ValueError, subprocess.CalledProcessError, KeyError, TypeError) as error:
        print(f"qualification: {error}", file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr.rstrip(), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
