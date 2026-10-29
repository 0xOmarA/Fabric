import Darwin
import FabricCore
import Foundation
import Testing

/// The second OS process of a real-kill parity test: this test bundle started again with a filter that selects only
/// `RealKillParityChild`, with environment values naming the store kind, the root and the kill boundary.
///
/// The child runs the workload inside a crash scope whose `halt` rule matches the kill boundary. At that instant, on the
/// thread that reached it, the scope's halt handler writes `parity: halted <boundary>` to the child's standard output
/// and blocks reading its standard input, so nothing after the boundary runs. The parent reads that line from the pipe
/// (a blocking read on a thread of its own), kills the child with `SIGKILL` and waits for the termination handler. No
/// marker file, poll or deadline is involved: every wait ends on an event of the child.
struct ParityChild {
    /// The running child.
    let process: Process
    /// The read end of the child's standard output.
    private let output: FileHandle
    /// The child's standard input, held open until the child ended, so its read never returns before the kill.
    private let input: Pipe
    /// Finishes when the child has terminated.
    private let ended: AsyncStream<Void>

    /// Starts the child of `run`.
    static func start(_ run: ParityRun) throws -> ParityChild {
        let arguments = ProcessInfo.processInfo.arguments
        guard let bundleFlag = arguments.firstIndex(of: "--test-bundle-path"), bundleFlag + 1 < arguments.count,
            let helper = arguments.first
        else {
            throw ParityChildError.unsupportedRunner(arguments)
        }
        let bundle = arguments[bundleFlag + 1]
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = [
            "--test-bundle-path", bundle, "--filter", "RealKillParityChild", bundle, "--testing-library", "swift-testing",
        ]
        process.environment = ParityChildLaunch.environment(for: run)
        let output = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardInput = input
        process.standardError = FileHandle.nullDevice
        let ended = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in ended.continuation.finish() }
        try process.run()
        return ParityChild(process: process, output: output.fileHandleForReading, input: input, ended: ended.stream)
    }

    /// The child's process identifier, for the test's kill.
    var processIdentifier: pid_t {
        process.processIdentifier
    }

    /// The child's report: the boundary it halted at, or how it ended without halting.
    func report() async -> ParityChildReport {
        let output = output
        return await withCheckedContinuation { continuation in
            let reader = Thread { continuation.resume(returning: ParityChannel.readReport(from: output)) }
            reader.name = "parity.child.output"
            reader.start()
        }
    }

    /// Waits for the child to terminate and returns how it ended.
    func ending() async -> ParityChildEnding {
        for await _ in ended {}
        try? input.fileHandleForWriting.close()
        return ParityChildEnding(reason: process.terminationReason, status: process.terminationStatus)
    }
}

/// What the child reported on its standard output.
enum ParityChildReport: Sendable, Equatable {
    /// It halted at this boundary (`name#k`) and waits to be killed.
    case halted(String)
    /// Its workload ran to the end: the boundary was never reached.
    case finished
    /// Its workload failed before the boundary.
    case failed(String)
    /// It closed its output without a report (it crashed or could not start).
    case silent
}

/// How the child ended.
struct ParityChildEnding: Sendable, Equatable {
    /// An exit or an uncaught signal.
    let reason: Process.TerminationReason
    /// The exit status or the signal number.
    let status: Int32

    /// Killed by `SIGKILL`.
    static let killed = ParityChildEnding(reason: .uncaughtSignal, status: SIGKILL)
}

/// Why a child could not be used.
enum ParityChildError: Error {
    /// The test runner's arguments do not name a test bundle.
    case unsupportedRunner([String])
}

/// What a child process was started for, read from its environment.
struct ParityChildLaunch: Sendable {
    /// The environment value naming the store kind.
    static let storeVariable = "FABRIC_PARITY_CHILD_STORE"
    /// The environment value naming the root.
    static let rootVariable = "FABRIC_PARITY_CHILD_ROOT"
    /// The environment value naming the kill boundary's point.
    static let pointVariable = "FABRIC_PARITY_CHILD_POINT"
    /// The environment value holding the kill boundary's ordinal.
    static let occurrenceVariable = "FABRIC_PARITY_CHILD_OCCURRENCE"

    /// The store kind.
    let store: ParityStore
    /// The root.
    let root: URL
    /// The rule halting at the kill boundary.
    let rule: CrashScopeRule

    /// The launch this process was started for, if it is a child.
    static var current: ParityChildLaunch? {
        let environment = ProcessInfo.processInfo.environment
        guard let store = environment[storeVariable].flatMap(ParityStore.init(rawValue:)),
            let root = environment[rootVariable], let point = environment[pointVariable],
            let occurrence = environment[occurrenceVariable].flatMap({ Int($0) })
        else {
            return nil
        }
        return ParityChildLaunch(
            store: store, root: URL(filePath: root, directoryHint: .isDirectory),
            rule: CrashScopeRule(name: point, match: .occurrence(occurrence), action: .halt))
    }

    /// This process's environment with the values naming `run`'s child.
    static func environment(for run: ParityRun) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment[storeVariable] = run.store.rawValue
        environment[rootVariable] = run.childRoot.path(percentEncoded: false)
        environment[pointVariable] = run.point
        environment[occurrenceVariable] = String(run.occurrence)
        return environment
    }
}

/// The child's side of the pipes.
enum ParityChannel {
    /// The prefix of the child's report line, which sets it apart from the test runner's own output.
    static let prefix = "parity: "

    /// Writes one report line to standard output, unbuffered.
    static func announce(_ report: String) {
        FileHandle.standardOutput.write(Data((prefix + report + "\n").utf8))
    }

    /// Blocks the calling thread until the parent kills the process. Should the parent die first, its end of the pipe
    /// closes and the child exits without running anything after the boundary.
    static func waitForTheKill() -> Never {
        while readLine() != nil {}
        _exit(EX_SOFTWARE)
    }

    /// Reads the child's output until its report line or the end of the output.
    static func readReport(from output: FileHandle) -> ParityChildReport {
        var pending = Data()
        while true {
            let chunk = output.availableData
            guard !chunk.isEmpty else {
                return .silent
            }
            pending.append(chunk)
            let text = String(decoding: pending, as: UTF8.self)
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) where line.hasPrefix(prefix) {
                let report = line.dropFirst(prefix.count)
                if report.hasPrefix("halted ") {
                    return .halted(String(report.dropFirst("halted ".count)))
                }
                if report == "finished" {
                    return .finished
                }
                return .failed(String(report))
            }
        }
    }
}

/// The child side: runs only in a process `ParityChild.start` launched.
@Suite
struct RealKillParityChild {
    /// Enabled only in a child, it runs its store kind's workload inside a crash scope halting at the kill boundary,
    /// where it reports and waits to be killed. Reaching the end means the boundary never fired, which it reports and
    /// fails on.
    @Test(.enabled(if: ParityChildLaunch.current != nil))
    func childRunsItsWorkloadUntilItsParentKillsIt() async throws {
        // Arrange
        let launch = try #require(ParityChildLaunch.current)

        // Act
        let end = await CrashPoints.withRules([launch.rule], world: launch.root, onHalt: { boundary in
            ParityChannel.announce("halted \(boundary.text)")
            ParityChannel.waitForTheKill()
        }) { _ async -> String in
            do {
                try await launch.store.operate(launch.root)
                return "finished"
            } catch {
                return "failed \(error)"
            }
        }
        ParityChannel.announce(end)

        // Assert
        #expect(end == "halted", "the workload ended without reaching its kill boundary")
    }
}
