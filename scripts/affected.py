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
- wide: Package.swift, Package.resolved, scripts/test.sh, scripts/lint.sh, scripts/lib/swift-flags.sh, Sources/FabricTest*/
  and Sources/FabricCore/
  change what every test runs on. They are reported as wide, never expanded through the graph: the caller applies the
  tier rule (docs/TESTING.md section 6). Only their own tests are selected (the module's own test target, the areas and
  edges that name the path; FabricToolingTests for the scripts and the manifest).
- docs: docs/** and Markdown outside Sources/, Tests/ and scripts/ run lint, and the tests that read the doc: the
  path edges of scripts/test-runtime-edges.txt covering it (kind `docs-read`, a normal change for the tier rule). A
  doc no edge covers (kind `docs`) runs lint only.
- source: Sources/<T>/ selects the test targets in the reverse dependency closure of T (graph plus runtime edges). An
  area-mapped target runs only the areas whose modules the change touches; a module's own test target runs whole when
  none of its areas does. An area-mapped target that the graph reaches but no area matches is reported as narrowed out
  (cross-area effects are the daily health run's).
- test: a file of a test target selects the target, or for an area-mapped one the file's area. A changed file without
  tests of its own (support code) selects the whole target, and so does a file inside a folder Package.swift excludes
  from the target (a fixture: data its tests read, never compiled, whatever it declares).
- path edges of scripts/test-runtime-edges.txt add their targets to any path they cover; a path covered only by them
  maps to them.
- scripts/**: FabricToolingTests; lint inputs (scripts/lint/, allow/, debt/, scripts/*.txt) also run lint.
- anything else is unknown and means everything (fail safe).

Output (--format json, the default): the tier (none, docs-only, normal, wide-only, mixed, everything), the wide and
unknown paths, whether lint runs, the selected targets with their areas and reasons, the targets reported as not run,
and per suite of scripts/test.sh the one --filter pattern that narrows it. --per-path adds each path's own mapping.
--format shell prints one line per fact for scripts/test.sh.

--admit prints the admission plan instead (`scripts/test.sh admit`, docs/TESTING.md section 5): the tests whose own
files changed, and one run of the self-tests of a changed test-support module, never its importers.
- A changed Swift file of a test target selects its enclosing suites: each file-scope type or extension holding a test
  (`^Target\\.Type(?:[/.]|$)`, every test of the suite, which the parallel pass runs together once) and each file-scope
  test function. Its tests are listed, each `new` when the merge base's version of the file does not declare it and each
  with the symbols scripts/allow/L21.txt lists for its file (`gated`, symbol to reason; scripts/test-report.py admits
  a skip of a test one of them names). A file without tests (a helper) selects nothing; a non-Swift file of a test
  target neither, nor any file Package.swift excludes from its target (a fixture: data for another test, never
  compiled), which the plan notes as not admitted.
- A changed file of a test-support module (Sources/FabricTest*, Sources/Fabric*Testing, and every module
  scripts/support-self-tests.txt names) adds the self-tests that file declares for it to the parallel pass only; such
  a module without a line there is refused, so a new support module declares its self-tests (or `none`).
- Declared admission edges (scripts/admit-edges.txt, `SOURCE -> SELECTED... # why`) add the test files a changed file
  runs through without declaring them: a changed body file of the agent-access generic tests selects every suite
  generated from it, a changed scenario file the suites generated over its cases. Each selected file is admitted as
  a changed one (its enclosing suites in the parallel pass; a test is new, and in the serial pass, only when the merge
  base does not declare it). Edges only add selections: they never take a test out of a pass or relax a check. The plan
  lists each edge that applied (`edges`; `admit-edge` lines in shell format).
- Budget and LongTests suites are refused (L20, rule 7): a suite or its file named for a budget, never a test whose
  function name holds the word, which its suite runs like any other (no suite selects or skips by it); opt-in tests (FabricPlatformChecks; Keychain and Gui names in
  a unit target) are listed as not run. CallsTests suites run in `calls`, WireBytes tests in `locale`.
Per suite, `parallel` is the pattern of the parallel pass, which runs every selected suite and self-test once at the
suite's normal width, and `serial` that of the serial pass, which runs only the new tests once more, one at a time, so
their own durations meet their class targets (null when the suite holds no new test). A new test's serial pattern
names its function in its file (`^Target\\.Type/(?:[^/]+/)*name\\([^/]*\\)/File\\.swift:`), so the suite's other tests do
not run twice. --json-output also writes the JSON plan to a file while --format shell prints the `admit-*` lines
scripts/test.sh reads.

Doc reads (docs/TESTING.md section 6): before mapping, the script reads the Swift code of every target for the docs
files it opens, and fails (status 2) when a test target or area reads a doc that no path edge selects it for, or when
a docs edge names anything but test targets and areas, covers no doc, or names one that does not read every doc the
edge covers. So the docs edges can neither miss a reader nor outlive one. A file reads a doc when a string literal of
its code (comments and the text of other literals left out) is the doc's path, a folder holding it (`"docs"`,
`"docs/design"`) or the text before an interpolation (`"docs/design/\\(name)"`), optionally after `../`. The read
belongs to the file-scope type or extension around the literal (every file-scope declaration of the file for a literal
at file scope), and every file whose code names that type reads the doc too, through as many helpers as it takes
(SpecTables reads DESIGN.md, so MainMenuTests, which calls SpecTables, reads it). A test file's read selects its area
or target; production and test-support code read only through the test files that name their types. Excluded
fixtures, the opt-in platform checks and DOC_READ_EXEMPT are left out. A doc is a docs path git tracks, or an
untracked file under docs/ that git does not ignore (doc_files): a literal naming an ignored file, such as the
build/test-report.md that every scripts/test.sh run writes and the runner's tests name inside a scratch repository, is
no read. The scan sees literals only: a test that walks the whole tree must leave docs/ out, as
PermissionRequestOptionTests does (exempt for naming docs/ to skip it), or have its own docs edge.

--test-targets prints only the package's test targets, one name per line, from the same (cached) dump: the unit
bundles `scripts/test.sh unit` may launch, so a bundle left in the build folder by a removed or renamed target, or by a
build of another branch, never runs against this tree.
"""

import argparse
import glob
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
# scripts/lib/swift-flags.sh holds the debug build flags that scripts/test.sh and scripts/lint.sh share.
WIDE_FILES = {'Package.swift', 'Package.resolved', 'scripts/test.sh', 'scripts/lint.sh', 'scripts/lib/swift-flags.sh'}
WIDE_MODULE = re.compile(r'^(FabricTest[^/]*|FabricCore)$')

# scripts/lint.sh and what it reads: a change to them runs lint.
LINT_INPUT = re.compile(r'^scripts/(lint\.sh$|lint/|allow/|debt/|[^/]+\.txt$)')

# The scripts/test.sh suite that runs a test target; every other test target runs in `unit`. FabricToolingTests holds
# a test that checks this table against run_suite in scripts/test.sh.
SUITES = {
    'FabricIntegrationTests': 'integration',
    'FabricCapabilityTests': 'integration',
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

# A line of an allowlist, as scripts/lint/lib/Lint/Lists.pm reads it: the entry, then `#` and the reason.
ALLOW_ENTRY = re.compile(r'^[\t ]*(.*?)[\t ]+#[\t ]*(.*?)[\t ]*$')

# Edge targets that are not test targets.
SPECIAL_TOKENS = {'lint', 'none', 'not-run'}

# A string literal of Swift code that may name a doc: a path under docs/ (or `docs` itself) or a Markdown file, after
# any `../`, closed by its quote or continued by an interpolation (plain or raw). Group 1 is the path; the match starts
# at the opening quote.
DOC_LITERAL = re.compile(r'"(?:\.\./)*((?:docs(?:/[A-Za-z0-9_./-]*)?|[A-Za-z0-9_./-]+\.md))(?=(")|\\\(|\\#+\()')
# A declaration at file scope (column 0, after modifiers and attributes) a read outside every type belongs to.
FILE_SCOPE_DECLARATION = re.compile(r'(?m)^(?:[@A-Za-z_][A-Za-z0-9_()]*\s+)*(?:let|var|func)\s+([A-Za-z_][A-Za-z0-9_]*)')
# A member an extension declares, which a read inside the extension belongs to.
MEMBER_DECLARATION = re.compile(r'(?:func|var|let|case|struct|class|enum|actor)\s+([A-Za-z_][A-Za-z0-9_]*)')
# Files whose code names doc paths as data, never to open them: the mapper's own tests hand doc paths to it as the
# changed paths and write docs into scratch repositories, and the permission option test names docs/ to skip it.
DOC_READ_EXEMPT = {
    'Tests/FabricToolingTests/AffectedSelectionTests.swift': 'the mapper\'s tests name doc paths as changed paths',
    'Tests/FabricToolingTests/PermissionRequestOptionTests.swift': 'names docs/ only to leave it out of its whole-tree scan',
}


def is_docs(path):
    """True for a docs path: docs/** and Markdown outside Sources/, Tests/ and scripts/."""
    return path.startswith('docs/') or (path.endswith('.md') and not path.startswith(('Sources/', 'Tests/', 'scripts/')))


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
    """The package's targets: kind, folder, excluded paths and direct dependencies, plus the runtime edges added as
    dependencies."""

    def __init__(self, dump):
        self.kind = {}
        self.folder = {}
        self.excludes = {}
        self.deps = {}
        for target in dump.get('targets', []):
            name = target['name']
            kind = target['type']
            self.kind[name] = kind
            default = 'Tests/' if kind == 'test' else 'Sources/'
            self.folder[name] = (target.get('path') or default + name).rstrip('/')
            # `exclude:` of the manifest, relative to the target's folder: SwiftPM neither compiles nor bundles them.
            self.excludes[name] = [os.path.normpath(os.path.join(self.folder[name], entry))
                                   for entry in target.get('exclude', []) or []]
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

    def excluded(self, target, path):
        """True when `path` (a file or folder of the repository) lies in what Package.swift excludes from `target`."""
        path = path.rstrip('/')
        return any(path == entry or path.startswith(entry + '/') for entry in self.excludes.get(target, ()))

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
        if self.graph.excluded(target, path):
            selection.add(target, None, 'holds %s, which Package.swift excludes from it (data its tests read)' % path)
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
            flags['lint'] = path in ('scripts/lint.sh', 'scripts/lib/swift-flags.sh')
            self.own_tests(selection, path, module, 'own tests of the wide path %s' % path)
        elif is_docs(path):
            # A doc the tests read selects them through its edges (only test targets and areas: check_doc_reads),
            # and its tier is a normal change's.
            kind = 'docs-read' if edge_tokens else 'docs'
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


class SwiftFile:
    """One Swift file the doc-read scan reads: its text, and its code (comments and literal text blanked) and file-scope
    types on demand, since blanking is slow and most files never need it."""

    def __init__(self, path, text):
        self.path = path
        self.text = text
        self._code = None
        self._types = None

    def code(self):
        """The text with comments and the contents of string literals blanked (blank_swift), offsets kept."""
        if self._code is None:
            self._code = blank_swift(self.text)
        return self._code

    def holders(self, offset):
        """The names a read at `offset` belongs to: the file-scope type around it, the members an extension around it
        declares (an extension of URL is no read of every file naming URL), or every file-scope declaration of the file
        for an offset outside all of them."""
        code = self.code()
        if self._types is None:
            self._types = top_level_types(code)
        for name, start, end, _ in self._types:
            if start <= offset < end:
                if not code.startswith('extension', start):
                    return [name]
                return self.members(code, code.find('{', start), end)
        return [name for name, _, _, _ in self._types] + FILE_SCOPE_DECLARATION.findall(code)

    @staticmethod
    def members(code, opening, end):
        """The names of the functions, properties, cases and types declared directly in the body at `opening`."""
        names = []
        depth = 0
        index = opening
        while index < end:
            char = code[index]
            if char == '{':
                depth += 1
            elif char == '}':
                depth -= 1
            elif depth == 1:
                found = MEMBER_DECLARATION.match(code, index)
                if found and (index == 0 or not (code[index - 1].isalnum() or code[index - 1] == '_')):
                    names.append(found.group(1))
                    index = found.end()
                    continue
            index += 1
        return names


def doc_files(repo):
    """The docs paths of the work tree that exist on disk. In a work tree of its own, git's view: every tracked docs
    path (docs/** and Markdown outside Sources/, Tests/ and scripts/) and the untracked files under docs/ that git does
    not ignore, so build output such as the runner's build/test-report.md, a git-ignored file at the root, is never a
    doc. A folder that is no work tree of its own (a fixture without git) has the files under docs/, hidden ones left
    out."""
    try:
        top = git(repo, 'rev-parse', '--show-toplevel').strip()
    except AffectedError:
        top = None
    if top and os.path.realpath(top) == os.path.realpath(repo):
        tracked = [p for p in git(repo, 'ls-files', '-z', '--cached').split('\0') if p and is_docs(p)]
        new = [p for p in git(repo, 'ls-files', '-z', '--others', '--exclude-standard', '--', 'docs').split('\0') if p]
        return sorted(p for p in set(tracked + new) if os.path.isfile(os.path.join(repo, p)))
    out = []
    for dirpath, dirnames, filenames in os.walk(os.path.join(repo, 'docs')):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith('.'))
        out.extend(os.path.relpath(os.path.join(dirpath, name), repo) for name in sorted(filenames)
                   if not name.startswith('.'))
    return out


def scanned_swift_files(repo, graph):
    """The Swift files whose code may open a doc while a suite of `all` runs: every file of every target of the
    package but what Package.swift excludes from it and the opt-in platform checks, less DOC_READ_EXEMPT. Production
    and test-support code count through the tests that name their types."""
    files = []
    seen = set()
    for target in sorted(graph.kind, key=lambda name: (-len(graph.folder[name]), name)):
        if target in NOT_RUN:
            continue
        for dirpath, dirnames, filenames in os.walk(os.path.join(repo, graph.folder[target])):
            relative = os.path.relpath(dirpath, repo)
            dirnames[:] = sorted(d for d in dirnames
                                 if not d.startswith('.') and not graph.excluded(target, os.path.join(relative, d)))
            for name in sorted(filenames):
                path = os.path.join(relative, name)
                if (not name.endswith('.swift') or path in seen or path in DOC_READ_EXEMPT
                        or graph.excluded(target, path)):
                    continue
                seen.add(path)
                with open(os.path.join(dirpath, name), encoding='utf-8', errors='replace') as handle:
                    files.append(SwiftFile(path, handle.read()))
    return files


def doc_reads(repo, graph, areas, files=None):
    """Which test targets and areas read which docs: {doc: {(target, area or None): sorted reading files}}, under the
    rules of the module docstring (Doc reads)."""
    files = scanned_swift_files(repo, graph) if files is None else files
    docs = doc_files(repo)
    known_docs = set(docs)
    reads_by_file = {}
    holder_docs = {}
    pending = []

    def resolve(named, closed):
        """The docs of doc_files a literal names: the file itself, the files of the folder it names, or (continued by
        an interpolation) every doc it begins. A literal naming any other file, such as an ignored build/ report a
        test writes in a scratch repository, names no doc."""
        normal = os.path.normpath(named) if closed else named
        if closed and normal in known_docs:
            return {normal}
        if not normal.startswith('docs') or '..' in normal.split('/'):
            return set()
        prefix = normal if not closed else normal.rstrip('/') + '/'
        return {doc for doc in docs if doc.startswith(prefix)}

    def record(source, offset, named):
        """`source` reads `named` docs at `offset`: so do the names that hold the offset."""
        reads_by_file.setdefault(source.path, set()).update(named)
        for name in source.holders(offset):
            known = holder_docs.setdefault(name, set())
            if not named <= known:
                known.update(named)
                pending.append(name)

    for source in files:
        if '"docs' not in source.text and '.md"' not in source.text and '"../' not in source.text:
            continue
        for match in DOC_LITERAL.finditer(source.text):
            named = resolve(match.group(1), match.group(2) is not None)
            # A quote the blanked code keeps opens a literal of the code, not one inside a comment or another literal.
            if named and source.code()[match.start()] == '"':
                record(source, match.start(), named)
    while pending:
        name = pending.pop()
        named = set(holder_docs[name])
        use = re.compile(r'(?<![A-Za-z0-9_])%s(?![A-Za-z0-9_])' % re.escape(name))
        for source in files:
            if name not in source.text:
                continue
            for match in use.finditer(source.code()):
                record(source, match.start(), named)
    reads = {}
    for path, named in reads_by_file.items():
        target = graph.test_target_of(path) if path.startswith('Tests/') else None
        if target is None:
            continue
        area = areas.area_of(graph, target, path) if areas.has(target) else None
        for doc in named:
            reads.setdefault(doc, {}).setdefault((target, area), set()).add(path)
    return {doc: {key: sorted(value) for key, value in by.items()} for doc, by in reads.items()}


def check_doc_reads(repo, graph, areas, edges, files=None):
    """Fails when a test target or area reads a doc that no path edge selects it for, or when a docs edge names
    anything but test targets and areas, covers no doc, or names one that does not read every doc it covers."""
    reads = doc_reads(repo, graph, areas, files)
    mapper = Mapper(repo, graph, areas, edges)
    problems = []
    for doc in sorted(reads):
        selection = Selection()
        mapper.map_path(doc, selection)
        for (target, area), readers in sorted(reads[doc].items(), key=lambda item: (item[0][0], item[0][1] or '')):
            selected = selection.targets.get(target, ())
            if selected is None or (area is not None and area in selected):
                continue
            referrer = target if area is None else '%s/%s' % (target, area)
            problems.append('%s reads %s (%s), but no path edge of scripts/test-runtime-edges.txt selects %s for it: '
                            'add `%s -> %s  # why`' % (referrer, doc, ', '.join(readers), referrer, doc, referrer))
    docs = doc_files(repo)
    for source, tokens in edges.paths:
        if not is_docs(source):
            continue
        covered = [doc for doc in docs if doc == source or (source.endswith('/') and doc.startswith(source))]
        if not covered:
            problems.append('scripts/test-runtime-edges.txt: the docs edge %s covers no doc' % source)
        for token in tokens:
            if token in SPECIAL_TOKENS or token.startswith('@'):
                problems.append('scripts/test-runtime-edges.txt: the docs edge %s names %s; a docs edge names the test '
                                'targets and areas that read the doc' % (source, token))
                continue
            target, _, area = token.partition('/')
            unread = [doc for doc in covered
                      if not any(t == target and (not area or a == area) for t, a in reads.get(doc, {}))]
            if unread:
                problems.append('scripts/test-runtime-edges.txt: the docs edge %s -> %s, but no test of %s reads %s'
                                % (source, token, token, ', '.join(unread[:3]) + (' and more' if len(unread) > 3 else '')))
    if problems:
        raise AffectedError('docs edges do not match the tests that read docs:\n  ' + '\n  '.join(problems))


def test_files(repo, graph, target, folder, recursive):
    """Swift files with tests under a folder (relative to the repository) of `target`, less what Package.swift excludes
    from the target: a fixture declaring tests is never compiled into it."""
    out = []
    base = os.path.join(repo, folder)
    for dirpath, dirnames, filenames in os.walk(base):
        relative = os.path.relpath(dirpath, repo)
        dirnames[:] = sorted(d for d in dirnames if not graph.excluded(target, os.path.join(relative, d)))
        if not recursive and dirpath != base:
            continue
        for name in sorted(filenames):
            if not name.endswith('.swift') or graph.excluded(target, os.path.join(relative, name)):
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
            files = test_files(repo, graph, target, folder, True)
            piece = re.escape(target) + '\\.'
        else:
            files = []
            for area in sorted(areas):
                found = test_files(repo, graph, target, folder if area == '(root)' else folder + '/' + area,
                                   area != '(root)')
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


# Admission (`--admit`, `scripts/test.sh admit`; docs/TESTING.md section 5, run-17 package E-ADMIT-GATE): the tests whose
# own files changed, and the self-tests of a changed test-support module (never its importers).

# Names that `unit` (UNIT_SKIPS in scripts/test.sh) leaves to the opt-in suites: a test of a unit-suite target whose ID
# holds one runs only with the owner present, so it is listed as not run.
OPT_IN_NAME = re.compile(r'Keychain|Gui')
# The test-support modules that must declare their self-tests: every Sources/FabricTest* module and every module whose
# name ends in Testing (FabricTestScratchTesting, FabricMCPTesting).
SUPPORT_MODULE = re.compile(r'^(?:FabricTest[A-Za-z]*|Fabric[A-Za-z]*Testing)$')
TYPE_DECLARATION = re.compile(r'\b(struct|class|enum|actor|extension)\s+([A-Za-z_][A-Za-z0-9_.]*)')
FUNC_DECLARATION = re.compile(r'\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*[(<]')
SUITE_MARK = re.compile(r'@Suite\b')
STRING_OPENING = re.compile(r'(#*)("""|")')


def blank_swift(text):
    """`text` with comments and the contents of string literals (plain, multi-line, raw) replaced by spaces, newlines
    kept: a brace or an `@Test` inside either is no code. A lexical reader, not a parser; interpolations are blanked
    with their literal, which never holds a declaration."""
    out = []
    i = 0
    n = len(text)
    while i < n:
        if text.startswith('//', i):
            j = text.find('\n', i)
            j = n if j < 0 else j
            out.append(' ' * (j - i))
            i = j
            continue
        if text.startswith('/*', i):
            depth = 0
            j = i
            while j < n:
                if text.startswith('/*', j):
                    depth += 1
                    j += 2
                elif text.startswith('*/', j):
                    depth -= 1
                    j += 2
                    if depth == 0:
                        break
                else:
                    j += 1
            out.append(re.sub(r'[^\n]', ' ', text[i:j]))
            i = j
            continue
        opening = STRING_OPENING.match(text, i) if text[i] in '#"' else None
        if opening and (text[i] == '"' or opening.group(1)):
            hashes, quote = opening.group(1), opening.group(2)
            close = quote + hashes
            j = opening.end()
            while j < n:
                if not hashes and text[j] == '\\':
                    j += 2
                    continue
                if text.startswith(close, j):
                    j += len(close)
                    break
                if quote == '"' and text[j] == '\n':
                    break
                j += 1
            out.append(opening.group(0) + re.sub(r'[^\n]', ' ', text[opening.end():j]))
            i = j
            continue
        out.append(text[i])
        i += 1
    return ''.join(out)


