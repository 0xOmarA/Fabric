"""The proofs of W15.3's tooling record (scripts/trace/w153/tooling.json): each mutant breaks what one of the area's
rows guards, the tests the row lists run on it, and the run notes which of them failed. Every file is put back byte
for byte after each mutant, and the tests run once unmutated first, so a failure is the mutant's.

Run from the repository root through the machine queue after `swift build --build-tests --scratch-path .build/b`:

    python3 scripts/trace/proofs/w153-tooling-rows.py "$PWD" .build/b [ID...]

Run on the tree of commit 2e4034254 (jobs 1111-085704-4c06 and 1111-104020-1e5e of the machine queue, then `--reparse`,
which reads each saved log again): unmutated, every selection passed; every mutant made the tests its rows list fail.
Under net-429, rateLimitPausesOnlyTheLimitedOperation hung (the run had no limit yet and was stopped by hand after 32
minutes); the record counts that hang as the runner counts one.

A mutant of a Swift file is built (`swift build --build-tests`) before its tests run, and the tree is built once more
after it is put back; a mutant of a script needs no build. A `unit` test runs as `swift test --skip-build --filter`,
the other suites through `scripts/test.sh <suite> -- --filter`, which give them their servers and environment. The
results go to .build/trace/w153-tooling-proofs.json (one entry per mutant: the mutant as the record writes it and the
tests that failed) and each run's output to .build/trace/proofs/<ID>.log.
"""
import json, os, re, signal, subprocess, sys

W = sys.argv[1]
SCRATCH = sys.argv[2]
ONLY = set(sys.argv[3:])
os.chdir(W)
OUT = '.build/trace/w153-tooling-proofs.json'
LOGS = '.build/trace/proofs'
os.makedirs(LOGS, exist_ok=True)

FIXTURES = ('unit', 'LintFixtureTests')
# Mutants whose tests read the changed file itself, so nothing is built: the manifest, a document, a source's text.
NO_BUILD = {'G1-layering', 'G3-closure', 'G4-test-support', 'G8-dispatch', 'G7-resources', 'G6-owner', 'G2-contract'}

