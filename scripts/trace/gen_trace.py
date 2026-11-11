"""Generates the trace sections of docs/TRACE.md (PLAN W15.1) from the design documents and the test index.

How to run, from the repository root (every step but the last writes into .build/trace/):

    mkdir -p .build/trace
    perl scripts/trace/dump.pl . > .build/trace/dump.json
    python3 scripts/trace/gen_trace.py . .build/trace/TRACE.gen.md
    python3 scripts/trace/survivors.py . .build/trace/survivors.md 34 d94947bfc f7dbaade0
    python3 scripts/trace/fill.py .

dump.pl reads the requirement ids L43 reads (scripts/lint/lib/Lint/Trace.pm) and every @Test function; this script
writes sections 1 to 12 and .build/trace/stats.json; survivors.py writes section 15 from the mutation sample's reports
(scripts/trace/mutation-sample/; its arguments are the second part's minutes and runner commit and the third part's
runner commit); fill.py joins intro.md, the sections and outro.md into docs/TRACE.md with section 14's counts.
scripts/lint.sh (L43) then judges the table. scripts/trace/proofs/ holds the scripts that showed each new test fails
under a mutant of the code it guards.

What changed from the first pass:
- A test whose documentation comment cites a C-number of DESIGN.md (its shared components C1 to C77, "DESIGN C40",
  "[C14]", "C40's", a DESIGN component's words in a UI target) never lands in PLAN 3's C row of that number.
- PLAN.md's lines are not row texts: PLAN 3's grid puts several unrelated C-numbers on one line.
- Tests of the test support (scripts/support-self-tests.txt), of the fault-injection rule and of the lint engine
  never land in a row by citation or search.
- Every row with a test found by a doc comment's id, a name or a symbol search carries a W15.3 gap.
- The data-core document and the budgets, laws and major modes of PN, EI and ES are traced.

Third pass (after the second review):
- A row's test cells are the columns its table's header names for tests, not its last cell: PN 1.15's agent resource
  limits and PN 0.1's decisions name none, so an id their prose mentions gives only suggested ("ref") tests.
- A budget whose gating cell says a count test is owed ("*Report only* until a count test lands", "no test pins yet",
  "not yet gated") is never n/a: its Gap names the owed test. A row whose only tests are reports carries a gap.
- PN-BUD17 names the tests that read the agent's allocator mode (HAND_TESTS); the generated generic suites of AA 17.5
  never enter a row by search.

Fourth pass (after the third review):
- A backticked suite is a row's test only when it stands on its own: in brackets after a named test
  (`offlineReadsFlushedByTheAgentMemberAfterQuit` (`ReadElsewhereSystemTests`, `HostRig`)) or after "in", it says where
  that test lives. A whole named suite lists every test (no cap), and a cell lists every test it holds.
- PN 1.15's budget rows are PN-BUD<n> (PLAN's PN-B<n> are PN's backbone issues). PN 2.3 is read like ES 2.3 (PN-U1,
  PN-MP10, PN-V1, PN-DESKTOP-01; one row per id of a grouped cell, with its own mechanism when the mechanism cell lists
  one id per mode); "as above" names the mechanism's rows and "ES tests" the ES 2.3 row of the same mode.
- A REQUIREMENTS.md row whose tests this trace took from other rows by hand (REQ_MAP) carries a W15.3 gap, since no
  document maps a requirement to its tests; REQ-LOG-4 takes lint L4's tests.
- A budget the design measures only in its report ("*Report only*", "never gated") lists its report tests without the
  report-only gap.

Fifth pass (after the fourth review):
- A suite is a location, not the row's test, also in brackets that place tests the text names (ES-S6's "against
  tuwunel (`AgentBundleGuiTests`)") and written `Suite`' `scenario` (AA-P16). A suite narrowed to report scenarios
  (AA 14's `AgentAccessReportTests` (`access.connect`, ...)) gives the tests that record them, and a scenario none
  records is a W15.3 gap. A suite with rows of the row's kind in the bracket after it is theirs (PN-S4's
  `LedgerCrashPointTests` (PN-S59)). A suite named whole gives the row's share: the tests whose doc comment cites the
  row when some do (BB-A19's `ServerFactsInteropTests`, PN-S12's `ReadElsewhereSystemTests`), else those that cite no
  other row of its kind.
- A test cell that names a row's variant ("PN-S18 variant") gives a W15.3 gap for the variant, never that row's tests.
- Every hand-mapped row carries the W15.3 hand gap: BB 0.1's design rules (DESIGN_RULE_MAP) and the graph rules whose
  BB-A20 this trace chose (GRAPH_RULE_ROWS), as REQ_MAP's requirements do.
- A root without one of the documents gives no rows from it, so a fixture root holds only what its case needs
  (FabricToolingTests' TraceGeneratorTests run this script on such roots).

Sixth pass (after the fifth review):
- A row takes every own test of each row its test cells name, whatever its own count (C7 PN-S35's, C23 BB-A9's and
  BB-A14's); only a row with fewer than two tests of its own also takes the rows its prose alone mentions, as
  suggestions. No count limits what a row lists: a referenced row, a law's or a rule's rows and a lint rule's rule
  tests give every test.
- A budget or mode whose test cell names the package that owes its test ("(owed by run-17 S-CALLS)", PN 1.15 and
  ES 1.10's way, CR-W13-99) owes it as "until a count test lands" does; the Gap names the test and the package.
- Section 12 lists the capability tests (FabricCapabilityTests) of each capability, by the row their suite's doc
  comment names; only a capability without one carries the W15.2 gap.

Seventh pass (after the sixth review):
- A row id in a test cell gives that row's tests only when it stands on its own (test_cell_ids); one that says where a
  named test or scenario lives, or gives context (a possessive before a named test or a narrower noun, an id beside or
  right before a named test, "C52 wake test", an id after a named scenario or test in its clause) is a mention, as the
  prose's are. Law cells are read the same way.
- BB 9.1's budget table (BB-BUD<n>), the single source of every budget, and DC 10.6's queries (DC-Q<n>) are traced: a
  budget that names another row of its table ("the Main thread row's count") takes that row's tests, the timeline window
  ("DC, ES tests (counts)") DC 18.3's row by hand (POINTED_ROWS), and a test an owed query's reason names (the plan
  check it is not among) is not its test.
- The capability tests' own support (Tests/FabricCapabilityTests/Support/, such as the answering call engine's tests)
  is test support: its tests are no capability's and enter no row.

Eighth pass (after the seventh review):
- A row id whose own words in a test cell name part of that row's tests and no test of it (test_cell_ids' delegated
  ids: a narrower noun, "C52 wake test"; "<noun> tests of <id>", C75's "thumbnail and key-query tests of C51"; "<id>'s
  <noun>" other than a count, BB-A7's "PN-S3's cases at `sync.afterParse` ...", PN-S46's "PN-T14's quarantine, repair
  and coalescing interleavings") gives every test of that row whatever the row's own count, with the W15.3 gap for
  tests of a row its text mentions; before, such an id gave them only to a row with fewer than two tests of its own, so
  C75, BB-A7, PN-S46, PN-S55, PN-BUD6 and AA-B2 dropped them silently. The same words followed by the test they mean
  ("the key-query tests of C51 (`name`)", "PN-S28b's report (`AgentSoakGuiReportTests`)") only locate it, and a
  scenario or pipeline point (`sync.afterParse`) names no test. Law cells are read the same way.

Ninth pass (after the eighth review):
- An id in a bracket that opens after a named test or scenario in its clause, or in a bracket inside one, is a mention
  wherever it sits in that bracket and in any form, the delegating ones too (in_bracket_after_named). Before, the id
  was judged by the bracket only when it opened its clause there, so a comma or semicolon before it ("`name` (with PN,
  PN-S18)", ES law 14; "`name` (class and thread censuses; also ES-S6 of 4.3)", C80) made it stand, and those rows
  listed PN-S18's and ES-S6's tests under an empty or unrelated Gap; and a delegating form ("`name` (C8's, above:
  ...)", C41) handed the row that row's tests.

W15.3's records (the record reader below `build`):
- Each area of W15.3 writes scripts/trace/w153/<area>.json for rows scripts/trace/w153-areas.json gives it. A claimed
  row's Tests cell is the record's tests (or its n/a reason) and its Gap keeps the design's own missing parts and the
  tests without a proof or with a stale one. A record that cannot be read, a row of another area or of none, an id the
  table has no row for, and a test that names no test refuse the run.
- survivors.py adds the per-package before and after table from scripts/trace/mutation-sample/w153-<Target>.json;
  fill.py says how many rows the records claim and close.
"""
import json, os, re, sys, collections

ROOT = sys.argv[1]
WORK = os.path.join(ROOT, '.build/trace')
HERE = os.path.dirname(os.path.abspath(__file__))
DUMP = json.load(open(os.path.join(WORK, 'dump.json')))
OUT = sys.argv[2] if len(sys.argv) > 2 else os.path.join(WORK, 'TRACE.gen.md')

REQS = DUMP['requirements']
REQ_BY_ID = {}
for r in REQS:
    REQ_BY_ID.setdefault(r['id'], r)

# A grouped first cell (PN 2.3's `MP1 to MP9, MP11`) gives each id the row's cells; each id's row reads as its own: the
# first cell is the id, and a mechanism cell that lists one id per mode (`C8, C11, ...`) gives the id its own.
GROUP_MECHANISM = re.compile(r'^(?:C\d+|[A-Z]{2}-[A-Z]+\d+[a-z]?)$')
for r in REQS:
    group = r.get('group')
    if not group or len(group) < 2:
        continue
    local = r['id'].split('-', 1)[1]
    cells = list(r['cells'])
    mechanisms = [x.strip() for x in cells[1].split(',')] if len(cells) > 1 else []
    cells[0] = local
    if len(mechanisms) == len(group) and all(GROUP_MECHANISM.match(x) for x in mechanisms):
        cells[1] = mechanisms[group.index(local)]
    r['cells'] = cells
    r['text'] = ' | '.join(cells)
TESTS = DUMP['tests']

by_name = collections.defaultdict(list)
for t in TESTS:
    by_name[t['name']].append(t)
by_target_name = collections.defaultdict(list)
for t in TESTS:
    by_target_name[(t['target'], t['name'])].append(t)


def ref_of(t):
    same = by_target_name[(t['target'], t['name'])]
    if len(same) == 1:
        return f"{t['target']}/{t['name']}"
    suite = t['types'][-1] if t['types'] else None
    dup = [x for x in same if (x['types'][-1] if x['types'] else None) == suite]
    if not suite or len(dup) > 1:
        return None
    return f"{t['target']}/{suite}/{t['name']}"


for t in TESTS:
    t['ref'] = ref_of(t)

FILES = {}


def read_text(rel):
    """A file of the root, or '' when the root lacks it: a fixture root holds only the documents its case needs, as L43
    reads no requirement from a document that is missing."""
    path = os.path.join(ROOT, rel)
    return open(path, encoding='utf-8', errors='replace').read() if os.path.exists(path) else ''


def file_lines(rel):
    if rel not in FILES:
        FILES[rel] = read_text(rel).split('\n')
    return FILES[rel]


def body_of(t):
    if 'body' in t:
        return t['body']
    lines = file_lines(t['file'])
    start = t['line'] - 1
    text = '\n'.join(lines[start:start + 400])
    depth, opened, end = 0, False, len(text)
    i, n = 0, len(text)
    in_str = False
    while i < n:
        c = text[i]
        if in_str:
            if c == '\\':
                i += 2
                continue
            if c == '"' or c == '\n':
                in_str = False
        elif text.startswith('//', i):
            j = text.find('\n', i)
            i = n if j < 0 else j
            continue
        elif c == '"':
            in_str = True
        elif c == '{':
            depth += 1
            opened = True
        elif c == '}':
            depth -= 1
            if opened and depth == 0:
                end = i + 1
                break
        i += 1
    t['body'] = text[:end]
    return t['body']


def doc_of(t):
    if 'doc' in t:
        return t['doc']
    lines = file_lines(t['file'])
    i = t['line'] - 2
    while i >= 0 and not lines[i].strip().startswith('///') and (lines[i].strip().startswith('@') or lines[i].strip() == '' or lines[i].strip().endswith(',') or lines[i].strip().endswith(')') or lines[i].strip().startswith('.')):
        if lines[i].strip() == '':
            break
        i -= 1
    doc = []
    while i >= 0 and lines[i].strip().startswith('///'):
        doc.append(lines[i].strip()[3:])
        i -= 1
    t['doc'] = ' '.join(reversed(doc))
    return t['doc']


KNOWN_WORDS = set()
for top in ('Sources', 'Tests', 'scripts'):
    for dp, dn, fn in os.walk(os.path.join(ROOT, top)):
        for f in fn:
            if f.endswith(('.swift', '.py', '.sh', '.pm', '.pl', '.rb')):
                KNOWN_WORDS.update(re.findall(r'[A-Za-z_][A-Za-z0-9_]*', open(os.path.join(dp, f), encoding='utf-8', errors='replace').read()))

# ---------------------------------------------------------------------------------------------------------------
# Tests that never trace a requirement by citation or search: the test support's own tests, the fault-injection
# rule's, and the lint engine's (the rules' fixtures run through lintRejectsEachRuleOnItsFixture and
# lintAcceptsEachRuleOnItsConformingFixture, which stay).
HARNESS_PATHS = []
for line in read_text('scripts/support-self-tests.txt').split('\n'):
    line = line.split('#', 1)[0].strip()
    if '->' not in line:
        continue
    HARNESS_PATHS += [p for p in line.split('->', 1)[1].split() if p.startswith('Tests/')]
HARNESS_PATHS += ['Tests/FabricToolingTests/LintEngineTests.swift', 'Tests/FabricToolingTests/LintRobustnessTests.swift',
                  'Tests/FabricToolingTests/LintTemporaryFolderTests.swift', 'Tests/FabricToolingTests/LintParityTests.swift']
