#!/usr/bin/env python3
"""Changed files to the test targets they affect (docs/TESTING.md section 6; run-17 package E-AFFECTED).

`scripts/test.sh affected [--base REF]` runs what this prints; verifiers read its JSON. Standard library only, so it
runs under the system python (`/usr/bin/python3 -I`) as well as the venv one.

Inputs:
- the changed paths: `git diff --name-only` against the merge base of HEAD and the base (default `develop`), plus
  uncommitted and untracked files, or the paths given with --paths / --paths-from;
- the target graph of `swift package dump-package`, evaluated on a copy of Package.swift placed alone in a folder (so
  SwiftPM never locks the work tree's build folder) and cached by the manifest's SHA-256 in .build/affected/, or the
  dump given with --graph;
- scripts/test-runtime-edges.txt: what the graph does not show. A test target that launches a built executable depends
  on it at run time; a test that reads a repository file (a peer, a fixture, a script) depends on that path;
- scripts/area-map.json: the area folders of the big test targets and the production modules each is the primary test
  of, so a change narrows those targets to the areas it concerns.

Path to selection, first rule that applies:
- wide: Package.swift, Package.resolved, scripts/test.sh, scripts/lint.sh, Sources/FabricTest*/ and Sources/FabricCore/
  change what every test runs on. They are reported as wide, never expanded through the graph: the caller applies the
  tier rule (docs/TESTING.md section 6). Only their own tests are selected (the module's own test target, the areas and
  edges that name the path; FabricToolingTests for the scripts and the manifest).
- docs: docs/** and Markdown outside Sources/ and Tests/ run lint only.
- source: Sources/<T>/ selects the test targets in the reverse dependency closure of T (graph plus runtime edges). An
  area-mapped target runs only the areas whose modules the change touches; a module's own test target runs whole when
  none of its areas does. An area-mapped target that the graph reaches but no area matches is reported as narrowed out
  (cross-area effects are the daily health run's).
- test: a file of a test target selects the target, or for an area-mapped one the file's area. A changed file without
  tests of its own (support code) selects the whole target.
- path edges of scripts/test-runtime-edges.txt add their targets to any path they cover; a path covered only by them
  maps to them.
- scripts/**: FabricToolingTests; lint inputs (scripts/lint/, allow/, debt/, scripts/*.txt) also run lint.
- anything else is unknown and means everything (fail safe).

Output (--format json, the default): the tier (none, docs-only, normal, wide-only, mixed, everything), the wide and
unknown paths, whether lint runs, the selected targets with their areas and reasons, the targets reported as not run,
and per suite of scripts/test.sh the one --filter pattern that narrows it. --per-path adds each path's own mapping.
--format shell prints one line per fact for scripts/test.sh.
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_REPO = os.path.dirname(SCRIPT_DIR)

# Paths that change what every test runs on (docs/TESTING.md section 6).
WIDE_FILES = {'Package.swift', 'Package.resolved', 'scripts/test.sh', 'scripts/lint.sh'}
WIDE_MODULE = re.compile(r'^(FabricTest[^/]*|FabricCore)$')

# scripts/lint.sh and what it reads: a change to them runs lint.
LINT_INPUT = re.compile(r'^scripts/(lint\.sh$|lint/|allow/|debt/|[^/]+\.txt$)')

# The scripts/test.sh suite that runs a test target; every other test target runs in `unit`. FabricToolingTests holds
# a test that checks this table against run_suite in scripts/test.sh.
SUITES = {
    'FabricIntegrationTests': 'integration',
    'FabricInteropTests': 'interop',
    'FabricSystemTests': 'system',
    'FabricUITests': 'ui',
    'FabricAppRoleTests': 'ui',
    'FabricDesignTests': 'design',
}

# Test targets no suite of `all` runs: they are reported as not run, never selected.
NOT_RUN = {'FabricPlatformChecks': 'opt-in platform suite (scripts/test.sh platform --opt-in)'}

# The suites of scripts/test.sh in the order `all` runs them (design last: it is not part of `all`).
SUITE_ORDER = ['unit', 'integration', 'interop', 'calls', 'system', 'ui', 'locale', 'design']

# Tests that `unit`, `interop` and the other suites leave to `calls` and `locale` (CALLS_SUITES and WireBytes in
# scripts/test.sh): a selected target holding them also gets those suites.
CALLS_DECLARATION = re.compile(r'\b(?:struct|class|enum|actor|extension)\s+\w*CallsTests\b')
WIRE_BYTES = re.compile(r'\b(?:struct|class|enum|actor|extension|func)\s+\w*WireBytes')
TEST_MARK = re.compile(r'@Test\b')

# Edge targets that are not test targets.
SPECIAL_TOKENS = {'lint', 'none', 'not-run'}


class AffectedError(Exception):
    """A failure that ends the run with a message and exit status 2."""


def git(repo, *args):
    """git on the work tree alone, whatever GIT_DIR or GIT_INDEX_FILE the caller set, without optional locks."""
    env = {k: v for k, v in os.environ.items() if k not in ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE')}
    result = subprocess.run(['git', '--no-optional-locks', '-C', repo] + list(args), env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode != 0:
        raise AffectedError('git %s failed: %s' % (' '.join(args), result.stderr.decode('utf-8', 'replace').strip()))
    return result.stdout.decode('utf-8', 'surrogateescape')


def changed_paths(repo, base):
    """Paths that differ from the merge base of HEAD and `base`: committed, staged, unstaged and untracked."""
    merge_base = git(repo, 'merge-base', 'HEAD', base).strip()
    diff = git(repo, 'diff', '--name-only', '--no-renames', '-z', merge_base)
    untracked = git(repo, 'ls-files', '-z', '--others', '--exclude-standard')
    paths = {p for p in (diff + untracked).split('\0') if p}
    return merge_base, sorted(paths)


def load_graph(repo, graph_file, cache_dir):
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
            raise AffectedError('swift package dump-package failed: ' + result.stderr.decode('utf-8', 'replace'))
        dump = json.loads(result.stdout.decode('utf-8'))
        partial = os.path.join(work, 'dump.json')
        with open(partial, 'w', encoding='utf-8') as handle:
            json.dump(dump, handle)
        os.replace(partial, cached)
        return dump
    finally:
        shutil.rmtree(work, ignore_errors=True)


class Graph:
    """The package's targets: kind, folder and direct dependencies, plus the runtime edges added as dependencies."""

    def __init__(self, dump):
        self.kind = {}
        self.folder = {}
        self.deps = {}
        for target in dump.get('targets', []):
            name = target['name']
            kind = target['type']
            self.kind[name] = kind
            default = 'Tests/' if kind == 'test' else 'Sources/'
            self.folder[name] = (target.get('path') or default + name).rstrip('/')
            names = []
            for dependency in target.get('dependencies', []):
                for value in dependency.values():
                    if isinstance(value, list) and value and isinstance(value[0], str):
                        names.append(value[0])
            self.deps[name] = set(names)
        self._dependents = None

    def tests(self):
        """The test targets."""
        return sorted(n for n, k in self.kind.items() if k == 'test')

    def add_edge(self, test_target, source):
        """A test target that depends on `source` at run time."""
        self.deps.setdefault(test_target, set()).add(source)
        self._dependents = None

    def reverse_closure(self, module):
        """`module` and every target that depends on it, directly or through others."""
        if self._dependents is None:
            self._dependents = {}
            for name, deps in self.deps.items():
                for dep in deps:
                    self._dependents.setdefault(dep, set()).add(name)
        seen = set()
        stack = [module]
        while stack:
            node = stack.pop()
            if node in seen:
                continue
            seen.add(node)
            stack.extend(self._dependents.get(node, ()))
        return seen

    def test_target_of(self, path):
        """The test target whose folder holds `path` (the longest folder wins), or None."""
        best = None
        for name in self.tests():
            folder = self.folder[name] + '/'
            if path.startswith(folder) and (best is None or len(folder) > len(self.folder[best]) + 1):
                best = name
        return best

    def source_target_of(self, path):
        """The non-test target whose folder holds `path`, or None."""
        for name, kind in self.kind.items():
            if kind != 'test' and path.startswith(self.folder[name] + '/'):
                return name
        return None


