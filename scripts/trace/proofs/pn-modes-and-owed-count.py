"""Shows the trace rule's tests of the third review's fixes fail under a cheap mutant of what each guards, then puts
every file back byte for byte:

- M1: PN 2.3's source loses `group => 1`, so `MP1 to MP3, MP5` gives only PN-MP1;
- M2: ES 1.10's id pattern loses its trailing note, so `ES-B18 (reporting)` gives no id;
- M3: L43 stops refusing an n/a row whose design still owes a count test.

Run from the repository root through the machine queue, after `swift build --build-tests --scratch-path .build/b` (it runs `swift test
--skip-build` there; each mutated file is put back byte for byte):

    python3 scripts/trace/proofs/pn-modes-and-owed-count.py "$PWD"
"""
import subprocess, sys, os
W = sys.argv[1]
os.chdir(W)
flags = ['--cache-path', W + '/.tools/swiftpm-cache', '--scratch-path', W + '/.build/b']
GROUPED = 'traceRuleReadsEachModeOfAGroupedCellAndAnIdWithWordsOrANoteAfterIt'
OWED = 'traceRuleRefusesNotApplicableWhileACountTestIsOwed'
TRACE = 'scripts/lint/lib/Lint/Trace.pm'
mutants = [
    ('M1', TRACE, "prefix => 'PN-', group => 1 },", "prefix => 'PN-' },", GROUPED),
    ('M2', TRACE, "first => qr/^(ES-B\\d+[a-z]?)(?:\\s+\\([^()]*\\))?$/,", "first => qr/^(ES-B\\d+[a-z]?)$/,", GROUPED),
    ('M3', 'scripts/lint/rules/L43.pm', "(traceRuleRefusesNotApplicableWhileACountTestIsOwed)\") if defined $owed;",
     "(traceRuleRefusesNotApplicableWhileACountTestIsOwed)\") if 0;", OWED),
]


def run(test):
    r = subprocess.run(['swift', 'test', '--skip-build'] + flags + ['--filter', test + r'\('], capture_output=True, text=True)
    out = r.stdout + r.stderr
    outcome = 'passed' if ('Test %s() passed' % test) in out else 'failed' if ('Test %s() failed' % test) in out else 'did not run'
    return r.returncode, outcome, out


ok = True
for test in (GROUPED, OWED):
    code, outcome, out = run(test)
    print('baseline %s: exit %d, %s' % (test, code, outcome), flush=True)
    if outcome != 'passed':
        print(out[-3000:])
        sys.exit(1)
for name, path, old, new, test in mutants:
    original = open(path, encoding='utf-8').read()
    assert original.count(old) == 1, (name, path, old)
    open(path, 'w', encoding='utf-8').write(original.replace(old, new))
    try:
        code, outcome, out = run(test)
    finally:
        open(path, 'w', encoding='utf-8').write(original)
    killed = outcome == 'failed'
    ok = ok and killed
    print('%s (%s): %s exit %d, %s -> %s' % (name, path, test, code, outcome, 'killed' if killed else 'SURVIVED'), flush=True)
    for line in out.splitlines():
        if 'Expectation failed' in line:
            print('   ', line.strip()[:240])
subprocess.run(['git', 'status', '--short', '--', TRACE, 'scripts/lint/rules/L43.pm'])
sys.exit(0 if ok else 1)