# The capability tests' own support (CapabilityApp, CapabilityServer, the answering call engine): its tests check the
# doubles the capability tests drive, never a capability or a row.
HARNESS_PATHS += ['Tests/FabricCapabilityTests/Support/']
HARNESS_REFS = {'FabricCoreTests/armedFailRuleMakesOnlyItsOccurrenceFail'}
FIXTURE_PAIR = ['FabricToolingTests/lintRejectsEachRuleOnItsFixture', 'FabricToolingTests/lintAcceptsEachRuleOnItsConformingFixture']


def harness(t):
    if t['ref'] in HARNESS_REFS:
        return True
    if t['file'] == 'Tests/FabricToolingTests/LintTests.swift' and t['ref'] not in FIXTURE_PAIR:
        return True
    return any(t['file'] == p or (p.endswith('/') and t['file'].startswith(p)) for p in HARNESS_PATHS)


# ---------------------------------------------------------------------------------------------------------------
# Citations: a doc comment's id, with DESIGN.md's C-numbers told apart from PLAN 3's.
DESIGN_NAMES = {}
for m in re.finditer(r'\[C(\d+) ([^\]]+)\]', read_text('docs/design/DESIGN.md')):
    DESIGN_NAMES.setdefault(int(m.group(1)), m.group(2))
UI_TARGETS = {'FabricUITests', 'FabricDesignTests', 'FabricPresentationTests', 'FabricAppRoleTests',
              'FabricTextLayoutTests', 'FabricRichTextTests'}
DESIGN_FIRST, DESIGN_LAST = 28, 70


STOP = {'and', 'the', 'for', 'its', 'with', 'not', 'are', 'from', 'one', 'all'}
PLAN_TITLES = {}
for line in read_text('docs/ARCHITECTURE.md').split('\n'):
    m = re.match(r'^\| C(\d+) ([^|]+)\|', line)
    if m:
        PLAN_TITLES[int(m.group(1))] = m.group(2).strip()
STRONG_UI = {'FabricUITests', 'FabricDesignTests'}


def words_of(name):
    words = [w for w in re.findall(r'[a-z]+', (name or '').lower()) if len(w) >= 3 and w not in STOP]
    return [w[:-1] if w.endswith('s') and len(w) > 3 else w for w in words]


def mentions(doc, words):
    text = doc.lower()
    return any(re.search(r'\b' + re.escape(w), text) for w in words)


def design_citation(doc, match, target):
    """Whether a C-number a doc comment cites is DESIGN.md's component rather than PLAN 3's failure mode: a DESIGN
    marker before it or `[C<n>`; in an interface target, a number of DESIGN's current components (C28 to C70) written
    `C<n>'s`, opening the comment, or beside words of that component's name, and, in FabricUITests and
    FabricDesignTests, any such number unless the comment uses words of PLAN 3's mode of that number."""
    n = int(match.group(0)[1:])
    before = doc[max(0, match.start() - 60):match.start()]
    if before.endswith('[') or 'DESIGN' in before:
        return True
    if n < DESIGN_FIRST or n > DESIGN_LAST or target not in UI_TARGETS:
        return False
    if doc[match.end():match.end() + 2] == "'s" or not doc[:match.start()].strip():
        return True
    if mentions(doc, words_of(DESIGN_NAMES.get(n))):
        return True
    if mentions(doc, words_of(PLAN_TITLES.get(n))):
        return False
    return target in STRONG_UI


ID_RE = re.compile(r'\b(BB-A\d+[a-z]?|PN-[TSPMD]\d+[a-z]?|PN-(?:N|U|MP|V)\d+|PN-DESKTOP-\d+|AA-(?:T|I|G|S|P|B|D|L)\d+[a-z]?|ES-[BS]\d+[a-z]?|C\d+)\b')
cited = collections.defaultdict(list)
CITES = collections.defaultdict(set)
DESIGN_CITED = collections.Counter()
for t in TESTS:
    # The test runner's own tests cite product ids only to name the tests they select, and the trace rule's and this
    # generator's own tests only as the ids of their fixture documents.
    if not t['ref'] or harness(t) or re.match(r'^Tests/FabricToolingTests/(?:Runner\w*Tests|Mutation/Trace(?:TableRule|Generator)Tests)\.swift$', t['file']):
        continue
    doc = doc_of(t)
    seen = set()
    for m in ID_RE.finditer(doc):
        rid = m.group(1)
        if rid in seen:
            continue
        if re.match(r'^C\d+$', rid) and design_citation(doc, m, t['target']):
            DESIGN_CITED['DS-' + rid] += 1
            continue
        seen.add(rid)
        cited[rid].append(t)
        CITES[t['ref']].add(rid)

# ---------------------------------------------------------------------------------------------------------------
# Rows of the architecture documents by first-cell id, for the tests they name. PLAN.md is left out: its section 3
# grid holds several C-numbers per line, none of whose tests belong to the others.
DOCS = ['docs/ARCHITECTURE.md', 'docs/architecture/00-backbone.md',
        'docs/architecture/10-process-and-notifications.md', 'docs/architecture/20-data-core.md',
        'docs/architecture/30-e2ee-and-identity.md', 'docs/architecture/40-edge-and-surface.md',
        'docs/architecture/50-agent-access.md']
# A table's test cells are the columns its header names for tests (ES 4.3's "Check" is its acceptance test). A table
# without one (PN 0.1's decisions, PN 1.15's agent resource limits, AA 0.1 and 0.4, PLAN 3's grid) names no test, so an
# id one of its other cells mentions (a "Why (section)" or a mechanism's "BB-A22's agent peaked at ...") only suggests
# that row's tests.
TEST_HEADER = re.compile(r'^(?:Tests?|Regression tests?|Protected by \((?:gating count|counted test)\)|Enforced by|Check)$')
TEST_HEADERS_SEEN = collections.Counter()


def split_cells(line):
    return [c.strip() for c in line.strip().strip('|').split('|')]


def table_header(rel, index):
    """The header cells of the table that holds line `index` (0-based) of `rel`."""
    lines = file_lines(rel)
    j = index
    while j > 0 and lines[j - 1].startswith('|'):
        j -= 1
    return split_cells(lines[j])


def test_columns_text(rel, index, cells, skip_first=False):
    """The text of a table row's test columns. `skip_first` leaves out the first column, which holds the id the row
    is found by: ES 4.4's fault rows open with their tests' ids ("BB-A15, BB-A19"), and BB-A19 is not a test of BB-A15's
    requirement."""
    header = table_header(rel, index)
    if len(header) != len(cells):
        print('warning: %s:%d has %d cells under a header of %d' % (rel, index + 1, len(cells), len(header)), file=sys.stderr)
    cols = [k for k, h in enumerate(header) if TEST_HEADER.match(h) and not (skip_first and k == 0)]
    for k in cols:
        TEST_HEADERS_SEEN[header[k]] += 1
    return ' '.join(cells[k] for k in cols if k < len(cells))


row_texts = collections.defaultdict(list)
row_test_texts = collections.defaultdict(list)
for rel in DOCS:
    for index, line in enumerate(file_lines(rel)):
        if not line.startswith('|'):
            continue
        first = line.split('|')[1].strip()
        m = re.match(r'^(BB-A\d+[a-z]?|PN-[TSPMD]\d+[a-z]?|AA-[A-Z]+\d+[a-z]?|ES-[BS]\d+[a-z]?|C\d+)\b', first)
        if m:
            row_texts[m.group(1)].append(line)
            row_test_texts[m.group(1)].append(test_columns_text(rel, index, split_cells(line), skip_first=True))

# A test the documents name: `name`, `name()`, `Suite/name`, or `SuiteTests.name` with an argument-label list
# (`NotificationCrashMatrixTests.notificationMatrixPresentsEachMessageOnceAtEveryBoundary(of:)`). A member of another
# type (`LedgerMemory.candidateRowsRead`) or a call with arguments (`afterIdentityStep(13)`) is no test.
NAME_RE = re.compile(r'`(?:([A-Z][A-Za-z0-9]+)/|([A-Z][A-Za-z0-9]*Tests)\.)?([a-z][A-Za-z0-9]{11,})(?:\((?:[a-z][A-Za-z0-9]*:)*\))?`')


def resolve(suite, name):
    cands = [t for t in by_name.get(name, []) if t['ref']]
    if suite:
        narrowed = [t for t in cands if suite in t['types']]
        if narrowed:
            cands = narrowed
    return cands


SUITE_RE = re.compile(r'`([A-Z][A-Za-z0-9]*Tests)`')

# A report scenario the documents name (`access.idle`, `call.setup`, `system.wakeToLiveLargeAccount.*`): lowerCamel
# words joined by dots, a trailing `.*` for every figure under it.
SCENARIO_RE = re.compile(r'`([a-z][A-Za-z0-9]*(?:\.[A-Za-z][A-Za-z0-9]*)+)(?:\.\*)?`')


def suite_tests(name):
    """Every test of a suite the documents name."""
    return sorted([t for t in TESTS if t['ref'] and name in t['types'] and not harness(t)], key=lambda t: t['name'])


def kind_of(rid):
    """The kind of a row id, the part before its number: `PN-S` for PN-S12, `C` for C77, `AA-B` for AA-B11."""
    return re.match(r'^(\D*)', rid).group(1)


def bracket_after(text, at):
    """The span (open, close) of the bracket that opens at `at` or after blanks only, or None."""
    after = re.match(r'\s*([(\[])', text[at:])
    if not after:
        return None
    open_at = at + after.start(1)
    close = {'(': ')', '[': ']'}[after.group(1)]
    depth, k = 0, open_at
    while k < len(text):
        if text[k] == after.group(1):
            depth += 1
        elif text[k] == close:
            depth -= 1
            if depth == 0:
                break
        k += 1
    return (open_at, k)


def in_brackets(text, at):
    """Whether position `at` of `text` lies inside round brackets."""
    depth = 0
    for ch in text[:at]:
        if ch == '(':
            depth += 1
        elif ch == ')':
            depth = max(0, depth - 1)
    return depth > 0


def locating_spans(text):
    """The spans of a text that say where a named test lives: the brackets right after a backticked test name
    (`name` (`SuiteTests`, `HostRig`), `name` [unit, `SuiteTests`: ...]) and the backticked word after `name` in."""
    spans = []
    for m in NAME_RE.finditer(text):
        span = bracket_after(text, m.end())
        if span:
            spans.append(span)
            continue
        inside = re.match(r'\s+in\s+(`[^`]+`)', text[m.end():])
        if inside:
            spans.append((m.end() + inside.start(1), m.end() + inside.end(1)))
    return spans


def scenarios_of(text, m):
    """The report scenarios that narrow the suite at match `m` of `text` to the tests that record them: those in the
    bracket right after it (`AgentAccessReportTests` (`access.connect`, the footprint of 16 connections)) and the one
    written before it (`call.setup` in `CallSetupReportTests`)."""
    span = bracket_after(text, m.end())
    if span:
        inside = SCENARIO_RE.findall(text[span[0]:span[1]])
        if inside:
            return inside
    before = re.search(SCENARIO_RE.pattern + r'\s+in\s+$', text[:m.start()])
    return [before.group(1)] if before else []


def possessive_scenario(text, m):
    """Whether the suite at match `m` is written with a possessive and a scenario of it (`AgentAccessReportTests`'
    `access.idle`): the text points at that suite's scenario in passing (AA-P16: "the footprint A/B is AA-B1's report
    (`AgentAccessReportTests`' `access.idle`), never this check's")."""
    return re.match(r"'\s*" + SCENARIO_RE.pattern, text[m.end():]) is not None


def writes_scenario(text, scenario):
    """Whether Swift text writes the scenario or a figure under it as a string literal (`"access.idle.cpu"`)."""
    return ('"%s"' % scenario) in text or ('"%s.' % scenario) in text


def scenario_tests(suite, scenario):
    """The tests of a report suite that record the scenario: those whose body writes it or whose doc comment names it
    (`access.idle`), or the suite's one test when a helper of its file writes it (WakeToLiveReportTests)."""
    tests = suite_tests(suite)
    hits = [t for t in tests if writes_scenario(body_of(t), scenario)
            or re.search(r'`%s(?:\.[^`]*)?`' % re.escape(scenario), doc_of(t))]
    if not hits and len(tests) == 1 and writes_scenario('\n'.join(file_lines(tests[0]['file'])), scenario):
        hits = tests
    return hits


def owners_of(text, m, rid):
    """The rows of `rid`'s kind in the bracket right after the suite at match `m`, which give the suite to those rows:
    `LedgerCrashPointTests` (PN-S59) in PN-S4's row is PN-S59's suite. A row of another document there
    (`LargeCatchUpReportTests` (BB-A22) in PN 1.15) only says whose the suite is too."""
    span = bracket_after(text, m.end())
    if not span or not rid:
        return set()
    return set(x for x in ID_RE.findall(text[span[0]:span[1]]) if kind_of(x) == kind_of(rid))


def suite_share(suite, rid):
    """The tests of a suite the documents name whole that are the row's: when the doc comments of some of them cite
    the row, those; otherwise every test but those whose doc comment cites another row of the row's kind (PN-S10's
    tests where PN-S12's row names their suite)."""
    tests = suite_tests(suite)
    if not rid:
        return tests
    citing = [t for t in tests if rid in CITES[t['ref']]]
    if citing:
        return citing
    kind = kind_of(rid)
    return [t for t in tests if not any(kind_of(x) == kind for x in CITES[t['ref']])]


class Named:
    """What a text names: `tests`, the test `missing` names no file declares, and the (suite, scenario) pairs whose
    scenario no test of the suite records (`unrecorded`)."""

    def __init__(self):
        self.tests, self.missing, self.unrecorded = [], [], []


