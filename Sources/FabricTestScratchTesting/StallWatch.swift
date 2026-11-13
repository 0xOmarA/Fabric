internal import FabricTestBeeps
package import Foundation

/// The stall watch of every test process (FabricTestBeeps' `FabricTestStall.h`): when tests are running and none ended
/// for the bound, the process writes the stack of its main thread and the tests it started and has not ended to its
/// standard error, which the runner keeps in the call's log. So a hang names its own cause, and no tool attaches to the
/// process (each attach raises the Developer Tools prompt on the owner's Mac).
///
/// FabricTestBeeps starts the watch on a thread of its own as the test bundle loads. The watch follows the event stream
/// the process writes where its `--event-stream-output-path` argument names (scripts/test.sh and scripts/test-target.sh
/// pass one to every test process); a process without one is not watched. The bound is `FABRIC_STALL_STACK_SECONDS`
/// (scripts/test.sh sets it to four fifths of its watchdog's interval, so the dump lands before the watchdog stops the
/// process), 240 s without it. The watch reads the stream's new lines once a second on the real clock, as the runner's
/// watchdog does; what counts as a stall is `StallLedger`'s.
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

    /// A watch of `stream` that reports a stall once no test ended for `bound`.
    package init(stream: URL, bound: Duration) {
        self.stream = stream
        self.bound = bound
    }

    /// The bound when `FABRIC_STALL_STACK_SECONDS` names none.
    package static let defaultBound = Duration.seconds(240)
    /// How long the report waits for a thread to write its stack.
    static let stackTimeoutMilliseconds: Int32 = 10_000

    /// The watch `arguments` and `environment` ask for: the stream `--event-stream-output-path` names and the bound
    /// `FABRIC_STALL_STACK_SECONDS` names (whole seconds, at least 1; otherwise `defaultBound`); nil without a stream.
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
        return StallWatch(stream: URL(filePath: path), bound: seconds.map { Duration.seconds($0) } ?? defaultBound)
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
        while true {
            Thread.sleep(forTimeInterval: 1)
            let now = start.duration(to: clock.now)
            for line in tail.newLines() {
                ledger.record(line, at: now)
            }
            if let stall = ledger.stall(at: now) {
                Self.report(stall, thread: 0, to: STDERR_FILENO)
            }
        }
    }

    /// Writes `stall` to `descriptor`: a header, the stack of registered thread `thread` (`fabric_test_stall_dump`; the
    /// main thread is 0), written by that thread itself, and the tests started and not ended.
    package static func report(_ stall: Stall, thread: Int32, to descriptor: Int32) {
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        let seconds = stall.quiet.components.seconds
        let name = thread == 0 ? "the main thread" : "thread \(thread)"
        output.write(Data("test process stall: no test ended for \(seconds) s; the stack of \(name):\n".utf8))
        switch fabric_test_stall_dump(thread, descriptor, stackTimeoutMilliseconds) {
        case 1:
            fabric_test_stall_write_images(descriptor)
        case 0:
            output.write(Data("test process stall: \(name) did not write its stack within \(stackTimeoutMilliseconds) ms\n".utf8))
        default:
            output.write(Data("test process stall: \(name) is not known to the stall dump\n".utf8))
        }
        let count = stall.running.count == 1 ? "1 test" : "\(stall.running.count) tests"
        output.write(Data("test process stall: \(count) started and not ended: \(stall.running.joined(separator: ", "))\n".utf8))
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