def closing_brace(code, opening):
    """The index just past the `}` that closes the `{` at `opening` in blanked code, or the end of the code."""
    depth = 0
    for index in range(opening, len(code)):
        if code[index] == '{':
            depth += 1
        elif code[index] == '}':
            depth -= 1
            if depth == 0:
                return index + 1
    return len(code)


def top_level_types(code):
    """The type declarations and extensions at file scope of blanked code: (name, start, end, attributes before)."""
    found = []
    depth = 0
    previous = 0
    index = 0
    while index < len(code):
        char = code[index]
        if char == '{':
            depth += 1
        elif char == '}':
            depth -= 1
        elif depth == 0 and (index == 0 or not (code[index - 1].isalnum() or code[index - 1] == '_')):
            declaration = TYPE_DECLARATION.match(code, index)
            brace = code.find('{', declaration.end()) if declaration else -1
            if declaration and brace >= 0:
                end = closing_brace(code, brace)
                found.append((declaration.group(2).split('.')[0], index, end, code[previous:index]))
                previous = end
                index = end
                continue
        index += 1
    return found


def test_functions(code):
    """The names of the functions that carry `@Test` in blanked code, with the offset of each attribute."""
    names = []
    for attribute in re.finditer(r'@Test\b', code):
        declaration = FUNC_DECLARATION.search(code, attribute.end())
        if declaration and not re.search(r'\b(struct|class|enum|actor|extension|var|let)\b',
                                         code[attribute.end():declaration.start()]):
            names.append((declaration.group(1), attribute.start()))
    return names