def named_tests(text, test_cell=False, rid=None):
    """The tests a text names for the row `rid`: `name`, `Suite/name`, and the share of a suite it names (Named).

    A backticked suite is a location, and adds nothing, when it stands in the brackets right after a named test, after
    "`name` in", in brackets that place tests the text names (against tuwunel (`AgentBundleGuiTests`), where the text
    names tests of that suite), or with a possessive and a scenario (`Suite`' `access.idle`). A suite narrowed to report
    scenarios (`Suite` (`access.connect`, ...), `call.setup` in `Suite`) gives the tests that record them, and a
    scenario none records is `unrecorded`. A suite with other rows of the row's kind in the bracket after
    it (`LedgerCrashPointTests` (PN-S59) in PN-S4's row) is theirs. Any other suite is named whole and gives the row's share of it
    (suite_share). In a cell that holds tests (`test_cell`), every unresolved lowerCamel name is missing; elsewhere only
    a long one that no file of the repository mentions, so a type or function named in prose is not taken for a
    test."""
    named = Named()
    seen = set()
    spans = locating_spans(text)
    for m in NAME_RE.finditer(text):
        suite, name = m.group(1) or m.group(2), m.group(3)
        if name in seen:
            continue
        seen.add(name)
        c = resolve(suite, name)
        if c:
            named.tests.extend(c)
        elif test_cell and sum(1 for ch in name if ch.isupper()) >= 2:
            named.missing.append(name)
        elif sum(1 for ch in name if ch.isupper()) >= 3 and len(name) >= 20 and name not in KNOWN_WORDS:
            named.missing.append(name)
    placed = set(s for t in named.tests for s in t['types'])
    for m in SUITE_RE.finditer(text):
        suite = m.group(1)
        if any(start <= m.start() <= end for start, end in spans):
            continue
        if (suite in placed and in_brackets(text, m.start())) or possessive_scenario(text, m):
            continue
        scenarios = scenarios_of(text, m)
        if scenarios:
            for scenario in scenarios:
                hits = scenario_tests(suite, scenario)
                named.tests.extend(hits)
                if not hits:
                    named.unrecorded.append((suite, scenario))
            continue
        owners = owners_of(text, m, rid)
        if owners and rid not in owners:
            continue
        named.tests.extend(suite_share(suite, rid))
    return named


def test_cells(rid):
    """The text of the cells of a requirement's own row that hold tests: the columns its table's header names for
    tests ("Test", "Regression test(s)", a budget's "Protected by (gating count)" or "(counted test)", a rule's
    "Enforced by"); empty for a table without one."""
    req = REQ_BY_ID.get(rid)
    cells = (req or {}).get('cells') or []
    if not cells or not req.get('path'):
        return ''
    return test_columns_text(req['path'], req['line'] - 1, cells)


def own_test_texts(rid):
    """The test cells of every row the documents give the id: its requirement row and the rows of other tables that
    open with it."""
    return [test_cells(rid)] + row_test_texts.get(rid, [])


def expand_ranges(text):
    def rep(m):
        prefix, a, b = m.group(1), int(m.group(2)), int(m.group(3))
        if b < a or b - a > 40:
            return m.group(0)
        return ', '.join(f'{prefix}{k}' for k in range(a, b + 1))
    return re.sub(r'\b(BB-A|PN-[TSPM]|AA-[A-Z]+|ES-[BS]|C)(\d+) to \1(\d+)\b', rep, text)


def referenced_ids(text):
    return [m for m in ID_RE.findall(expand_ranges(text))]


# ---------------------------------------------------------------------------------------------------------------
# A row's tests with where each came from: named (the documents name it for the row), cited (a doc comment cites
# the row's id), rule (a lint rule's fixtures or its own rule test file), generic (the manifest and example tests of
# every operation), search (a name, symbol or body search). A row inherits the provenance of the rows it refers to.
class Found:
    def __init__(self):
        self.tests = []
        self.prov = {}
        self.missing = []
        # (suite, scenario) pairs the row names whose scenario no test of the suite records, and the rows whose
        # variant the row's test cell names ("PN-S18 variant"), which no test is.
        self.unrecorded = []
        self.variants = []

    def add(self, tests, prov):
        for t in tests:
            if not t['ref']:
                continue
            if t['ref'] not in self.prov:
                self.tests.append(t)
                self.prov[t['ref']] = prov
            elif self.prov[t['ref']] != 'named' and prov == 'named':
                self.prov[t['ref']] = 'named'
        return self

    def merge(self, other, prov=None):
        """Every test of `other`, found as `other` found it or as `prov`."""
        for t in other.tests:
            self.add([t], prov or other.prov[t['ref']])
        return self

    def flags(self):
        return set(self.prov[t['ref']] for t in self.tests)


def uniq(tests):
    out, seen = [], set()
    for t in tests:
        if t['ref'] and t['ref'] not in seen:
            seen.add(t['ref'])
            out.append(t)
    return out


def own_text(rid):
    req = REQ_BY_ID.get(rid)
    return req['text'] if req else ''


direct_cache = {}


def direct_tests(rid):
    """The tests the documents name in the row (or in the requirement's own text), then those whose doc comment cites
    the id."""
    if rid in direct_cache:
        return direct_cache[rid]
    found = Found()
    missing = []
    for text in row_texts.get(rid, []) + [without_owed_reason(rid, own_text(rid))]:
        named = named_tests(text, rid=rid)
        found.add(named.tests, 'named')
        missing += named.missing
        found.unrecorded += [x for x in named.unrecorded if x not in found.unrecorded]
    for text in own_test_texts(rid):
        missing += named_tests(without_owed_reason(rid, text), test_cell=True, rid=rid).missing
    found.add(cited.get(rid, []), 'cited')
    found.missing = sorted(set(missing) - {t['name'] for t in found.tests})
    direct_cache[rid] = found
    return found


def without_owed_reason(rid, text):
    """`text` without the words of the row's test cell that say why its design still owes the count test ("*Report
    only* until a count test lands (CR-W13-123): ... are not among the large tables the plan check refuses to scan
    (`StatementPlanTests/hotStatementsNeverScanLargeTables`)", DC 10.6's filtered list): a test they name is the check
    that does not cover the row, never its test."""
    cell = test_cells(rid)
    m = OWED.search(cell)
    reason = cell[m.end():] if m else ''
    return text.replace(reason, '') if reason.strip() and names_a_thing(reason) else text


def variant_ids(text):
    """The row ids a text writes as "<id> variant" (PN 2.3's V6: "PN-S18 variant"): a variant of that row's test,
    which is not that row's test."""
    return set(m.group(1) for m in re.finditer(ID_RE.pattern + r'\s+variants?\b', expand_ranges(text)))


def named_thing(span):
    """Whether a backticked span names a test, a suite or a report scenario (`name`, `Suite/name`, `SuiteTests`,
    `app.mediaScroll`, `app.*`), not a type, a setting or a profile (`skewed-age`, `Contents/MacOS/Fabric`)."""
    return bool(NAME_RE.fullmatch(span) or SUITE_RE.fullmatch(span) or SCENARIO_RE.fullmatch(span)
                or re.fullmatch(r'`[a-z][A-Za-z0-9]*\.\*`', span))


def names_a_thing(text):
    return any(named_thing(m.group(0)) for m in re.finditer(r'`[^`]*`', text))


def bracket_depths(text):
    """The round and square bracket depth at each position of `text` (a bracket counts at its own depth's inside, so
    `(` sits at the outer depth and `)` at the inner), backticked spans opaque."""
    depths, depth, ticks = [], 0, False
    for ch in text:
        if ch == '`':
            ticks = not ticks
        if not ticks and ch in '([':
            depths.append(depth)
            depth += 1
            continue
        if not ticks and ch in ')]':
            depth = max(0, depth - 1)
        depths.append(depth)
    return depths


def clause_before(text, depths, at):
    """The text of the clause `at` ends, at `at`'s bracket depth, nested brackets' contents left out: a clause starts
    after a `;`, a `:`, a `,` that is not a digit group (2,000), a sentence's end or the open of its bracket."""
    level, out, k = depths[at] if at < len(depths) else 0, [], at - 1
    ticks = False
    while k >= 0:
        ch = text[k]
        if ch == '`' or ticks:
            ticks = ticks != (ch == '`')
            if depths[k] == level:
                out.append(ch)
            k -= 1
            continue
        if depths[k] < level:
            break
        if depths[k] == level:
            if ch in ';:' or (ch == ',' and not (text[k - 1:k].isdigit() and text[k + 1:k + 2].isdigit())) \
                    or (ch == '.' and text[k + 1:k + 2].isspace()):
                break
            out.append(ch)
        k -= 1
    return ''.join(reversed(out))


def bracket_open(text, depths, at):
    """Where the innermost bracket around position `at` (inside a bracket) opens."""
    level, start = depths[at], at
    while start > 0 and not (depths[start - 1] == level - 1 and text[start - 1] in '(['):
        start -= 1
    return start - 1


def enclosing_bracket(text, depths, at):
    """The content of the innermost bracket around position `at`, or None at the top level."""
    if not depths or depths[at] == 0:
        return None
    level = depths[at]
    start = bracket_open(text, depths, at) + 1
    end = at
    while end < len(text) and depths[end] >= level:
        end += 1
    return text[start:end]


def in_bracket_after_named(text, depths, at):
    """Whether position `at` sits in a bracket that opens after a named test or scenario in its clause, or in a bracket
    inside one, wherever it sits in that bracket: "`name` (PN-S18)", "`name` (with PN, PN-S18)", "`name` (class and
    thread censuses; also ES-S6 of 4.3)", "`name` (C8's, above: ...)". What such a bracket holds is about that test, so
    an id there says where it lives or what it covers. The clause before each bracket judges it, never the clauses
    inside it before the id."""
    while 0 <= at < len(depths) and depths[at] > 0:
        at = bracket_open(text, depths, at)
        if at < 0:
            return False
        clause = clause_before(text, depths, at)
        if names_a_thing(clause) and not coordinated(clause):
            return True
    return False


def coordinated(clause):
    """Whether a clause that names a test ends in "and" or "or" after its last named thing (and that thing's bracket):
    the id after it is another item of the list (`LaunchPathTests/...` and ES-B1's other counts), not a word about
    that test."""
    last = [m for m in re.finditer(r'`[^`]*`', clause) if named_thing(m.group(0))][-1]
    return re.fullmatch(r'\s*(?:\(\)|\[\])?\s*(?:and|or)\s+', clause[last.end():]) is not None


def names_a_test(text):
    """Whether a text names a test or a suite (`name`, `Suite/name`, `SuiteTests`), not only a scenario or a pipeline
    point (`sync.afterParse`, which PN-S3's cases are at)."""
    return any(NAME_RE.fullmatch(m.group(0)) or SUITE_RE.fullmatch(m.group(0)) for m in re.finditer(r'`[^`]*`', text))


def clause_after(text, depths, at):
    """The text from `at` to the end of its clause at `at`'s bracket depth, nested brackets kept: a clause ends at a
    `;`, a `:`, a `,` that is not a digit group (2,000), a sentence's end or the close of its bracket."""
    level, k, ticks = (depths[at] if at < len(depths) else 0), at, False
    while k < len(text):
        ch = text[k]
        if ch == '`':
            ticks = not ticks
        elif not ticks:
            if depths[k] < level:
                break
            if depths[k] == level and (ch in ';:' or (ch == ',' and not (text[k - 1:k].isdigit() and text[k + 1:k + 2].isdigit()))
                                       or (ch == '.' and (k + 1 == len(text) or text[k + 1].isspace()))):
                break
        k += 1
    return text[at:k]


# "<noun> tests of <id>" (C75's "thumbnail and key-query tests of C51"): part of that row's tests, none named.
TESTS_OF = re.compile(r'\b(?!(?:the|all|every|its)\b)[a-z][\w-]*\s+tests?\s+of\s+$')
# "<id> <noun> test" (ES 2.3's "I C52 wake test"): a narrower noun.
NARROWER_TEST = re.compile(r'\s+(?!tests?\b)(?:[a-z][\w-]*\s+){1,3}tests?\b')