class AreaMap:
    """scripts/area-map.json: area folders of the big targets and the modules (or Module/Folder) each tests."""

    def __init__(self, data, graph):
        self.targets = {}
        for target, entry in data.get('targets', {}).items():
            if graph.kind.get(target) != 'test':
                raise AffectedError('scripts/area-map.json names %s, which is not a test target' % target)
            areas = {}
            for area, modules in entry.get('areas', {}).items():
                for module in modules:
                    if module.split('/')[0] not in graph.kind:
                        raise AffectedError('scripts/area-map.json: %s/%s names %s, which is not a target'
                                            % (target, area, module))
                areas[area] = list(modules)
            self.targets[target] = areas

    def has(self, target):
        """True when the target is narrowed by areas."""
        return target in self.targets

    def area_of(self, graph, target, path):
        """The area of a path inside an area-mapped target: its first folder, `(root)` for the target's own files,
        None for a folder the map does not list."""
        rest = path[len(graph.folder[target]) + 1:]
        if '/' not in rest:
            return '(root)'
        area = rest.split('/')[0]
        return area if area in self.targets[target] else None

    def areas_for_source(self, target, source_path):
        """The areas of `target` one of whose modules (`Module` or `Module/Folder`) holds `source_path`."""
        hits = set()
        for area, modules in self.targets.get(target, {}).items():
            for module in modules:
                folder = 'Sources/%s/' % module.rstrip('/')
                # A changed folder (an `@Module` edge token) covers the areas of every folder inside it.
                if source_path.startswith(folder) or (source_path.endswith('/') and folder.startswith(source_path)):
                    hits.add(area)
        return hits


