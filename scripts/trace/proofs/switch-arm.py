"""Shows the switch-arm test fails when the switch-arm rule is gone, then restores the runner.

Run from the repository root through the machine queue, after `swift build --build-tests --scratch-path .build/b` (it runs `swift test
--skip-build` there; each mutated file is put back byte for byte):

    python3 scripts/trace/proofs/switch-arm.py "$PWD"
"""
import subprocess, sys, os
W = sys.argv[1]
os.chdir(W)
path = 'scripts/mutate.py'
old = "        if arm:\n"
new = "        if False and arm:\n"
test = 'deleteStatementLeavesBreakInAOneLineSwitchArm'
flags = ['--cache-path', W + '/.tools/swiftpm-cache', '--scratch-path', W + '/.build/b']
original = open(path, encoding='utf-8').read()
assert original.count(old) == 1
open(path, 'w', encoding='utf-8').write(original.replace(old, new))
try:
    run = subprocess.run(['swift', 'test', '--skip-build'] + flags + ['--filter', test + r'\('], capture_output=True, text=True)
    out = run.stdout + run.stderr
    ok = run.returncode != 0 and 'failed after' in out and 'Test %s()' % test in out
    print('%s: mutated %s -> exit %d, %s' % (test, path, run.returncode, 'FAILS as it should' if ok else 'DID NOT FAIL'))
finally:
    open(path, 'w', encoding='utf-8').write(original)
subprocess.run(['git', 'diff', '--stat', '--', path])