def test_cell_ids(text):
    """The row ids a test cell names, as (standing, delegated).

    Standing: the row's test reference, an id that stands on its own, alone or in a list of ids ("BB-A4, BB-A5"), in a
    bracket of its own after prose ("no such thread (BB-A28)"), as "<id> tests" or as "<id>'s count" or "<id>'s other
    counts" (the gating count of a budget is its tests): the row takes that row's tests as named.

    Delegated: an id whose own words name part of that row's tests and no test of it, a narrower noun ("C52 wake test"),
    "<noun> tests of <id>" ("thumbnail and key-query tests of C51") or "<id>'s <noun>" other than a count (BB-A7's
    "PN-S3's cases at `sync.afterParse` ...", PN-S46's "PN-T14's quarantine, repair and coalescing interleavings",
    PN-BUD6's "BB-A23's held commit"): the row takes that row's tests whatever its own count, with the W15.3 gap for
    tests of a row its text mentions (row_tests), since the design hands it part of them without naming which.

    Neither (a mention, as the prose's are): an id that only says where a named test or scenario lives, or gives
    context: a possessive before a named test, or one whose noun a test or suite names (PN-S3's `handover...`, ES-B14's
    count (`InlineImageTests/...`), PN-S28b's report (`AgentSoakGuiReportTests`)); an id beside a named test in the same
    bracket ((BB-A6, `handoversKeepAtMostOneSyncInFlight`)) or right before one (PN-S28c `idleHoursLeaveNoResidue`,
    PN-P7 (`AgentBundleGuiTests/...`)); an id after a named scenario or test in its clause (`app.mediaScroll` ... is its
    report (ES-S4); `AppGuiReportTests` runs the `app.*` scenarios of ES-B1, ...); and any id in a bracket that opens
    after a named scenario or test in its clause, wherever it sits in the bracket and in any form above, delegating
    ones too (in_bracket_after_named: `HandoverResidueSystemTests/handoversLeaveNoResidue` (PN-S28), ES law 14's
    `CallSystemTests/...` (with PN, PN-S18), ES 2.1's C80 `AgentBundleGuiTests/...` (class and thread censuses; also
    ES-S6 of 4.3), EI 2.1's C41 `handoverAtEverySendPointNeverReusesAnIndexOrChain` (C8's, above: ...)).

    A list of ids joined by commas or "and" is read as one: what comes before its first id or after its last id judges
    them all, but a named test right after the list is only its last id's."""
    text = expand_ranges(text)
    depths = bracket_depths(text)
    runs = []
    for m in ID_RE.finditer(text):
        if runs and re.fullmatch(r'\s*(?:,\s*(?:and\s+)?|and\s+)', text[runs[-1][-1].end():m.start()]):
            runs[-1].append(m)
        else:
            runs.append([m])
    standing, delegated = set(), set()
    for run in runs:
        first, last = run[0], run[-1]
        if in_bracket_after_named(text, depths, first.start()):
            # A mention in any form, also "<id>'s", a narrower noun or "<noun> tests of <id>".
            continue
        after = text[last.end():]
        span = bracket_after(after, 0)
        located = span is not None and names_a_test(after[span[0]:span[1] + 1])
        if TESTS_OF.search(text[:first.start()]):
            # Part of the rows' tests, unless a bracket right after names the test it means.
            if not located:
                delegated |= set(m.group(1) for m in run)
            continue
        if re.match(r"['’]s\b", after):
            rest = after[2:]
            count = re.match(r'\s+(?:other\s+)?counts?\b', rest)
            if count:
                span = bracket_after(rest, count.end())
                if span and names_a_thing(rest[span[0]:span[1] + 1]):
                    continue
                ids = run
            else:
                # A possessive before a named thing locates it; one before a noun that no test or suite of its clause
                # names hands the row part of the rows' tests.
                if not re.match(r'\s*`', rest) and not names_a_test(clause_after(text, depths, last.end() + 2)):
                    delegated |= set(m.group(1) for m in run)
                continue
        else:
            narrower = NARROWER_TEST.match(after)
            if narrower:
                if not names_a_test(clause_after(text, depths, last.end() + narrower.end())):
                    delegated |= set(m.group(1) for m in run)
                continue
            ids = run
            if re.match(r'\s*`', after) and names_a_thing(after[:after.find('`', after.find('`') + 1) + 1]):
                ids = run[:-1]
            elif span and names_a_thing(after[span[0]:span[1] + 1]):
                ids = run[:-1]
        inside = enclosing_bracket(text, depths, first.start())
        if inside is not None and names_a_thing(inside):
            continue
        clause = clause_before(text, depths, first.start())
        if not (names_a_thing(clause) and not coordinated(clause)):
            standing |= set(m.group(1) for m in ids)
    return standing, delegated


def rows_in_words(rid, text):
    """The rows of the row's own table a test cell names by their first cell and their count ("the Main thread
    row's count", BB 9.1's first sign-in): that row's gating count is the row's test, as "<id>'s count" is."""
    req = REQ_BY_ID.get(rid) or {}
    found = set()
    for m in re.finditer(r"\bthe ([A-Z][^;:,.()`]*?) row's counts?\b", text):
        same = [r['id'] for r in REQS if r.get('path') == req.get('path') and kind_of(r['id']) == kind_of(rid)
                and (r.get('cells') or [''])[0].lower() == m.group(1).lower()]
        if len(same) != 1:
            raise SystemExit('gen_trace.py: %s names "the %s row", which %s rows of its table open with'
                             % (rid, m.group(1), len(same) or 'no'))
        found.add(same[0])
    return found


def cell_rows(rid):
    """The rows a row's test cells name, as (standing, delegated) (test_cell_ids): the standing ones are its test
    references, with, for a test cell that reads "as above" (PN 2.3's MP1 to MP9, MP11), the rows of the row's mechanism
    cell; the delegated ones hand it part of their tests without naming one."""
    ids, delegated = set(), set()
    for text in own_test_texts(rid):
        standing, handed = test_cell_ids(text)
        ids |= standing | rows_in_words(rid, text)
        delegated |= handed
    if test_cells(rid).strip() == 'as above':
        ids |= set(referenced_ids((REQ_BY_ID[rid]['cells'] + [''])[1]))
    return ids, delegated - ids


def row_tests(rid):
    """A row's tests: its own (direct_tests), then every own test of each row its test cells name on its own (cell_rows,
    test_cell_ids' standing ids), whatever its own count, found as that row found it; every own test of each row whose
    own words in a test cell hand it part of that row's tests without naming one ("thumbnail and key-query tests of
    C51", "PN-S3's cases at ...", "C52 wake test"), whatever its own count, as a suggestion (`ref`, a W15.3 gap); and,
    only when it has fewer than two tests of its own, every own test of each row its prose or its test cells only
    mention, as a suggestion too. A row's own tests are those the documents name in its rows and those whose doc comment
    cites it, never those of the rows it names in turn. A row written as "<id> variant" gives none of its tests: the
    variant is a test of its own, which the Gap names."""
    direct = direct_tests(rid)
    found = Found().merge(direct)
    found.missing = list(direct.missing)
    found.unrecorded = list(direct.unrecorded)
    in_test_cell, delegated = cell_rows(rid)
    texts = row_texts.get(rid, []) + [own_text(rid)]
    variants = variant_ids(' '.join(texts))
    found.variants = sorted(variants - {rid})
    suggest = len(found.tests) < 2
    mentioned = referenced_ids(' '.join(texts))
    for ref_id in list(dict.fromkeys(mentioned + sorted((in_test_cell | delegated) - set(mentioned)))):
        if ref_id == rid or ref_id in variants:
            continue
        if ref_id in in_test_cell:
            found.merge(direct_tests(ref_id))
        elif ref_id in delegated or suggest:
            found.merge(direct_tests(ref_id), 'ref')
    return found


PREFERRED = ['FabricIntegrationTests', 'FabricInteropTests', 'FabricSystemTests']


def rank(tests, prefer=PREFERRED):
    def key(t):
        try:
            p = prefer.index(t['target'])
        except ValueError:
            p = len(prefer)
        return (p, t['target'], t['name'])
    return sorted(tests, key=key)


def by_ref(ref):
    for t in TESTS:
        if t['ref'] == ref:
            return t
    raise SystemExit('missing ' + ref)


RULE_FILE = re.compile(r'^Tests/FabricToolingTests/(?:AgentAccess/)?Lint\w*RuleTests\.swift$|^Tests/FabricToolingTests/Mutation/Trace(?:Table|Record)\w*Tests\.swift$')


def lint_rule_tests(n):
    """A lint rule's fixtures (the two fixture tests run every rule over its folders under Fixtures/lint) and the
    tests of the rule test files whose bodies name the rule."""
    found = Found()
    folder = os.path.join(ROOT, 'Tests/FabricToolingTests/Fixtures/lint/L%d' % n)
    if os.path.isdir(folder):
        names = os.listdir(folder)
        if any(x.startswith('bad') for x in names):
            found.add([by_ref(FIXTURE_PAIR[0])], 'rule')
        if any(x.startswith('good') for x in names):
            found.add([by_ref(FIXTURE_PAIR[1])], 'rule')
    pat = re.compile(r'(?<![A-Za-z0-9-])L%d(?![0-9])' % n)
    own = [t for t in TESTS if t['ref'] and RULE_FILE.match(t['file']) and pat.search(body_of(t))]
    found.add(sorted(own, key=lambda t: t['name']), 'rule')
    return found


endpoint_type = {}
for dp, dn, fn in os.walk(os.path.join(ROOT, 'Sources/FabricAPI')):
    for f in fn:
        if not f.endswith('.swift'):
            continue
        text = open(os.path.join(dp, f), encoding='utf-8').read()
        m = re.search(r'static let operation = OperationID\.(\w+)', text)
        s = re.search(r'\bstruct (\w+)\b', text)
        if m and s:
            endpoint_type[m.group(1)] = s.group(1)


def generated_generic(t):
    """A generated suite of AA 17.5's generic tests (one per tool and body file): its suite name holds the tool's, but
    it tests the generic property, so only the AA-G rows (which name it) trace it, never a search."""
    return '/Generic/Generated/' in t['file']


def tests_mentioning(word, targets=None):
    pat = re.compile(r'\b%s\b' % re.escape(word))
    return [t for t in TESTS if t['ref'] and not harness(t) and not generated_generic(t)
            and (not targets or t['target'] in targets) and pat.search(body_of(t))]


def tests_named(regex, targets=None):
    pat = re.compile(regex)
    return [t for t in TESTS if t['ref'] and not harness(t) and not generated_generic(t)
            and (not targets or t['target'] in targets)
            and (pat.search(t['name']) or (t['types'] and pat.search(t['types'][-1])))]


GENERIC_OPS = ['FabricAPITests/everySpecExampleRequestAndResponseRoundTrips',
               'FabricAPITests/builtRequestBodiesValidateAgainstTheOpenAPISchemas']

# ---------------------------------------------------------------------------------------------------------------
# Hand mappings (as in the first pass). No document maps a requirement of REQUIREMENTS.md, or a design rule of BB 0.1, to
# its tests, so a row whose tests come from rows chosen here ('rows', DESIGN_RULE_MAP, GRAPH_RULE_ROWS' BB-A20) or from
# tests named here ('generic') carries a W15.3 gap (HAND_GAP), as one whose tests a name search found ('kw') carries the
# search gap.
REQ_MAP = {
    'REQ-OWN-1': ('na', 'the language of every target; SwiftPM builds nothing else (BB 1.1)'),
    'REQ-OWN-2': ('rows', ['BB-G8', 'PN-P1']),
    'REQ-OWN-3': ('rows', ['BB-L14']),
    'REQ-OWN-4': ('rows', ['ES-B1', 'ES-B2', 'ES-B3', 'LAW-11', 'LAW-22']),
    'REQ-OWN-5': ('rows', ['LAW-1', 'BB-A4', 'PN-S1', 'AA-I1']),
    'REQ-OWN-6': ('generic', ['FabricAPITests/manifestMatchesSpecOperations', 'FabricAPITests/identityManifestMatchesSpecOperations']),
    'REQ-OWN-7': ('rows', ['BB-B4', 'BB-L3']),
    'REQ-OWN-8': ('rows', ['LAW-23', 'BB-A17']),
    'REQ-OWN-9': ('rows', ['PN-S1', 'PN-S2', 'PN-S3']),
    'REQ-OWN-10': ('kw', r'standingFollowsTheRegistryAtEachRequest|demandPublishedThroughTheSinkReachesTheServingStanding|unreadableStandingNeitherUnregistersNorRuns|aNewToolNeedsNoFrameworkEdit'),
    'REQ-OWN-11': ('na', 'the conjunction of REQ-OWN-1 to REQ-OWN-10; each has its row'),
    'REQ-NOTIFY-1': ('rows', ['PN-S1', 'PN-T1']),
    'REQ-NOTIFY-2': ('rows', ['PN-S2', 'PN-P1']),
    'REQ-NOTIFY-3': ('rows', ['BB-A1', 'BB-A2', 'BB-A3', 'C3']),
    'REQ-NOTIFY-4': ('rows', ['PN-S3', 'C1', 'C2']),
    'REQ-NOTIFY-5': ('rows', ['PN-S4', 'PN-S5']),
    'REQ-NOTIFY-6': ('rows', ['PN-S28', 'PN-P7']),
    'REQ-NOTIFY-7': ('na', 'a possible later addition; nothing is built, so nothing can break'),
    'REQ-NOTIFY-8': ('rows', ['PN-S1', 'PN-S2', 'PN-S3']),
    'REQ-DECISION-1': ('rows', ['ES-S2']),
    'REQ-DECISION-2': ('na', 'which counterparts the tests use; reviewed per package (PLAN 0, Tests)'),
    'REQ-DECISION-3': ('rows', ['BB-L2']),
    'REQ-DECISION-4': ('kw', r'(?i)sync.*(V3|Classic)|classicSync'),
    'REQ-DECISION-5': ('na', 'how the work is organised, not a property of the code'),
    'REQ-DECISION-6': ('rows', ['PN-P2']),
    'REQ-AGENT-1': ('kw', r'standingFollowsTheRegistryAtEachRequest|demandPublishedThroughTheSinkReachesTheServingStanding|unreadableStandingNeitherUnregistersNorRuns'),
    'REQ-AGENT-2': ('rows', ['AA-T21', 'AA-L1', 'AA-L8']),
    'REQ-AGENT-3': ('rows', ['AA-T17', 'AA-T24']),
    'REQ-AGENT-4': ('rows', ['AA-T22', 'AA-L2', 'AA-L6']),
    'REQ-AGENT-5': ('rows', ['AA-B1', 'AA-B2']),
    'REQ-AGENT-6': ('rows', ['AA-I1', 'AA-T1']),
    'REQ-AGENT-7': ('na', 'a pointer to the design document; its rows are the AA rows of this table'),
    'REQ-RESEARCH-1': ('na', 'how the design was made; reviewed, not tested'),
    'REQ-RESEARCH-2': ('na', 'how the design was made; reviewed, not tested'),
    'REQ-RESEARCH-3': ('na', 'a rule for the design documents; each failure mode has its C row here'),
    'REQ-RESEARCH-4': ('na', 'an illustration of REQ-RESEARCH-1; search\'s own rows are MOD-search, OP-search and its failure modes'),
    'REQ-LOG-1': ('rows', ['BB-L4', 'BB-A17']),
    'REQ-LOG-2': ('kw', r'^$'),
    'REQ-LOG-3': ('rows', ['BB-A17']),
    'REQ-LOG-4': ('rows', ['BB-L4']),
    'REQ-LOG-5': ('kw', r'(?i)signpost'),
    'REQ-LOG-6': ('kw', r'(?i)exportLogs|logExport|exportedLog|ExportLogs'),
    'REQ-LOG-7': ('na', 'how developers read logs; nothing in Fabric to break'),
    'REQ-LOG-8': ('kw', r'(?i)exportedLog|secretsNever.*Log|logsNever|neverLogged|errorPath.*Log'),
    'REQ-HARD-1': ('na', 'a rule for the people and agents who test; no code path reaches the owner\'s Element client'),
    'REQ-HARD-2': ('rows', ['BB-L16']),
    'REQ-HARD-3': ('na', 'a rule for commits, checked when changes land'),
    'REQ-HARD-4': ('rows', ['LAW-22', 'BB-L20']),
    'REQ-TEST-1': ('kw', r'(?i)flaky|verdictLine|testVerdicts'),
    'REQ-TEST-2': ('rows', ['BB-L17', 'BB-L18', 'BB-L19', 'BB-L28']),
    'REQ-TEST-3': ('rows', ['BB-L20']),
    'REQ-TEST-4': ('rows', ['LAW-22', 'BB-L20']),
    'REQ-TEST-5': ('rows', ['BB-L25', 'BB-A4']),
    'REQ-TEST-6': ('kw', r'(?i)^cost|costRun|classTarget|classCeiling'),
    'REQ-TEST-7': ('kw', r'(?i)serverFace|ServerFace'),
    'REQ-TEST-8': ('kw', r'(?i)mutationRunner'),
}

