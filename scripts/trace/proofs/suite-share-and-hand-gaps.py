"""Shows TraceGeneratorTests (Tests/FabricToolingTests/Mutation/TraceGeneratorTests.swift) fail under a cheap mutant of
each generator rule they guard, then puts scripts/trace/gen_trace.py back byte for byte:

- M1: a suite in brackets that place tests the text names is no longer a location (ES-S6 lists other rows' tests);
- M2: a suite named whole gives every test it holds (BB-A19, PN-S12, law 3 and PN-N4 list other rows' tests);
- M3: a suite's bracket of report scenarios no longer narrows it (AA-B11 lists every report of the suite);
- M4: a scenario matches any figure that starts with its name (`access.connect` takes `access.connectedIdle`);
- M5: a suite written `Suite`' `scenario` is no longer a location (AA-P16 lists the reports);
- M6: a row written "<id> variant" inherits that row's tests (PN-V6);
- M7: a design rule of BB 0.1 loses the hand-mapping gap (BB-B2);
- M8: a graph rule loses the hand-mapping gap for BB-A20 (BB-G1).

Run from the repository root through the machine queue, after `swift build --build-tests --scratch-path .build/b` (it
runs `swift test --skip-build` there; the generator is a script, so a mutant needs no build):

    python3 scripts/trace/proofs/suite-share-and-hand-gaps.py "$PWD"
"""
import subprocess, sys, os
W = sys.argv[1]
os.chdir(W)
flags = ['--cache-path', W + '/.tools/swiftpm-cache', '--scratch-path', W + '/.build/b']
SHARE = 'traceGeneratorListsOnlyTheTestsASuiteMentionPointsTo'
SCENARIO = 'traceGeneratorMapsAReportScenarioToTheTestThatRecordsIt'
VARIANT = 'traceGeneratorGivesAVariantRowAGapNotThatRowsTests'
HAND = 'traceGeneratorGivesEveryHandMappedRuleTheHandGap'
GEN = 'scripts/trace/gen_trace.py'
mutants = [
    ('M1', "        if (suite in placed and in_brackets(text, m.start())) or possessive_scenario(text, m):",
     "        if possessive_scenario(text, m):", SHARE),
    ('M2', "    tests = suite_tests(suite)\n    if not rid:\n        return tests",
     "    tests = suite_tests(suite)\n    if True:\n        return tests", SHARE),
    ('M3', "        inside = SCENARIO_RE.findall(text[span[0]:span[1]])", "        inside = []", SCENARIO),
    ('M4', "    return ('\"%s\"' % scenario) in text or ('\"%s.' % scenario) in text",
     "    return ('\"%s' % scenario) in text", SCENARIO),
    ('M5', "        if (suite in placed and in_brackets(text, m.start())) or possessive_scenario(text, m):",
     "        if suite in placed and in_brackets(text, m.start()):", SCENARIO),
    ('M6', "            if ref_id != rid and ref_id not in variants:", "            if ref_id != rid:", VARIANT),
    ('M7', "        extras.append(HAND_GAP % ('those of ' + ', '.join(DESIGN_RULE_MAP[rid])) if found.tests\n"
           "                      else 'no test found for the rows it rests on')\n", "", HAND),
    ('M8', "            extras.append(GRAPH_HAND_GAP % ', '.join(by_hand))", "            pass", HAND),
]


def run(test):
    r = subprocess.run(['swift', 'test', '--skip-build'] + flags + ['--filter', test + r'\('], capture_output=True, text=True)
    out = r.stdout + r.stderr
    outcome = 'passed' if ('Test %s() passed' % test) in out else 'failed' if ('Test %s() failed' % test) in out else 'did not run'
    return r.returncode, outcome, out


ok = True
for test in (SHARE, SCENARIO, VARIANT, HAND):
    code, outcome, out = run(test)
    print('baseline %s: exit %d, %s' % (test, code, outcome), flush=True)
    if outcome != 'passed':
        print(out[-3000:])
        sys.exit(1)
original = open(GEN, encoding='utf-8').read()
for name, old, new, test in mutants:
    assert original.count(old) == 1, (name, old)
    open(GEN, 'w', encoding='utf-8').write(original.replace(old, new))
    try:
        code, outcome, out = run(test)
    finally:
        open(GEN, 'w', encoding='utf-8').write(original)
    killed = outcome == 'failed'
    ok = ok and killed
    print('%s: %s exit %d, %s -> %s' % (name, test, code, outcome, 'killed' if killed else 'SURVIVED'), flush=True)
    for line in out.splitlines():
        if 'Expectation failed' in line:
            print('   ', line.strip()[:240])
subprocess.run(['git', 'status', '--short', '--', GEN])
sys.exit(0 if ok else 1)
