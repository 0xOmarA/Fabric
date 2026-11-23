internal import FabricTestBeeps
package import Foundation
internal import Testing

/// The stall watch of every test process (FabricTestBeeps' `FabricTestStall.h`): when tests are running and none ended
/// for the bound, the process writes the stack of its main thread and the tests it started and has not ended to its
/// standard error, which the runner keeps in the call's log. With a verdict file it also publishes the whole report
/// next to it, with extension `.report.txt` in place of `.txt`. So a hang names its own cause, and no tool attaches to the
/// process (each attach raises the Developer Tools prompt on the owner's Mac).
///
/// FabricTestBeeps starts the watch on a thread of its own as the test bundle loads. The watch follows the event stream
/// the process writes where its `--event-stream-output-path` argument names (scripts/test.sh and scripts/test-target.sh
/// pass one to every test process); a process without one is not watched. The bound is `FABRIC_STALL_STACK_SECONDS`
/// (scripts/test.sh sets it to four fifths of its watchdog's interval, so the dump lands before the watchdog stops the
/// process), 240 s without it. The watch reads the stream's new lines once a second on the real clock, as the runner's
/// watchdog does; what counts as a stall is `StallLedger`'s. When the runner names a file in `FABRIC_STALL_VERDICT`, the
/// watch also writes its verdict there (`verdictRecord(_:verdict:)`), the file scripts/test.sh reads to run a starved
/// call's unfinished tests again and scripts/test-target.sh reads when the process's console has no verdict.
///
/// ```
/// test process stall: no test ended for 240 s; the stack of the main thread:
/// 0   libsystem_kernel.dylib   0x000000018c1a1c34 mach_msg2_trap + 8
/// ...
/// test process stall: 1 test started and not ended: FabricUITests.RoomFormFlowTests/addressStaysOnStepTwo()/...
/// ```
package struct StallWatch: Equatable, Sendable {
    /// The process's event stream.
    package let stream: URL
    /// How long no test may end while tests run.
    package let bound: Duration
    /// Where the verdict of a stall is written for the runner, when it names a file.
    package let verdictFile: URL?

    /// A watch of `stream` that reports a stall once no test ended for `bound`, and writes its verdict to `verdictFile`.
    package init(stream: URL, bound: Duration, verdictFile: URL? = nil) {
        self.stream = stream
        self.bound = bound
        self.verdictFile = verdictFile
    }

    /// The bound when `FABRIC_STALL_STACK_SECONDS` names none.
    package static let defaultBound = Duration.seconds(240)
    /// How long the report waits for a thread to write its stack.
    static let stackTimeoutMilliseconds: Int32 = 10_000

    /// The watch `arguments` and `environment` ask for: the stream `--event-stream-output-path` names, the bound
    /// `FABRIC_STALL_STACK_SECONDS` names (whole seconds, at least 1; otherwise `defaultBound`) and the verdict file
    /// `FABRIC_STALL_VERDICT` names (none when it is empty or unset); nil without a stream.
    package static func configured(arguments: [String], environment: [String: String]) -> StallWatch? {
        let option = "--event-stream-output-path"
        var path: String?
        for (index, argument) in arguments.enumerated() {
            if argument == option, index + 1 < arguments.count {
                path = arguments[index + 1]
            } else if argument.hasPrefix(option + "=") {
                path = String(argument.dropFirst(option.count + 1))
            }
        }
        guard let path, !path.isEmpty else {
            return nil
        }
        let seconds = environment["FABRIC_STALL_STACK_SECONDS"].flatMap { Int64($0) }.flatMap { $0 >= 1 ? $0 : nil }
        let verdict = environment["FABRIC_STALL_VERDICT"].flatMap { $0.isEmpty ? nil : URL(filePath: $0) }
        return StallWatch(stream: URL(filePath: path), bound: seconds.map { Duration.seconds($0) } ?? defaultBound, verdictFile: verdict)
    }

    /// Registers the calling thread with the stall dump, so `report(_:thread:to:)` can show its stack, and returns its
    /// number, or -1 when every place is taken (the stall dump keeps 15 besides the main thread's).
    package static func registerCurrentThread() -> Int32 {
        fabric_test_stall_register_current_thread()
    }

    /// Follows the stream for as long as the process runs, reporting each stall to standard error.
    func run() {
        let clock = ContinuousClock()
        let start = clock.now
        var ledger = StallLedger(bound: bound)
        var tail = StreamTail(file: stream)
        var samples: [(instant: Duration, microseconds: UInt64)] = []
        while true {
            Thread.sleep(forTimeInterval: 1)
            let now = start.duration(to: clock.now)
            samples.append((now, fabric_test_process_processor_microseconds()))
            samples.removeAll { now - $0.instant > bound + .seconds(60) }
            for line in tail.newLines() {
                ledger.record(line, at: now)
            }
            if let stall = ledger.stall(at: now) {
                let from = samples.first { $0.instant >= now - stall.quiet } ?? samples[0]
                let usage = StallUsage(
                    processorSeconds: Double(samples[samples.count - 1].microseconds - from.microseconds) / 1_000_000,
                    seconds: (now - from.instant) / .seconds(1), load: fabric_test_machine_load(),
                    processors: Int(fabric_test_machine_processors()))
                let console = FileHandle.standardError
                let verdict: StallVerdict
                if let verdictFile, let report = try? Self.report(
                    stall, thread: 0, usage: usage, to: verdictFile.deletingPathExtension().appendingPathExtension("report.txt")
                ) {
                    try? console.write(contentsOf: report.text)
                    verdict = report.verdict
                } else {
                    guard let reported = try? Self.writeReport(stall, thread: 0, usage: usage, to: console) else { continue }
                    verdict = reported
                }
                if let verdictFile {
                    try? Data(Self.verdictRecord(stall, verdict: verdict).utf8).write(to: verdictFile, options: .atomic)
                }
            }
        }
    }

    /// Captures the report into a scratch file beside `file`, then publishes the complete UTF-8 text atomically.
    @discardableResult
    package static func report(_ stall: Stall, thread: Int32, usage: StallUsage, to file: URL) throws -> (verdict: StallVerdict, text: Data) {
        let temporary = file.deletingLastPathComponent().appending(path: ".stall-report-\(UUID().uuidString)")
        try Data().write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let output = try FileHandle(forWritingTo: temporary)
        let verdict = try writeReport(stall, thread: thread, usage: usage, to: output)
        try output.close()
        let raw = try Data(contentsOf: temporary)
        let text = Data(String(decoding: raw, as: UTF8.self).utf8)
        try text.write(to: file, options: .atomic)
        return (verdict, text)
    }

    /// Writes `stall` to `output`: a header, the stack of registered thread `thread` (`fabric_test_stall_dump`; the
    /// main thread is 0), captured by that thread itself, every thread of the process with its run state, share of a
    /// processor and stack, read by the watch (`fabric_test_stall_dump_threads`), what `usage` and the threads' states
    /// make of the stall (`StallVerdict`: busy, starved, parked or slow), and the tests started and not ended; returns
    /// the verdict.
    private static func writeReport(_ stall: Stall, thread: Int32, usage: StallUsage, to output: FileHandle) throws -> StallVerdict {
        let descriptor = output.fileDescriptor
        let seconds = stall.quiet.components.seconds
        let name = thread == 0 ? "the main thread" : "thread \(thread)"
        try output.write(contentsOf: Data("test process stall: no test ended for \(seconds) s; the stack of \(name):\n".utf8))
        switch fabric_test_stall_dump(thread, descriptor, stackTimeoutMilliseconds) {
        case 1:
            break
        case 0:
            try output.write(contentsOf: Data("test process stall: \(name) did not write its stack within \(stackTimeoutMilliseconds) ms\n".utf8))
        default:
            try output.write(contentsOf: Data("test process stall: \(name) is not known to the stall dump\n".utf8))
        }
        fabric_test_stall_dump_threads(descriptor)
        // A test that waits on a child process (a server, a seeding tool) parks while the child works: the child's runnable
        // threads count with the process's own, so a child the machine starves reads as starved, not as a parked test.
        let running = Int(fabric_test_stall_last_running_threads()) + Int(fabric_test_children_running_threads())
        let verdict = usage.verdict(runningThreads: running)
        try output.write(contentsOf: Data("test process stall: \(verdict.description)\n".utf8))
        try output.write(contentsOf: Data((RunnableThreads.now().line + "\n").utf8))
        try output.write(contentsOf: Data((runningLine(stall) + "\n").utf8))
        return verdict
    }

    /// The report's line naming the tests started and not ended.
    static func runningLine(_ stall: Stall) -> String {
        let count = stall.running.count == 1 ? "1 test" : "\(stall.running.count) tests"
        return "test process stall: \(count) started and not ended: \(stall.running.joined(separator: ", "))"
    }

    /// The verdict file's text (`FABRIC_STALL_VERDICT`), one item a line, the form scripts/lib/stall-stop.py writes too:
    /// the verdict's word (busy, parked, starved or slow), the report's verdict line, its line of tests started and not
    /// ended, and those tests' event-stream IDs, separated by tabs.
    ///
    /// ```
    /// starved
    /// test process stall: starved: 2 threads could run; the process used 32.7 s of processor in 240 s (14% ...
    /// test process stall: 2 tests started and not ended: FabricUITests.ATests/a()/A.swift:3:5, FabricUITests.B...
    /// FabricUITests.ATests/a()/A.swift:3:5<TAB>FabricUITests.BTests/b()/B.swift:9:5
    /// ```
    package static func verdictRecord(_ stall: Stall, verdict: StallVerdict) -> String {
        [verdict.word, "test process stall: \(verdict.description)", runningLine(stall), stall.running.joined(separator: "\t")]
            .map { $0 + "\n" }.joined()
    }
}