# Rows whose table names no test (PN 1.15's agent resource limits) and whose tests this trace found by the setting the
# row states: (refs, provenance, gap text).
HAND_TESTS = {
    'PN-BUD15': ([], 'search',
               'no test pins the agent\'s pragmas (DC-B21 owes the count test, CR-W13-123); PN 1.15 gives 2 MB per '
               'connection where DC 17 and ConnectionProfile give the agent\'s writer 4 MB'),
    'PN-BUD17': (['FabricToolingTests/renderedAgentPlistStartsTheAgentInTheSpaceEfficientAllocatorMode',
                'FabricToolingTests/plistCheckRefusesAnAgentPlistWithoutTheTemplatesEnvironment',
                'FabricSystemTests/hostsInTheAgentRoleStartInTheAgentsAllocatorMode'], 'setting',
               'PN 1.15 names no test for the row; these were found by the setting\'s name (MallocSpaceEfficient), and '
               'each failed under a mutant of what it guards (section 15); PN 1.15 should name them'),
}

# Budgets whose test cell points at a subsystem's tests without naming a row (BB 9.1's timeline window: "DC, ES tests
# (counts)"), by their id's kind and first cell: the row of that subsystem's table, by its first cell, whose tests this
# trace takes by hand (POINTED_GAP), and why.
POINTED_ROWS = {
    ('BB-BUD', 'Timeline window'): ('DC-M', 'Timeline: unbounded memory', 'DC 18.3\'s mode whose windows of at most 400 rows cite backbone 9.1'),
}


def pointed_row(rid):
    """The (prefix, first cell, why) of the subsystem row whose tests a row takes by hand, or None."""
    return POINTED_ROWS.get((kind_of(rid), ((REQ_BY_ID.get(rid) or {}).get('cells') or [''])[0]))


def row_by_first_cell(prefix, first):
    """The one requirement whose id starts with `prefix` and whose first cell is `first`; the generator stops when
    there is none or several, so a renamed row never drops the tests silently."""
    ids = [r['id'] for r in REQS if r['id'].startswith(prefix) and (r.get('cells') or [''])[0] == first]
    if len(ids) != 1:
        raise SystemExit('gen_trace.py: %d rows %s... open with "%s"' % (len(ids), prefix, first))
    return ids[0]


DESIGN_RULE_MAP = {
    'BB-B1': ['LAW-4', 'LAW-6'],
    'BB-B2': ['BB-A4', 'LAW-1'],
    'BB-B3': ['BB-A11', 'LAW-3'],
    'BB-B4': ['BB-A10', 'BB-L3'],
    'BB-B5': ['BB-A16'],
    'BB-B6': ['BB-A4', 'BB-A2', 'BB-L25'],
    'BB-B7': ['LAW-12'],
}

# The graph rules' `precondition`s in Package.swift (F11) are what BB-A20 edits; BB-A20 is mapped by hand (HAND_GAP), the
# rows the rule's Enforced-by cell names (G3's and G8's BB-A28, G8's BB-A32) are the design's.
GRAPH_RULE_ROWS = {'BB-G1': ['BB-A20'], 'BB-G3': ['BB-A20', 'BB-A28'], 'BB-G4': ['BB-A20'], 'BB-G8': ['BB-A20', 'BB-A28', 'BB-A32']}

MODULE_KEYWORDS = {
    'account_data': r'AccountData', 'admin': r'(?i)whois|adminSuspend|adminLock|^admin',
    'content_repo': r'(?i)media|upload|thumbnail|contentRepo', 'device_management': r'(?i)device(s)?(List|Name|Rename|Delete|Management)|deleteDevice|renameDevice',
    'dm': r'DirectMessage|directMessage|DirectChat|directChat|DirectRoom|directRoom|mDirect|\bdm[A-Z]|DM\b', 'end_to_end_encryption': r'(?i)megolm|olm|decrypt|encrypt',
    'event_annotations': r'(?i)reaction|annotation', 'event_context': r'EventContext|eventContext|contextOf|AroundTheEvent|aroundTheEvent|jumpTo|JumpTo',
    'event_replacements': r'Edit|^edit|edit[A-Z]|Replacement|replacement', 'guest_access': r'(?i)guest', 'history_visibility': r'(?i)historyVisibility|history.*visib',
    'ignore_users': r'IgnoredUser|ignoredUser|IgnoreUser|ignoreUser|IgnoreList|ignoreList', 'image_packs': r'ImagePack|imagePack|Emote|\bemote', 'index': r'(?i)clientServerIndex|specIndex|versions',
    'instant_messaging': r'(?i)roomMessage|textMessage|messageContent|msgtype|mRoomMessage', 'invite_permission': r'(?i)invitePermission|inviteBlock|blockInvites',
    'mentions': r'(?i)mention', 'moderation_policies': r'(?i)policyList|policyRule|moderationPolic', 'mutual_rooms': r'(?i)mutualRooms',
    'openid': r'(?i)openId', 'policy_servers': r'(?i)policyServer', 'presence': r'(?i)presence', 'push': r'(?i)pushRule|pusher',
    'read_markers': r'(?i)readMarker|fullyRead', 'receipts': r'(?i)receipt', 'recent_emoji': r'(?i)recentEmoji',
    'reference_relations': r'ReferenceRelation|referenceRelation|mReference|RelReference', 'report_content': r'(?i)report(Event|Room|User|Content)|abuseReport', 'rich_replies': r'(?i)reply|replies',
    'room_previews': r'RoomPreview|roomPreview|Peek|peek|SummaryPreview|summaryPreview', 'room_upgrades': r'RoomUpgrade|roomUpgrade|upgradeRoom|UpgradeRoom|Tombstone|tombstone|Predecessor|predecessor', 'search': r'(?i)search',
    'secrets': r'SecretStorage|secretStorage|SecretShar|secretShar|\bssss|Ssss|recoveryKey|RecoveryKey', 'send_to_device': r'(?i)toDevice', 'server_acls': r'ServerAcl|serverAcl|ACL',
    'server_notices': r'(?i)serverNotice', 'spaces': r'(?i)space', 'sso_login': r'SSO|Sso[A-Z]|\bsso', 'stickers': r'(?i)sticker',
    'tags': r'(?i)\btags?\b|roomTag|favourite|lowPriority', 'third_party_invites': r'(?i)thirdPartyInvite|3pidInvite',
    'third_party_networks': r'ThirdPartyNetwork|thirdPartyNetwork|ThirdPartyProtocol|thirdPartyProtocol|ThirdPartyLookup|thirdPartyLookup', 'threading': r'(?i)thread',
    'typing_notifications': r'(?i)typing', 'voip_events': r'(?i)call(Invite|Answer|Hangup|Candidates|Signal)|voip',
}

# The user-visible capabilities of PLAN W15.2, each a row of section 12: (key, title, the words the names of its tests
# start with). PLAN's "rooms and spaces", "invites and knocks" and the sign-out of "account management" are the rows the
# capability tests name (`trace rows CAP-join, CAP-leave`), and the capabilities PLAN leaves to "and the rest" that a
# capability test names (forward, mentions, display names and avatars, account settings) have rows of their own.
CAPABILITIES = [
    ('send', 'Send a message', r'send'),
    ('receive', 'Receive a message', r'receive'),
    ('edit', 'Edit a message', r'edit'),
    ('redact', 'Remove (redact) a message', r'redact'),
    ('react', 'React to a message', r'react'),
    ('reply', 'Reply to a message', r'reply'),
    ('thread', 'Reply in a thread', r'thread'),
    ('forward', 'Forward a message', r'forward'),
    ('typing', 'Typing notifications', r'typing'),
    ('presence', 'Presence', r'presence'),
    ('receipts', 'Read receipts and read state', r'readReceipt|seenBy'),
    ('mentions', 'Mentions', r'mention'),
    ('search', 'Message search', r'messageSearch'),
    ('people-search', 'People search', r'peopleSearch'),
    ('profiles', 'Profiles (own and others)', r'ownProfile|othersProfile'),
    ('display-names-avatars', 'Display names and avatars', r'displayName|avatar'),
    ('create-room', 'Create a room', r'createRoom'),
    ('direct-chat', 'Start a direct conversation', r'directMessage'),
    ('directory', 'Browse the room directory and join from it', r'directory'),
    ('join', 'Join a room by its address', r'join'),
    ('leave', 'Leave a room, or be removed from one', r'leave|removal'),
    ('spaces', 'Spaces: create, show, browse and join their rooms', r'createSpace|space|browseSpace'),
    ('space-rooms', 'Create a room in a space', r'createRoomInAChosenSpace'),
    ('invite', 'Invites: send, accept, decline', r'invite'),
    ('knock', 'Knocks: ask to join, be let in', r'knock'),
    ('calls-signalling', 'Call signalling', r'call'),
    ('media', 'Media: send, view, download', r'media|files'),
    ('notifications', 'Notifications', r'notification|readingTheRoom'),
    ('verification', 'Device and user verification', r'verif'),
    ('backup-and-recovery', 'Key backup and recovery', r'backup|recovery'),
    ('account-management', 'Account management: sign-in, password, deactivation', r'signIn|password|deactivat'),
    ('sign-out', 'Sign out', r'signOut'),
    ('account-settings', 'Account settings: status message', r'accountSettings'),
    ('storage-cleanup', 'Storage cleanup', r'storageCleanup'),
    ('moderation', 'Moderation: kick, ban, power levels', r'kick|ban|powerLevel'),
    ('pins', 'Pinned messages', r'pin'),
    ('polls', 'Polls', r'poll'),
    ('room-settings', 'Room settings: name, topic, avatar, encryption, history', r'roomSettings|rename|settings'),
    ('drafts', 'Composer drafts', r'draft'),
    ('multiple-accounts', 'Several accounts at once', r'multipleAccounts|twoAccounts|secondAccount|accountSwitch'),
    ('agent-access', 'Agent access over MCP', r'grants|reading|waiting|sending|joining'),
    ('export-logs', 'Export Logs', r'exportLogs'),
]
# The parts of a capability with capability tests that none of them drives yet, for its W15.2 gap.
CAPABILITY_PARTS = {'room-settings': 'the room\'s avatar or encryption'}
CAPABILITY_TARGET = 'FabricCapabilityTests'
CAP_ID = re.compile(r'\bCAP-([a-z0-9]+(?:-[a-z0-9]+)*)\b')


def suite_doc(t):
    """The doc comment of the type that holds a test (its outermost type), from the type's declaration in the test's
    target."""
    if not t['types']:
        return ''
    decl = re.compile(r'^\s*(?:(?:public|internal|private|fileprivate|final)\s+)*(?:struct|class|enum|actor)\s+%s\b'
                      % re.escape(t['types'][0]))
    files = [t['file']] + sorted(set(x['file'] for x in TESTS if x['target'] == t['target']) - {t['file']})
    for rel in files:
        lines = file_lines(rel)
        for i, line in enumerate(lines):
            if not decl.match(line):
                continue
            j = i - 1
            while j >= 0 and lines[j].strip().startswith('@'):
                j -= 1
            doc = []
            while j >= 0 and lines[j].strip().startswith('///'):
                doc.append(lines[j].strip()[3:])
                j -= 1
            return ' '.join(reversed(doc))
    return ''


def capability_tests():
    """The capability tests of each row of section 12, by key: a test of FabricCapabilityTests belongs to the row its
    suite's doc comment names ("trace row CAP-send"); in a suite that names several rows ("trace rows CAP-join,
    CAP-leave, CAP-invite and CAP-knock"), to the one of them whose words its name starts with (docs/TESTING.md: each
    test is named after its capability first). A test that lands in no row or in several, or a suite that names a row
    section 12 does not have, stops the generator, so no capability test is left out silently."""
    words = {key: pattern for key, _, pattern in CAPABILITIES}
    tests, errors = collections.defaultdict(list), []
    for t in sorted(TESTS, key=lambda x: (x['file'], x['line'])):
        if t['target'] != CAPABILITY_TARGET or not t['ref'] or harness(t):
            continue
        named = list(dict.fromkeys(CAP_ID.findall(suite_doc(t))))
        unknown = [key for key in named if key not in words]
        if unknown:
            errors.append('%s: its suite names %s, which section 12 has no row for' % (t['ref'], ', '.join('CAP-' + k for k in unknown)))
            continue
        rows = named if len(named) < 2 else [key for key in named if re.match(r'(?:%s)' % words[key], t['name'])]
        if len(rows) != 1:
            errors.append('%s: %s' % (t['ref'], 'its suite names no CAP row' if not named else
                                       'its name starts with the words of %s of its suite\'s rows %s'
                                       % ('none' if not rows else ' and '.join(rows), ', '.join(named))))
            continue
        tests[rows[0]].append(t)
    if errors:
        raise SystemExit('gen_trace.py: a capability test maps to no row of section 12:\n  ' + '\n  '.join(errors))
    return tests


