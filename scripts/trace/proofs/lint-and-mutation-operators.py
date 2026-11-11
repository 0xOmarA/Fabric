"""Shows three tests fail under a cheap mutant of what they guard: the mutation runner's multi-line signature and
cancellation operators and the trace rule's gate of a parameterised test.

Run from the repository root through the machine queue, after `swift build --build-tests --scratch-path .build/b` (it runs `swift test
--skip-build` there; each mutated file is put back byte for byte):

    python3 scripts/trace/proofs/lint-and-mutation-operators.py "$PWD"
"""
import subprocess, sys, os
W = sys.argv[1]
os.chdir(W)
P = [
 ('operatorsReadMultiLineSignaturesAndLeaveDeclarationsAlone', 'scripts/mutate.py', "        if signature is None and (FUNC_DECL.match(stripped) or INIT_DECL.match(stripped)) and '{' not in stripped \\\n", "        if False and (FUNC_DECL.match(stripped) or INIT_DECL.match(stripped)) and '{' not in stripped \\\n"),
 ('cancellationMutantsRemoveTheGuardWithItsElseBlock', 'scripts/mutate.py', "                edits = [(k, indent if k == index else '') for k in range(index, end + 1)]\n                add('skip-cancellation'", "                edits = [(index, indent)]\n                add('skip-cancellation'"),
 ('traceTableNeedsTheGateOfATestNoDefaultSuiteRuns', 'scripts/lint/lib/Lint/Trace.pm', "    $traits =~ s/\\barguments\\s*:.*//s;\n", "\n"),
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
        failed = run.returncode != 0 and ('failed after' in out)
        ran = 'Test %s()' % test in out
        results.append((test, path, run.returncode, failed and ran))
        print('%s: mutated %s -> exit %d, %s' % (test, path, run.returncode, 'FAILS as it should' if failed and ran else 'DID NOT FAIL'), flush=True)
    finally:
        open(path, 'w', encoding='utf-8').write(original)
print('all killed' if all(r[3] for r in results) else 'SOME SURVIVED')
subprocess.run(['git', 'diff', '--stat'])
