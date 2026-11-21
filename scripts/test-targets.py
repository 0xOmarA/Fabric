#!/usr/bin/env python3
"""The package's test targets, one name per line (scripts/test.sh unit).

The names come from `swift package dump-package`, evaluated on a copy of Package.swift placed alone in a folder (so
SwiftPM never locks the work tree's build folder) and cached by the manifest's SHA-256 in .build/test-targets/, or
from the JSON file --graph names. Exit 0 with the names, 2 when the manifest cannot be evaluated.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile

DEFAULT_REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class ManifestError(Exception):
    """Package.swift cannot be evaluated."""


def load_dump(repo: str, graph_file: str | None, cache_dir: str) -> dict:
    """dump-package's JSON: the given file, the cached dump of this Package.swift, or a new dump (then cached)."""
    if graph_file:
        with open(graph_file, encoding='utf-8') as handle:
            return json.load(handle)
    with open(os.path.join(repo, 'Package.swift'), 'rb') as handle:
        manifest = handle.read()
    os.makedirs(cache_dir, exist_ok=True)
    cached = os.path.join(cache_dir, 'dump-%s.json' % hashlib.sha256(manifest).hexdigest())
    if os.path.exists(cached):
        with open(cached, encoding='utf-8') as handle:
            return json.load(handle)
    work = tempfile.mkdtemp(prefix='dump-', dir=cache_dir)
    try:
        with open(os.path.join(work, 'Package.swift'), 'wb') as handle:
            handle.write(manifest)
        os.makedirs(os.path.join(work, 'tmp'))
        env = dict(os.environ, TMPDIR=os.path.join(work, 'tmp'))
        result = subprocess.run(['swift', 'package', '--package-path', work, 'dump-package'], env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if result.returncode != 0:
            raise ManifestError('swift package dump-package failed: ' + result.stderr.decode('utf-8', 'replace'))
        dump = json.loads(result.stdout.decode('utf-8'))
        partial = os.path.join(work, 'dump.json')
        with open(partial, 'w', encoding='utf-8') as handle:
            json.dump(dump, handle)
        os.replace(partial, cached)
        return dump
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main(argv: list[str]) -> int:
    """Prints the test targets by name, sorted; 2 when the manifest cannot be read."""
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--repo', default=DEFAULT_REPO, help='the package root (default: this script\'s repository)')
    parser.add_argument('--graph', help='a `swift package dump-package` JSON to use instead of evaluating Package.swift')
    parser.add_argument('--cache', help='folder of cached dumps (default: <repo>/.build/test-targets)')
    parser.add_argument('--dump', action='store_true', help='print the evaluated SwiftPM graph as JSON')
    args = parser.parse_args(argv)
    repo = os.path.abspath(args.repo)
    try:
        dump = load_dump(repo, args.graph, args.cache or os.path.join(repo, '.build', 'test-targets'))
    except (ManifestError, OSError, ValueError) as error:
        sys.stderr.write('test-targets.py: %s\n' % error)
        return 2
    if args.dump:
        sys.stdout.write(json.dumps(dump) + '\n')
        return 0
    names = sorted(target['name'] for target in dump.get('targets', []) if target.get('type') == 'test')
    sys.stdout.write(''.join(name + '\n' for name in names))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