/// The machine's runnable threads (running or ready to run) by scheduler priority, from every process this user may
/// read (FabricTestBeeps' `fabric_test_machine_runnable_threads`, which attaches to nothing): the report's line that
/// tells a machine whose processors the tests compete for from one whose load counts background-tier threads that never
/// compete (2026-11-13: about 60 runnable at priority 4 kept the load above the 16 processors).
package struct RunnableThreads: Equatable, Sendable {
    /// Runnable threads at priorities 0 to 4 (the background tier), 5 to 19, 20 to 30, 31 to 36 and 37 up.
    package let bands: [Int]
    /// The processes read.
    package let read: Int
    /// The processes that exist.
    package let processes: Int

    /// Counts of `bands`, from `read` of `processes` processes.
    package init(bands: [Int], read: Int, processes: Int) {
        self.bands = bands
        self.read = read
        self.processes = processes
    }

    /// The machine's runnable threads now.
    package static func now() -> RunnableThreads {
        let found = fabric_test_machine_runnable_threads()
        let bands = found.bands
        return RunnableThreads(
            bands: [Int(bands.0), Int(bands.1), Int(bands.2), Int(bands.3), Int(bands.4)], read: Int(found.read),
            processes: Int(found.processes))
    }

    /// The report's line.
    package var line: String {
        let count = { (index: Int) in index < bands.count ? bands[index] : 0 }
        return "test process stall: runnable threads on the machine by scheduler priority: 0 to 4 (background) \(count(0)), "
            + "5 to 19 \(count(1)), 20 to 30 \(count(2)), 31 to 36 \(count(3)), 37 up \(count(4)); "
            + "\(read) of \(processes) processes read"
    }
}

