import FabricTestScratchTesting
import Foundation
import Testing

/// The runner's no-progress watchdog (run-17 package E-WATCHDOG, docs/TESTING.md section 2, Waiting): a `swift test`
/// whose tests stop ending is stopped, SIGTERM first and SIGKILL for what is left after the grace, and the report
/// names every unfinished test with the waits the harness journal still held for it, as hang work items; the run
/// fails, the history gets hang items and no verdict, and nothing retries.
///
/// The stand-in `swift` of ``RunnerStandIns`` never exits (`FAKE_SWIFT_HANGS`): it writes per-bundle streams as
/// SwiftPM's test processes do and a pending-wait journal, then fires its watchdog with `SIGUSR1`, the alarm, and
/// blocks for good. The injected interval is a day, so the watchdog's own clock never decides anything here: no test
/// waits on real time.
///
/// The watchdog's progress rule is driven tick by tick (`TickingSwift`): its one-second alarm is replaced by ticks the
/// stand-in sends (`FABRIC_WATCHDOG_TICKS`). The watchdog acknowledges every tick it does not fire on with the number
/// of ticks no test ended in and the tick it fires on with nothing, so the acknowledgements end at the tick before the
/// fire: each was logged before the stand-in sent the next tick, and nothing the stand-in does after the watchdog
/// decided to fire reaches the tests.
@Suite(.scratchDirectory)
struct RunnerHangGuardTests {
    /// The Beta bundle's test, which ended before the hang.
    static let beta = "RecorderBetaTests.SharedNameTests/same()"
    /// The Alpha bundle's tests in flight when it stopped: started, never ended.
    static let inFlight = [
        "RecorderAlphaTests.OutcomeTests/cases(value:)", "RecorderAlphaTests.OutcomeTests/crashes()",
        "RecorderAlphaTests.OutcomeTests/fails()", "RecorderAlphaTests.SharedNameTests/same()",
    ]
    /// The Alpha bundle's tests it discovered and never started.
    static let neverStarted = ["RecorderAlphaTests.OutcomeTests/knownIssue()", "RecorderAlphaTests.OutcomeTests/skipped()"]

    /// A `swift test` that never exits and ignores SIGTERM is killed with SIGKILL; each in-flight test is an
    /// unfinished hang item listing exactly the waits still pending for it (an ended wait and a line the kill cut
    /// short are not), a wait outside any test is listed with the call, the bundle that ended keeps its outcome, the
    /// run fails, and the history holds hang items and no verdict.
    @Test func swiftThatNeverExitsIsKilledAndItsInFlightTestsAreHangItemsWithTheirPendingWaits() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let hang = try await HangingSwift(in: repository, mode: "ignoring-term")

        // Act
        let run = try await Tooling.run(repository.runner, arguments: ["unit"], environment: hang.environment)
        let items = try JSONDecoder().decode(
            [HangWorkItem].self, from: Data(contentsOf: repository.repositoryRoot.appending(path: "build/test-work-items.json")))
        let report = try HangReport.latest(in: repository)
        let flaky = try await Tooling.run(repository.runner, arguments: ["report", "flaky", "--json"], environment: repository.environment)
        let hangs = try await Tooling.run(repository.runner, arguments: ["report", "hang", "--json"], environment: repository.environment)
        let standIn = try #require(try repository.lines(of: repository.hangLog).first)
        let alive = try await Tooling.run(URL(filePath: "/bin/ps"), arguments: ["-p", standIn])