# (id, file, old text, new text, operator, [(suite, filter)])
MUTANTS = [
    # Lint rules: each rule's bad fixture and its own rule tests.
    ('L14-webkit', 'scripts/lint/rules/L14.pm', "(WebKit|WKWebView)", "(WebKitNeverNamed)", 'narrow-pattern', [FIXTURES]),
    ('L14-token', 'scripts/lint/rules/L14.pm', "my $TOKEN = Lint::pattern('access_token=');", "my $TOKEN = Lint::pattern('access_token=never');",
     'narrow-pattern', [FIXTURES]),
    ('L2-unsafe', 'scripts/lint/rules/L2.pm', "my $UNSAFE = Lint::pattern('(^|[^A-Za-z0-9_])unsafe([^A-Za-z0-9_]|$)');",
     "my $UNSAFE = Lint::pattern('(^|[^A-Za-z0-9_])unsafeNeverNamed([^A-Za-z0-9_]|$)');", 'narrow-pattern', [FIXTURES]),
    ('L4-print', 'scripts/lint/rules/L4.pm', "(print|debugPrint|NSLog|os_log)\\(", "(debugPrint|os_log)\\(", 'narrow-pattern',
     [FIXTURES]),
    ('L16-tmp', 'scripts/lint/rules/L16.pm', "my $PATH = '(^|[^A-Za-z0-9_.~-])((/private)?(/var)?/tmp|(/private)?/var/folders)([^A-Za-z0-9_.-]|$)';",
     "my $PATH = '(^|[^A-Za-z0-9_.~-])((/private)?/var/folders)([^A-Za-z0-9_.-]|$)';", 'narrow-pattern',
     [FIXTURES, ('unit', 'LintTemporaryFolderTests')]),
    ('L20-footprint', 'scripts/lint/rules/L20.pm', "            while ($code->[$index] =~ /$FOOTPRINT/g) {\n",
     "            while (0 && $code->[$index] =~ /$FOOTPRINT/g) {\n", 'negate-condition', [FIXTURES, ('unit', 'LintMeasurementRuleTests')]),
    ('L17-sleep', 'scripts/lint/lib/Lint/RealTime.pm', "    ['task-sleep', qr/\\bTask\\s*\\.\\s*sleep\\b/a, undef, 'Task.sleep'],\n", "",
     'delete-statement', [FIXTURES, ('unit', 'LintTimeRuleTests')]),
    ('L19-eventually', 'scripts/lint/rules/L19.pm', "my $HELPER = qr/(?<![A-Za-z0-9_])(eventually|eventuallyFinds|withinDeadline)\\s*[({<]/a;",
     "my $HELPER = qr/(?<![A-Za-z0-9_])(eventuallyFinds|withinDeadline)\\s*[({<]/a;", 'narrow-pattern', [FIXTURES, ('unit', 'LintTimeRuleTests')]),
    ('L28-asyncio', 'scripts/lint/rules/L28.pm', "    ['asyncio-sleep', qr/\\basyncio\\s*\\.\\s*sleep\\s*\\(/a, 'asyncio.sleep'],\n", "",
     'delete-statement', [FIXTURES, ('unit', 'LintTimeRuleTests')]),
    ('L25-second-kill', 'scripts/lint/rules/L25.pm', "        } elsif (defined $first{$kind}) {\n", "        } elsif (0) {\n",
     'negate-condition', [FIXTURES, ('unit', 'LintBoundaryRuleTests')]),
    ('L15-template', 'scripts/lint/rules/L15.pm', "            } elsif ($expected ne $actual) {\n", "            } elsif (0) {\n",
     'negate-condition', [FIXTURES, ('unit', 'ManifestGraphTests')]),
    ('L1-import', 'scripts/lint/rules/L1.pm', '                if (index($allowed, " $module ") < 0) {\n', '                if (0) {\n',
     'negate-condition', [FIXTURES]),
    # The design rules of BB 0.1: derived values recomputed in the input's transaction, uncertainty as a type, one
    # classification per failure, CPU-heavy functions off the main actor.
    ('store-projection', 'Sources/FabricStore/Transactions/WriteTransaction.swift', "                for run in runs {\n",
     "                for run in runs.prefix(0) {\n", 'skip-loop', [('unit', 'ProjectionAuditTests')]),
    ('net-429', 'Sources/FabricNet/Classification/FailureClassifier.swift', "        if status == 429 || body.isRateLimit {\n",
     "        if false {\n", 'negate-condition', [('unit', 'rateLimitPausesOnlyTheLimitedOperation|ClassifierTests')]),
    ('L3-optional', 'scripts/lint/rules/L3.pm', "(BB 5.5)') } if returns_optional($signature);", "(BB 5.5)') } if 0;",
     'negate-condition', [FIXTURES]),
    ('L7-heavy', 'scripts/lint/rules/L7.pm', "my $HEAVY = qr/parse|decode|decrypt|layout|measure|index/;", "my $HEAVY = qr/neverNamed/;",
     'narrow-pattern', [FIXTURES]),
    # The manifest's graph preconditions and resources (G1, G3, G4, G7, G8; BB-A20) and BB 1.1's owners (G6).
    ('G1-layering', 'Package.swift', '        precondition(byName[dep]!.level < node.level, "layering violation: \\(node.name) -> \\(dep)")  // G1\n',
     '        precondition(true, "layering violation: \\(node.name) -> \\(dep)")  // G1\n', 'return-early-or-default',
     [('unit', 'ManifestGraphTests')]),
    ('G3-closure', 'Package.swift', '    closure(of: "FabricAgentRole").isDisjoint(with: agentForbidden),\n', '    true,\n', 'return-early-or-default',
     [('unit', 'ManifestGraphTests')]),
    ('G4-test-support', 'Package.swift', 'precondition(closure(of: "Fabric").isDisjoint(with: testSupport), "bundled executable links test support")  // G4\n',
     'precondition(true, "bundled executable links test support")  // G4\n', 'return-early-or-default', [('unit', 'ManifestGraphTests')]),
    ('G8-dispatch', 'Package.swift', '    byName["Fabric"]!.deps.sorted() == ["FabricAgentRole", "FabricAppRole"],\n', '    true,\n',
     'return-early-or-default', [('unit', 'ManifestGraphTests')]),
    ('G7-resources', 'Package.swift', '    "FabricUI": [.process("Design/Symbols.xcassets")], "FabricTextLayout": [.copy("Resources/Fonts")],\n',
     '    "FabricTextLayout": [.copy("Resources/Fonts")],\n', 'delete-statement', [('unit', 'ManifestGraphTests')]),
    ('G6-owner', 'docs/architecture/00-backbone.md', '| 1 | `FabricMCPRelay` | library | AA |', '| 1 | FabricMCPRelay | library | AA |', 'delete-statement',
     [('unit', 'ManifestGraphTests')]),
    ('G2-contract', 'Sources/FabricAPI/Transport/RequestSender.swift', 'protocol RequestSender', 'protocol RequestSenders', 'rename-declaration',
     [('unit', 'GraphRuleTests')]),
    # The runner: flaky outcomes, cost ceilings, the long suite and the server faces.
    ('flips', 'scripts/test-report.py', '        flips = flips_on(connection, identity.tree, keys)\n', '        flips = {}\n', 'return-early-or-default',
     [('unit', 'aFlipBetweenABundleRunAndACostRunOfUnitIsFlaky|outcomeThatDiffersBetweenTheParallelAndSerialPassesIsRefusedAndFlaky')]),
    ('ceiling', 'scripts/test-report.py', '            breach = "ceiling" if seconds > ceiling else "target"\n', '            breach = "target"\n',
     'return-early-or-default', [('unit', 'RunnerReportTests')]),
    ('long-suite', 'scripts/test.sh', '    report | lint | profile | gui-automation | gui-notify | tree) ;;\n',
     '    long | report | lint | profile | gui-automation | gui-notify | tree) ;;\n', 'widen-case', [('unit', 'longSuiteIsRefusedAsAnUnknownSuite')]),
    ('face-hostile', 'Sources/FabricTestHarness/Proxy/ServerFace.swift', '        case .hostile: [.hostile]\n', '        case .hostile: []\n',
     'return-early-or-default', [('integration', 'serverFaceRewritesOnlyWhatFabricReads')]),
    # The mutation runner stays in its repository and finds survivors.
    ('mutate-inside', 'scripts/mutate.py', "        if not inside(absolute, sources):\n", "        if False:\n", 'negate-condition',
     [('unit', 'mutationRunnerStaysInTheRepository')]),
    ('mutate-outcome', 'scripts/mutate.py', "outcome = {'passed': 'survived', 'failed': 'killed', 'timeout': 'hang'}[tested]",
     "outcome = {'passed': 'killed', 'failed': 'killed', 'timeout': 'hang'}[tested]", 'swap-value', [('unit', 'MutationRunnerTests')]),
    # Logging: levels, laziness, privacy, categories, the unloggable wrappers, export and its scanner.
    ('log-notice-type', 'Sources/FabricCore/Observability/Log.swift', "        case .notice: .default\n", "        case .notice: .info\n",
     'swap-value', [('unit', 'LogTapTests')]),
    ('log-eager', 'Sources/FabricCore/Observability/Log.swift',
     "        segments.append(.value(value, privacy.mask(for: String.self)))\n",
     "        let text = value()\n        segments.append(.value({ text }, privacy.mask(for: String.self)))\n",
     'evaluate-eagerly', [('unit', 'LogTapTests')]),
    ('log-render-twice', 'Sources/FabricCore/Observability/Log.swift', "            UnifiedLogShape(rendered).write(to: logger, type: level.osType)\n",
     "            UnifiedLogShape(message.rendered()).write(to: logger, type: level.osType)\n", 'evaluate-again', [('unit', 'LogTapTests')]),
    ('log-auto-private', 'Sources/FabricCore/Observability/Log.swift',
     "        case .automatic: Value.self is any Numeric.Type || Value.self == Bool.self ? .none : .redacted\n",
     "        case .automatic: .none\n", 'return-early-or-default', [('unit', 'LogTapTests')]),
    ('shape-mask', 'Sources/FabricCore/Observability/Log.swift',
     '                    hidden.append(HiddenLogValue(text: segment.text, mask: segment.mask, tail: ""))\n',
     '                    hidden.append(HiddenLogValue(text: segment.text, mask: .redacted, tail: ""))\n', 'swap-value', [('unit', 'LogTapTests')]),
    ('log-category', 'Sources/FabricCore/Observability/Log.swift',
     "                let record = LogRecord(level: level, category: category, text: rendered.fullText, origin: LogOrigin.current)\n",
     "                let record = LogRecord(level: level, category: .launch, text: rendered.fullText, origin: LogOrigin.current)\n",
     'swap-value', [('unit', 'LogTapTests')]),
    ('wrapper-mirror', 'Sources/FabricCore/Secrets/TextSecrets.swift',
     "    /// The token for the `Authorization` header.\n    package func revealForAuthorizationHeader() -> String { text }\n\n    /// An empty mirror: reflection shows only the type name.\n    package var customMirror: Mirror { Mirror(self, children: []) }\n",
     "    /// The token for the `Authorization` header.\n    package func revealForAuthorizationHeader() -> String { text }\n\n    /// An empty mirror: reflection shows only the type name.\n    package var customMirror: Mirror { Mirror(self, children: [\"text\": text]) }\n",
     'swap-value', [('unit', 'wrappersPrintNothing')]),
    ('wrapper-printable-token', 'Sources/FabricCore/Secrets/TextSecrets.swift',
     "package struct AccessToken: Sendable, Equatable, CustomReflectable {\n",
     "package struct AccessToken: Sendable, Equatable, CustomReflectable, CustomStringConvertible {\n    package var description: String { \"\" }\n",
     'add-conformance', [('unit', 'everyCoreWrapperFailsToCompileInALogger')]),
    ('wrapper-printable-text', 'Sources/FabricCore/Secrets/TextSecrets.swift',
     "package struct UserText: Sendable, Hashable, CustomReflectable, JSONDecodable {\n",
     "package struct UserText: Sendable, Hashable, CustomReflectable, JSONDecodable, CustomStringConvertible {\n    package var description: String { \"\" }\n",
     'add-conformance', [('unit', 'everyCoreWrapperFailsToCompileInALogger')]),
    ('export-redact', 'Sources/FabricPlatform/Logs/LogExporter.swift', "escape(LogExportSecretScanner.redact(entry.message)),\n",
     "escape(entry.message),\n", 'delete-statement', [('unit', 'LogExportTests')]),
    ('export-count', 'Sources/FabricPlatform/Logs/LogExporter.swift', "                    count &+= 1\n", "                    count &+= 0\n",
     'swap-value', [('unit', 'LogExportTests')]),
    ('scanner-prefixed', 'Sources/FabricPlatform/Logs/LogExportSecretScanner.swift',
     "        let withoutPrefixed = withoutKeys.replacing(prefixedToken) { _ in tokenReplacement }\n",
     "        let withoutPrefixed = withoutKeys\n", 'delete-statement', [('unit', 'LogExportTests')]),
    # The audit run, the per-batch counts and an error path's line, on the in-process rig (system suite).
    ('token-logged', 'Sources/FabricAPI/Auth/AuthenticationSecrets.swift',
     "    package init(json: JSONView) throws(JSONDecodingError) {\n        self.init(try json.string())\n    }\n\n    /// Encodes the token text, for the round trip",
     "    package init(json: JSONView) throws(JSONDecodingError) {\n        self.init(try json.string())\n        let token = revealForAuthorizationHeader()\n        Log.identity.debug(\"token \\(token, privacy: .private)\")\n    }\n\n    /// Encodes the token text, for the round trip",
     'insert-log', [('system', 'secretsAndUserTextNeverReachTheLogTap')]),
    ('backlog-notice', 'Sources/FabricE2EE/Decryption/Service/DecryptionService+Event.swift',
     '        Log.crypto.debug("event undecryptable: ', '        Log.crypto.notice("event undecryptable: ', 'raise-level',
     [('system', 'undecryptableBacklogPagedInByTheGapFillWritesTheSameNoticesForAThousandEventsAsForAHundred')]),
    ('malformed-line', 'Sources/FabricSync/Engine/Apply/MalformedTimelineItems.swift',
     "        log.write(.malformedTimeline(self, trace: trace))\n", "", 'delete-statement',
     [('system', 'malformedEventInABatchLeavesItsThreeMessagesPostedOnceAndLogsOneInertItem')]),
]