def test_selectors(text):
    """The enclosing suites of a Swift file's tests: each file-scope type or extension that holds a test or carries
    `@Suite` (Swift Testing names a test `Module.Type/Inner/name()`, so the outermost type covers every test inside it),
    with the names of the tests inside it, and each file-scope `@Test` function. ('type' | 'function', name, tests)."""
    code = blank_swift(text)
    types = top_level_types(code)
    tests = test_functions(code)
    selectors = []
    for name, start, end, attributes in types:
        inside = [test for test, offset in tests if start <= offset < end]
        if inside or SUITE_MARK.search(attributes):
            existing = next((s for s in selectors if s[0] == 'type' and s[1] == name), None)
            if existing:
                existing[2].extend(t for t in inside if t not in existing[2])
            else:
                selectors.append(('type', name, inside))
    for test, offset in tests:
        if not any(start <= offset < end for _, start, end, _ in types):
            selectors.append(('function', test, [test]))
    return selectors


class SelfTests:
    """scripts/support-self-tests.txt: `MODULE -> PATH... # reason`. MODULE is a test-support target; each PATH is a
    test file or a folder of one (ending with /) under Tests/, or `none` for a module without self-tests."""

    def __init__(self, text, repo, graph):
        self.paths = {}
        for number, raw in enumerate(text.splitlines(), 1):
            line = raw.strip()
            if not line or line.startswith('#'):
                continue
            body, _, reason = line.partition('#')
            module, arrow, tokens = body.partition('->')
            module = module.strip()
            tokens = tokens.split()
            where = 'scripts/support-self-tests.txt:%d' % number
            if not reason.strip():
                raise AffectedError('%s has no reason (`# why`)' % where)
            if not arrow or not module or not tokens:
                raise AffectedError('%s is not `MODULE -> PATH... # reason`' % where)
            if graph.kind.get(module) not in ('regular', 'executable'):
                raise AffectedError('%s: %s is not a source target' % (where, module))
            if module in self.paths:
                raise AffectedError('%s: %s is declared twice' % (where, module))
            if tokens == ['none']:
                self.paths[module] = []
                continue
            for token in tokens:
                target = graph.test_target_of(token)
                if not token.startswith('Tests/') or target is None or not os.path.exists(os.path.join(repo, token)):
                    raise AffectedError('%s: %s is no file or folder of a test target' % (where, token))
                if token.endswith('/') != os.path.isdir(os.path.join(repo, token)):
                    raise AffectedError('%s: %s must end with / exactly when it is a folder' % (where, token))
            self.paths[module] = tokens

    @staticmethod
    def load(repo, graph, path=None):
        """The file of the repository, or the one given."""
        with open(path or os.path.join(repo, 'scripts', 'support-self-tests.txt'), encoding='utf-8') as handle:
            return SelfTests(handle.read(), repo, graph)