        // Assert
        #expect(run.status == 1)
        #expect(run.standardOutput.contains("test.sh: HANG no test ended for 86400 s: stopped swift test (1 processes) with SIGKILL"))
        #expect(Dictionary(uniqueKeysWithValues: items.filter { $0.kind == "unfinished" }.map { ($0.testID, $0.pendingWaits ?? ["not stopped by the watchdog"]) }) == [
            "RecorderAlphaTests.OutcomeTests/cases(value:)": [], "RecorderAlphaTests.OutcomeTests/crashes()": ["nio-alice to answer sync_once (command 4)"],
            "RecorderAlphaTests.OutcomeTests/fails()": ["tuwunel-7 to exit", "scripted-peer event tick (from event 0)"],
            "RecorderAlphaTests.SharedNameTests/same()": [], "RecorderAlphaTests.OutcomeTests/knownIssue()": [],
            "RecorderAlphaTests.OutcomeTests/skipped()": [],
        ])
        #expect(items.filter { $0.kind == "unfinished" }.allSatisfy { $0.stoppedBy == "watchdog" })
        #expect(report.outcomes[Self.beta] == "passed")
        #expect(report.hang?.stoppedWith == "SIGKILL")
        #expect(report.hang?.intervalSeconds == 86400)
        #expect(report.hang?.unattributedWaits.map(\.awaits) == ["harness template build"])
        #expect(flaky.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) == "[]")
        #expect(try JSONDecoder().decode([HangEntry].self, from: Data(hangs.standardOutput.utf8)).map(\.testID).sorted()
            == (Self.inFlight + Self.neverStarted).sorted())
        #expect(alive.status == 1)
    }

    /// A `swift test` that never exits but honours SIGTERM ends with the SIGTERM: the watchdog waits out no grace
    /// (the injected grace is a day) and sends no SIGKILL, and the run still fails with the hang.
    @Test func swiftThatHonoursSigtermIsStoppedBySigtermAlone() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let hang = try await HangingSwift(in: repository, mode: "honouring-term", graceSeconds: 86400)

        // Act
        let run = try await Tooling.run(repository.runner, arguments: ["unit"], environment: hang.environment)
        let report = try HangReport.latest(in: repository)

        // Assert
        #expect(run.status == 1)
        #expect(report.hang?.stoppedWith == "SIGTERM")
        #expect(report.failures.contains { $0.hasPrefix("unit: HANG: no test ended for 86400 s") })
    }

    /// Without an injected interval the watchdog waits five minutes for a test to end, and fifteen minutes in the
    /// design suite, whose renders take minutes inside one test: under the machine queue's 1800 s limit for a filtered
    /// run, so a hung design run gets its hang report.
    @Test(arguments: [DefaultInterval(suite: "unit", seconds: 300), DefaultInterval(suite: "design", seconds: 900)])
    func watchdogIntervalDefaultsToFiveMinutesAndFifteenMinutesForDesign(expected: DefaultInterval) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let hang = try await HangingSwift(in: repository, mode: "honouring-term", intervalSeconds: nil)

        // Act
        let run = try await Tooling.run(repository.runner, arguments: [expected.suite], environment: hang.environment)
        let report = try HangReport.latest(in: repository)

        // Assert
        #expect(run.status == 1)
        #expect(report.hang?.intervalSeconds == expected.seconds)
    }
}

/// The watchdog's progress rule (run-17 package E-WATCHDOG): it fires when no test ends for its interval, not after
/// its interval of total time. The stand-in `swift test` sends every tick itself (`TickingSwift`), so each test
/// decides how many ticks pass and what the test processes wrote before each, and waits on no clock.
@Suite(.scratchDirectory)
struct RunnerWatchdogProgressTests {
    /// A run whose test processes end a test (or a parameterized case) before every tick never trips the watchdog,
    /// however many more ticks than its interval pass: each tick finds progress and starts the count again, and the
    /// run ends on its own and passes.
    @Test(arguments: ["testEnded", "testCaseEnded"])
    func endedTestBeforeEveryTickKeepsTheWatchdogQuietPastItsInterval(kind: String) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let ticking = try await TickingSwift(in: repository, ticks: 4, progress: kind, stream: .own, intervalTicks: 2)

        // Act
        let run = try await Tooling.run(repository.runner, arguments: ["unit"], environment: ticking.environment)
        let report = try HangReport.latest(in: repository)
        let acknowledged = try repository.lines(of: ticking.log)