def line_of(text, old):
    return text[:text.index(old)].count('\n') + 1


def changed_lines(original, old, new):
    """The mutant as the record writes it: the first line it changes (1-based), the text it changes and what it wrote,
    each line stripped and joined by line breaks. A pure insertion names the line it follows, before and after."""
    start = line_of(original, old)
    whole_old = original.split('\n')
    first = start - 1
    line_start = original.rfind('\n', 0, original.index(old)) + 1
    prefix = original[line_start:original.index(old)]
    old_lines = (prefix + old).split('\n')
    new_lines = (prefix + new).split('\n')
    head = 0
    while head < min(len(old_lines), len(new_lines)) and old_lines[head] == new_lines[head]:
        head += 1
    tail = 0
    while tail < min(len(old_lines), len(new_lines)) - head and old_lines[-1 - tail] == new_lines[-1 - tail]:
        tail += 1
    removed = old_lines[head:len(old_lines) - tail]
    added = new_lines[head:len(new_lines) - tail]
    if not removed:
        anchor = whole_old[first + head - 1].strip()
        return first + head, anchor, '\n'.join([anchor] + [x.strip() for x in added])
    return first + head + 1, '\n'.join(x.strip() for x in removed), '\n'.join(x.strip() for x in added if x.strip())


# A test run that outlasts this (a mutant that makes a test wait for what never comes) is stopped and counts as failed,
# as scripts/mutate.sh counts a hang with the killed mutants.
TEST_LIMIT = 900