class AdmitEdges:
    """scripts/admit-edges.txt: `SOURCE -> SELECTED... # why`, the test files a changed file runs through without
    declaring them (docs/TESTING.md section 5). SOURCE is a repository path that may hold `{name}` once: one or more
    letters, digits or underscores within one path segment. Each SELECTED is a pattern of test files under Tests/, in
    which `{name}` stands for what SOURCE's matched and `*` for any characters within one path segment. A missing file
    declares no edge."""

    NAME = '{name}'

    def __init__(self, text):
        self.edges = []
        for number, raw in enumerate(text.splitlines(), 1):
            line = raw.strip()
            if not line or line.startswith('#'):
                continue
            body, _, reason = line.partition('#')
            source, arrow, selected = body.partition('->')
            source = source.strip()
            selected = selected.split()
            where = 'scripts/admit-edges.txt:%d' % number
            if not reason.strip():
                raise AffectedError('%s has no reason (`# why`)' % where)
            if not arrow or not source or not selected:
                raise AffectedError('%s is not `SOURCE -> SELECTED... # why`' % where)
            if source.count(self.NAME) > 1 or '*' in source:
                raise AffectedError('%s: SOURCE holds `{name}` at most once and no `*`' % where)
            for pattern in selected:
                if not pattern.startswith('Tests/') or (self.NAME in pattern and self.NAME not in source):
                    raise AffectedError('%s: %s is no pattern of test files under Tests/ (its `{name}` needs one in '
                                        'SOURCE)' % (where, pattern))
            regex = '^' + re.escape(source).replace(re.escape(self.NAME), '(?P<name>[A-Za-z0-9_]+)') + '$'
            self.edges.append((number, re.compile(regex), selected))

    @staticmethod
    def load(repo, path=None):
        """The file of the repository, or the one given; no edges when the repository has none."""
        try:
            with open(path or os.path.join(repo, 'scripts', 'admit-edges.txt'), encoding='utf-8') as handle:
                return AdmitEdges(handle.read())
        except FileNotFoundError:
            return AdmitEdges('')

    def selected(self, repo, path):
        """Each edge whose SOURCE matches `path` and that selects a file of the repository, as (line number, the files it
        selects, sorted): a match that selects nothing (`Generic/ListingGenericTests.swift`, of which nothing is generated)
        is no edge of the plan."""
        out = []
        for number, regex, selected in self.edges:
            found = regex.match(path)
            if not found:
                continue
            name = found.groupdict().get('name')
            files = set()
            for pattern in selected:
                concrete = pattern.replace(self.NAME, name) if name else pattern
                for match in glob.glob(os.path.join(glob.escape(repo), concrete)):
                    if os.path.isfile(match):
                        files.add(os.path.relpath(match, repo))
            if files:
                out.append((number, sorted(files)))
        return out