class Edges:
    """scripts/test-runtime-edges.txt: `SOURCE -> TOKEN... # reason`. SOURCE is a target name or a repository path (a
    folder ends with /). TOKEN is a test target, a test target's area (`Target/Area`), `@Module` or `@Module/Folder`
    (what a change of that source folder selects, never wide), `lint`, `not-run` or `none`."""

    def __init__(self, text, graph, areas):
        self.modules = {}
        self.paths = []
        for number, raw in enumerate(text.splitlines(), 1):
            line = raw.strip()
            if not line or line.startswith('#'):
                continue
            body, _, reason = line.partition('#')
            if not reason.strip():
                raise AffectedError('scripts/test-runtime-edges.txt:%d has no reason (`# why`)' % number)
            source, arrow, tokens = body.partition('->')
            source = source.strip()
            tokens = tokens.split()
            if not arrow or not source or not tokens:
                raise AffectedError('scripts/test-runtime-edges.txt:%d is not `SOURCE -> TOKEN... # reason`' % number)
            for token in tokens:
                self._validate(token, number, graph, areas)
            if '/' in source or '.' in source:
                self.paths.append((source, tokens))
            elif graph.kind.get(source) in ('regular', 'executable'):
                for token in tokens:
                    if token.startswith('@') or token in SPECIAL_TOKENS or '/' in token:
                        raise AffectedError('scripts/test-runtime-edges.txt:%d: a target edge names whole test targets'
                                            % number)
                    self.modules.setdefault(source, []).append(token)
            else:
                raise AffectedError('scripts/test-runtime-edges.txt:%d: %s is neither a path nor a source target'
                                    % (number, source))

    @staticmethod
    def _validate(token, number, graph, areas):
        """Refuses a token that names no test target, area or source target, so a stale edge fails loudly."""
        if token in SPECIAL_TOKENS:
            return
        if token.startswith('@'):
            if token[1:].split('/')[0] not in graph.kind or graph.kind[token[1:].split('/')[0]] == 'test':
                raise AffectedError('scripts/test-runtime-edges.txt:%d: %s names no source target' % (number, token))
            return
        target, _, area = token.partition('/')
        if graph.kind.get(target) != 'test':
            raise AffectedError('scripts/test-runtime-edges.txt:%d: %s is not a test target' % (number, target))
        if area and area not in areas.targets.get(target, {}):
            raise AffectedError('scripts/test-runtime-edges.txt:%d: %s has no area %s in scripts/area-map.json'
                                % (number, target, area))

    def for_path(self, path):
        """The tokens of every path edge covering `path`."""
        tokens = []
        for source, values in self.paths:
            if path == source or (source.endswith('/') and path.startswith(source)):
                tokens.extend(values)
        return tokens


