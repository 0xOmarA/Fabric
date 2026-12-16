"""Read the package SwiftPM actually builds, including computed target dependencies."""

import json
import subprocess
from pathlib import Path
from typing import Set


def read(source: Path) -> dict:
    return json.loads(subprocess.check_output(
        ["/usr/bin/xcrun", "swift", "package", "--package-path", str(source), "dump-package"], timeout=120))


def dependencies(package: dict, product: str) -> Set[str]:
    graph = {t["name"]: t["dependencies"] for t in package["targets"]}
    pending = [product]
    found = set()
    while pending:
        name = pending.pop()
        if name not in found:
            found.add(name)
            for edge in graph[name]:
                pending.append((edge.get("target") or edge["byName"])[0])
    found.remove(product)
    return found
