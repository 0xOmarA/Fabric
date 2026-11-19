import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The stall watch of every test process (`StallWatch`, FabricTestBeeps' `FabricTestStall.h`): what counts as a stall, where the watch reads
/// its process's tests and bound, and the report, whose stack the stalled thread writes itself.
@Suite(.scratchDirectory)
struct StallWatchTests {
    /// Tests running while none ended for the bound make a stall, counted from the last end of a test or of a case, and
    /// each stall is reported once; with nothing running there is none.
    @Test func aStallIsTestsRunningWhileNoneEndedForTheBoundReportedOnce() {
        // Arrange
        var ledger = StallLedger(bound: .seconds(60))
        ledger.record(Self.event("testStarted", "S/first()"), at: .zero)
        ledger.record(Self.event("testStarted", "S/second()"), at: .zero)
        ledger.record(Self.event("testEnded", "S/first()"), at: .seconds(10))

        // Act
        let beforeTheBound = ledger.stall(at: .seconds(69))
        let atTheBound = ledger.stall(at: .seconds(70))
        let again = ledger.stall(at: .seconds(80))
        ledger.record(Self.event("testCaseEnded", "S/second()"), at: .seconds(90))
        let afterACaseEnded = ledger.stall(at: .seconds(149))
        let theNextStall = ledger.stall(at: .seconds(150))
        ledger.record("not an event", at: .seconds(151))
        ledger.record(Self.event("testEnded", "S/second()"), at: .seconds(152))
        let nothingRunning = ledger.stall(at: .seconds(1_000))

        // Assert
        #expect(beforeTheBound == nil)
        #expect(atTheBound == Stall(quiet: .seconds(60), running: ["S/second()"]))
        #expect(again == nil)
        #expect(afterACaseEnded == nil)
        #expect(theNextStall == Stall(quiet: .seconds(60), running: ["S/second()"]))
        #expect(nothingRunning == nil)
    }

    /// The exit check stays quiet for a complete run and names just the tests still running in an unfinished one.
    @Test func anUnfinishedRunNamesTheTestsStillRunning() {
        // Arrange
        var ledger = StallLedger(bound: .zero)
        let beforeRun = ledger.unfinishedRunMessage
        ledger.record(Self.event("runStarted", ""), at: .zero)
        let beforeTests = ledger.unfinishedRunMessage
        ledger.record(Self.event("testStarted", "S/completed()"), at: .zero)
        ledger.record(Self.event("testStarted", "S/active()"), at: .zero)
        ledger.record(Self.event("testEnded", "S/completed()"), at: .zero)

        // Act
        let interrupted = ledger.unfinishedRunMessage
        ledger.record(Self.event("testEnded", "S/active()"), at: .zero)
        let afterLastTest = ledger.unfinishedRunMessage
        ledger.record(Self.event("runEnded", ""), at: .zero)

        // Assert
        #expect(beforeRun == nil)
        #expect(beforeTests?.contains("still running: none") == true)
        #expect(interrupted?.contains("still running: S/active()") == true)
        #expect(interrupted?.contains("S/completed()") == false)
        #expect(afterLastTest?.contains("still running: none") == true)
        #expect(ledger.unfinishedRunMessage == nil)
    }

    /// The watch follows the stream the process's `--event-stream-output-path` names, in either spelling, with the
    /// bound `FABRIC_STALL_STACK_SECONDS` names when it is a whole number of seconds, 240 s otherwise, and writes its
    /// verdict where `FABRIC_STALL_VERDICT` names, nowhere when it is empty; a process without a stream is not watched.
    @Test func theWatchReadsItsStreamAndBoundFromTheProcess() {
        // Arrange
        let helper = ["swiftpm-testing-helper", "--test-bundle-path", "B.xctest", "--event-stream-output-path", "/run/events.jsonl", "B"]

        // Act
        let named = StallWatch.configured(arguments: helper, environment: ["FABRIC_STALL_STACK_SECONDS": "120"])
        let joined = StallWatch.configured(arguments: ["helper", "--event-stream-output-path=/run/e.jsonl"], environment: [:])
        let unreadable = StallWatch.configured(arguments: helper, environment: ["FABRIC_STALL_STACK_SECONDS": "0"])
        let withoutStream = StallWatch.configured(arguments: ["helper", "--test-bundle-path", "B.xctest"], environment: [:])
        let verdict = StallWatch.configured(arguments: helper, environment: ["FABRIC_STALL_VERDICT": "/run/stall-unit.txt"])
        let emptyVerdict = StallWatch.configured(arguments: helper, environment: ["FABRIC_STALL_VERDICT": ""])

        // Assert
        #expect(named == StallWatch(stream: URL(filePath: "/run/events.jsonl"), bound: .seconds(120)))
        #expect(verdict?.verdictFile == URL(filePath: "/run/stall-unit.txt"))
        #expect(emptyVerdict != nil && emptyVerdict?.verdictFile == nil)
        #expect(joined == StallWatch(stream: URL(filePath: "/run/e.jsonl"), bound: .seconds(240)))
        #expect(unreadable?.bound == .seconds(240))
        #expect(withoutStream == nil)
    }

    /// The stream is read as it grows: each complete line once, a line still without its newline at the next read.
    @Test func theStreamIsReadLineByLineAsItGrows() throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "stream").appending(path: "events.jsonl")
        try Data("one\ntw".utf8).write(to: file)
        var tail = StreamTail(file: file)
        let first = tail.newLines()
        let output = try FileHandle(forWritingTo: file)
        try output.seekToEnd()
        try output.write(contentsOf: Data("o\nthree\n".utf8))
        try output.close()

        // Act
        let second = tail.newLines()
        let third = tail.newLines()

        // Assert
        #expect(first == ["one"])
        #expect(second == ["two", "three"])
        #expect(third == [])
    }

    /// The report names how long no test ended, then the stack the stalled thread captures in its own signal handler
    /// (the handler's frame, the semaphore wait it is parked in and the function it is parked from), then the tests
    /// started and not ended. The thread was started from a worker of the cooperative pool, which blocks the signal;
    /// registering it unblocks it.
    @Test func aReportShowsTheStackTheStalledThreadWritesAndTheTestsStillRunning() throws {
        // Arrange
        let parked = ParkedThread()
        parked.start()
        defer { parked.release() }
        let file = try TestScratch.newFolder(named: "stall").appending(path: "report.txt")
        let stall = Stall(quiet: .seconds(240), running: ["S/first()", "S/second()"])

        // Act
        try StallWatch.report(stall, thread: parked.place, usage: Self.quiet, to: file)
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)

        // Assert
        #expect(parked.place > 0)
        #expect(lines.first == "test process stall: no test ended for 240 s; the stack of thread \(parked.place):")
        #expect(lines.last == "test process stall: 2 tests started and not ended: S/first(), S/second()")
        #expect(lines.contains { $0.hasPrefix("test process stall: ") && $0.contains("the process used 1.2 s of processor in 240 s (1% of one processor); the machine's load was 3.5 on 16 processors") }, "\(lines)")
        #expect(lines.contains { $0.contains("_sigtramp") }, "\(lines)")
        #expect(lines.contains { $0.contains("_dispatch_semaphore_wait_slow") }, "\(lines)")
        #expect(lines.contains { $0.contains("parkedForTheStallDump") }, "\(lines)")
    }

    /// After the stalled thread's own stack the report lists every thread of the process, each read by the watch with
    /// its name, run state and stack: a thread that never registered and blocks the stall signal (it was started from a
    /// worker of the cooperative pool, whose mask it inherits) is shown waiting in the function it is parked in, the
    /// main thread is marked, and the machine's runnable threads are counted by scheduler priority.
    @Test func aReportListsEveryThreadWithItsStackEvenOneThatBlocksTheSignal() throws {
        // Arrange
        let parked = ParkedThread(named: "stall test unregistered", registering: false)
        parked.start()
        defer { parked.release() }
        let file = try TestScratch.newFolder(named: "stall").appending(path: "threads.txt")
        let stall = Stall(quiet: .seconds(240), running: ["S/first()"])

        // Act
        try StallWatch.report(stall, thread: 0, usage: Self.quiet, to: file)
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)

        // Assert
        let header = try #require(lines.firstIndex { $0.contains("\"stall test unregistered\"") }, "\(lines)")
        let stack = lines[(header + 1)...].prefix { !$0.hasPrefix("thread ") && !$0.hasPrefix("test process stall:") }
        #expect(parked.place == -1)
        #expect(lines.contains { $0.hasPrefix("test process stall: ") && $0.contains("threads besides the stall watch") })
        #expect(lines[header].contains(": waiting, "), "\(lines[header])")
        #expect(stack.contains { $0.contains("parkedForTheStallDump") }, "\(stack)")
        #expect(lines.contains { $0.hasPrefix("thread ") && $0.contains(" (main) ") }, "\(lines)")
        #expect(lines.contains { $0.hasPrefix("test process stall: runnable threads on the machine by scheduler priority: ") }, "\(lines)")
    }

    /// A report reader sees one complete version at a time, even when it opens the file before a replacement.
    @Test func aReportReaderOnlySeesWholeReportsDuringReplacement() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "stall").appending(path: "report.txt")
        let earlier = Stall(quiet: .seconds(120), running: ["S/first()"])
        let later = Stall(quiet: .seconds(240), running: ["S/second()"])
        let original = try StallWatch.report(earlier, thread: 0, usage: Self.quiet, to: file).text
        let openReader = try FileHandle(forReadingFrom: file)
        defer { try? openReader.close() }
        let finished = Mutex(false)

        // Act
        let writer = Task.detached {
            defer { finished.withLock { $0 = true } }
            return try StallWatch.report(later, thread: 0, usage: Self.quiet, to: file).text
        }
        let observations = Result {
            var replacements: Set<Data> = []
            for _ in 0..<4_096 {
                let snapshot = try Data(contentsOf: file)
                if snapshot != original {
                    replacements.insert(snapshot)
                }
                if finished.withLock({ $0 }) {
                    break
                }
            }
            return replacements
        }
        let replacement = try await writer.value
        let retained = try openReader.readToEnd()
        let published = try Data(contentsOf: file)

        // Assert
        #expect(retained == original)
        #expect(published == replacement)
        #expect(try observations.get().isSubset(of: [replacement]))
        let text = try #require(String(validating: published, as: UTF8.self))
        #expect(text.hasPrefix("test process stall: no test ended for 240 s;"))
        #expect(text.hasSuffix("test process stall: 1 test started and not ended: S/second()\n"))
    }

    /// The process's first font requests were made, one at a time, before this test, as before any main-actor test:
    /// the main queue waited for the warm-up and saw it finish before it ran main-actor work.
    @MainActor @Test func theFontWarmUpFinishesBeforeAnyMainActorTest() {
        // Arrange
        let main = Thread.isMainThread

        // Act
        let finished = FontWarmUp.finished
        let gated = FontWarmUp.gatedTheMainQueue

        // Assert
        #expect(main)
        #expect(finished)
        #expect(gated)
    }

    /// A stall's verdict comes from the process's processor time over the stall and its threads' states: busy at half a
    /// processor or more; else parked when no thread could run, starved when one could on a machine loaded to its
    /// processors, slow when one could on a machine with processors to spare.
    @Test func aStallIsBusyParkedStarvedOrSlowByItsProcessorTimeTheLoadAndItsThreads() {
        // Arrange
        let working = StallUsage(processorSeconds: 236, seconds: 240, load: 312.4, processors: 16)
        let idle = StallUsage(processorSeconds: 0.2, seconds: 240, load: 312.4, processors: 16)
        let spare = StallUsage(processorSeconds: 0.2, seconds: 240, load: 3.5, processors: 16)

        // Act
        let busy = working.verdict(runningThreads: 3)
        let parked = idle.verdict(runningThreads: 0)
        let starved = idle.verdict(runningThreads: 5)
        let slow = spare.verdict(runningThreads: 2)

        // Assert
        #expect(busy == .busy(working))
        #expect(parked == .parked(idle))
        #expect(starved == .starved(idle, runningThreads: 5))
        #expect(slow == .slow(spare, runningThreads: 2))
        #expect(busy.description == "busy: the process used 236.0 s of processor in 240 s (98% of one processor); the machine's load was 312.4 on 16 processors")
        #expect(starved.description.hasPrefix("starved: 5 threads could run; the process used 0.2 s of processor in 240 s (0% of one processor)"))
    }

    /// The verdict file holds, a line each, the verdict's word, the report's verdict line, its line of tests started
    /// and not ended, and those tests' IDs separated by tabs, for the runner to read without parsing the console.
    @Test func theVerdictFileHoldsTheWordTheLinesAndTheTestsNotEnded() {
        // Arrange
        let stall = Stall(quiet: .seconds(240), running: ["M.ATests/a()/A.swift:3:5", "M.BTests/b(value:)/B.swift:9:5"])
        let starved = StallVerdict.starved(StallUsage(processorSeconds: 32.7, seconds: 240, load: 225.1, processors: 16), runningThreads: 2)

        // Act
        let record = StallWatch.verdictRecord(stall, verdict: starved)
        let parked = StallWatch.verdictRecord(Stall(quiet: .seconds(240), running: ["M.ATests/a()/A.swift:3:5"]), verdict: .parked(Self.quiet))

        // Assert
        #expect(record.split(separator: "\n", omittingEmptySubsequences: false) == [
            "starved",
            "test process stall: starved: 2 threads could run; the process used 32.7 s of processor in 240 s (14% of one processor); "
                + "the machine's load was 225.1 on 16 processors",
            "test process stall: 2 tests started and not ended: M.ATests/a()/A.swift:3:5, M.BTests/b(value:)/B.swift:9:5",
            "M.ATests/a()/A.swift:3:5\tM.BTests/b(value:)/B.swift:9:5",
            "",
        ])
        #expect(parked.hasPrefix("parked\ntest process stall: parked: every thread waits; "))
    }

    /// The report counts the machine's runnable threads by scheduler priority from every process it may read, the
    /// calling thread among them, and says them in one line.
    @Test func theReportCountsTheMachinesRunnableThreadsByPriority() {
        // Arrange
        let fixed = RunnableThreads(bands: [61, 3, 40, 2, 1], read: 412, processes: 731)

        // Act
        let now = RunnableThreads.now()

        // Assert
        #expect(now.bands.count == 5)
        #expect(now.bands.reduce(0, +) >= 1, "this thread runs: \(now)")
        #expect(now.read >= 1 && now.processes >= now.read, "\(now)")
        #expect(fixed.line == "test process stall: runnable threads on the machine by scheduler priority: 0 to 4 (background) 61, "
            + "5 to 19 3, 20 to 30 40, 31 to 36 2, 37 up 1; 412 of 731 processes read")
    }

    /// A stall's usage with little processor time on a machine with processors to spare.
    static let quiet = StallUsage(processorSeconds: 1.2, seconds: 240, load: 3.5, processors: 16)

    /// One line of an event stream as Swift Testing writes it.
    static func event(_ kind: String, _ test: String) -> String {
        #"{"kind":"event","payload":{"instant":{"absolute":1,"since1970":1},"kind":"\#(kind)","messages":[],"testID":"\#(test)"},"version":"6.4.0"}"#
    }
}