class Selection:
    """Selected test targets: target -> None for the whole target, or the set of its areas; with reasons."""

    # Reasons kept per target: the first few explain a selection; a diff of thousands of files would list them all.
    REASONS_KEPT = 5

    def __init__(self):
        self.targets = {}
        self.reasons = {}
        self.reason_count = {}
        self.not_run = {}
        self.narrowed_out = {}

    def add(self, target, area, reason):
        """Selects a whole target (area None) or one of its areas; a whole target absorbs its areas."""
        if target in NOT_RUN:
            self.not_run.setdefault(target, NOT_RUN[target])
            return
        if area is None:
            self.targets[target] = None
        elif self.targets.get(target, set()) is not None:
            self.targets.setdefault(target, set()).add(area)
        reasons = self.reasons.setdefault(target, {})
        if reason not in reasons:
            self.reason_count[target] = self.reason_count.get(target, 0) + 1
            if len(reasons) < self.REASONS_KEPT:
                reasons[reason] = True

    def merge(self, other):
        """Adds everything another selection holds."""
        for target, areas in other.targets.items():
            if areas is None:
                self.targets[target] = None
            elif self.targets.get(target, set()) is not None:
                self.targets.setdefault(target, set()).update(areas)
            reasons = self.reasons.setdefault(target, {})
            for reason in other.reasons.get(target, {}):
                if reason not in reasons and len(reasons) < self.REASONS_KEPT:
                    reasons[reason] = True
            self.reason_count[target] = self.reason_count.get(target, 0) + other.reason_count.get(target, 0)
        for key, value in other.not_run.items():
            self.not_run.setdefault(key, value)
        for key, value in other.narrowed_out.items():
            self.narrowed_out.setdefault(key, []).extend(value)

    def reasons_of(self, target):
        """The kept reasons of a target, with a count of the others."""
        kept = list(self.reasons.get(target, {}))
        rest = self.reason_count.get(target, 0) - len(kept)
        return kept + (['and %d more' % rest] if rest > 0 else [])

    def tokens(self):
        """The selection as `Target` and `Target/Area` strings."""
        out = []
        for target in sorted(self.targets):
            areas = self.targets[target]
            if areas is None:
                out.append(target)
            else:
                out.extend('%s/%s' % (target, area) for area in sorted(areas))
        return out