def run(command, log, limit=None):
    with open(log, 'ab') as out:
        out.write(('$ %s\n' % ' '.join(command)).encode())
        out.flush()
        child = subprocess.Popen(command, stdout=out, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True)
        try:
            return child.wait(timeout=limit)
        except subprocess.TimeoutExpired:
            os.killpg(child.pid, signal.SIGTERM)
            try:
                child.wait(timeout=30)
            except subprocess.TimeoutExpired:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()
            out.write(('\nproof runner: stopped after %d s; the tests that started and did not end hung\n' % limit).encode())
            return 124


def build(log):
    return run(['swift', 'build', '--build-tests', '--scratch-path', SCRATCH], log)


def tests(selections, log):
    """Runs each selection; returns the names of the tests that failed and whether every run passed."""
    start = os.path.getsize(log) if os.path.exists(log) else 0
    passed = True
    for suite, pattern in selections:
        if suite == 'unit':
            command = ['swift', 'test', '--skip-build', '--scratch-path', SCRATCH, '--filter', pattern]
        else:
            command = ['/bin/bash', 'scripts/test.sh', suite, '--scratch-path', SCRATCH, '--', '--filter', pattern]
        passed = run(command, log, TEST_LIMIT) == 0 and passed
    text = open(log, encoding='utf-8', errors='replace').read()[start:]
    failed = failed_tests(text)
    return failed, passed


