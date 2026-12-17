"""Compare the two test interpreters' installed packages with their reviewed, hash-locked dependencies."""

import json
import re
from pathlib import Path
from typing import Set

import kit
from kit import Row, row


def pins(path: Path) -> Set[str]:
    return set(re.findall(r"^([\w.-]+==[^\s;]+)", path.read_text(), re.MULTILINE))


def check_environment(t: Row, python: Path, folder: str, allowed: Set[str]) -> None:
    roots = kit.REPO / folder / "requirements.in"
    names = set(re.findall(r"^([\w.-]+)(?:\[.*?\])?==", roots.read_text(), re.MULTILINE))
    t.check(names == allowed, f"{folder} direct dependencies {sorted(names)}")
    # Use the same isolated interpreter as the peers. Build tools have their own environments.
    inspect = ("import importlib.metadata as m, json; "
               "print(json.dumps([d.name + '==' + d.version for d in m.distributions()]))")
    packages = json.loads(kit.run([str(python), "-I", "-c", inspect]).stdout)
    installed = {re.sub(r"[-_.]+", "-", name.lower()) + "==" + version
                 for name, version in (item.split("==", 1) for item in packages)}
    expected = pins(roots.with_suffix(".lock"))
    t.check(installed == expected and len(packages) == len(expected),
            f"{folder} has {len(packages)} packages, {len(expected)} pinned, "
            f"missing {sorted(expected - installed)}, unexpected {sorted(installed - expected)}")


@row("K4", "Test peers run with their pinned dependencies")
def k4(t: Row) -> None:
    check_environment(t, kit.TOOLS / "venv/bin/python", "Tests/Peers",
                      {"matrix-nio", "vodozemac", "aiortc", "mcp", "pyyaml"})
    if kit.SYNAPSE_PYTHON.exists():
        check_environment(t, kit.SYNAPSE_PYTHON, "scripts/synapse",
                          {"matrix-synapse", "pixeltable-pgserver", "psycopg2-binary"})
    else:
        t.note("Synapse is not installed")
