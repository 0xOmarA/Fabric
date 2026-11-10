"""Shows the tests of the ninth pass's fix fail under a cheap mutant of what each guards, one mutant at a time, and puts
the generator back byte for byte after each. The fix: an id in a bracket that opens after a named test or scenario
(in_bracket_after_named) is a mention wherever it sits in that bracket, in any form, the delegating ones too.

- B1: the bracket rule is deleted (ES law 14's "`name` (with PN, PN-S18)", C80's "`name` (class and thread censuses;
  also ES-S6 of 4.3)" and "(over handovers; the census of the agent (PN-S28))" and C78's "is its report (ES-S4)" then
  stand, and C41's "`name` (C8's, above: ...)" delegates);
- B2: the bracket is judged only when the id opens its clause in it (the defect: a comma or semicolon before the id in
  the bracket stopped the walk, so law 14 and C80 take PN-S18's, ES-S6's and PN-S28's tests as named);
- B3: a possessive skips the bracket rule (C41 takes C8's tests with the mentions gap);
- B4: only the innermost bracket is judged (C80's "(PN-S28)" inside "(over handovers; ...)" stands).

Run from the repository root through the machine queue after `swift build --build-tests` (each mutant runs
`swift test --skip-build`; the generator is a script, so a mutant needs no build). The second argument, when given,
is the build's scratch path:

    python3 scripts/trace/proofs/bracket-mentions.py "$PWD" [.build/b]

Run on the tree of commit ec9649d9d (job 1110-190021-d0fa of the machine queue): unmutated, both tests passed; each of
the 4 mutants failed each of the 8 expectations it guards and no other, and the generator was put back.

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
EARLY = "        if in_bracket_after_named(text, depths, first.start()):\n"
WALK = "    while 0 <= at < len(depths) and depths[at] > 0:\n"
mutants = [
    ('B1', EARLY, "        if False:\n", ['rows["ES-LAW-14"]', 'rows["C80"]', 'rows["C78"]', 'rows["C41"]']),
    ('B2', WALK + "        at = bracket_open(text, depths, at)\n",
     WALK + "        if clause_before(text, depths, at) != text[bracket_open(text, depths, at) + 1:at]:\n"
     "            return False\n        at = bracket_open(text, depths, at)\n", ['rows["ES-LAW-14"]', 'rows["C80"]']),
    ('B3', EARLY,
     "        if in_bracket_after_named(text, depths, first.start()) and not re.match(r\"['’]s\\b\", text[last.end():]):\n",
     ['rows["C41"]']),
    ('B4', WALK, "    if 0 <= at < len(depths) and depths[at] > 0:\n", ['rows["C80"]']),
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
