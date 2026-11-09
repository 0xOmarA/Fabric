"""PN-BUD17's tests: the three that read the agent's allocator mode pass, then each fails under a mutant of what it
guards (M1: the plist template loses MallocSpaceEfficient; M2: bundle.sh's plist check stops comparing
EnvironmentVariables). Every file is put back byte for byte.

Run from the repository root through the machine queue, after `swift build --build-tests --scratch-path .build/b` (it runs `swift test
--skip-build` there; each mutated file is put back byte for byte):

    python3 scripts/trace/proofs/allocator-mode.py "$PWD"
"""
import subprocess, sys, os
W = sys.argv[1]
os.chdir(W)
flags = ['--cache-path', W + '/.tools/swiftpm-cache', '--scratch-path', W + '/.build/b']
RENDER = 'renderedAgentPlistStartsTheAgentInTheSpaceEfficientAllocatorMode'
CHECK = 'plistCheckRefusesAnAgentPlistWithoutTheTemplatesEnvironment'
HOSTS = 'hostsInTheAgentRoleStartInTheAgentsAllocatorMode'


def run(tests):
    pattern = '|'.join(t + r'\(' for t in tests)
    r = subprocess.run(['swift', 'test', '--skip-build'] + flags + ['--filter', pattern], capture_output=True, text=True)
    out = r.stdout + r.stderr
    return r.returncode, {t: ('passed' if ('Test %s() passed' % t) in out else 'failed' if ('Test %s() failed' % t) in out else 'did not run') for t in tests}, out


def mutate(path, old, new):
    original = open(path, encoding='utf-8').read()
    assert original.count(old) == 1, (path, old)
    open(path, 'w', encoding='utf-8').write(original.replace(old, new))
    return original


code, res, out = run([RENDER, CHECK, HOSTS])
print('baseline: exit %d %s' % (code, res))
if code != 0 or any(v != 'passed' for v in res.values()):
    print(out[-4000:])
    sys.exit(1)
ok = True
mutants = [
    ('M1', 'Packaging/agent.plist.template', '\t\t<key>MallocSpaceEfficient</key>\n\t\t<string>1</string>\n', '', [RENDER, HOSTS]),
    ('M2', 'scripts/bundle.sh', '    for key in ProgramArguments EnvironmentVariables; do\n', '    for key in ProgramArguments; do\n', [CHECK]),
]
for name, path, old, new, tests in mutants:
    original = mutate(path, old, new)
    try:
        code, res, out = run(tests)
    finally:
        open(path, 'w', encoding='utf-8').write(original)
    killed = all(v == 'failed' for v in res.values())
    ok = ok and killed
    print('%s (%s): exit %d %s -> %s' % (name, path, code, res, 'killed' if killed else 'SURVIVED'))
    if not killed:
        print(out[-3000:])
subprocess.run(['git', 'status', '--short', '--', 'Packaging/agent.plist.template', 'scripts/bundle.sh'])
sys.exit(0 if ok else 1)
