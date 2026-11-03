import FabricTestScratchTesting
import Foundation
import Testing

/// One case of the debt ratchet of a real-time rule: a file and its debt list on the base revision (`develop`), and
/// the same file and list in the working tree that `lint.sh --gate` judges.
struct RatchetCase: Sendable, CustomTestStringConvertible {
    /// What the case shows, for the test report.
    let testDescription: String
    /// The rule, `L17` or `L28`.
    let rule: String
    /// The root-relative path of the file with the real-time sites.
    let path: String
    /// The file on the base revision.
    let baseFile: String
    /// The debt list on the base revision.
    let baseDebt: String
    /// The file in the working tree.
    let file: String
    /// The debt list in the working tree.
    let debt: String
    /// The exact standard output expected.
    let output: String
    /// The exit status expected.
    let status: Int32

    /// A Python peer that waits on the event loop's clock until a deadline, twice in the working tree.
    private static let peerOnce =
        "import asyncio\n\n\nasync def wait(peer, args):\n    deadline = asyncio.get_running_loop().time() + 30\n    await peer.until(deadline)\n"
    /// The same peer with a second deadline read.
    private static let peerTwice =
        peerOnce + "    if asyncio.get_running_loop().time() > deadline:\n        raise TimeoutError(\"late\")\n"
    /// A Swift test helper that sleeps once.
    private static let sleepOnce = "func pause() async throws {\n    try await Task.sleep(for: .seconds(1))\n}\n"
    /// The same helper sleeping twice.
    private static let sleepTwice =
        "func pause() async throws {\n    try await Task.sleep(for: .seconds(1))\n    try await Task.sleep(for: .seconds(2))\n}\n"

    /// The cases.
    static let all: [RatchetCase] = [
        RatchetCase(
            testDescription: "a Python deadline site added to the debt list is growth the gate refuses", rule: "L28",
            path: "Tests/Peers/demo/ext_demo.py", baseFile: peerOnce,
            baseDebt: "Tests/Peers/demo/ext_demo.py:loop-time#1  # I-E2EE: loop.time() deadline\n", file: peerTwice,
            debt: "Tests/Peers/demo/ext_demo.py:loop-time#1  # I-E2EE: loop.time() deadline\n"
                + "Tests/Peers/demo/ext_demo.py:loop-time#2  # I-E2EE: loop.time() deadline\n",
            output:
                "L28 scripts/debt/L28.txt:2: debt entry Tests/Peers/demo/ext_demo.py:loop-time#2 is not on develop; debt only shrinks\n",
            status: 1),
        RatchetCase(
            testDescription: "a Python deadline site added without a debt entry is a finding of its own", rule: "L28",
            path: "Tests/Peers/demo/ext_demo.py", baseFile: peerOnce,
            baseDebt: "Tests/Peers/demo/ext_demo.py:loop-time#1  # I-E2EE: loop.time() deadline\n", file: peerTwice,
            debt: "Tests/Peers/demo/ext_demo.py:loop-time#1  # I-E2EE: loop.time() deadline\n",
            output:
                "L28 Tests/Peers/demo/ext_demo.py:7: real time in a Python peer (loop.time()); answer on events or wait on the proxy's clock (Tests/Peers/proxy/clock.py) (docs/TESTING.md 2) [loop-time#2]\n",
            status: 1),
        RatchetCase(
            testDescription: "a converted Python site leaves its debt entry stale", rule: "L28",
            path: "Tests/Peers/demo/ext_demo.py", baseFile: peerTwice,
            baseDebt: "Tests/Peers/demo/ext_demo.py:loop-time#1  # I-E2EE: loop.time() deadline\n"
                + "Tests/Peers/demo/ext_demo.py:loop-time#2  # I-E2EE: loop.time() deadline\n", file: peerOnce,
            debt: "Tests/Peers/demo/ext_demo.py:loop-time#1  # I-E2EE: loop.time() deadline\n"
                + "Tests/Peers/demo/ext_demo.py:loop-time#2  # I-E2EE: loop.time() deadline\n",
            output:
                "L28 scripts/debt/L28.txt:2: stale debt entry Tests/Peers/demo/ext_demo.py:loop-time#2: the debt is paid; delete it\n",
            status: 1),
        RatchetCase(
            testDescription: "debt that shrank with its converted site passes the gate", rule: "L28",
            path: "Tests/Peers/demo/ext_demo.py", baseFile: peerTwice,
            baseDebt: "Tests/Peers/demo/ext_demo.py:loop-time#1  # I-E2EE: loop.time() deadline\n"
                + "Tests/Peers/demo/ext_demo.py:loop-time#2  # I-E2EE: loop.time() deadline\n", file: peerOnce,
            debt: "Tests/Peers/demo/ext_demo.py:loop-time#1  # I-E2EE: loop.time() deadline\n", output: "", status: 0),
        RatchetCase(
            testDescription: "a Swift sleep added to the debt list is growth the gate refuses", rule: "L17",
            path: "Tests/FabricNetTests/Support/Pause.swift", baseFile: sleepOnce,
            baseDebt: "Tests/FabricNetTests/Support/Pause.swift:task-sleep#1  # C-NET: Task.sleep\n", file: sleepTwice,
            debt: "Tests/FabricNetTests/Support/Pause.swift:task-sleep#1  # C-NET: Task.sleep\n"
                + "Tests/FabricNetTests/Support/Pause.swift:task-sleep#2  # C-NET: Task.sleep\n",
            output:
                "L17 scripts/debt/L17.txt:2: debt entry Tests/FabricNetTests/Support/Pause.swift:task-sleep#2 is not on develop; debt only shrinks\n",
            status: 1),
    ]
}

