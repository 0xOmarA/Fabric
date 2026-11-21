#!/usr/bin/python3
"""Require the green ref, or an exact manual whole-check certificate until green exists."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


OBJECT_ID = re.compile(r"(?:[0-9a-f]{40}|[0-9a-f]{64})")


class Refusal(ValueError):
    pass


def git(repo, *args, check=True):
    return subprocess.run(
        ["git", "--no-replace-objects", "-C", str(repo), *args],
        capture_output=True, text=True, check=check,
    )


def revision(repo, ref, kind="commit"):
    return git(repo, "rev-parse", "--verify", "--end-of-options", f"{ref}^{{{kind}}}").stdout.strip()


def certificate_path(repo):
    common = git(repo, "rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip()
    return Path(common).parent / ".build" / "preview-whole-check.json"


def write_json(path, record):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as output:
        temporary = Path(output.name)
        try:
            json.dump(record, output, indent=2, sort_keys=True)
            output.write("\n")
            output.flush()
            os.fsync(output.fileno())
            os.replace(temporary, path)
        finally:
            temporary.unlink(missing_ok=True)


def read_json(path):
    record = json.loads(path.read_text())
    if not isinstance(record, dict):
        raise Refusal(f"{path} must hold a JSON object")
    return record


def is_whole_check(record, commit, tree):
    return (
        isinstance(record, dict)
        and record.get("version") == 1
        and record.get("whole_check") == "passed"
        and record.get("commit") == commit
        and record.get("tree") == tree
        and re.fullmatch(r"[0-9a-f]{64}", str(record.get("report_sha256"))) is not None
    )


def certify(repo, ref, evidence):
    """Record the lead's explicit attestation, with a digest of the whole-check report."""
    commit = revision(repo, ref)
    report = evidence.read_bytes()
    if not report.strip():
        raise Refusal("the whole-check report is empty")
    path = certificate_path(repo)
    write_json(path, {
        "version": 1,
        "whole_check": "passed",
        "commit": commit,
        "tree": revision(repo, commit, "tree"),
        "report_sha256": hashlib.sha256(report).hexdigest(),
    })
    return path


def require(repo, commit):
    if not OBJECT_ID.fullmatch(commit) or revision(repo, commit) != commit:
        raise Refusal("certification requires the full commit ID")
    green = "refs/heads/green"
    status = git(repo, "show-ref", "--exists", green, check=False).returncode
    if status == 0:
        checkpoint = revision(repo, green)
        ancestor = git(repo, "merge-base", "--is-ancestor", commit, checkpoint, check=False)
        if ancestor.returncode != 0:
            raise Refusal(f"{commit} is outside green ({checkpoint}) or ancestry could not be verified")
        return {"green": checkpoint}
    if status != 2:
        raise Refusal("could not determine whether refs/heads/green exists")

    path = certificate_path(repo)
    if not path.is_file():
        raise Refusal(f"green does not exist and no whole-check certificate exists at {path}")
    certificate = read_json(path)
    if not is_whole_check(certificate, commit, revision(repo, commit, "tree")):
        raise Refusal(f"whole-check certificate does not certify {commit}")
    return certificate


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path.cwd())
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("require", "certify"):
        command = commands.add_parser(name)
        command.add_argument("--commit", required=True)
        if name == "certify":
            command.add_argument("--passed-whole-check", required=True, type=Path,
                                 help="attest that this report records a passed whole check of --commit")
    args = parser.parse_args()
    try:
        if args.command == "certify":
            print(certify(args.repo, args.commit, args.passed_whole_check))
        else:
            require(args.repo, args.commit)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"certificate: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