class Mapper:
    """Maps changed paths to a Selection under the rules of the module docstring."""

    def __init__(self, repo, graph, areas, edges):
        self.repo = repo
        self.graph = graph
        self.areas = areas
        self.edges = edges
        for source, tests in edges.modules.items():
            for test in tests:
                graph.add_edge(test, source)

    @staticmethod
    def is_wide(path, module):
        """True for the paths every test runs on (docs/TESTING.md section 6)."""
        return path in WIDE_FILES or bool(module and WIDE_MODULE.match(module))

    def source_change(self, selection, path, module, reason):
        """A non-wide change of `path` in source target `module`: its reverse closure, narrowed by areas."""
        for target in sorted(self.graph.reverse_closure(module)):
            if self.graph.kind.get(target) != 'test':
                continue
            if not self.areas.has(target):
                selection.add(target, None, reason)
                continue
            hits = self.areas.areas_for_source(target, path)
            if hits:
                for area in sorted(hits):
                    selection.add(target, area, reason)
            elif target == module + 'Tests':
                selection.add(target, None, reason + ' (its own test target; no area names the folder)')
            else:
                selection.narrowed_out.setdefault(target, []).append(path)

    def own_tests(self, selection, path, module, reason):
        """A wide path's own tests: the module's test target, the areas that name the path, its edges."""
        if module:
            own = module + 'Tests'
            if self.graph.kind.get(own) == 'test':
                hits = self.areas.areas_for_source(own, path) if self.areas.has(own) else set()
                if hits:
                    for area in sorted(hits):
                        selection.add(own, area, reason)
                else:
                    selection.add(own, None, reason)
            for target in sorted(self.areas.targets):
                for area in sorted(self.areas.areas_for_source(target, path)):
                    selection.add(target, area, reason)
            for test in self.edges.modules.get(module, []):
                selection.add(test, None, reason)
        else:
            selection.add('FabricToolingTests', None, reason)

    def test_change(self, selection, path, target):
        """A file of a test target: its area, or the whole target for unmapped targets and for support files."""
        if not self.areas.has(target):
            selection.add(target, None, 'holds the changed file %s' % path)
            return
        area = self.areas.area_of(self.graph, target, path)
        if area is None:
            selection.add(target, None, 'holds %s, whose folder scripts/area-map.json does not list' % path)
        elif not os.path.exists(os.path.join(self.repo, path)):
            selection.add(target, area, 'held the deleted file %s' % path)
        elif path.endswith('.swift') and self.has_tests(path):
            selection.add(target, area, 'holds the changed test file %s' % path)
        else:
            selection.add(target, None, 'holds the changed support file %s (no tests of its own)' % path)

    def has_tests(self, path):
        """True when a Swift file declares a test."""
        try:
            with open(os.path.join(self.repo, path), encoding='utf-8', errors='replace') as handle:
                return bool(TEST_MARK.search(handle.read()))
        except OSError:
            return False

    def apply_token(self, selection, token, path, flags):
        """Adds what one edge token covering `path` selects, or sets its flag."""
        reason = 'reads or runs %s (scripts/test-runtime-edges.txt)' % path
        if token == 'lint':
            flags['lint'] = True
        elif token == 'none':
            flags['none'] = True
        elif token == 'not-run':
            flags['notRun'] = True
            selection.not_run.setdefault(path, 'opt-in or interface-driven; never run by a suite of `all`')
        elif token.startswith('@'):
            folder = token[1:]
            self.source_change(selection, 'Sources/%s/' % folder, folder.split('/')[0], reason)
        else:
            target, _, area = token.partition('/')
            selection.add(target, area or None, reason)

    def map_path(self, path, selection):
        """Adds one path's selection; returns its kind and its flags (wide, lint, unknown, none, notRun)."""
        flags = {'wide': False, 'lint': False, 'unknown': False, 'none': False, 'notRun': False}
        module = self.graph.source_target_of(path) if path.startswith('Sources/') else None
        edge_tokens = self.edges.for_path(path)
        if self.is_wide(path, module):
            kind = 'wide'
            flags['wide'] = True
            flags['lint'] = path == 'scripts/lint.sh'
            self.own_tests(selection, path, module, 'own tests of the wide path %s' % path)
        elif path.startswith('docs/') or (path.endswith('.md') and not path.startswith(('Sources/', 'Tests/', 'scripts/'))):
            kind = 'docs'
            flags['lint'] = True
        elif module:
            kind = 'source'
            self.source_change(selection, path, module, 'depends on the changed module %s' % module)
        elif path.startswith('Tests/') and self.graph.test_target_of(path):
            kind = 'test'
            self.test_change(selection, path, self.graph.test_target_of(path))
        elif path.startswith('scripts/'):
            kind = 'scripts'
            flags['lint'] = bool(LINT_INPUT.match(path))
            selection.add('FabricToolingTests', None, 'tests scripts/ (%s)' % path)
        elif edge_tokens:
            kind = 'edge'
        else:
            kind = 'unknown'
            flags['unknown'] = True
        for token in edge_tokens:
            self.apply_token(selection, token, path, flags)
        if kind == 'edge' and set(edge_tokens) == {'none'}:
            kind = 'none'
        return kind, flags