/// One working-tree case of a real-time rule: files written into an empty root and the exact findings.
struct SiteCase: Sendable, CustomTestStringConvertible {
    /// What the case shows, for the test report.
    let testDescription: String
    /// The rule.
    let rule: String
    /// Root-relative paths and their contents.
    let files: [String: String]
    /// The exact standard output expected.
    let output: String

    /// The message of an L17 finding for one class.
    private static func l17(_ what: String) -> String {
        "real time in test code (\(what)); drive time through a ManualTimeSource the test advances (docs/TESTING.md 2)"
    }

    /// The message of an L19 finding of a polling helper by its name.
    private static func l19Helper(_ name: String) -> String {
        "polling helper (\(name)); wait on an event (CommitWait, awaitRequest, settle) instead of polling until a deadline (docs/TESTING.md 2)"
    }

    /// The message of an L19 finding of a function taking a timeout and an interval.
    private static let l19TimeoutInterval =
        "polling helper (a function taking a timeout and an interval); wait on an event instead of polling until a deadline (docs/TESTING.md 2)"

    /// The message of an L19 finding of a yield in a loop.
    private static let l19YieldLoop =
        "Task.yield() in a loop; wait on an event or settle the ManualTimeSource instead of yielding until something happens (docs/TESTING.md 2)"