def failed_tests(text):
    """The tests a run's output says failed: Swift Testing's `Test name(...) recorded an issue` and `... failed after`, and
    after a stopped run the tests that started and never ended (hung)."""
    failed = set(re.findall(r'Test (\w+)\([^)]*\)(?: with [^\n]*?)? (?:recorded an issue|failed after)', text))
    if 'proof runner: stopped after' in text:
        started = set(re.findall(r'Test (\w+)\([^)]*\) started', text))
        ended = set(re.findall(r'Test (\w+)\([^)]*\)(?: with [^\n]*?)? (?:passed|failed) after', text))
        failed |= started - ended
    return sorted(failed)


results = json.load(open(OUT)) if os.path.exists(OUT) else {}
if ONLY == {'--reparse'}:
    for ident, result in results.items():
        log = os.path.join(LOGS, ident + '.log')
        if os.path.exists(log) and 'mutant' in result:
            result['failed'] = failed_tests(open(log, encoding='utf-8', errors='replace').read())
            print('%s: %s' % (ident, ', '.join(result['failed']) or ('NOT VIABLE' if not result['built'] else 'SURVIVED')))
    json.dump(results, open(OUT, 'w'), indent=1)
    sys.exit(0)
chosen = [m for m in MUTANTS if not ONLY or m[0] in ONLY]
selections = sorted({s for m in chosen for s in m[5]})
base_log = os.path.join(LOGS, 'unmutated.log')
open(base_log, 'w').close()
# Each selection once unmutated; a mutant whose selection fails unmutated is not tried, the others are.
broken = set()
for selection in selections:
    _, passed = tests([selection], base_log)
    if not passed:
        broken.add(selection)
print('unmutated: %s' % ('passed' if not broken else 'FAILED %s' % sorted(broken)), flush=True)
for ident, path, old, new, operator, picked in chosen:
    if old is None:
        print('%s: no mutant text yet; skipped' % ident, flush=True)
        continue
    if broken.intersection(picked):
        print('%s: its tests fail unmutated; skipped' % ident, flush=True)
        continue
    original = open(path, encoding='utf-8').read()
    assert original.count(old) == 1, (ident, old)
    log = os.path.join(LOGS, ident + '.log')
    open(log, 'w').close()
    swift = path.endswith('.swift') and ident not in NO_BUILD
    try:
        open(path, 'w', encoding='utf-8').write(original.replace(old, new))
        built = build(log) if swift else 0
        failed, passed = tests(picked, log) if built == 0 else ([], False)
    finally:
        open(path, 'w', encoding='utf-8').write(original)
    line, before, after = changed_lines(original, old, new)
    results[ident] = {
        'mutant': {'file': path, 'line': line, 'operator': operator, 'before': before, 'after': after},
        'built': built == 0, 'passed': passed, 'failed': failed,
    }
    print('%s: %s' % (ident, ('NOT VIABLE' if built else ('failed: ' + ', '.join(failed) if failed else 'SURVIVED'))), flush=True)
    json.dump(results, open(OUT, 'w'), indent=1)
if any(m[1].endswith('.swift') and m[0] not in NO_BUILD for m in chosen):
    print('rebuild after restore: exit %d' % build(os.path.join(LOGS, 'restore.log')), flush=True)
subprocess.run(['git', 'status', '--short', '--', 'scripts', 'Sources'])