def test_files(repo, folder, recursive):
    """Swift files with tests under a folder (relative to the repository)."""
    out = []
    base = os.path.join(repo, folder)
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames.sort()
        if not recursive and dirpath != base:
            continue
        for name in sorted(filenames):
            if not name.endswith('.swift'):
                continue
            try:
                with open(os.path.join(dirpath, name), encoding='utf-8', errors='replace') as handle:
                    if TEST_MARK.search(handle.read()):
                        out.append(os.path.relpath(os.path.join(dirpath, name), repo))
            except OSError:
                continue
    return out


def file_pattern(names):
    """A pattern matching test IDs (`Module.Suite/test()/File.swift:line:column`) of tests in the named files."""
    stems = sorted({re.escape(os.path.splitext(os.path.basename(n))[0]) for n in names})
    return '.*/(?:%s)\\.swift:' % '|'.join(stems)


def scan(repo, files, pattern):
    """True when one of the files matches `pattern`."""
    for path in files:
        try:
            with open(os.path.join(repo, path), encoding='utf-8', errors='replace') as handle:
                if pattern.search(handle.read()):
                    return True
        except OSError:
            continue
    return False


def suites_of(repo, graph, selection, notes):
    """Per suite, the --filter pattern that narrows it to the selection (`^(?:piece|piece)`)."""
    pieces = {}
    for target in sorted(selection.targets):
        areas = selection.targets[target]
        folder = graph.folder[target]
        if areas is None:
            files = test_files(repo, folder, True)
            piece = re.escape(target) + '\\.'
        else:
            files = []
            for area in sorted(areas):
                found = test_files(repo, folder if area == '(root)' else folder + '/' + area, area != '(root)')
                if not found:
                    notes.append('%s/%s holds no tests' % (target, area))
                files.extend(found)
            if not files:
                continue
            piece = re.escape(target) + '\\.' + file_pattern(files)
        suite = SUITES.get(target, 'unit')
        pieces.setdefault(suite, []).append(piece)
        if scan(repo, files, CALLS_DECLARATION):
            pieces.setdefault('calls', []).append(piece)
        if scan(repo, files, WIRE_BYTES):
            pieces.setdefault('locale', []).append(piece)
    return {suite: '^(?:%s)' % '|'.join(pieces[suite]) for suite in SUITE_ORDER if suite in pieces}


def compute(repo, paths, graph, areas, edges, per_path):
    """The result for a set of changed paths: tier, selection, suites and, with `per_path`, each path's mapping."""
    mapper = Mapper(repo, graph, areas, edges)
    selection = Selection()
    kinds = {}
    wide, unknown, lint = [], [], False
    mapping = {}
    for path in paths:
        own = Selection() if per_path else selection
        kind, flags = mapper.map_path(path, own)
        if per_path:
            selection.merge(own)
            mapping[path] = {'kind': kind, 'tests': own.tokens(), 'notRun': sorted(own.not_run),
                             'narrowedOut': sorted(own.narrowed_out), 'lint': flags['lint'], 'none': flags['none']}
        kinds.setdefault(kind, []).append(path)
        lint = lint or flags['lint']
        if flags['wide']:
            wide.append(path)
        if flags['unknown']:
            unknown.append(path)
    code = set(kinds) - {'docs', 'none'}
    if unknown:
        tier = 'everything'
    elif not code:
        tier = 'docs-only' if 'docs' in kinds else 'none'
    elif code == {'wide'}:
        tier = 'wide-only'
    elif 'wide' in code:
        tier = 'mixed'
    else:
        tier = 'normal'
    notes = []
    suites = {} if tier in ('everything', 'docs-only', 'none') else suites_of(repo, graph, selection, notes)
    for target in sorted(selection.narrowed_out):
        if target not in selection.targets:
            notes.append('%s is reached through the graph but no area of scripts/area-map.json names the change; '
                         'the daily health run covers it' % target)
    result = {
        'tier': tier,
        'everything': tier == 'everything',
        'lint': lint or tier == 'everything',
        'wide': wide,
        'unknown': unknown,
        'changed': paths,
        'kinds': {k: v for k, v in sorted(kinds.items())},
        'targets': [{'target': t, 'areas': None if selection.targets[t] is None else sorted(selection.targets[t]),
                     'suite': SUITES.get(t, 'unit'), 'reasons': selection.reasons_of(t)}
                    for t in sorted(selection.targets)],
        'selection': selection.tokens(),
        'narrowedOut': sorted(t for t in selection.narrowed_out if t not in selection.targets),
        'notRun': [{'what': k, 'reason': v} for k, v in sorted(selection.not_run.items())],
        'suites': suites,
        'notes': notes,
    }
    if per_path:
        result['paths'] = mapping
    return result