    /// The cases.
    static let all: [SiteCase] = [
        SiteCase(
            testDescription: "sites are numbered per class from the top and one line can hold several classes",
            rule: "L17",
            files: [
                "Tests/FabricCoreTests/Waits.swift":
                    "func waits() async throws {\n    try await Task.sleep(for: .seconds(1))\n"
                    + "    let started = ContinuousClock.now; try await Task.sleep(until: started + .seconds(1), clock: .continuous)\n"
                    + "}\n"
            ],
            output:
                "L17 Tests/FabricCoreTests/Waits.swift:2: \(l17("Task.sleep")) [task-sleep#1]\n"
                + "L17 Tests/FabricCoreTests/Waits.swift:3: \(l17("Task.sleep")) [task-sleep#2]\n"
                + "L17 Tests/FabricCoreTests/Waits.swift:3: \(l17("ContinuousClock.now or SuspendingClock.now")) [clock-now#1]\n"),
        SiteCase(
            testDescription: "a debt entry lifts its own site and leaves a new site of its class in the same file",
            rule: "L17",
            files: [
                "Tests/FabricNetTests/Support/Pause.swift":
                    "func pause() async throws {\n    try await Task.sleep(for: .seconds(1))\n    try await Task.sleep(for: .seconds(2))\n}\n",
                "scripts/debt/L17.txt": "Tests/FabricNetTests/Support/Pause.swift:task-sleep#1  # C-NET: Task.sleep\n",
            ],
            output: "L17 Tests/FabricNetTests/Support/Pause.swift:3: \(l17("Task.sleep")) [task-sleep#2]\n"),
        SiteCase(
            testDescription: "the proxy clock may read the real clock while another proxy file may not", rule: "L28",
            files: [
                "Tests/Peers/proxy/clock.py": "import time\n\n\ndef now():\n    return time.monotonic()\n",
                "Tests/Peers/proxy/rules.py": "import time\n\n\ndef now():\n    return time.monotonic()\n",
            ],
            output:
                "L28 Tests/Peers/proxy/rules.py:5: real time in a Python peer (time.monotonic); answer on events or wait on the proxy's clock (Tests/Peers/proxy/clock.py) (docs/TESTING.md 2) [time-monotonic#1]\n"
        ),
        SiteCase(
            testDescription: "a triple-quoted string that spans lines hides its words from the Python rule", rule: "L28",
            files: [
                "Tests/Peers/demo/ext_demo.py":
                    "def wait():\n    \"\"\"Never asyncio.sleep(1)\n    nor time.time() here.\"\"\"\n    return 'time.sleep(1)'  # time.sleep(2)\n"
                    + "\n\nasync def late(loop):\n    return loop.time()\n"
            ],
            output:
                "L28 Tests/Peers/demo/ext_demo.py:8: real time in a Python peer (loop.time()); answer on events or wait on the proxy's clock (Tests/Peers/proxy/clock.py) (docs/TESTING.md 2) [loop-time#1]\n"
        ),
        SiteCase(
            testDescription: "a yield inside a loop body opened on an earlier line is a polling loop", rule: "L19",
            files: [
                "Tests/FabricCoreTests/Spin.swift":
                    "func spin(model: Model) async {\n    await Task.yield()\n    while model.busy\n    {\n        if model.late {\n            await Task.yield()\n        }\n    }\n    await Task.yield()\n}\n"
            ],
            output:
                "L19 Tests/FabricCoreTests/Spin.swift:6: Task.yield() in a loop; wait on an event or settle the ManualTimeSource instead of yielding until something happens (docs/TESTING.md 2) [yield-loop#1]\n"
        ),
        SiteCase(
            testDescription: "a closure in a loop header leaves the body to the brace after the header's parentheses",
            rule: "L19",
            files: [
                "Tests/FabricCoreTests/Drain.swift":
                    "func drain(queue: Queue, items: [Int], model: Model) async {\n"
                    + "    while let next = queue.first(where: { $0.ready }) {\n        await Task.yield()\n        next.run()\n    }\n"
                    + "    for item in items.filter({ $0 > 0 }) {\n        await Task.yield()\n    }\n"
                    + "    let ready = items.map({ value in value + 1 })\n    await Task.yield()\n"
                    + "    while model.busy { await Task.yield() }\n"
                    + "    repeat {\n        await Task.yield()\n    } while model.busy\n    await Task.yield()\n}\n"
            ],
            output:
                "L19 Tests/FabricCoreTests/Drain.swift:3: Task.yield() in a loop; wait on an event or settle the ManualTimeSource instead of yielding until something happens (docs/TESTING.md 2) [yield-loop#1]\n"
                + "L19 Tests/FabricCoreTests/Drain.swift:7: Task.yield() in a loop; wait on an event or settle the ManualTimeSource instead of yielding until something happens (docs/TESTING.md 2) [yield-loop#2]\n"
                + "L19 Tests/FabricCoreTests/Drain.swift:11: Task.yield() in a loop; wait on an event or settle the ManualTimeSource instead of yielding until something happens (docs/TESTING.md 2) [yield-loop#3]\n"
                + "L19 Tests/FabricCoreTests/Drain.swift:13: Task.yield() in a loop; wait on an event or settle the ManualTimeSource instead of yielding until something happens (docs/TESTING.md 2) [yield-loop#4]\n"
        ),
        SiteCase(
            testDescription:
                "a helper called with a trailing closure or a generic clause is polling, one finding per helper and line, and a name that only ends in a helper's is not",
            rule: "L19",
            files: [
                "Tests/FabricCoreTests/Forms.swift":
                    "package func withinDeadline<Value: Sendable>(\n    _ body: () async -> Value?\n) async -> Value? { nil }\n"
                    + "func forms(work: Work) async throws {\n    try await eventually { work.done }\n"
                    + "    let row = try await eventuallyFinds<Row> { work.row }\n"
                    + "    let both = [withinDeadline(1), eventually(2), eventually(3)]\n"
                    + "    let near = [preeventually(1), _eventually(2), step2withinDeadline(3), runAeventuallyFinds(4)]\n}\n"
            ],
            output:
                "L19 Tests/FabricCoreTests/Forms.swift:1: \(l19Helper("withinDeadline")) [within-deadline#1]\n"
                + "L19 Tests/FabricCoreTests/Forms.swift:5: \(l19Helper("eventually")) [eventually#1]\n"
                + "L19 Tests/FabricCoreTests/Forms.swift:6: \(l19Helper("eventuallyFinds")) [eventually-finds#1]\n"
                + "L19 Tests/FabricCoreTests/Forms.swift:7: \(l19Helper("eventually")) [eventually#2]\n"
                + "L19 Tests/FabricCoreTests/Forms.swift:7: \(l19Helper("withinDeadline")) [within-deadline#2]\n"),
        SiteCase(
            testDescription:
                "a timeout and an interval are found as labels, names, prefixes and suffixes, over lines, once per line",
            rule: "L19",
            files: [
                "Tests/FabricCoreTests/Support/Polls.swift":
                    "func poll(timeout limit: Duration, every interval: Duration) {}\n"
                    + "func pollAgain(maxTimeout: Duration, pollInterval: Duration) {}\n"
                    + "func pollMore(timeoutSeconds limit: Int, intervalMilliseconds step: Int) {}\n"
                    + "func pollLast(_ waitTimeout: Duration, interval step: Duration) {}\n"
                    + "func first(timeout: Duration, interval: Duration) {}; func second(timeout: Duration, interval: Duration) {}\n"
                    + "struct Poller {\n    package func poll(\n        timeout: Duration, interval: Duration\n    ) {}\n}\n"
            ],
            output:
                "L19 Tests/FabricCoreTests/Support/Polls.swift:1: \(l19TimeoutInterval) [timeout-interval#1]\n"
                + "L19 Tests/FabricCoreTests/Support/Polls.swift:2: \(l19TimeoutInterval) [timeout-interval#2]\n"
                + "L19 Tests/FabricCoreTests/Support/Polls.swift:3: \(l19TimeoutInterval) [timeout-interval#3]\n"
                + "L19 Tests/FabricCoreTests/Support/Polls.swift:4: \(l19TimeoutInterval) [timeout-interval#4]\n"
                + "L19 Tests/FabricCoreTests/Support/Polls.swift:5: \(l19TimeoutInterval) [timeout-interval#5]\n"
                + "L19 Tests/FabricCoreTests/Support/Polls.swift:7: \(l19TimeoutInterval) [timeout-interval#6]\n"),
        SiteCase(
            testDescription:
                "a parameter list a regex literal leaves open is never read into the functions after it", rule: "L19",
            files: [
                "Tests/FabricCoreTests/Support/Match.swift":
                    "func matches(_ text: String, pattern: Regex<Substring> = /\\(/) -> Bool { true }\n"
                    + "func waitForEvent(timeout: Duration) {}\nfunc tick(every interval: Duration) {}\n"
            ],
            output: ""),
        SiteCase(
            testDescription: "the while that closes a repeat loop leaves the next block of its scope a plain block",
            rule: "L19",
            files: [
                "Tests/FabricCoreTests/Step.swift":
                    "func step(model: Model, work: Work) async {\n    repeat {\n        work.step()\n    } while model.busy\n"
                    + "    if model.late { await Task.yield() }\n}\n"
            ],
            output: ""),
        SiteCase(
            testDescription: "closures inside a loop header's square brackets leave the body to the brace after them",
            rule: "L19",
            files: [
                "Tests/FabricCoreTests/Steps.swift":
                    "func steps(model: Model) async {\n    for step in [{ model.a() }, { model.b() }] {\n"
                    + "        await Task.yield()\n        step()\n    }\n}\n"
            ],
            output: "L19 Tests/FabricCoreTests/Steps.swift:3: \(l19YieldLoop) [yield-loop#1]\n"),
        SiteCase(
            testDescription: "a line with two yields in a loop is one site and the next loop's yield is the second",
            rule: "L19",
            files: [
                "Tests/FabricCoreTests/Twice.swift":
                    "func twice(model: Model) async {\n    while model.busy { await Task.yield(); await Task.yield() }\n"
                    + "    for item in model.items {\n        await Task.yield()\n    }\n}\n"
            ],
            output:
                "L19 Tests/FabricCoreTests/Twice.swift:2: \(l19YieldLoop) [yield-loop#1]\n"
                + "L19 Tests/FabricCoreTests/Twice.swift:4: \(l19YieldLoop) [yield-loop#2]\n"),
        SiteCase(
            testDescription: "a for-in loop with a type annotation is a loop", rule: "L19",
            files: [
                "Tests/FabricCoreTests/Typed.swift":
                    "func typed(values: [Int]) async {\n    for value: Int in values {\n        await Task.yield()\n    }\n}\n"
            ],
            output: "L19 Tests/FabricCoreTests/Typed.swift:3: \(l19YieldLoop) [yield-loop#1]\n"),
        SiteCase(
            testDescription: "for and while as argument labels inside parentheses open no loop", rule: "L19",
            files: [
                "Tests/FabricCoreTests/Labels.swift":
                    "func label(for name: String, then body: () async -> Void = { await Task.yield() }) async { await Task.yield() }\n"
                    + "func head(model: Model) async {\n"
                    + "    let first = await model.first(while: { await Task.yield(); return true })\n"
                    + "    if model.late { await Task.yield() }\n}\n"
            ],
            output: ""),
        SiteCase(
            testDescription:
                "closers a regex literal leaves unbalanced never take the scan out of the file's frame or below depth 0",
            rule: "L19",
            files: [
                "Tests/FabricCoreTests/Closers.swift":
                    "func spin(model: Model) async {\n    let closers = /\\}\\}/\n    let parentheses = /\\)\\]/\n"
                    + "    while model.busy {\n        await Task.yield()\n    }\n}\n"
            ],
            output: "L19 Tests/FabricCoreTests/Closers.swift:5: \(l19YieldLoop) [yield-loop#1]\n"),
        SiteCase(
            testDescription: "loop keywords inside identifiers and member names and another type's yield are no loop",
            rule: "L19",
            files: [
                "Tests/FabricCoreTests/Spellings.swift":
                    "func spellings(model: Model, schedule: Schedule) async {\n"
                    + "    let meanwhile = model.busy\n    if meanwhile { await Task.yield() }\n"
                    + "    let whileBusy = model.busy\n    if whileBusy { await Task.yield() }\n"
                    + "    let repeatCount = model.count\n    if repeatCount > 0 { await Task.yield() }\n"
                    + "    let therefor = model.count\n    if therefor > 0 { await Task.yield() }\n"
                    + "    schedule.for { await Task.yield() }\n    schedule.while { await Task.yield() }\n"
                    + "    schedule.repeat { await Task.yield() }\n    autorepeat { await Task.yield() }\n"
                    + "    let format = model.format\n    if format.isEmpty { await Task.yield() }\n"
                    + "    while model.busy { SubTask.yield() }\n}\n"
            ],
            output: ""),
    ]
}

