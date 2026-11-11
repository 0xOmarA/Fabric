"""Shows the test of the eighth pass's fix fails under a cheap mutant of what each guards, one mutant at a time, and
puts the generator back byte for byte after each. The fix: a row id whose own words in a test cell name part of that
row's tests and no test of it (test_cell_ids' delegated ids) gives that row's tests whatever the row's own count, with
the W15.3 gap for tests of a row its text mentions.

- D1: "<noun> tests of <id>" no longer delegates (C75's "thumbnail and key-query tests of C51", law 5's "the wake
  tests of C52" give nothing, as before the fix);
- D2: the "<noun> tests of <id>" rule is deleted (C51 and C52 then stand, so their tests come as named, with no gap);
- D3: "<noun> tests of <id>" delegates even with the test it means named after it (C76 takes C51's other test);
- D4: "<id>'s <noun>" no longer delegates (BB-A7's "PN-S3's cases at ...", PN-S46's "PN-T14's quarantine, repair and
  coalescing interleavings" give nothing, as before the fix);
- D5: "<id>'s <noun>" delegates even when a test of its clause names what it means (C80's "PN-S28b's report
  (`name`)" takes PN-S28b's other test);
- D6: a narrower noun no longer delegates (C53's "I C52 wake test" gives nothing on a row with two tests);
- D7: a narrower noun delegates even with the test it means named after it (C54's "C52 wake test (`name`)");
- D8: a row takes the delegated rows' tests only with fewer than two of its own (the defect the fix removes);
- D9: a law takes them only with fewer than two of its own;
- D10: a scenario or pipeline point names a test (BB-A7's `sync.afterParse` would locate PN-S3's cases).

Run from the repository root through the machine queue after `swift build --build-tests` (each mutant runs
`swift test --skip-build`; the generator is a script, so a mutant needs no build). The second argument, when given,
is the build's scratch path:

    python3 scripts/trace/proofs/delegated-ids.py "$PWD" [.build/b]

Run on the tree of commit ecacf4f79 (job 1110-144914-2473 of the machine queue): unmutated, both tests passed; each of
the 10 mutants failed each of the 16 expectations it guards and no other, and the generator was put back.

A guarded expectation is killed when its `#expect` fails.
"""
import subprocess, sys, os
W = sys.argv[1]
SCRATCH = ['--scratch-path', sys.argv[2]] if len(sys.argv) > 2 else []
os.chdir(W)
GEN = 'scripts/trace/gen_trace.py'
HANDS = 'traceGeneratorGivesARowTheTestsOfARowItsTestColumnHandsItPartOfWithTheMentionsGap'
STAND = 'traceGeneratorTakesARowIdInATestColumnAsItsTestsOnlyWhenItStandsOnItsOwn'
FILTER = 'TraceGeneratorTests/(%s|%s)' % (HANDS, STAND)
MARKERS = ('Expectation failed: ', 'Expectation failed: (', 'Caught error: ')
POSSESSIVE = "                if not re.match(r'\\s*`', rest) and not names_a_test(clause_after(text, depths, last.end() + 2)):\n"
NARROWER = "                if not names_a_test(clause_after(text, depths, last.end() + narrower.end())):\n"
mutants = [
    ('D1', "            if not located:\n                delegated |= set(m.group(1) for m in run)\n            continue\n",
     "            continue\n", ['rows["C75"]', 'rows["LAW-5"]']),
    ('D2', "        if TESTS_OF.search(text[:first.start()]):\n", "        if False:\n", ['rows["C75"]', 'rows["LAW-5"]']),
    ('D3', "            if not located:\n", "            if True:\n", ['rows["C76"]']),
    ('D4', POSSESSIVE, "                if False:\n", ['rows["BB-A7"]', 'rows["PN-S46"]']),
    ('D5', POSSESSIVE, "                if not re.match(r'\\s*`', rest):\n", ['rows["C80"]']),
    ('D6', NARROWER, "                if False:\n", ['rows["C53"]']),
    ('D7', NARROWER, "                if True:\n", ['rows["C54"]']),
    ('D8', "        elif ref_id in delegated or suggest:\n", "        elif suggest:\n",
     ['rows["C75"]', 'rows["BB-A7"]', 'rows["PN-S46"]', 'rows["C53"]']),
    ('D9', "            elif x in delegated or suggest:\n", "            elif suggest:\n", ['rows["LAW-5"]']),
    ('D10', "and not names_a_test(clause_after(text, depths, last.end() + 2)):\n",
     "and not names_a_thing(clause_after(text, depths, last.end() + 2)):\n", ['rows["BB-A7"]']),
]
original = open(GEN, encoding='utf-8').read()


def failures():
    r = subprocess.run(['swift', 'test'] + SCRATCH + ['--skip-build', '--filter', FILTER], capture_output=True, text=True)
    return [line for line in (r.stdout + r.stderr).splitlines() if any(m in line for m in MARKERS)], r.returncode


def kills(expectation, line):
    return any((m + expectation) in line for m in MARKERS)


unmutated, status = failures()
print('unmutated: %d expectations failed, exit %d' % (len(unmutated), status), flush=True)
ok = not unmutated and status == 0
for name, old, new, guarded in mutants:
    assert original.count(old) == 1, (name, old)
    try:
        open(GEN, 'w', encoding='utf-8').write(original.replace(old, new))
        failed, _ = failures()
    finally:
        open(GEN, 'w', encoding='utf-8').write(original)
    for expectation in guarded:
        killed = any(kills(expectation, line) for line in failed)
        ok = ok and killed
        print('%s: %s -> %s' % (name, expectation, 'killed' if killed else 'SURVIVED'), flush=True)
    others = [line for line in failed if not any(kills(e, line) for e in guarded)]
    if others:
        print('%s: also failed: %s' % (name, '; '.join(line[max(line.find(m) for m in MARKERS):][:80] for line in others)), flush=True)
subprocess.run(['git', 'status', '--short', '--', GEN])
sys.exit(0 if ok else 1)