def shell_lines(result):
    """The result as one `<fact> <value>` line each, which scripts/test.sh reads."""
    lines = ['tier %s' % result['tier'], 'lint %s' % ('yes' if result['lint'] else 'no'),
             'everything %s' % ('yes' if result['everything'] else 'no')]
    lines += ['wide %s' % p for p in result['wide']]
    lines += ['unknown %s' % p for p in result['unknown']]
    lines += ['suite %s %s' % (s, f) for s, f in result['suites'].items()]
    lines += ['notrun %s %s' % (n['what'], n['reason']) for n in result['notRun']]
    lines += ['note %s' % n for n in result['notes']]
    return '\n'.join(lines) + '\n'


def main(argv):
    """Parses the arguments, maps the paths and prints the result; 2 when the inputs cannot be read."""
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--repo', default=DEFAULT_REPO, help='the work tree (default: this script\'s repository)')
    parser.add_argument('--base', default='develop', help='the ref whose merge base with HEAD the diff starts at')
    parser.add_argument('--paths', nargs='*', help='map these paths instead of the diff')
    parser.add_argument('--paths-from', help='map the paths listed one per line in this file (- for stdin)')
    parser.add_argument('--graph', help='a `swift package dump-package` JSON to use instead of evaluating Package.swift')
    parser.add_argument('--cache', help='folder of cached dumps (default: <repo>/.build/affected)')
    parser.add_argument('--edges', help='runtime edges file (default: <repo>/scripts/test-runtime-edges.txt)')
    parser.add_argument('--area-map', help='area map (default: <repo>/scripts/area-map.json)')
    parser.add_argument('--format', choices=['json', 'shell'], default='json')
    parser.add_argument('--per-path', action='store_true', help='add each path\'s own mapping to the JSON')
    args = parser.parse_args(argv)
    repo = os.path.abspath(args.repo)
    try:
        if args.paths is not None:
            base_commit, paths = None, sorted(set(args.paths))
        elif args.paths_from:
            handle = sys.stdin if args.paths_from == '-' else open(args.paths_from, encoding='utf-8')
            with handle:
                base_commit, paths = None, sorted({line.strip() for line in handle if line.strip()})
        else:
            base_commit, paths = changed_paths(repo, args.base)
        graph = Graph(load_graph(repo, args.graph, args.cache or os.path.join(repo, '.build', 'affected')))
        with open(args.area_map or os.path.join(repo, 'scripts', 'area-map.json'), encoding='utf-8') as handle:
            areas = AreaMap(json.load(handle), graph)
        with open(args.edges or os.path.join(repo, 'scripts', 'test-runtime-edges.txt'), encoding='utf-8') as handle:
            edges = Edges(handle.read(), graph, areas)
        result = compute(repo, paths, graph, areas, edges, args.per_path)
    except (AffectedError, OSError, ValueError) as error:
        sys.stderr.write('affected.py: %s\n' % error)
        return 2
    if base_commit:
        result['base'] = {'ref': args.base, 'mergeBase': base_commit}
    if args.format == 'shell':
        sys.stdout.write(shell_lines(result))
    else:
        json.dump(result, sys.stdout, indent=1, sort_keys=True)
        sys.stdout.write('\n')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
