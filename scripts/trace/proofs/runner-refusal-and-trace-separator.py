"""Shows each new test of the review fixes fails under a cheap mutation of the code it protects, then restores it.

Run from the repository root through the machine queue, after `swift build --build-tests --scratch-path .build/b` (it runs `swift test
--skip-build` there; each mutated file is put back byte for byte):

    python3 scripts/trace/proofs/runner-refusal-and-trace-separator.py "$PWD"
"""
import subprocess, sys, os
W = sys.argv[1]
os.chdir(W)
P = [
    ('mutationRunnerLeavesAFileThatChangedAfterAKilledRun', 'scripts/mutate.py',
     "        if entry.get('mutant') is None or digest_of(current) != entry['mutant']:\n            return 'refused'\n",
     "\n"),
    ('traceRuleNumbersTheRowsAndReadsTheTestNamesOfTheDataCoreDocument', 'scripts/lint/lib/Lint/Trace.pm',
     "                next if $line =~ $SEPARATOR || ($index < $end && $lines->[$index + 1] =~ $SEPARATOR);\n",
     "                next if $line =~ $SEPARATOR;\n"),
]
flags = ['--cache-path', W + '/.tools/swiftpm-cache', '--scratch-path', W + '/.build/b']
results = []
for test, path, old, new in P:
    original = open(path, encoding='utf-8').read()
    assert original.count(old) == 1, (test, old)
    open(path, 'w', encoding='utf-8').write(original.replace(old, new))
    try:
        run = subprocess.run(['swift', 'test', '--skip-build'] + flags + ['--filter', test + r'\('], capture_output=True, text=True)
        out = run.stdout + run.stderr
        failed = run.returncode != 0 and 'failed after' in out
        ran = 'Test %s()' % test in out
        results.append(failed and ran)
        print('%s: mutated %s -> exit %d, %s' % (test, path, run.returncode, 'FAILS as it should' if failed and ran else 'DID NOT FAIL'), flush=True)
        for line in out.splitlines():
            if 'Expectation failed' in line:
                print('   ', line.strip()[:220])
    finally:
        open(path, 'w', encoding='utf-8').write(original)
print('all killed' if all(results) else 'SOME SURVIVED')
subprocess.run(['git', 'status', '--short', '--', 'scripts'])