/// The real-time rules L17 (Swift test code), L18 (Sources), L19 (deadline polling) and L28 (Python peers): the exact
/// sites each fixture reports, their per-class numbering that debt entries name, and the debt ratchet of
/// `lint.sh --gate`.
@Suite(.scratchDirectory)
struct LintTimeRuleTests {
    /// The rules of this suite.
    private static let rules: Set<String> = ["L17", "L18", "L19", "L28"]

    /// The violating fixtures of these rules.
    static let violating: [LintFixture] = LintFixture.violating.filter { rules.contains($0.rule) }

    /// Every `bad*` fixture of these rules reports exactly the sites in its `expected-findings.txt`, so a pattern that
    /// stops matching, matches more or numbers a site wrongly fails here, not only a missing rule id.
    @Test(arguments: violating)
    func eachViolatingFixtureReportsExactlyItsSites(fixture: LintFixture) async throws {
        // Arrange
        let expected = try String(
            contentsOf: fixture.directory.appending(path: "expected-findings.txt"), encoding: .utf8)
        let root = try Tooling.copyToScratch(fixture.directory)

        // Act
        let result = try await Tooling.run(
            Tooling.script("lint.sh"), arguments: ["--root", root.path(), "--rules", fixture.rule])

        // Assert
        #expect(result.standardOutput == expected)
        #expect(result.status == 1)
    }