def symbol_search(text, limit=3):
    words = []
    for m in re.finditer(r'`([A-Z][A-Za-z0-9]{5,})(?:\.[a-z][A-Za-z0-9]*)?`', text):
        if m.group(1) not in words:
            words.append(m.group(1))
    found = []
    for w in words[:4]:
        hits = rank([t for t in tests_mentioning(w) if t['gate'] == 'default'])
        found += hits[:2]
        if len(uniq(found)) >= limit:
            break
    return uniq(found)[:limit]


# ---------------------------------------------------------------------------------------------------------------
def cell_of(tests):
    parts = []
    for t in tests:
        gate = '' if t['gate'] == 'default' else f" ({t['gate']})"
        parts.append(f"`{t['ref']}`{gate}")
    return ', '.join(parts)


def clean(text, limit=150):
    text = re.sub(r'\s+', ' ', text).strip().replace('|', '/')
    if len(text) > limit:
        cut = text[:limit].rsplit(' ', 1)[0]
        text = cut.rstrip(',;:') + ' …'
    return text


SUBSYSTEM = re.compile(r'^(?:DC|EI|PN|ES)-(?:B\d+$|LAW-|M\d+$|N\d+$|[A-Z][A-Z0-9]*-?\d+$)')


def summary(rid):
    r = REQ_BY_ID.get(rid)
    if not r:
        return ''
    cells = r.get('cells') or []
    if rid.startswith('OP-'):
        return clean(r['text'])
    if rid.startswith(('DC-PROP-', 'DC-STATIC-')):
        return clean('%s (named by DC %s)' % (r['text'], '20.4' if rid.startswith('DC-PROP-') else '20.5'))
    if cells:
        if rid.startswith('DC-Q'):
            # DC 10.6: the query, then its reported target (its second cell is the statement's shape).
            text = cells[0] + ': ' + (cells[2] if len(cells) > 2 else '')
        elif rid.startswith(('LAW-', 'BB-B', 'EI-E')) or re.match(r'^BB-L\d', rid) or (SUBSYSTEM.match(rid) and not re.match(r'^ES-[BS]\d', rid)):
            text = cells[0] + ': ' + (cells[1] if len(cells) > 1 else '')
        elif rid.startswith('BB-G'):
            text = cells[1] if len(cells) > 1 else ''
        elif re.match(r'^C\d+$', rid):
            text = ''
        elif rid.startswith('MOD-'):
            text = r['text'].strip('`')
        else:
            text = cells[1] if len(cells) > 1 else ''
        text = re.sub(r'`([^`]*)`', r'\1', text)
        return clean(text)
    return clean(re.sub(r'`([^`]*)`', r'\1', r['text']))


c_titles = {}
for line in read_text('docs/ARCHITECTURE.md').split('\n'):
    m = re.match(r'^\| (C\d+) ([^|]+)\|', line)
    if m:
        c_titles[m.group(1)] = m.group(2).strip()
for rid, texts in row_texts.items():
    if re.match(r'^C\d+$', rid) and rid not in c_titles:
        for line in texts:
            cells = [c.strip() for c in line.split('|')[1:]]
            if len(cells) > 1 and cells[1]:
                c_titles[rid] = cells[1]
                break

CITED_GAP = 'tests found by a doc comment that cites the id; confirm each fails when it breaks'
HAND_GAP = 'no document names this requirement\'s tests; this trace took %s by hand; confirm each fails when it breaks'
GRAPH_HAND_GAP = ('BB 1.2 does not name %s for the rule; this trace took its tests by hand, since the rule\'s `precondition`s '
                  'are what BB-A20 edits; confirm each fails when it breaks')
VARIANT_GAP = 'the design\'s test is a %s variant that no test declares; that row\'s own tests are not this mode\'s'
REF_GAP = 'tests of a row its text mentions; confirm each fails when it breaks'
POINTED_GAP = ('the design names only "%s" for the row; this trace took the tests of %s (%s) by hand; confirm each fails '
               'when it breaks')
SEARCH_GAP = 'tests found by name or symbol search; confirm each fails when it breaks'


def gap_text(missing, extras, unrecorded=()):
    bits = []
    if missing:
        names = ', '.join(f'`{n}`' for n in missing[:3])
        more = f' and {len(missing) - 3} more' if len(missing) > 3 else ''
        bits.append(f'the design names {names}{more}, which no test declares')
    by_suite = collections.OrderedDict()
    for suite, scenario in unrecorded:
        by_suite.setdefault(suite, []).append(f'`{scenario}`')
    for suite, scenarios in by_suite.items():
        bits.append('the design names the report scenario%s %s of `%s`, which none of its tests records'
                    % ('s' if len(scenarios) > 1 else '', ' and '.join(scenarios), suite))
    for extra in extras:
        if extra and extra not in bits:
            bits.append(extra)
    return ('W15.3: ' + '; '.join(bits)) if bits else ''


# What a test cell says when the design still owes the test that gates the row: a budget's "*Report only* until a count
# test lands", "which no test pins yet", "not yet gated", or the package that owes it, which PN 1.15 and ES 1.10 name
# until its test lands (CR-W13-99): "(owed by run-17 S-CALLS)". scripts/lint/lib/Lint/Trace.pm's $OWED is the same.
OWED = re.compile(r'until a count test|no test pins|not yet gated|no gating test\b[^.;]*\byet\b|\bowed by [^);]*[^);\s]', re.I)
OWED_BY = re.compile(r'\bowed by (run-\d+ [A-Z][A-Z0-9-]*[A-Z0-9]|[A-Z][A-Za-z0-9.-]*[A-Za-z0-9])')


# What each row that owes a test leaves ungated, in the design's words (its test cell), for the Gap cell.
OWED_WORDS = {
    'DC-B13': 'no gating test bounds a keystroke\'s rows yet (the word and trigram tables are not among the plan check\'s large tables)',
    'DC-B21': 'the agent\'s cache_size and mmap_size are the connection pragmas of DC 2.1, which no test pins yet; the footprint is only a report',
    'EI-B5': 'report only for the preparation\'s transactions until a count test pins them',
    'PN-BUD11': 'an empty /sync response\'s statement steps, bounded by owned accounts and pending candidates, are not yet gated (no package owns them after CR-W13-129)',
    'PN-BUD3': 'that a call invite whose key arrives inside the grace rings at the exact instant of the manual clock',
    'BB-BUD10': 'that a call invite whose key arrives inside the grace rings at the exact instant of the manual clock',
    'BB-BUD12': 'a /sync response that changes nothing: its statement work at two volumes is not yet gated (no package owns it after CR-W13-129)',
    'DC-Q2': 'the filtered list\'s steps, which follow how many rooms the predicates skip (room_list_entry and space_closure are not among the plan check\'s large tables); no report scenario measures it yet',
    'DC-Q3': 'the Tags filter\'s steps at two store sizes (room_user_tag is not among the plan check\'s large tables); no report scenario measures it yet',
    'DC-Q5': 'no gating test bounds a keystroke\'s rows yet (the word and trigram tables are not among the plan check\'s large tables), as DC 17\'s switcher row',
    'EI-M32': 'the agent\'s resource census over simulated hours and handovers (PN-S28, PN-S28c)',
}


# A budget row: DC 17, EI 1.33, ES 1.10 and AA 14 give their own `<DOC>-B<n>`, PN 1.15's rows are `PN-BUD<n>`, BB 9.1's
# (the single source of every budget) `BB-BUD<n>` and DC 10.6's queries, each with its target and gating count, `DC-Q<n>`.
BUDGET = re.compile(r'^(?:(?:DC|EI|ES|AA)-B|PN-BUD|BB-BUD|DC-Q)\d+$')


def owed_count(rid):
    """What a row's test cell says is still owed a test ("*Report only* until a count test lands", "which no test pins
    yet", "not yet gated", "(owed by run-17 S-CALLS)"), with who owes it (the package or change request named there);
    None when it owes none."""
    text = test_cells(rid)
    m = OWED.search(text)
    if not m:
        return None
    owner = OWED_BY.search(text)
    cr = re.search(r'\bCR-W\d+-\d+\b', text)
    words = OWED_WORDS.get(rid)
    if not words:
        print('warning: %s owes a test; add its words to OWED_WORDS' % rid, file=sys.stderr)
        words = clean(re.sub(r'[`*]', '', text), 140)
    return words, owner.group(1) if owner else (cr.group(0) if cr else None)


def report_only(rid):
    """A budget whose design says no count bounds it (its gating cell starts *Report only*, ES-B19's "none (the
    owner's sliding-sync evidence, never gated)", or BB 9.1's "none: a storage figure, not work") and owes none."""
    text = test_cells(rid)
    return (text.startswith('*Report only*') or bool(re.match(r'^none(?: \([^)]*never gated\)|:)', text))) and not owed_count(rid)


def report_only_reason(rid):
    """The n/a reason of a report-only budget: the release report measures it, unless its gating cell says no report
    scenario does yet (DC 10.6's badges)."""
    if re.search(r'no report scenario measures it yet', test_cells(rid)):
        return 'report only by the design (no count bounds it); no report scenario measures it yet'
    return 'report only by the design (no count bounds it); the release report measures it'


def report_gated(found):
    """Whether every test of a row is a report (`.reportRun`), which fails only on its scenario's functional check,
    never on the figure it writes."""
    return bool(found.tests) and all(t['gate'] == 'report' for t in found.tests)


# PN 2.3's major modes: `PN-N<n>`, `PN-U<n>`, `PN-MP<n>`, `PN-V<n>`, `PN-DESKTOP-<nn>`.
PN_MODE = re.compile(r'^PN-(?:N|U|MP|V)\d+$|^PN-DESKTOP-\d+$')


def pn_mode_tests(rid, found, extras):
    """A PN 2.3 mode whose test cell says "ES tests" takes the tests of ES 2.3's row of the same mode (`PN-V4` those of
    `ES-V4`), as suggested ones; a test cell that names no test and no row ("DC tests", "FabricBench", "backbone") is
    the gap."""
    cell = test_cells(rid).strip()
    local = rid.split('-', 1)[1]
    if cell == 'as above':
        # The tests of the mechanism's rows as this trace gives them (section 3's C rows), found as they were.
        for mechanism in referenced_ids((REQ_BY_ID[rid]['cells'] + [''])[1]):
            found.merge(build(mechanism)[0])
    elif cell == 'ES tests' and ('ES-' + local) in REQ_BY_ID:
        found.merge(build('ES-' + local)[0], 'ref')
        if not found.tests:
            extras.append('the design leaves the mode to ES-%s, which has no test' % local)
    if not found.tests and not extras and cell and not referenced_ids(cell) and '`' not in cell and not cell.startswith('none'):
        extras.append('the design\'s test cell says "%s", which names no test' % clean(cell, 60))