/// The processor time a stalled process used over the stall and the machine's load then, which tell a process that
/// works from one that waits and from one the machine starves (`verdict(runningThreads:)`).
package struct StallUsage: Equatable, Sendable {
    /// The processor time the process used over the window, user and system, in seconds.
    package let processorSeconds: Double
    /// The window's length in seconds.
    package let seconds: Double
    /// The machine's load average over the last minute (-1 when unread).
    package let load: Double
    /// The machine's logical processors.
    package let processors: Int

    /// The usage of `processorSeconds` over `seconds` on a machine at `load` with `processors` processors.
    package init(processorSeconds: Double, seconds: Double, load: Double, processors: Int) {
        self.processorSeconds = processorSeconds
        self.seconds = seconds
        self.load = load
        self.processors = processors
    }

    /// What the usage and the number of threads running or ready to run make of the stall: busy when the process used
    /// at least half a processor; otherwise parked when no thread could run, starved when one could on a machine
    /// whose load reached its processors, and slow when one could on a machine with processors to spare.
    package func verdict(runningThreads: Int) -> StallVerdict {
        let share = seconds > 0 ? processorSeconds / seconds : 0
        if share >= 0.5 {
            return .busy(self)
        }
        if runningThreads <= 0 {
            return .parked(self)
        }
        return processors > 0 && load >= Double(processors) ? .starved(self, runningThreads: runningThreads) : .slow(self, runningThreads: runningThreads)
    }

    /// The usage in words.
    var words: String {
        let share = seconds > 0 ? Int((processorSeconds / seconds * 100).rounded()) : 0
        let machine = load < 0 ? "the machine's load could not be read" : "the machine's load was \(Self.tenths(load)) on \(processors) processors"
        return "the process used \(Self.tenths(processorSeconds)) s of processor in \(Int(seconds.rounded())) s (\(share)% of one processor); \(machine)"
    }

    /// `value` to one decimal.
    private static func tenths(_ value: Double) -> String {
        "\((value * 10).rounded() / 10)"
    }
}

