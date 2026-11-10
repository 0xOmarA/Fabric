"""Shows the tests of the seventh pass's fixes fail under a cheap mutant of what each guards, one mutant at a time, and
puts every file back byte for byte after each:

- S1: a possessive id is read as standing (BB-A6 takes PN-S3's tests, C78 ES-B14's);
- S2: an id beside a named test in one bracket stands (PN-BUD1 takes BB-A6's);
- S3: an id right before a named test stands (PN-BUD2 takes PN-S28c's);
- S4: an id with a narrower noun stands ("I C52 wake test": ES-DESKTOP-03 takes C52's tests as named);
- S5: an id after a named scenario or test in its clause stands (ES-S4 takes ES-B14's and ES-B16's tests);
- S6: an id joined to a named test by "and" is no longer a list item (C83's "and ES-B16's other counts");
- S7: "<id>'s count" is no longer the row's count (ES-B18, C83);
- B1: L43 reads every table of BB 9.1 as budgets (the law above them becomes BB-BUD1);
- B2: L43 no longer reports a BB 9.1 without its budget table;
- B3: L43 loses the BB 9.1 source (no BB-BUD requirement);
- G1: the timeline window budget no longer points at DC 18.3's row (BB 9.1's "DC, ES tests");
- G2: a row named in words ("the Main thread row's count") gives nothing;
- G3: an owed query lists the test its owed reason names (DC 10.6's filtered list and the plan check);
- G4: a report-only query that no scenario measures says the release report measures it;
- G5: BB 9.1's "none: a storage figure, not work" is no longer report only;
- G6: BB-BUD and DC-Q rows are not budgets (no n/a, a "regression" test owed);
- H1: the capability tests' own support (Tests/FabricCapabilityTests/Support/) is no longer test support (its double's
  self-test names no CAP row, so the generator stops);
- H2: the refusal of a capability test whose suite names a row section 12 lacks no longer names that row.

Run from the repository root through the machine queue after `swift build --build-tests` (each mutant runs
`swift test --skip-build`; the generator and L43 are scripts, so a mutant needs no build). The second argument, when
given, is the build's scratch path:

    python3 scripts/trace/proofs/standing-ids-and-budget-sources.py "$PWD" [.build/b]

Run on the tree of commit 0f764c512 (job 1110-094507-9ee5 of the machine queue): unmutated, every test passed; each of
the 18 mutants failed each expectation it guards, and every file was put back.

A guarded expectation is killed when its `#expect` fails, or, for one that reads a generator run, when that run throws
with the text given (the test then stops at the throw).
"""
import subprocess, sys, os
W = sys.argv[1]
SCRATCH = ['--scratch-path', sys.argv[2]] if len(sys.argv) > 2 else []
os.chdir(W)
GEN = 'scripts/trace/gen_trace.py'
TRACE = 'scripts/lint/lib/Lint/Trace.pm'
STAND = 'traceGeneratorTakesARowIdInATestColumnAsItsTestsOnlyWhenItStandsOnItsOwn'
BUDGETS = 'traceGeneratorReadsTheBackbonesBudgetsAndTheDataCoresQueries'
RULE = 'traceRuleReadsTheBackbonesBudgetTableAndTheDataCoresQueries'
CAPABILITIES = 'traceGeneratorListsTheCapabilityTestsOfEachCapability'
FILTER = 'TraceGeneratorTests/(%s|%s|%s)|TraceTableRuleTests/%s' % (STAND, BUDGETS, CAPABILITIES, RULE)
MARKERS = ('Expectation failed: ', 'Caught error: ')
mutants = [
    ('S1', GEN, "        if re.match(r\"['’]s\\b\", after):\n", "        if False:\n", ['rows["BB-A6"]', 'rows["C78"]']),
    ('S2', GEN, "        if inside is not None and names_a_thing(inside):\n", "        if False:\n", ['rows["PN-BUD1"]']),
    ('S3', GEN, "            if re.match(r'\\s*`', after) and names_a_thing(", "            if False and names_a_thing(",
     ['rows["PN-BUD2"]']),
    ('S4', GEN, "            if re.match(r'\\s+(?!tests?\\b)(?:[a-z][\\w-]*\\s+){1,3}tests?\\b', after):\n",
     "            if False:\n", ['rows["ES-DESKTOP-03"]']),
    ('S5', GEN, "            if names_a_thing(clause) and not coordinated(clause):\n", "            if False:\n", ['rows["ES-S4"]']),
    ('S6', GEN, "    return re.fullmatch(r'\\s*(?:\\(\\)|\\[\\])?\\s*(?:and|or)\\s+', clause[last.end():]) is not None\n",
     "    return False\n", ['rows["C83"]']),
    ('S7', GEN, "            count = re.match(r'\\s+(?:other\\s+)?counts?\\b', rest)\n", "            count = None\n",
     ['rows["ES-B18"]', 'rows["C83"]']),
    ('B1', TRACE, "                next if $source->{table} && ($header->[0] // '') ne $source->{table};\n", "",
     ['rows["BB-BUD2"]', 'rows["BB-BUD6"]', 'result.standardOutput']),
    ('B2', TRACE, "        if ($source->{table} && !$tables) {\n", "        if (0) {\n", ['withoutBudgets.standardOutput']),
    ('B3', TRACE, "    { doc => 'bb', kind => 'rows', heading => qr/^### 9\\.1 The 24 laws\\s*$/, table => 'Budget', prefix => 'BB-BUD' },\n",
     "", ['rows["BB-BUD1"]', 'result.standardOutput', 'withoutBudgets.standardOutput']),
    ('G1', GEN, "    ('BB-BUD', 'Timeline window'): ", "    ('BB-BUD', 'Timeline windows'): ", ['rows["BB-BUD3"]']),
    ('G2', GEN, "    for m in re.finditer(r\"\\bthe ([A-Z][^;:,.()`]*?) row's counts?\\b\", text):\n",
     "    for m in []:\n", ['rows["BB-BUD4"]']),
    ('G3', GEN, "    return text.replace(reason, '') if reason.strip() and names_a_thing(reason) else text\n",
     "    return text\n", ['rows["DC-Q1"]']),
    ('G4', GEN, "    if re.search(r'no report scenario measures it yet', test_cells(rid)):\n", "    if False:\n", ['rows["DC-Q3"]']),
    ('G5', GEN, "re.match(r'^none(?: \\([^)]*never gated\\)|:)', text)", "re.match(r'^none \\([^)]*never gated\\)', text)",
     ['rows["BB-BUD5"]']),
    ('G6', GEN, "BUDGET = re.compile(r'^(?:(?:DC|EI|ES|AA)-B|PN-BUD|BB-BUD|DC-Q)\\d+$')",
     "BUDGET = re.compile(r'^(?:(?:DC|EI|ES|AA)-B|PN-BUD)\\d+$')", ['rows["BB-BUD5"]', 'rows["DC-Q1"]', 'rows["DC-Q3"]']),
    ('H1', GEN, "HARNESS_PATHS += ['Tests/FabricCapabilityTests/Support/']\n", "",
     ['gen_trace.py exited 1: gen_trace.py: a capability test maps to no row of section 12']),
    ('H2', GEN, "            errors.append('%s: its suite names %s, which section 12 has no row for' % (t['ref'], ', '.join('CAP-' + k for k in unknown)))\n",
     "            errors.append(t['ref'])\n", ['refusal?.description.contains']),
]

