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
    func eachViolatingFixtureReportsExactlyItsSites(fixture: LintFixture) throws {
        // Arrange
        let expected = try String(
            contentsOf: fixture.directory.appending(path: "expected-findings.txt"), encoding: .utf8)
        let root = try Tooling.copyToScratch(fixture.directory)

        // Act
        let result = try Tooling.run(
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
    func siteCasesReportExactlyTheirSites(siteCase: SiteCase) throws {
        // Arrange
        let root = try LintRoot.make()
        for (path, text) in siteCase.files { try root.write(path, text) }

        // Act
        let result = try root.lint(["--rules", siteCase.rule])

        // Assert
        #expect(result.standardOutput == siteCase.output)
        #expect(result.status == (siteCase.output.isEmpty ? 0 : 1))
    }

    /// `--gate` refuses debt the base revision lacks, a converted site's entry is stale, and debt that shrank with
    /// its site passes: the migration debt of the real-time rules only shrinks.
    @Test(arguments: RatchetCase.all)
    func debtRatchetDecidesEachCase(ratchetCase: RatchetCase) throws {
        // Arrange
        let root = try LintRoot.make()
        let debtPath = "scripts/debt/\(ratchetCase.rule).txt"
        try root.write(ratchetCase.path, ratchetCase.baseFile)
        try root.write(debtPath, ratchetCase.baseDebt)
        try root.git(["init", "-q", "-b", "develop"])
        try root.git(["add", "-A"])
        try root.git(["commit", "-q", "-m", "base"])
        try root.write(ratchetCase.path, ratchetCase.file)
        try root.write(debtPath, ratchetCase.debt)

        // Act
        let result = try root.lint(["--rules", ratchetCase.rule, "--gate", "--base", "develop"])

        // Assert
        #expect(result.standardOutput == ratchetCase.output)
        #expect(result.status == ratchetCase.status)
    }

    /// The parity oracle of the engine port compares fixtures with the old script, which had no real-time rules
    /// and knew L17 as the design-token rule; it must leave the overhaul's L17 fixtures out instead of running the
    /// old design-token rule (and the engine's L29) on them.
    @Test func parityLeavesTheFixturesOfTheOverhaulRulesOutOfItsReferences() throws {
        // Arrange
        let checkout = try ParityCheckout.make()
        try checkout.root.write(
            "Tests/FabricToolingTests/Fixtures/lint/L17/bad-task-sleep/Tests/FabricCoreTests/Waits.swift",
            "func waits() async throws {\n    try await Task.sleep(for: .seconds(1))\n}\n")
        let oldScript = try checkout.writeOldScriptStandIn()

        // Act
        let capture = try checkout.captureOld(oldScript: oldScript)
        let corpora = try FileManager.default.contentsOfDirectory(
            atPath: checkout.output.appending(path: "corpora").path(percentEncoded: false))

        // Assert
        #expect(capture.status == 0)
        #expect(corpora.sorted() == ["fx-L29-bad-colour"])
    }
}