    /// Each rule of the suite has violating fixtures, so the parameterized test above can never pass on none.
    @Test func everyTimeRuleHasViolatingFixtures() {
        // Arrange
        let rules = Self.rules

        // Act
        let covered = Set(Self.violating.map(\.rule))

        // Assert
        #expect(covered == rules)
    }

    /// Sites are numbered per class, so a debt entry names one site and a new one is never covered by an old entry.
    @Test(arguments: SiteCase.all)
    func siteCasesReportExactlyTheirSites(siteCase: SiteCase) async throws {
        // Arrange
        let root = try LintRoot.make()
        for (path, text) in siteCase.files { try root.write(path, text) }

        // Act
        let result = try await root.lint(["--rules", siteCase.rule])

        // Assert
        #expect(result.standardOutput == siteCase.output)
        #expect(result.status == (siteCase.output.isEmpty ? 0 : 1))
    }

    /// `--gate` refuses debt the base revision lacks, a converted site's entry is stale, and debt that shrank with
    /// its site passes: the migration debt of the real-time rules only shrinks.
    @Test(arguments: RatchetCase.all)
    func debtRatchetDecidesEachCase(ratchetCase: RatchetCase) async throws {
        // Arrange
        let root = try LintRoot.make()
        let debtPath = "scripts/debt/\(ratchetCase.rule).txt"
        try root.write(ratchetCase.path, ratchetCase.baseFile)
        try root.write(debtPath, ratchetCase.baseDebt)
        try await root.git(["init", "-q", "-b", "develop"])
        try await root.git(["add", "-A"])
        try await root.git(["commit", "-q", "-m", "base"])
        try root.write(ratchetCase.path, ratchetCase.file)
        try root.write(debtPath, ratchetCase.debt)

        // Act
        let result = try await root.lint(["--rules", ratchetCase.rule, "--gate", "--base", "develop"])

        // Assert
        #expect(result.standardOutput == ratchetCase.output)
        #expect(result.status == ratchetCase.status)
    }

    /// The parity oracle of the engine port compares fixtures with the old script, which had no real-time rules
    /// and knew L17 as the design-token rule; it must leave the overhaul's L17 fixtures out instead of running the
    /// old design-token rule (and the engine's L29) on them.
    @Test func parityLeavesTheFixturesOfTheOverhaulRulesOutOfItsReferences() async throws {
        // Arrange
        let checkout = try ParityCheckout.make()
        try checkout.root.write(
            "Tests/FabricToolingTests/Fixtures/lint/L17/bad-task-sleep/Tests/FabricCoreTests/Waits.swift",
            "func waits() async throws {\n    try await Task.sleep(for: .seconds(1))\n}\n")
        let oldScript = try checkout.writeOldScriptStandIn()

        // Act
        let capture = try await checkout.captureOld(oldScript: oldScript)
        let corpora = try FileManager.default.contentsOfDirectory(
            atPath: checkout.output.appending(path: "corpora").path(percentEncoded: false))

        // Assert
        #expect(capture.status == 0)
        #expect(corpora.sorted() == ["fx-L29-bad-colour"])
    }
}