        // Assert
        #expect(run.status == 0)
        #expect(acknowledged == ["idle 0", "idle 0", "idle 0", "idle 0"])
        #expect(report.hang == nil)
        #expect(!run.standardOutput.contains("HANG"))
    }

    /// A run started with SIGALRM blocked (blocked signals pass through `exec` to everything a process starts) still
    /// wakes its watchdog for every tick, and its `swift test` starts with that mask, no more: the watchdog keeps its
    /// signals blocked while it works and sleeps only in `sigsuspend`, which unblocks them and sleeps in one step, so
    /// a tick still pending when it goes to sleep wakes it. A watchdog that slept in a call a pending signal does not
    /// end (`waitpid`), or with the mask it inherited, never sees the first tick and the run hangs; one that handed
    /// its own mask on would leave `swift test` deaf to the SIGTERM that stops it.
    @Test func runStartedWithTheTickBlockedWakesTheWatchdogForEveryTickAndHandsSwiftTestThatMask() async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let ticking = try await TickingSwift(in: repository, ticks: 4, progress: "testEnded", stream: .own, intervalTicks: 2)

        // Act
        let run = try await Tooling.run(
            URL(filePath: "/usr/bin/perl"),
            arguments: ["-MPOSIX", "-e", Self.withTheTickBlocked, repository.runner.path(percentEncoded: false), "unit"],
            environment: ticking.environment)
        let acknowledged = try repository.lines(of: ticking.log)
        let masks = try String(contentsOf: ticking.masks, encoding: .utf8)

        // Assert
        #expect(run.status == 0)
        #expect(acknowledged == ["idle 0", "idle 0", "idle 0", "idle 0"])
        #expect(masks == "ALRM\n")
    }

    /// A perl program that sets its signal mask to SIGALRM alone and runs its arguments in its place, so the runner
    /// starts with exactly that signal blocked whatever mask the test process has.
    static let withTheTickBlocked = #"""
        POSIX::sigprocmask(POSIX::SIG_SETMASK(), POSIX::SigSet->new(POSIX::SIGALRM())) or die "cannot block SIGALRM: $!\n";
        exec { $ARGV[0] } @ARGV or die "cannot run $ARGV[0]: $!\n";
        """#

    /// Ticks after which no test ended fire the watchdog on exactly the interval's tick: the two before it are
    /// acknowledged and the third is not, the watchdog stopping the stand-in instead. A test that only started, an
    /// end line still missing its newline, and an end in a stream folder that existed before the watchdog started
    /// are no progress of this call.
    @Test(arguments: [
        NoProgress(kind: "testStarted", stream: .own), NoProgress(kind: "testEnded", stream: .unterminated),
        NoProgress(kind: "testEnded", stream: .earlier),
    ])
    func ticksWithoutATestEndingFireTheWatchdogOnTheIntervalsTick(noProgress: NoProgress) async throws {
        // Arrange
        let repository = try await RunnerStandIns.make()
        defer { try? FileManager.default.removeItem(at: repository.scratch) }
        let ticking = try await TickingSwift(
            in: repository, ticks: 5, progress: noProgress.kind, stream: noProgress.stream, intervalTicks: 3)

        // Act
        let run = try await Tooling.run(repository.runner, arguments: ["unit"], environment: ticking.environment)
        let report = try HangReport.latest(in: repository)
        let acknowledged = try repository.lines(of: ticking.log)

        // Assert
        #expect(run.status == 1)
        #expect(acknowledged == ["idle 1", "idle 2"])
        #expect(report.hang?.intervalSeconds == 3)
        #expect(report.hang?.stoppedWith == "SIGTERM")
    }
}

/// Where the stand-in writes the event it appends before each tick (`FAKE_SWIFT_TICK_STREAM`).
enum TickStream: String, Sendable {
    /// A `swiftpm-test-output-*` folder the test process makes, one complete line per event.
    case own
    /// The same folder, each event without its newline, as a line still being written.
    case unterminated
    /// A `swiftpm-test-output-*` folder the run's `swift build` made, before the watchdog started.
    case earlier
}

/// An event before each tick that is no progress of the watchdog's call.
struct NoProgress: Sendable, CustomTestStringConvertible {
    /// The event's kind.
    let kind: String
    /// Where it goes.
    let stream: TickStream

    /// The kind and the stream, for the case's name.
    var testDescription: String { "\(kind) in \(stream.rawValue)" }
}

/// The stand-in environment of a run whose `swift test` sends its watchdog's ticks itself: the tick FIFO the
/// watchdog acknowledges every tick it does not fire on, the log of those acknowledgements, the log of the signals
/// the stand-in started with blocked, and what the stand-in appends before each tick.
struct TickingSwift {
    /// The runner's environment.
    let environment: [String: String]
    /// The watchdog's acknowledgements, one `idle <ticks without progress>` line per tick it did not fire on, each
    /// appended before the stand-in sent the next tick.
    let log: URL
    /// One line per stand-in `swift test`, naming which of SIGALRM, SIGUSR1, SIGTERM, SIGINT and SIGHUP it started
    /// with blocked (`TICK_MASK_LOG`): the watchdog blocks them while it works, and must hand `swift test` the mask
    /// it started with instead.
    let masks: URL

    /// Makes the FIFO in the repository's scratch folder; `ticks` is how many ticks the stand-in sends unless the
    /// watchdog stops it first, appending one `progress` event into `stream` before each, and `intervalTicks` the
    /// watchdog's interval, counted in ticks. The grace is a day, so a stop the watchdog makes is the SIGTERM alone.
    init(in repository: RunnerStandIns, ticks: Int, progress: String, stream: TickStream, intervalTicks: Int) async throws {
        let fifo = repository.scratch.appending(path: "watchdog-ticks.fifo")
        let made = try await Tooling.run(URL(filePath: "/usr/bin/mkfifo"), arguments: [fifo.path(percentEncoded: false)])
        guard made.status == 0 else {
            throw ToolingError.scratchSetupFailed("mkfifo: \(made.standardError)")
        }
        log = repository.scratch.appending(path: "ticks.log")
        masks = repository.scratch.appending(path: "masks.log")
        environment = repository.environment.merging([
            "FABRIC_WATCHDOG_TICKS": fifo.path(percentEncoded: false), "TICK_LOG": log.path(percentEncoded: false),
            "TICK_MASK_LOG": masks.path(percentEncoded: false),
            "FAKE_SWIFT_TICKS": String(ticks), "FAKE_SWIFT_TICK_PROGRESS": progress,
            "FAKE_SWIFT_TICK_STREAM": stream.rawValue, "FABRIC_WATCHDOG_SECONDS": String(intervalTicks),
            "FABRIC_WATCHDOG_GRACE_SECONDS": "86400",
        ]) { _, new in new }
    }
}

/// A suite and the watchdog interval it runs under by default.
struct DefaultInterval: Sendable, CustomTestStringConvertible {
    /// The suite of scripts/test.sh.
    let suite: String
    /// Its interval in seconds.
    let seconds: Int

    /// The suite's name, for the case's name.
    var testDescription: String { suite }
}

/// The stand-in environment of a run whose `swift test` never exits: the recorded Beta bundle, ended, and the Alpha
/// bundle cut right after `crashes()` started, as two per-bundle streams; a journal with waits of two in-flight tests,
/// one wait that ended, one outside any test and a last line the kill cut short; a FIFO nothing writes.
struct HangingSwift {
    /// The runner's environment.
    let environment: [String: String]

    /// Writes the streams, the journal and the FIFO into the repository's scratch folder; `mode` is the stand-in's
    /// `FAKE_SWIFT_HANGS`, `graceSeconds` the watchdog's grace and `intervalSeconds` its interval (the runner's
    /// default when nil).
    init(in repository: RunnerStandIns, mode: String, graceSeconds: Int = 0, intervalSeconds: Int? = 86400) async throws {
        let recorded = try EventStream.recorded("recorded-parallel")
        let streams = repository.scratch.appending(path: "hang-streams", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: streams, withIntermediateDirectories: true)
        try recorded.onlyBundle(of: "RecorderBetaTests").write(to: streams.appending(path: "event-stream-0-RecorderBetaTests.jsonl"))
        try recorded.onlyBundle(of: "RecorderAlphaTests")
            .cutAfter(kind: "testStarted", of: "RecorderAlphaTests.OutcomeTests/crashes()")
            .write(to: streams.appending(path: "event-stream-1-RecorderAlphaTests.jsonl"))
        let crashes = "RecorderAlphaTests.OutcomeTests/crashes()/AlphaTests.swift:45:6"
        let fails = "RecorderAlphaTests.OutcomeTests/fails()/AlphaTests.swift:29:6"
        let journal = repository.scratch.appending(path: "hang-waits.jsonl")
        try [
            #"{"wait":1,"process":41,"test":"\#(fails)","awaits":"scripted-peer to answer emit (command 1)"}"#,
            #"{"wait":2,"process":41,"test":null,"awaits":"harness template build"}"#,
            #"{"done":1,"process":41}"#,
            #"{"wait":3,"process":41,"test":"\#(fails)","awaits":"tuwunel-7 to exit"}"#,
            #"{"wait":1,"process":42,"test":"\#(crashes)","awaits":"nio-alice to answer sync_once (command 4)"}"#,
            #"{"wait":4,"process":41,"test":"\#(fails)","awaits":"scripted-peer event tick (from event 0)"}"#,
            #"{"done":2,"process":42}"#,
            #"{"wait":5,"process":41,"test":"\#(crashes)","awa"#,
        ].map { $0 + "\n" }.joined().write(to: journal, atomically: true, encoding: .utf8)
        let block = repository.scratch.appending(path: "never-written.fifo")
        let made = try await Tooling.run(URL(filePath: "/usr/bin/mkfifo"), arguments: [block.path(percentEncoded: false)])
        guard made.status == 0 else {
            throw ToolingError.scratchSetupFailed("mkfifo: \(made.standardError)")
        }
        try repository.classify("RecorderBetaTests", as: "unit")
        try repository.classify("RecorderAlphaTests", as: "unit")
        // An empty interval is the runner's default, whatever the test process inherited.
        environment = repository.environment.merging([
            "FAKE_SWIFT_HANGS": mode, "FAKE_SWIFT_HANG_STREAMS": streams.path(percentEncoded: false),
            "FAKE_SWIFT_HANG_WAITS": journal.path(percentEncoded: false),
            "FAKE_SWIFT_HANG_BLOCK": block.path(percentEncoded: false),
            "FABRIC_WATCHDOG_SECONDS": intervalSeconds.map(String.init) ?? "",
            "FABRIC_WATCHDOG_GRACE_SECONDS": String(graceSeconds),
        ]) { _, new in new }
    }
}

/// An unfinished work item of build/test-work-items.json, with what the watchdog added.
struct HangWorkItem: Decodable {
    /// unfinished, slow or flaky.
    let kind: String
    /// The test.
    let testID: String
    /// `watchdog` for a test of a call the watchdog stopped.
    let stoppedBy: String?
    /// The waits still pending for it then.
    let pendingWaits: [String]?
}

/// What the run's JSON report (<run>/test-report.json) says about a hang.
struct HangReport {
    /// Each test's outcome.
    let outcomes: [String: String]
    /// Why the run failed.
    let failures: [String]
    /// The watchdog's stop of the run's one call.
    let hang: Stop?

    /// The watchdog's stop, as the report lists it with its call.
    struct Stop: Decodable {
        /// The interval no test ended in.
        let intervalSeconds: Int
        /// SIGTERM or SIGKILL: the last signal it needed.
        let stoppedWith: String
        /// The waits of no unfinished test.
        let unattributedWaits: [Wait]
    }

    /// A pending wait.
    struct Wait: Decodable {
        /// What it awaited.
        let awaits: String
    }

    /// The report's layout, as far as these tests read it.
    private struct Layout: Decodable {
        /// One judged test.
        struct Test: Decodable {
            /// Its ID without location.
            let id: String
            /// passed, failed, skipped or unfinished.
            let outcome: String
        }

        /// One `swift test` call.
        struct Call: Decodable {
            /// The watchdog's stop, when it stopped the call.
            let hang: Stop?
        }

        /// Every judged test.
        let tests: [Test]
        /// Why the run failed.
        let failures: [String]
        /// Every call.
        let streams: [Call]
    }

    /// The report of the repository's only run.
    static func latest(in repository: RunnerStandIns) throws -> HangReport {
        let runs = try FileManager.default.contentsOfDirectory(at: repository.runRoot, includingPropertiesForKeys: nil)
        guard runs.count == 1, let run = runs.first else {
            throw ToolingError.runnerCallsUnexpected("expected one run folder, found \(runs.count)")
        }
        let layout = try JSONDecoder().decode(Layout.self, from: Data(contentsOf: run.appending(path: "test-report.json")))
        return HangReport(
            outcomes: Dictionary(uniqueKeysWithValues: layout.tests.map { ($0.id, $0.outcome) }), failures: layout.failures,
            hang: layout.streams.first?.hang)
    }
}