/// What a stall was, by the stalled process's own processor time, the machine's load and its threads' states.
package enum StallVerdict: Equatable, Sendable, CustomStringConvertible {
    /// The process kept at least half a processor busy: a test works without ending (a loop, a slow render).
    case busy(StallUsage)
    /// No thread could run: every thread waits (a deadlock, or a wait nothing ends).
    case parked(StallUsage)
    /// Threads could run and got little processor on a machine whose load reached its processors.
    case starved(StallUsage, runningThreads: Int)
    /// Threads could run and got little processor on a machine with processors to spare.
    case slow(StallUsage, runningThreads: Int)

    /// The verdict's word, the first line of the verdict file: busy, parked, starved or slow.
    package var word: String {
        switch self {
        case .busy: "busy"
        case .parked: "parked"
        case .starved: "starved"
        case .slow: "slow"
        }
    }

    /// The verdict's line of the report.
    package var description: String {
        switch self {
        case .busy(let usage): "busy: \(usage.words)"
        case .parked(let usage): "parked: every thread waits; \(usage.words)"
        case .starved(let usage, let running): "starved: \(running) threads could run; \(usage.words)"
        case .slow(let usage, let running): "slow: \(running) threads could run on a machine with processors to spare; \(usage.words)"
        }
    }
}

/// The lines a file gained since the last read, each once: a line without its newline yet waits for the next read.
package struct StreamTail {
    /// The file.
    package let file: URL
    /// How many bytes were read.
    private var offset: UInt64 = 0
    /// The bytes read after the last newline.
    private var partial = Data()

    /// A tail at the file's start.
    package init(file: URL) {
        self.file = file
    }

    /// The complete lines written since the last call; none when the file cannot be read (not yet created, say).
    package mutating func newLines() -> [String] {
        let added: Data
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            try handle.seek(toOffset: offset)
            added = try handle.readToEnd() ?? Data()
        } catch {
            return []
        }
        offset += UInt64(added.count)
        partial.append(added)
        guard let last = partial.lastIndex(of: UInt8(ascii: "\n")) else {
            return []
        }
        let complete = partial[partial.startIndex..<last]
        partial = Data(partial[partial.index(after: last)...])
        return complete.split(separator: UInt8(ascii: "\n")).map { String(decoding: $0, as: UTF8.self) }
    }
}

/// Where FabricTestBeeps' watch thread runs, once, as the test bundle loads.
@_cdecl("fabric_test_stall_watch")
func watchForStalls() {
    StallWatch.configured(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment)?.run()
}

/// Reports an unfinished run from the thread that called exit and tells the bootstrap to fail the process.
/// Swift Testing's exit-test children inherit their parent's stream argument. Only the parent owns that run.
@_cdecl("fabric_test_report_unfinished_run")
nonisolated func reportUnfinishedTestRun() -> Bool {
    guard let stream = StallWatch.configured(arguments: ProcessInfo.processInfo.arguments, environment: [:])?.stream,
        ExitTest.current == nil else { return false }
    var tail = StreamTail(file: stream)
    var ledger = StallLedger(bound: .zero)
    for line in tail.newLines() {
        ledger.record(line, at: .zero)
    }
    guard let message = ledger.unfinishedRunMessage else { return false }
    try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
    return true
}

/// The font warm-up every test process makes as its bundle loads (FabricTestBeeps' `FabricTestStall.h`): the process's
/// first font requests, one at a time, finished before any main-actor test runs.
package enum FontWarmUp {
    /// Whether the warm-up finished.
    package static var finished: Bool {
        fabric_test_fonts_warmed() == 1
    }

    /// Whether the main queue waited for the warm-up and saw it finish: true for any main-actor work the tests run.
    package static var gatedTheMainQueue: Bool {
        fabric_test_fonts_gated() == 1
    }
}
