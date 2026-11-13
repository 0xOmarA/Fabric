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

    /// The watch follows the stream the process's `--event-stream-output-path` names, in either spelling, with the
    /// bound `FABRIC_STALL_STACK_SECONDS` names when it is a whole number of seconds, 240 s otherwise; a process
    /// without a stream is not watched.
    @Test func theWatchReadsItsStreamAndBoundFromTheProcess() {
        // Arrange
        let helper = ["swiftpm-testing-helper", "--test-bundle-path", "B.xctest", "--event-stream-output-path", "/run/events.jsonl", "B"]

        // Act
        let named = StallWatch.configured(arguments: helper, environment: ["FABRIC_STALL_STACK_SECONDS": "120"])
        let joined = StallWatch.configured(arguments: ["helper", "--event-stream-output-path=/run/e.jsonl"], environment: [:])
        let unreadable = StallWatch.configured(arguments: helper, environment: ["FABRIC_STALL_STACK_SECONDS": "0"])
        let withoutStream = StallWatch.configured(arguments: ["helper", "--test-bundle-path", "B.xctest"], environment: [:])

        // Assert
        #expect(named == StallWatch(stream: URL(filePath: "/run/events.jsonl"), bound: .seconds(120)))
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

    /// The report names how long no test ended, then the stack the stalled thread writes from its own signal handler
    /// (the handler's frame, the semaphore wait it is parked in and the function it is parked from), then the tests
    /// started and not ended. The thread was started from a worker of the cooperative pool, which blocks the signal;
    /// registering it unblocks it.
    @Test func aReportShowsTheStackTheStalledThreadWritesAndTheTestsStillRunning() throws {
        // Arrange
        let parked = ParkedThread()
        parked.start()
        let file = try TestScratch.newFolder(named: "stall").appending(path: "report.txt")
        try Data().write(to: file)
        let output = try FileHandle(forWritingTo: file)
        let stall = Stall(quiet: .seconds(240), running: ["S/first()", "S/second()"])

        // Act
        StallWatch.report(stall, thread: parked.place, to: output.fileDescriptor)
        parked.release()
        try output.close()
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)

        // Assert
        #expect(parked.place > 0)
        #expect(lines.first == "test process stall: no test ended for 240 s; the stack of thread \(parked.place):")
        #expect(lines.last == "test process stall: 2 tests started and not ended: S/first(), S/second()")
        #expect(lines.contains { $0.contains("_sigtramp") }, "\(lines)")
        #expect(lines.contains { $0.contains("_dispatch_semaphore_wait_slow") }, "\(lines)")
        #expect(lines.contains { $0.contains("parkedForTheStallDump") }, "\(lines)")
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

    /// A thread not started yet.
    init() {}

    /// Its number with the stall dump.
    var place: Int32 {
        number.withLock { $0 }
    }

    /// Starts the thread and returns once it registered.
    func start() {
        Thread { [self] in parkedForTheStallDump(self) }.start()
        registered.wait()
    }

    /// Registers the calling thread and waits for `release()`.
    func park() {
        number.withLock { $0 = StallWatch.registerCurrentThread() }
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