def make_row(rid):
    """(Found, n/a reason, extra gap texts); the Found holds the tests, their provenance and the missing names."""
    found, na, extras = Found(), None, []
    if rid.startswith('REQ-'):
        kind, val = REQ_MAP[rid]
        if kind == 'na':
            na = val
        elif kind == 'rows':
            for x in val:
                found.merge(build(x)[0] if re.match(r'^(?:LAW-|BB-L|BB-B\d|BB-G)', x) else row_tests(x))
            if not found.tests:
                extras.append('no test found for the rows it rests on')
            else:
                extras.append(HAND_GAP % ('those of ' + ', '.join(val)))
        elif kind == 'generic':
            found.add([by_ref(r) for r in val], 'named')
            extras.append(HAND_GAP % 'the spec manifest\'s tests')
        elif kind == 'kw':
            found.add(rank([t for t in tests_named(val) if t['gate'] == 'default'])[:5], 'search')
            if not found.tests:
                extras.append('no test found')
    elif rid.startswith('LAW-'):
        cells = REQ_BY_ID[rid]['cells']
        text = cells[-1] if cells else ''
        named = named_tests(text, rid=rid)
        found.add(named.tests, 'named')
        found.missing, found.unrecorded = named.missing, named.unrecorded
        # A row the cell names on its own gives every test it has; one whose words hand the law part of its tests
        # (test_cell_ids' delegated ids) gives its own as suggestions whatever the law's count, and one it only
        # mentions, suggestions while the law has fewer than two tests.
        (standing, delegated), suggest = test_cell_ids(text), len(found.tests) < 2
        for x in referenced_ids(text):
            if x in standing:
                found.merge(row_tests(x))
            elif x in delegated or suggest:
                found.merge(direct_tests(x), 'ref')
        if not found.tests:
            extras.append('the matrix names "%s" but no test' % clean(re.sub(r'`', '', text), 120))
    elif re.match(r'^BB-L\d+$', rid) or re.match(r'^AA-L\d+$', rid):
        n = int(rid[4:]) + (30 if rid.startswith('AA-') else 0)
        found = lint_rule_tests(n)
        if not found.tests:
            extras.append('no fixture or rule test runs the rule')
    elif rid.startswith('BB-G') or rid.startswith('EI-E'):
        r = REQ_BY_ID[rid]
        text = r['cells'][-1] if r['cells'] else ''
        named = named_tests(r['text'], rid=rid)
        found.add(named.tests, 'named')
        found.missing, found.unrecorded = named.missing, named.unrecorded
        rows = GRAPH_RULE_ROWS.get(rid, [])
        for x in rows:
            found.merge(row_tests(x))
        # A row the Enforced-by cell names (G3's BB-A28) is the design's; BB-A20 is this trace's choice.
        by_hand = [x for x in rows if x not in referenced_ids(text)]
        if by_hand:
            extras.append(GRAPH_HAND_GAP % ', '.join(by_hand))
        for n in re.findall(r'\bL(\d+)\b', text):
            found.merge(lint_rule_tests(int(n)))
        found.merge(row_tests(rid))
        if not found.tests:
            found.add(symbol_search(r['text']), 'search')
            if not found.tests:
                extras.append('no test found')
        elif found.flags() <= {'rule'} and re.search(r'\btests?\b', re.sub(r'`[^`]*`', '', text)):
            extras.append('only the lint rule is traced; the design also names "%s"' % clean(re.sub(r'`', '', text), 90))
    elif re.match(r'^BB-B\d', rid):
        # BB 0.1 has no test column and no document maps a design rule to tests.
        for x in DESIGN_RULE_MAP[rid]:
            found.merge(build(x)[0] if x.startswith(('LAW-', 'BB-L')) else row_tests(x))
        extras.append(HAND_GAP % ('those of ' + ', '.join(DESIGN_RULE_MAP[rid])) if found.tests
                      else 'no test found for the rows it rests on')
    elif rid.startswith('OP-'):
        op = rid[3:]
        identity = op.startswith('identity-')
        opid = op[len('identity-'):] if identity else op
        case = ('identity' + opid[0].upper() + opid[1:]) if identity else opid
        tname = endpoint_type.get(case)
        specific = []
        if tname:
            specific = rank([t for t in tests_mentioning(tname) if t['gate'] == 'default' and 'Manifest' not in t['name']],
                            prefer=['FabricIntegrationTests', 'FabricInteropTests', 'FabricSystemTests', 'FabricAccountTests', 'FabricSyncTests', 'FabricAPITests'])
        generic = ['FabricAPITests/identityManifestMatchesSpecOperations' if identity else 'FabricAPITests/manifestMatchesSpecOperations']
        if not identity and REQ_BY_ID[rid]['text'] not in ('oauthRegister', 'oauthToken', 'oauthRevoke', 'oauthDeviceAuthorization', 'submitValidationToken'):
            generic += GENERIC_OPS
        found.add(specific[:4], 'search')
        found.add([by_ref(g) for g in generic], 'generic')
        if not specific:
            extras.append('only the generic manifest and example tests reach this operation; no behaviour test sends it')
    elif rid.startswith('MOD-'):
        pat = MODULE_KEYWORDS.get(rid[4:])
        found.add((rank([t for t in tests_named(pat) if t['gate'] == 'default']) if pat else [])[:6], 'search')
        if not found.tests:
            extras.append('no test found for the module')
    elif rid.startswith(('DC-PROP-', 'DC-STATIC-')):
        name = REQ_BY_ID[rid]['text']
        if name.endswith('Tests'):
            found.add(sorted([t for t in TESTS if t['ref'] and name in t['types']], key=lambda t: t['name']), 'named')
        else:
            found.add(resolve(None, name), 'named')
        if not found.tests:
            found.missing = [name]
    else:
        if rid in HAND_TESTS:
            # The row's own tests (named or cited) and the hand-found ones; never the tests of an id its prose
            # mentions (PN-BUD17's mechanism cites BB-A22's footprint, whose tests read no allocator mode).
            refs, prov, why = HAND_TESTS[rid]
            found = Found().merge(direct_tests(rid))
            found.missing = list(direct_tests(rid).missing)
            found.unrecorded = list(direct_tests(rid).unrecorded)
            found.add([by_ref(r) for r in refs], prov)
            extras.append(why)
        else:
            found = row_tests(rid)
        if pointed_row(rid):
            prefix, first, why = pointed_row(rid)
            target = row_by_first_cell(prefix, first)
            found.merge(direct_tests(target))
            extras.append(POINTED_GAP % (clean(re.sub(r'`', '', test_cells(rid)), 60), target, why))
        extras += [VARIANT_GAP % x for x in found.variants]
        if not found.tests and rid.startswith(('PN-D', 'AA-D')):
            found.add(symbol_search(REQ_BY_ID[rid]['text']), 'search')
        if PN_MODE.match(rid):
            pn_mode_tests(rid, found, extras)
        owed = owed_count(rid)
        if owed:
            words, by = owed
            extras.append('the design owes a %s test%s: %s' % ('count' if BUDGET.match(rid) else 'regression', f' ({by})' if by else '', words))
        if not found.tests and BUDGET.match(rid) and report_only(rid):
            na = report_only_reason(rid)
        elif not found.tests and not found.missing and not owed and rid not in HAND_TESTS and not extras:
            extras.append('no test found')
        elif report_gated(found) and BUDGET.match(rid) and not owed and not found.missing and not report_only(rid):
            # A budget's bound needs a count that fails; ES-S4's report suite is itself the requirement.
            extras.append('only report tests reach the budget, which fail on a scenario\'s functional check but never on its figure')
    flags = found.flags()
    if 'cited' in flags:
        extras.append(CITED_GAP)
    if 'ref' in flags:
        extras.append(REF_GAP)
    if 'search' in flags and not rid.startswith('OP-'):
        extras.append(SEARCH_GAP)
    elif 'search' in flags and 'only the generic' not in ' '.join(extras):
        extras.append('the behaviour tests were found by the endpoint type they build; confirm each fails when the operation breaks')
    return found, na, extras


build_cache = {}


def build(rid):
    if rid not in build_cache:
        build_cache[rid] = make_row(rid)
    return build_cache[rid]


# ---------------------------------------------------------------------------------------------------------------
# W15.3's trace records. Each area of W15.3 writes one record, scripts/trace/w153/<area>.json, for the rows it closes,
# and scripts/trace/w153-areas.json gives each area the rows it owns. A record's row lists the tests that fail when the
# row breaks and a proof for each: the mutant it failed under ({file, line, operator, before, after}) or the defect it
# caught (an entry of the record's `defects` with that test); or an `na` reason where the design itself withdraws or
# defers the row. The row's Tests cell becomes the record's tests (or its n/a), and its Gap keeps only what the design
# still says is missing (a test it names that no file declares, a report scenario no test records, a test it owes)
# and the tests without a proof yet. A proof whose file no longer holds the mutated text is stale: the code it broke
# has changed, so the test is proved again. Rows that take another row's tests by hand still take that row's own.
# lint L43 checks the same records in the checked tree (scripts/lint/lib/Lint/Trace.pm's records).
AREAS_PATH = 'scripts/trace/w153-areas.json'
RECORDS_DIR = 'scripts/trace/w153'
RECORD_KEYS = {'rows', 'equivalents', 'defects', 'note'}
RECORD_ROW_KEYS = {'tests', 'proof', 'na', 'note'}
PROOF_KEYS = {'test', 'mutant', 'defect', 'failed', 'note'}
MUTANT_KEYS = {'file', 'line', 'operator', 'before', 'after'}
EQUIVALENT_KEYS = MUTANT_KEYS | {'why', 'target'}
DEFECT_KEYS = {'file', 'test', 'record'}
OPERATOR_NAME = re.compile(r'^[a-z]+(?:-[a-z]+)*$')
REF_INDEX = {t['ref']: t for t in TESTS if t['ref']}
UNPROVEN_GAP = 'no proof yet in its record (%s) that %s %s when the row breaks'
STALE_GAP = 'the proof of %s in its record (%s) no longer matches its file, which changed; prove %s again'


def record_ref(ref, where):
    """The test a record names, written as the table writes it (`Target/test`, or `Target/Suite/test` where the name
    is not unique in its target), or a problem."""
    if not isinstance(ref, str):
        return None, '%s: a test is a string `Target/test`' % where
    if ref in REF_INDEX:
        return REF_INDEX[ref], None
    parts = ref.split('/')
    same = by_target_name.get((parts[0], parts[-1]), []) if len(parts) >= 2 else []
    if len(same) == 1 and same[0]['ref']:
        return None, '%s: write `%s` as `%s`' % (where, ref, same[0]['ref'])
    if len(same) > 1:
        return None, '%s: `%s` names %d tests; write it Target/Suite/test' % (where, ref, len(same))
    return None, '%s: `%s` names no test of Tests/%s' % (where, ref, parts[0])


def mutant_problems(m, where, kinds=MUTANT_KEYS):
    """What makes a mutant ({file, line, operator, before, after}) unreadable."""
    if not isinstance(m, dict):
        return ['%s: the mutant is an object {file, line, operator, before, after}' % where]
    problems = ['%s: unknown field `%s`' % (where, k) for k in sorted(set(m) - kinds)]
    missing = sorted(MUTANT_KEYS - set(m))
    if missing:
        return problems + ['%s: the mutant lacks %s' % (where, ', '.join(missing))]
    path = m['file']
    if not isinstance(path, str) or not path or path.startswith('/') or '..' in path.split('/'):
        problems.append('%s: the mutant\'s file is a path inside the repository' % where)
    elif path.startswith('Tests/') and not path.startswith('Tests/Fixtures/'):
        problems.append('%s: the mutant is of a test file (%s); a proof breaks the code the row guards' % (where, path))
    if not isinstance(m['line'], int) or isinstance(m['line'], bool) or m['line'] < 1:
        problems.append('%s: the mutant\'s line is a whole number of at least 1' % where)
    if not isinstance(m['operator'], str) or not OPERATOR_NAME.match(m['operator']):
        problems.append('%s: the mutant\'s operator is a lower-case name (negate-condition)' % where)
    if not isinstance(m['before'], str) or not m['before'].strip() or not isinstance(m['after'], str):
        problems.append('%s: the mutant\'s before is the text it changes and its after what it wrote (empty for a removal)' % where)
    elif m['before'] == m['after']:
        problems.append('%s: the mutant\'s after equals its before, so it changes nothing' % where)
    return problems


def mutant_text_pieces(m):
    """The lines of a mutant's before text, each as the file must still hold it (reorder-awaits joins its two lines
    with ` / `)."""
    pieces = m['before'].split('\n')
    if m['operator'] == 'reorder-awaits':
        pieces = [p for piece in pieces for p in piece.split(' / ')]
    return [p.strip() for p in pieces if p.strip()]


def stale(m):
    """Whether a mutant's file is gone or no longer holds the text it changed."""
    text = read_text(m['file'])
    return not text or not all(piece in text for piece in mutant_text_pieces(m))


def load_areas():
    path = os.path.join(ROOT, AREAS_PATH)
    if not os.path.exists(path):
        return {}, []
    try:
        data = json.load(open(path, encoding='utf-8'))
    except ValueError as problem:
        return {}, ['%s: not JSON (%s)' % (AREAS_PATH, problem)]
    if not isinstance(data, dict) or not all(isinstance(v, list) and all(isinstance(x, str) for x in v) for v in data.values()):
        return {}, ['%s: an object of area keys, each with the list of row ids it owns' % AREAS_PATH]
    owner, problems = {}, []
    for key, ids in data.items():
        for rid in ids:
            if rid in owner:
                problems.append('%s: row %s belongs to both %s and %s' % (AREAS_PATH, rid, owner[rid], key))
            owner.setdefault(rid, key)
    return owner, problems


def load_records(row_ids):
    """The rows the records claim, by id: (area, rel, row entry, the record's defects), and the problems that refuse
    the run."""
    owner, problems = load_areas()
    folder = os.path.join(ROOT, RECORDS_DIR)
    names = sorted(n for n in os.listdir(folder) if n.endswith('.json')) if os.path.isdir(folder) else []
    areas = set(owner.values())
    claims = {}
    for name in names:
        key, rel = name[:-5], '%s/%s' % (RECORDS_DIR, name)
        if key not in areas:
            problems.append('%s: no area of %s is called %s' % (rel, AREAS_PATH, key))
            continue
        try:
            record = json.load(open(os.path.join(folder, name), encoding='utf-8'))
        except ValueError as problem:
            problems.append('%s: not JSON (%s)' % (rel, problem))
            continue
        if not isinstance(record, dict):
            problems.append('%s: a record is an object {rows, equivalents, defects}' % rel)
            continue
        problems += ['%s: unknown field `%s`' % (rel, k) for k in sorted(set(record) - RECORD_KEYS)]
        rows = record.get('rows', {})
        defects = record.get('defects', [])
        equivalents = record.get('equivalents', [])
        if not isinstance(rows, dict) or not isinstance(defects, list) or not isinstance(equivalents, list):
            problems.append('%s: rows is an object by row id, equivalents and defects are lists' % rel)
            continue
        defect_tests = set()
        for i, d in enumerate(defects):
            where = '%s: defects[%d]' % (rel, i)
            if not isinstance(d, dict) or set(d) != DEFECT_KEYS:
                problems.append('%s: a defect is {file, test, record}' % where)
                continue
            if not all(isinstance(d[k], str) and d[k].strip() for k in DEFECT_KEYS):
                problems.append('%s: file, test and record are text' % where)
                continue
            test, problem = record_ref(d['test'], where)
            problems += [problem] if problem else []
            defect_tests.add(d['test'])
        for i, e in enumerate(equivalents):
            where = '%s: equivalents[%d]' % (rel, i)
            problems += mutant_problems(e, where, EQUIVALENT_KEYS)
            if isinstance(e, dict) and not (isinstance(e.get('why'), str) and e['why'].strip()):
                problems.append('%s: an equivalent says why no test can tell it from the original' % where)
        for rid, entry in rows.items():
            where = '%s: row %s' % (rel, rid)
            if rid not in row_ids:
                problems.append('%s: the table has no row %s' % (where, rid))
                continue
            if owner.get(rid) != key:
                problems.append('%s: the row belongs to %s, not %s' % (where, owner.get(rid, 'no area'), key))
                continue
            if not isinstance(entry, dict):
                problems.append('%s: a row is an object {tests, proof, na, note}' % where)
                continue
            problems += ['%s: unknown field `%s`' % (where, k) for k in sorted(set(entry) - RECORD_ROW_KEYS)]
            tests, proofs, na = entry.get('tests', []), entry.get('proof', []), entry.get('na')
            if not isinstance(tests, list) or not isinstance(proofs, list) or not (na is None or isinstance(na, str)):
                problems.append('%s: tests and proof are lists, na a reason or null' % where)
                continue
            if na is not None and (not na.strip() or tests or proofs):
                problems.append('%s: an n/a row gives its reason and lists no test or proof' % where)
                continue
            if na is not None and ('|' in na or '\n' in na):
                problems.append('%s: the n/a reason is one line without `|`, as the table cell holds it' % where)
                continue
            if na is None and not tests:
                problems.append('%s: the row lists no test and no n/a reason' % where)
                continue
            if len(set(map(str, tests))) != len(tests):
                problems.append('%s: a test is listed twice' % where)
            for ref in tests:
                problems += [p for p in [record_ref(ref, where)[1]] if p]
            for j, proof in enumerate(proofs):
                at = '%s: proof[%d]' % (where, j)
                if not isinstance(proof, dict):
                    problems.append('%s: a proof is {test, mutant, failed} or {test, defect, failed}' % at)
                    continue
                problems += ['%s: unknown field `%s`' % (at, k) for k in sorted(set(proof) - PROOF_KEYS)]
                if proof.get('test') not in tests:
                    problems.append('%s: `%s` is not among the row\'s tests' % (at, proof.get('test')))
                if proof.get('failed') is not True:
                    problems.append('%s: a proof is a run in which the test failed ("failed": true)' % at)
                if ('mutant' in proof) == ('defect' in proof):
                    problems.append('%s: a proof gives the mutant the test failed under or the defect it caught' % at)
                elif 'mutant' in proof:
                    problems += mutant_problems(proof['mutant'], at)
                elif not (isinstance(proof['defect'], str) and proof['defect'].strip()):
                    problems.append('%s: the defect says what the test caught' % at)
                elif proof.get('test') not in defect_tests:
                    problems.append('%s: the record\'s defects have no entry for `%s`' % (at, proof.get('test')))
            claims[rid] = (key, rel, entry)
    return claims, problems


