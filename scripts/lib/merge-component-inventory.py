#!/usr/bin/env python3
"""Merge component inventory entries by name, or register the driver for this clone."""

import json
from pathlib import Path
import shlex
import subprocess
import sys


MISSING = object()
PYTHON = "/usr/bin/python3"


class Conflict(ValueError):
    """The sides disagree on the same inventory data."""


def load(path):
    text = Path(path).read_text(encoding="utf-8")
    entries = json.loads(text) if text.strip() else []
    if not isinstance(entries, list):
        raise ValueError("expected a list of inventory entries")
    result = {}
    for entry in entries:
        name = entry.get("name") if isinstance(entry, dict) else None
        if not isinstance(name, str) or not name or name in result:
            raise ValueError("expected one entry per nonempty component name")
        result[name] = entry
    return result


def picks(base, ours, theirs):
    if ours == theirs or theirs == base:
        return ours
    if ours == base:
        return theirs
    raise Conflict("both sides changed the value")


def keys(ours, theirs):
    return dict.fromkeys((*ours, *theirs))


def merge_owners(base, ours, theirs):
    base, ours, theirs = ([] if side is MISSING else side for side in (base, ours, theirs))
    if any(not isinstance(side, list) or any(not isinstance(owner, str) for owner in side)
           for side in (base, ours, theirs)):
        raise Conflict("owners must be lists of paths")
    removed = set(base) - (set(ours) & set(theirs))
    kept = [owner for owner in keys(ours, theirs) if owner not in removed]
    return sorted(kept) if ours == sorted(ours) and theirs == sorted(theirs) else kept


def merge_callers(base, ours, theirs):
    base, ours, theirs = ({} if side is MISSING else side for side in (base, ours, theirs))
    if any(not isinstance(side, dict) or any(type(count) is not int or count < 1 for count in side.values())
           for side in (base, ours, theirs)):
        raise Conflict("callers must map paths to positive counts")
    result = {}
    for path in keys(ours, theirs):
        before, left, right = (side.get(path, 0) for side in (base, ours, theirs))
        try:
            count = picks(before, left, right)
        except Conflict:
            count = left + right - before
        if count < 0:
            raise Conflict(f"incompatible caller counts for {path}")
        if count:
            result[path] = count
    return dict(sorted(result.items())) if list(ours) == sorted(ours) and list(theirs) == sorted(theirs) else result


def merge_entry(base, ours, theirs):
    # Both sides changed an existing entry. Keep independent field edits and
    # reconcile the two inventory fields with domain-specific merge rules.
    if any(side is MISSING for side in (base, ours, theirs)):
        raise Conflict("different additions or a deletion against an edit")
    merged = {}
    for key in keys(ours, theirs):
        values = [side.get(key, MISSING) for side in (base, ours, theirs)]
        try:
            value = picks(*values)
        except Conflict as error:
            if key == "owners":
                value = merge_owners(*values)
            elif key == "callers":
                value = merge_callers(*values)
            else:
                raise Conflict(f"{key}: {error}") from error
        if value is not MISSING:
            merged[key] = value
    return merged


def merge(base, ours, theirs):
    result = []
    for name in keys(ours, theirs):
        values = [side.get(name, MISSING) for side in (base, ours, theirs)]
        try:
            entry = picks(*values)
        except Conflict:
            try:
                entry = merge_entry(*values)
            except Conflict as error:
                raise Conflict(f"{name}: {error}") from error
        if entry is not MISSING:
            result.append(entry)
    return result


def main(args):
    if args == ["--install"]:
        driver = Path(__file__).resolve()
        command = shlex.join((PYTHON, str(driver), "%O", "%A", "%B"))
        subprocess.run(("git", "-C", str(driver.parents[2]), "config", "--local",
                        "merge.component-inventory.driver", command), check=True)
        return 0
    if len(args) != 3:
        print("usage: merge-component-inventory.py BASE OURS THEIRS | --install", file=sys.stderr)
        return 2
    try:
        result = merge(*(load(path) for path in args))
        Path(args[1]).write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    except (ValueError, OSError) as error:
        print(f"component inventory: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
