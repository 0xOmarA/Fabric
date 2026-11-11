"""Shows the tests of the sixth pass's fixes fail under a cheap mutant of what each guards, then puts every file back
byte for byte. The mutants touch separate rules, and each guarded expectation reads a row no other mutant changes, so
one run with all of them applied shows each expectation failing under its own mutant:

- M1: a row takes the rows its test column names only when it has fewer than two tests of its own (C23 loses BB-A9's
  and BB-A14's tests);
- M2: a law takes three tests of each row it names (law 12 lists three of BB-A14's four);
- M3: a lint rule takes five of its rule tests (BB-L7 lists five of six);
- M4: no span locates a named test's suite (DC-M1's [unit, `Suite`: ...] and PN-S5's `name` in `Suite` list the
  suite's other tests);
- M5: a suite named whole gives six of its tests (PN-S40 lists six of seven);
- M6: the generator's owed pattern loses "owed by <package>" (PN-BUD1 reads "no test found");
- M7: every capability carries the W15.2 gap (CAP-send, CAP-receive and CAP-edit, whose capability tests exist);
- M8: L43's $OWED loses "owed by <package>" (DC-B5's n/a is accepted).

Run on the tree of this commit (job 1110-005752-8995 of the machine queue: each expectation below failed, and no
other), from the repository root through the machine queue after `swift build --build-tests`:

    python3 scripts/trace/proofs/inheritance-locations-owed-and-capabilities.py "$PWD"
"""
import subprocess, sys, os
W = sys.argv[1]
os.chdir(W)
GEN = 'scripts/trace/gen_trace.py'
TRACE = 'scripts/lint/lib/Lint/Trace.pm'
mutants = [
    ('M1', GEN, "        if ref_id in in_test_cell:\n", "        if ref_id in in_test_cell and suggest:\n", 'rows["C23"]'),
    ('M2', GEN, "        for x in referenced_ids(text):\n            found.merge(row_tests(x))\n",
     "        for x in referenced_ids(text):\n            found.merge(Found().add(row_tests(x).tests[:3], 'named'))\n", 'rows["LAW-12"]'),
    ('M3', GEN, "    found.add(sorted(own, key=lambda t: t['name']), 'rule')\n",
     "    found.add(sorted(own, key=lambda t: t['name'])[:5], 'rule')\n", 'rows["BB-L7"]'),
    ('M4', GEN, "    spans = locating_spans(text)\n", "    spans = []\n", 'rows["DC-M1"]', 'rows["PN-S5"]'),
    ('M5', GEN, "        named.tests.extend(suite_share(suite, rid))\n", "        named.tests.extend(suite_share(suite, rid)[:6])\n",
     'rows["PN-S40"]'),
    ('M6', GEN, "|\\bowed by [^);]*[^);\\s]', re.I)", "', re.I)", 'rows["PN-BUD1"]'),
    ('M7', GEN, "    gap = CAPABILITY_GAP if not found else (", "    gap = CAPABILITY_GAP if True else (",
     'rows["CAP-send"]', 'rows["CAP-receive"]', 'rows["CAP-edit"]'),
    ('M8', TRACE, "|\\bowed by [^);]*[^);\\s]/i;", "/i;", 'refused.standardOutput'),
]
FILTER = ('TraceGeneratorTests/traceGenerator(GivesARowEveryTest|TakesASuiteAfter|NamesThePackage|ListsTheCapability)'
          '|traceRuleRefusesNotApplicableWhileACountTestIsOwed')

originals = {path: open(path, encoding='utf-8').read() for path in (GEN, TRACE)}
mutated = dict(originals)
for name, path, old, new, *_ in mutants:
    assert mutated[path].count(old) == 1, (name, old)
    mutated[path] = mutated[path].replace(old, new)
try:
    for path, text in mutated.items():
        open(path, 'w', encoding='utf-8').write(text)
    r = subprocess.run(['swift', 'test', '--skip-build', '--filter', FILTER], capture_output=True, text=True)
finally:
    for path, text in originals.items():
        open(path, 'w', encoding='utf-8').write(text)
failed = [line for line in (r.stdout + r.stderr).splitlines() if 'Expectation failed: ' in line]
ok = True
for name, path, old, new, *guarded in mutants:
    for expectation in guarded:
        killed = any(('Expectation failed: ' + expectation) in line for line in failed)
        ok = ok and killed
        print('%s: %s -> %s' % (name, expectation, 'killed' if killed else 'SURVIVED'), flush=True)
expected = sum(len(m) - 4 for m in mutants)
if len(failed) != expected:
    ok = False
    print('%d expectations failed, %d expected:' % (len(failed), expected))
    print('\n'.join(failed))
subprocess.run(['git', 'status', '--short', '--', GEN, TRACE])
sys.exit(0 if ok else 1)