def old_version(repo, commit, path):
    """The text of `path` at `commit`, or None when it did not exist there."""
    env = {k: v for k, v in os.environ.items() if k not in ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE')}
    result = subprocess.run(['git', '--no-optional-locks', '-C', repo, 'cat-file', 'blob', '%s:%s' % (commit, path)],
                            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    return result.stdout.decode('utf-8', 'replace') if result.returncode == 0 else None


class Admission:
    """The admission plan: per suite of scripts/test.sh, the pattern the parallel pass runs once (every selected suite
    and self-test) and the pattern the serial pass runs once (the new tests alone, each by its function and file); the
    tests of the changed files, each new or not; what cannot be admitted, what only opt-in runs run, and notes."""

    def __init__(self):
        self.parallel = {}
        self.serial = {}
        self.reasons = {}
        self.tests = []
        self.refused = []
        self.not_run = []
        self.notes = []
        self.edges = []

    def add(self, suite, piece, reason):
        """Adds one pattern piece to a suite's parallel pass."""
        if piece not in self.parallel.setdefault(suite, []):
            self.parallel[suite].append(piece)
        reasons = self.reasons.setdefault(suite, [])
        if reason not in reasons:
            reasons.append(reason)

    def add_new(self, suite, piece):
        """Adds one new test's pattern piece to a suite's serial pass, whose own durations judge it."""
        if piece not in self.serial.setdefault(suite, []):
            self.serial[suite].append(piece)

    def as_json(self):
        """The plan as JSON, the suites in the order `all` runs them."""
        runs = []
        for suite in SUITE_ORDER:
            if suite in self.parallel:
                runs.append({
                    'suite': suite, 'parallel': '^(?:%s)' % '|'.join(self.parallel[suite]),
                    'serial': '^(?:%s)' % '|'.join(self.serial[suite]) if self.serial.get(suite) else None,
                    'reasons': self.reasons[suite],
                })
        return {'runs': runs, 'tests': self.tests, 'refused': self.refused, 'notRun': self.not_run, 'notes': self.notes,
                'edges': self.edges}


def admission_suites(target, selector, tests, file_stem):
    """The suites of scripts/test.sh that run one selector of `target`, or a reason it is refused or not run."""
    names = [selector, file_stem] + list(tests)
    if any('Budget' in name for name in (selector, file_stem)):
        return None, 'refused', 'a suite named for a wall-clock budget (lint L20, docs/TESTING.md rule 7)'
    if selector.endswith('LongTests'):
        return None, 'refused', 'the long suite no longer exists (docs/TESTING.md rule 7)'
    if any(name.endswith('ReportTests') for name in (selector, file_stem)):
        return None, 'notRun', ('report suite: runs only under scripts/test.sh report (FABRIC_REPORT=1), whose figures '
                                'never gate (docs/TESTING.md rule 4)')
    own = SUITES.get(target, 'unit')
    if own == 'unit' and any(OPT_IN_NAME.search(name) for name in names):
        return None, 'notRun', 'opt-in: `unit` leaves it to the keychain or gui suite, which needs the owner'
    if selector.endswith('CallsTests'):
        return ['calls'], None, None
    if any('WireBytes' in name for name in names):
        # `unit` skips every ID holding WireBytes; the target suites run such tests as well as `locale` does.
        return (['locale'] if own == 'unit' else [own, 'locale']), None, None
    return [own], None, None


def gated_symbols(repo):
    """The entries of the repository's scripts/allow/L21.txt that name a symbol, by path: the opt-in tests,
    child-process entries and generators an environment gate may skip (`path:symbol  # reason`, symbol a test function
    or a type), each symbol with its reason. A missing file lists none."""
    gated = {}
    try:
        with open(os.path.join(repo, 'scripts', 'allow', 'L21.txt'), encoding='utf-8') as handle:
            lines = handle.read().splitlines()
    except FileNotFoundError:
        return gated
    for line in lines:
        if re.match(r'[\t ]*(#|$)', line):
            continue
        found = ALLOW_ENTRY.match(line)
        entry, reason = (found.group(1), found.group(2)) if found else (line.strip(), '')
        path, _, symbol = entry.partition(':')
        if symbol:
            gated.setdefault(path, {})[symbol] = reason
    return gated


def admit(repo, paths, merge_base, graph, self_tests, edges=None):
    """The admission plan of the changed `paths` (docs/TESTING.md section 5), with the test files the declared edges
    select for them (`edges`, scripts/admit-edges.txt)."""
    plan = Admission()
    done = set()
    gated = gated_symbols(repo)
    edges = edges or AdmitEdges('')
    for path in paths:
        full = os.path.join(repo, path)
        if not os.path.isfile(full):
            continue
        module = graph.source_target_of(path) if path.startswith('Sources/') else None
        if module:
            if module in done or (module not in self_tests.paths and not SUPPORT_MODULE.match(module)):
                continue
            done.add(module)
            admit_support(repo, plan, graph, module, self_tests)
            continue
        target = graph.test_target_of(path) if path.startswith('Tests/') else None
        if target is None:
            continue
        if graph.excluded(target, path):
            plan.notes.append('%s is excluded from %s by Package.swift: data for another test, never compiled; not '
                              'admitted' % (path, target))
            continue
        if target in NOT_RUN:
            plan.not_run.append({'what': path, 'reason': NOT_RUN[target]})
            continue
        if not path.endswith('.swift'):
            plan.notes.append('%s is no Swift file: nothing to admit (its readers are not re-admitted)' % path)
            continue
        admit_file(repo, plan, target, path, merge_base, gated.get(path, {}), has_edges=bool(edges.selected(repo, path)))
    admit_edges(repo, plan, paths, merge_base, graph, gated, edges)
    return plan


def admit_edges(repo, plan, paths, merge_base, graph, gated, edges):
    """The test files the declared edges select for the changed `paths` that exist, each admitted once as a changed
    file is unless the change holds it already: edges only add selections."""
    admitted = set(paths)
    for path in paths:
        if not os.path.isfile(os.path.join(repo, path)):
            continue
        for number, selected in edges.selected(repo, path):
            plan.edges.append({'line': number, 'from': path, 'selected': selected})
            for chosen in selected:
                if chosen in admitted:
                    continue
                admitted.add(chosen)
                target = graph.test_target_of(chosen)
                if target is None or graph.excluded(target, chosen) or target in NOT_RUN or not chosen.endswith('.swift'):
                    continue
                admit_file(repo, plan, target, chosen, merge_base, gated.get(chosen, {}),
                           reason='the enclosing suites of the tests in %s, which scripts/admit-edges.txt:%d selects for '
                                  '%s' % (chosen, number, path))


def admit_support(repo, plan, graph, module, self_tests):
    """One run of a changed test-support module's own self-tests, in the parallel pass alone."""
    if module not in self_tests.paths:
        plan.refused.append({'what': 'Sources/%s/' % module, 'reason': 'a changed test-support module without a line '
                             'in scripts/support-self-tests.txt: declare its self-tests (or `none`)'})
        return
    if not self_tests.paths[module]:
        plan.notes.append('%s has no self-tests (scripts/support-self-tests.txt): nothing to admit' % module)
        return
    reason = 'self-tests of the changed test-support module %s' % module
    for token in self_tests.paths[module]:
        target = graph.test_target_of(token)
        folder = graph.folder[target]
        if token.rstrip('/') == folder:
            files = test_files(repo, graph, target, folder, True)
            piece = re.escape(target) + '\\.'
        else:
            files = test_files(repo, graph, target, token.rstrip('/'), True) if token.endswith('/') else [token]
            piece = re.escape(target) + '\\.' + file_pattern(files)
        suite = SUITES.get(target, 'unit')
        plan.add(suite, piece, reason)
        if scan(repo, files, CALLS_DECLARATION):
            plan.add('calls', piece, reason)
        if scan(repo, files, WIRE_BYTES):
            plan.add('locale', piece, reason)


def admit_file(repo, plan, target, path, merge_base, gated, reason=None, has_edges=False):
    """The enclosing suites of the tests a changed (or edge-selected, `reason`) test file declares, for the parallel
    pass; each new test by its function and file, for the serial pass; and the tests themselves, each with the
    scripts/allow/L21.txt entries of its file (`gated`, symbol to reason): the report admits a skip of a test whose
    function or enclosing type one of them names. A helper with declared edges (`has_edges`) re-admits what they
    select."""
    with open(os.path.join(repo, path), encoding='utf-8', errors='replace') as handle:
        selectors = test_selectors(handle.read())
    if not any(tests for _, _, tests in selectors):
        if has_edges:
            plan.notes.append('%s declares no tests: a helper of %s, whose users scripts/admit-edges.txt selects'
                              % (path, target))
        else:
            plan.notes.append('%s declares no tests: a helper of %s, whose users are not re-admitted' % (path, target))
        return
    old = old_version(repo, merge_base, path) if merge_base else None
    old_names = {name for _, _, tests in test_selectors(old) for name in tests} if old else set()
    stem = os.path.splitext(os.path.basename(path))[0]
    for kind, name, tests in selectors:
        if not tests:
            continue
        suites, verdict, why = admission_suites(target, name, tests, stem)
        what = '%s.%s (%s)' % (target, name, path)
        if verdict == 'refused':
            plan.refused.append({'what': what, 'reason': why})
            continue
        if verdict == 'notRun':
            plan.not_run.append({'what': what, 'reason': why})
            continue
        piece = re.escape(target) + '\\.' + re.escape(name) + ('(?:[/.]|$)' if kind == 'type' else '\\(')
        for suite in suites:
            plan.add(suite, piece, reason or 'the enclosing suites of the tests in %s' % path)
        for test in tests:
            new = test not in old_names
            if new:
                for suite in suites:
                    plan.add_new(suite, new_test_piece(target, kind, name, test, os.path.basename(path)))
            plan.tests.append({'target': target, 'path': path, 'fileID': '%s/%s' % (target, os.path.basename(path)),
                               'name': test, 'new': new, 'suites': suites, 'gated': gated})


def new_test_piece(target, kind, selector, test, file_name):
    """The serial pass's pattern piece for one new test: its ID, `Target.Type/Inner/name(labels:)/File.swift:line:column`
    (or `Target.name(labels:)/File.swift:...` at file scope), by its outermost type, its function and its file, so the
    pass runs that test and not the rest of its suite (a same-named function in another nested type of the same file
    runs too, which only measures one test more)."""
    scope = re.escape(selector) + '/(?:[^/]+/)*' if kind == 'type' else ''
    return '%s\\.%s%s\\([^/]*\\)/%s:' % (re.escape(target), scope, re.escape(test), re.escape(file_name))


def print_admission(repo, args, base_commit, paths, graph):
    """Prints (and with --json-output writes) the admission plan of `paths`. The tests of a changed file are new when
    the merge base's version of the file does not declare them; paths given on the command line are compared with the
    merge base of HEAD and --base when there is one."""
    if base_commit is None:
        try:
            base_commit = git(repo, 'merge-base', 'HEAD', args.base).strip()
        except AffectedError:
            base_commit = None
    plan = admit(repo, paths, base_commit, graph, SelfTests.load(repo, graph, args.self_tests),
                 AdmitEdges.load(repo, args.admit_edges)).as_json()
    plan['changed'] = paths
    plan['base'] = {'ref': args.base, 'mergeBase': base_commit}
    if args.json_output:
        partial = args.json_output + '.partial'
        with open(partial, 'w', encoding='utf-8') as handle:
            json.dump(plan, handle, indent=1, sort_keys=True)
            handle.write('\n')
        os.replace(partial, args.json_output)
    if args.format == 'shell':
        lines = ['admit-parallel %s %s' % (run['suite'], run['parallel']) for run in plan['runs']]
        lines += ['admit-serial %s %s' % (run['suite'], run['serial']) for run in plan['runs'] if run['serial']]
        lines += ['admit-tests %d %d' % (len(plan['tests']), sum(1 for test in plan['tests'] if test['new']))]
        lines += ['admit-refused %s: %s' % (item['what'], item['reason']) for item in plan['refused']]
        lines += ['admit-notrun %s: %s' % (item['what'], item['reason']) for item in plan['notRun']]
        lines += ['admit-note %s' % note for note in plan['notes']]
        lines += ['admit-edge %s -> %d test file(s) (scripts/admit-edges.txt:%d)' % (edge['from'], len(edge['selected']),
                                                                                  edge['line'])
                  for edge in plan['edges']]
        sys.stdout.write('\n'.join(lines) + '\n')
    else:
        json.dump(plan, sys.stdout, indent=1, sort_keys=True)
        sys.stdout.write('\n')
    return 0


def print_test_targets(repo, args):
    """--test-targets: the package's test targets, one per line by name; 2 when the manifest cannot be evaluated."""
    try:
        graph = Graph(load_graph(repo, args.graph, args.cache or os.path.join(repo, '.build', 'affected')))
    except (AffectedError, OSError, ValueError) as error:
        sys.stderr.write('affected.py: %s\n' % error)
        return 2
    sys.stdout.write(''.join(name + '\n' for name in graph.tests()))
    return 0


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
    parser.add_argument('--admit', action='store_true',
                        help='print the admission plan of the change instead (scripts/test.sh admit)')
    parser.add_argument('--self-tests', help='test-support self-tests (default: <repo>/scripts/support-self-tests.txt)')
    parser.add_argument('--admit-edges', help='declared admission edges (default: <repo>/scripts/admit-edges.txt)')
    parser.add_argument('--json-output', help='with --admit, also write the JSON plan to this file')
    parser.add_argument('--test-targets', action='store_true',
                        help='print the package\'s test targets, one per line, and nothing else (scripts/test.sh unit)')
    args = parser.parse_args(argv)
    repo = os.path.abspath(args.repo)
    if args.test_targets:
        return print_test_targets(repo, args)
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
        if args.admit:
            return print_admission(repo, args, base_commit, paths, graph)
        with open(args.area_map or os.path.join(repo, 'scripts', 'area-map.json'), encoding='utf-8') as handle:
            areas = AreaMap(json.load(handle), graph)
        with open(args.edges or os.path.join(repo, 'scripts', 'test-runtime-edges.txt'), encoding='utf-8') as handle:
            edges = Edges(handle.read(), graph, areas)
        check_doc_reads(repo, graph, areas, edges)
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