def record_proofs(rel, entry):
    """The tests of a claimed row without a proof, and those whose every proof is stale."""
    unproven, stale_ones = [], []
    for ref in entry.get('tests', []):
        proofs = [p for p in entry.get('proof', []) if p.get('test') == ref]
        if not proofs:
            unproven.append(ref)
        elif all('mutant' in p and stale(p['mutant']) for p in proofs):
            stale_ones.append(ref)
    return unproven, stale_ones


def names(refs):
    return ', '.join('`%s`' % r for r in refs)


def record_cell(rid, found, na, extras):
    """The Tests and Gap cells of a row a record claims."""
    key, rel, entry = CLAIMS[rid]
    kept = [e for e in extras if e.startswith('the design owes a ')]
    if entry.get('na') is not None:
        return 'n/a: ' + entry['na'].strip(), gap_text(found.missing, kept, found.unrecorded)
    unproven, stale_ones = record_proofs(rel, entry)
    if unproven:
        kept.append(UNPROVEN_GAP % (rel, names(unproven), 'fails' if len(unproven) == 1 else 'fail'))
    if stale_ones:
        kept.append(STALE_GAP % (names(stale_ones), rel, 'it' if len(stale_ones) == 1 else 'them'))
    return cell_of([REF_INDEX[r] for r in entry['tests']]), gap_text(found.missing, kept, found.unrecorded)


ROW_IDS = set(REQ_BY_ID) | {'CAP-' + key for key, _, _ in CAPABILITIES}
CLAIMS, RECORD_PROBLEMS = load_records(ROW_IDS)
if RECORD_PROBLEMS:
    raise SystemExit('gen_trace.py: the W15.3 records cannot be read:\n  ' + '\n  '.join(RECORD_PROBLEMS))
# Per area: the rows its record claims, and those it closes (no Gap left).
RECORD_STATS = collections.defaultdict(collections.Counter)


def count_record(rid, gap):
    key = CLAIMS[rid][0]
    RECORD_STATS[key]['claimed'] += 1
    RECORD_STATS[key]['closed'] += 0 if gap else 1
    if 'no proof yet in its record' in gap:
        GAPS['record without proof'] += 1
    if 'no longer matches its file' in gap:
        GAPS['stale proof'] += 1


GAPS = collections.Counter()


def render(rid, title=None):
    found, na, extras = build(rid)
    tests, missing = found.tests, found.missing
    text = title if title is not None else summary(rid)
    if na:
        cell = f'n/a: {na}'
    elif tests:
        cell = cell_of(tests)
    else:
        cell = 'none'
    gap = gap_text(missing, extras, found.unrecorded)
    if rid in CLAIMS:
        cell, gap = record_cell(rid, found, na, extras)
        count_record(rid, gap)
    if cell == 'none' and not gap:
        gap = 'W15.3: no test found'
    if cell == 'none':
        GAPS['no test'] += 1
    if 'which no test declares' in gap:
        GAPS['names a test that no file declares'] += 1
    if 'search' in gap or 'endpoint type' in gap:
        GAPS['tests found by search or name'] += 1
    if CITED_GAP in gap:
        GAPS['tests found by a doc comment'] += 1
    if REF_GAP in gap:
        GAPS['tests of a row the text mentions'] += 1
    if 'only the generic' in gap:
        GAPS['operation with only generic tests'] += 1
    if 'only the lint rule is traced' in gap:
        GAPS['only the lint half traced'] += 1
    if 'the design owes a ' in gap:
        GAPS['owes a test'] += 1
    if 'only report tests reach the budget' in gap:
        GAPS['only report tests'] += 1
    if 'names no test for the row; these were found by the setting' in gap:
        GAPS['found by the setting'] += 1
    if ' by hand' in gap:
        GAPS['mapped by hand'] += 1
    if 'which none of its tests records' in gap:
        GAPS['report scenario no test records'] += 1
    if 'variant that no test declares' in gap:
        GAPS['variant no test declares'] += 1
    if 'which names no test' in gap:
        GAPS['test cell names no test'] += 1
    if cell.startswith('n/a'):
        GAPS['n/a'] += 1
    return f'| {rid} | {text} | {cell} | {gap} |', cell, gap


# ---------------------------------------------------------------------------------------------------------------
HEADER = '| Row | Requirement | Tests | Gap |\n|-----|-------------|-------|-----|'


def ids_with(prefix_re):
    return [r['id'] for r in REQS if re.match(prefix_re, r['id'])]


def numkey(rid):
    m = re.match(r'^(.*?)(\d+)([a-z]?)$', rid)
    return (m.group(1), int(m.group(2)), m.group(3)) if m else (rid, 0, '')


def line_of(rid):
    return REQ_BY_ID[rid]['line']


def grouped(ids, groups):
    """Ids in the order of `groups` (each a regex), each group in document order."""
    def key(rid):
        for index, pattern in enumerate(groups):
            if re.match(pattern, rid):
                return (index, line_of(rid), numkey(rid))
        return (len(groups), line_of(rid), numkey(rid))
    return sorted(ids, key=key)


plan = [
    ('1. Requirements (REQUIREMENTS.md)', 'The owner\'s requirements and the rules that follow them, one row per numbered or bulleted item, numbered within its section (`REQ-NOTIFY-3` is the third item of "Notifications").', r'^REQ-', None),
    ('2. Laws (ARCHITECTURE.md 4.1)', 'Each subsystem document also states how it keeps each law; those rows are its own (`PN-LAW-1`, `DC-LAW-1`, `EI-LAW-1`, `ES-LAW-8`) in its section below.', r'^LAW-', None),
    ('3. Critical failure modes (PLAN 3, ARCHITECTURE.md 4.2)', 'The regression tests of each mode, from the subsystem documents\' mode tables and the tests whose doc comment cites the mode. DESIGN.md numbers its shared components C1 to C77 as well; a test that cites one of those ("DESIGN C40", "[C14]", "C40\'s anatomy") is never in these rows, and section 13 will trace them as `DS-C<n>`.', r'^C\d+$', None),
    ('4. Backbone (BB): design rules, graph rules, lint rules, budgets, acceptance tests', '`BB-BUD<n>` is the n-th row of BB 9.1\'s budget table, the single source of every budget (`BB-B<n>` are BB 0.1\'s design rules); a subsystem\'s table repeats a budget by reference or tightens it, and those rows are the subsystem\'s own below.', r'^BB-', [r'^BB-B\d', r'^BB-G', r'^BB-L', r'^BB-BUD', r'^BB-A']),
    ('5. Process and notifications (PN): decisions, budgets, laws, major modes, unit, system, platform and former manual tests', '`PN-BUD<n>` is the n-th row of PN 1.15 (budgets, then agent resource limits); PLAN 0\'s `PN-B1` to `PN-B27` are PN\'s backbone issues, which the code cites, so no row here takes those ids. PN 2.3\'s major modes keep their own ids with the prefix `PN-` (`PN-N1`, `PN-U1`, `PN-MP10`, `PN-V1`, `PN-DESKTOP-01`); a cell that groups modes (`MP1 to MP9, MP11`, `V7, V8, V9`) gives one row per mode, with the mechanism of its place in the group (`PN-MP1` is C8) and, for "as above", the tests of that mechanism\'s row.', r'^PN-', [r'^PN-D\d', r'^PN-BUD', r'^PN-LAW-', r'^PN-N\d', r'^PN-U\d', r'^PN-MP\d', r'^PN-V\d', r'^PN-DESKTOP-', r'^PN-T', r'^PN-S', r'^PN-P', r'^PN-M\d']),
    ('6. Data core (DC): budgets, queries, laws, major modes, property and static tests', '`DC-B<n>` is the n-th row of DC 17\'s budget table, `DC-Q<n>` the n-th query of DC 10.6 (its target and gating count) and `DC-M<n>` the n-th mode of DC 18.3 (their rows carry no id); DC 18.1\'s critical modes are the C rows of section 3. `DC-PROP-<test>` and `DC-STATIC-<test>` are the tests DC 20.4 and 20.5 name.', r'^DC-', [r'^DC-B', r'^DC-Q', r'^DC-LAW-', r'^DC-M', r'^DC-PROP-', r'^DC-STATIC-']),
    ('7. E2EE and identity (EI): ground rules, budgets, laws, major modes', '`EI-B<n>` is the n-th row of EI 1.33\'s budget table and `EI-M<n>` the n-th mode of EI 2.3; EI 2.2\'s critical modes are the C rows of section 3.', r'^EI-', [r'^EI-E', r'^EI-B', r'^EI-LAW-', r'^EI-M']),
    ('8. Edge and surface (ES): budgets, laws, major modes, bundle checks', 'ES 2.3\'s modes keep the ids of their domain reports (`ES-N2`, `ES-PERF-04`); ES 2.1\'s critical modes are the C rows of section 3.', r'^ES-', [r'^ES-B', r'^ES-LAW-', r'^ES-(?!S\d)', r'^ES-S']),
    ('9. Agent access (AA): decisions, probes, budgets, generic tests, catalogue, lint rules', None, r'^AA-', 'aa'),
    ('10. Spec operations (PLAN 2.1, 2.3)', 'Every operation of the checked-in manifest (`Tests/Fixtures/spec/manifest.json`); the identity server\'s carry `OP-identity-`. Every operation has the generic round-trip and manifest tests; the specific tests send it.', r'^OP-', 'name'),
    ('11. Spec modules (PLAN 2.2)', None, r'^MOD-', 'name'),
]


def family_sort(ids, order):
    if order is None:
        return sorted(ids, key=numkey) if ids and not ids[0].startswith('REQ-') else ids
    if order == 'aa':
        return sorted(ids, key=lambda x: (x.split('-')[1].rstrip('0123456789abc'), numkey(x)))
    if order == 'name':
        return sorted(ids)
    return grouped(ids, order)


out = [open(os.path.join(HERE, 'intro.md'), encoding='utf-8').read().rstrip('\n')]
counts = {}
for title, note, pattern, order in plan:
    ids = family_sort(list(dict.fromkeys(ids_with(pattern))), order)
    out += ['', f'## {title}', '']
    if note:
        out += [note, '']
    out.append(HEADER)
    for rid in ids:
        t = c_titles.get(rid) if re.match(r'^C\d+$', rid) else None
        line, cell, gap = render(rid, clean(t) if t else None)
        out.append(line)
    counts[title] = len(ids)

CAPABILITY_GAP = 'W15.2: no capability test drives it through the production composition'
CAPABILITY_PART_GAP = 'W15.2: no capability test drives %s through the production composition'
out += ['', '## 12. User-visible capabilities (W15.2)', '',
        'One row per user-visible capability of PLAN W15.2: its tests are the capability tests (`FabricCapabilityTests`), which obtain the behaviour from the shipping composition root, drive it through the window and read the effect at nio and tuwunel. A test belongs to the row its suite\'s doc comment names ("trace row CAP-send"), and in a suite that names several rows to the one whose capability its name starts with (`joinByAddressFromJoinRoomReachesNioAndTuwunel` is CAP-join\'s). PLAN\'s "rooms and spaces" and "invites and knocks" are the rows those tests name (create-room to knock), and capabilities its "and the rest" covers have rows once a capability test names them. A capability without a capability test lists none and carries the W15.2 gap, as does a part of one that no capability test drives yet; the narrower tests of its behaviour are in the rows of sections 1 to 11.',
        '', HEADER]
CAPABILITY_TESTS = capability_tests()
for key, title, _ in CAPABILITIES:
    found = CAPABILITY_TESTS.get(key, [])
    cell = cell_of(found) if found else 'none'
    gap = CAPABILITY_GAP if not found else (CAPABILITY_PART_GAP % CAPABILITY_PARTS[key] if key in CAPABILITY_PARTS else '')
    if 'CAP-' + key in CLAIMS:
        # A capability's record lists its capability tests; what it still lacks is W15.3's, as for every claimed row.
        cell, gap = record_cell('CAP-' + key, Found(), None, [])
        count_record('CAP-' + key, gap)
    out.append(f'| CAP-{key} | {title} | {cell} | {gap} |')

json.dump({'counts': counts, 'gaps': GAPS, 'designCited': DESIGN_CITED, 'records': RECORD_STATS},
          open(os.path.join(WORK, 'stats.json'), 'w'), indent=1)
open(OUT, 'w', encoding='utf-8').write('\n'.join(out) + '\n')
print(counts)
print(GAPS)
print('DESIGN citations left out:', sum(DESIGN_CITED.values()), 'in', len(DESIGN_CITED), 'ids')