/// A thread registered with the stall dump and parked in `parkedForTheStallDump` until released.
private final class ParkedThread: Sendable {
    /// Its number with the stall dump, -1 until it registered.
    private let number = Mutex<Int32>(-1)
    /// Signalled once it registered.
    private let registered = DispatchSemaphore(value: 0)
    /// What ends its wait.
    private let gate = DispatchSemaphore(value: 0)

    /// Whether the thread registers with the stall dump, which unblocks the stall signal on it.
    private let registering: Bool
    /// The thread's name.
    private let name: String

    /// A thread not started yet, named `name`, registering with the stall dump unless `registering` is false.
    init(named name: String = "stall test parked", registering: Bool = true) {
        self.name = name
        self.registering = registering
    }

    /// Its number with the stall dump.
    var place: Int32 {
        number.withLock { $0 }
    }

    /// Starts the thread and returns once it registered.
    func start() {
        let thread = Thread { [self] in parkedForTheStallDump(self) }
        thread.name = name
        thread.start()
        registered.wait()
    }

    /// Registers the calling thread and waits for `release()`.
    func park() {
        if registering {
            number.withLock { $0 = StallWatch.registerCurrentThread() }
        }
        registered.signal()
        gate.wait()
    }

    /// Ends the thread's wait.
    func release() {
        gate.signal()
    }
}

/// Parks the calling thread for `thread`, so its stack shows this function.
@inline(never)
private func parkedForTheStallDump(_ thread: ParkedThread) {
    thread.park()
}