originals = {path: open(path, encoding='utf-8').read() for path in (GEN, TRACE)}


def failures():
    r = subprocess.run(['swift', 'test'] + SCRATCH + ['--skip-build', '--filter', FILTER], capture_output=True, text=True)
    return [line for line in (r.stdout + r.stderr).splitlines() if any(m in line for m in MARKERS)], r.returncode


def kills(expectation, line):
    return any((m + expectation) in line for m in MARKERS)


ok = True
unmutated, status = failures()
print('unmutated: %d expectations failed, exit %d' % (len(unmutated), status), flush=True)
ok = not unmutated and status == 0
for name, path, old, new, guarded in mutants:
    assert originals[path].count(old) == 1, (name, old)
    try:
        open(path, 'w', encoding='utf-8').write(originals[path].replace(old, new))
        failed, _ = failures()
    finally:
        open(path, 'w', encoding='utf-8').write(originals[path])
    for expectation in guarded:
        killed = any(kills(expectation, line) for line in failed)
        ok = ok and killed
        print('%s: %s -> %s' % (name, expectation, 'killed' if killed else 'SURVIVED'), flush=True)
    others = [line for line in failed if not any(kills(e, line) for e in guarded)]
    if others:
        print('%s: also failed: %s' % (name, '; '.join(line[max(line.find(m) for m in MARKERS):][:80] for line in others)), flush=True)
subprocess.run(['git', 'status', '--short', '--', GEN, TRACE])
sys.exit(0 if ok else 1)
