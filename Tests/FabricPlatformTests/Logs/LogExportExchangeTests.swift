import FabricCore
import FabricPlatform
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// "Export Logs…" for a user who is not an administrator (PN 1.14): the app's entries and the agent's, which the agent
/// writes when the app asks, merged by timestamp into one file; the app's alone when no agent answers within
/// `AppLogExport.agentWait`; every process at once, with no exchange, for an administrator. Each process's view of the
/// unified log is a test's fixed entries, written by the production writer and scanner (`LogExportFile`).
@Suite(.scratchDirectory)
struct LogExportExchangeTests {
    /// The agent's responder answers the app's request: the file holds both processes' lines in time order, with no
    /// clock moved (the answer ends the wait), each process exported from the request's start, and the exchange's
    /// folder is left empty.
    @Test func nonAdministratorExportMergesTheAgentsEntriesInTimeOrder() async throws {
        // Arrange
        let time = ManualTimeSource()
        let folder = LogExportFolder(paths: FabricPaths(root: try TestScratch.newFolder(named: "exchange-answered")))
        let bus = SignalBus()
        let app = ExchangeLogs(everyProcess: .refused, own: ExchangeSamples.entries(process: "app", pid: 10, firstSecond: 0))
        let agent = ExchangeLogs(everyProcess: .refused, own: ExchangeSamples.entries(process: "agent", pid: 20, firstSecond: 1))
        let responder = AgentLogExportResponder(folder: folder, source: agent, signals: bus.end("agent"))
        let answering = time.activity.root("test.agent") { await responder.run() }
        let export = AppLogExport(folder: folder, source: app, signals: bus.end("app"), time: time.timeSource)
        let destination = folder.url.deletingLastPathComponent().appending(path: "fabric-logs.txt")

        // Act
        let exporting = time.activity.root("test.export") { await ExchangeResult.of(export, to: destination) }
        await time.settle()
        let result = await exporting.value
        answering.cancel()
        let lines = try String(contentsOf: destination, encoding: .utf8).split(separator: "\n").map(String.init)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))

        // Assert
        #expect(result == .written(LogExportSummary(scope: .thisProcessAndAgent, entries: 2 * ExchangeSamples.linesPerProcess)))
        #expect(lines.map { $0.split(separator: "\t")[2] } == ["app", "agent", "app", "agent", "app", "agent", "app", "agent", "app", "agent"])
        #expect(lines.allSatisfy { !$0.contains(ExchangeSamples.token) })
        #expect(agent.startsAsked == [ExchangeSamples.start])
        #expect(app.startsAsked == [ExchangeSamples.start])
        #expect(bus.posted == [.logExportRequested, .logExportWritten])
        #expect(left.isEmpty)
    }

    /// No agent runs: the export waits `agentWait` on the clock, no less, then writes the app's lines alone, as an
    /// export of this process.
    @Test func withNoAgentTheExportWritesTheAppsEntriesAloneAfterTheWait() async throws {
        // Arrange
        let time = ManualTimeSource()
        let folder = LogExportFolder(paths: FabricPaths(root: try TestScratch.newFolder(named: "exchange-unanswered")))
        let bus = SignalBus()
        let app = ExchangeLogs(everyProcess: .refused, own: ExchangeSamples.entries(process: "app", pid: 10, firstSecond: 0))
        let export = AppLogExport(folder: folder, source: app, signals: bus.end("app"), time: time.timeSource)
        let destination = folder.url.deletingLastPathComponent().appending(path: "fabric-logs.txt")
        let finished = ExchangeFlag()

        // Act
        let exporting = time.activity.root("test.export") {
            let result = await ExchangeResult.of(export, to: destination)
            finished.raise()
            return result
        }
        await time.settle()
        await time.advance(by: AppLogExport.agentWait - .milliseconds(1))
        let finishedBeforeTheWait = finished.isRaised
        await time.advance(by: .milliseconds(1))
        let result = await exporting.value
        let lines = try String(contentsOf: destination, encoding: .utf8).split(separator: "\n")

        // Assert
        #expect(!finishedBeforeTheWait)
        #expect(result == .written(LogExportSummary(scope: .thisProcess, entries: ExchangeSamples.linesPerProcess)))
        #expect(lines.count == ExchangeSamples.linesPerProcess)
        #expect(bus.posted == [.logExportRequested])
    }

    /// An administrator's store holds every process: the export reads it once and asks no agent.
    @Test func administratorExportReadsEveryProcessAndAsksNoAgent() async throws {
        // Arrange
        let time = ManualTimeSource()
        let folder = LogExportFolder(paths: FabricPaths(root: try TestScratch.newFolder(named: "exchange-administrator")))
        let bus = SignalBus()
        let every = ExchangeSamples.entries(process: "app", pid: 10, firstSecond: 0) + ExchangeSamples.entries(process: "agent", pid: 20, firstSecond: 1)
        let app = ExchangeLogs(everyProcess: .entries(every), own: [])
        let export = AppLogExport(folder: folder, source: app, signals: bus.end("app"), time: time.timeSource)
        let destination = folder.url.deletingLastPathComponent().appending(path: "fabric-logs.txt")

        // Act
        let result = await ExchangeResult.of(export, to: destination)

        // Assert
        #expect(result == .written(LogExportSummary(scope: .allProcesses, entries: 2 * ExchangeSamples.linesPerProcess)))
        #expect(bus.posted.isEmpty)
        #expect(app.startsAsked.isEmpty)
    }
}

/// How an export ended, comparable.
enum ExchangeResult: Sendable, Equatable {
    /// Written.
    case written(LogExportSummary)
    /// Failed.
    case failed(LogExportError)

    /// The result of `export` of the samples' window to `destination`.
    static func of(_ export: AppLogExport, to destination: URL) async -> ExchangeResult {
        do throws(LogExportError) {
            return .written(try await export.export(since: ExchangeSamples.start, to: destination))
        } catch {
            return .failed(error)
        }
    }
}

/// Whether something happened yet.
final class ExchangeFlag: Sendable {
    /// The value.
    private let value = Mutex(false)

    /// Not yet.
    init() {}

    /// Whether it happened.
    var isRaised: Bool {
        value.withLock { $0 }
    }

    /// It happened.
    func raise() {
        value.withLock { $0 = true }
    }
}

/// The entries the exchange tests export.
enum ExchangeSamples {
    /// Lines each process logs.
    static let linesPerProcess = 5
    /// A token of tuwunel's shape, which the scan replaces.
    static let token = "Qx7pLm2ZrT9vWc4KsN8bHd3FgJ6yAe5U"
    /// The start of the export window: 2026-10-03T04:00:00Z.
    static let start = Date(timeIntervalSince1970: 1_791_000_000)

    /// One process's lines two seconds apart from `firstSecond` after `start`, and one line before `start`, which no
    /// export holds.
    static func entries(process: String, pid: Int32, firstSecond: Int) -> [LogExportEntry] {
        let early = LogExportEntry(
            date: start.addingTimeInterval(-60), processIdentifier: pid, process: process, category: "platform", level: .notice, message: "too early")
        return [early]
            + (0..<linesPerProcess).map { index in
                LogExportEntry(
                    date: start.addingTimeInterval(Double(firstSecond + 2 * index)), processIdentifier: pid, process: process, category: "platform",
                    level: .notice, message: "\(process) \(index) token \(token)")
            }
    }
}

/// One process's view of the unified log: fixed entries, written by the production writer from the start it is asked
/// for, which it records.
final class ExchangeLogs: ProcessLogSource {
    /// What a read of every process gives.
    enum EveryProcess: Sendable {
        /// The store refuses (not an administrator).
        case refused
        /// These entries.
        case entries([LogExportEntry])
    }

    /// What a read of every process gives.
    private let everyProcess: EveryProcess
    /// This process's entries.
    private let own: [LogExportEntry]
    /// The starts this process's own export was asked for.
    private let starts = Mutex<[Date]>([])

    /// A view of `own`, and of `everyProcess` for a read of every process.
    init(everyProcess: EveryProcess, own: [LogExportEntry]) {
        self.everyProcess = everyProcess
        self.own = own
    }

    /// The starts this process's own export was asked for.
    var startsAsked: [Date] {
        starts.withLock { $0 }
    }

    /// Every process's entries since `start`, or the refusal.
    func exportEveryProcess(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        switch everyProcess {
        case .refused: throw .storeUnavailable(.allProcesses)
        case .entries(let entries): return try LogExportFile.write(entries.filter { $0.date >= start }, scope: .allProcesses, to: destination)
        }
    }

    /// This process's entries since `start`.
    func exportThisProcess(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        starts.withLock { $0.append(start) }
        return try LogExportFile.write(own.filter { $0.date >= start }, scope: .thisProcess, to: destination)
    }
}

/// The signals of several processes in this one: a post reaches every other end's subscriptions, never its own, as
/// `DistributedProcessSignals` delivers another process's posts; every post is recorded in order.
final class SignalBus: Sendable {
    /// The subscriptions by end, and the posts.
    private let state = Mutex(BusState())

    /// A bus with no end.
    init() {}

    /// The end of the process named `name`.
    func end(_ name: String) -> any ProcessSignals {
        BusEnd(name: name, bus: self)
    }

    /// Every signal posted, in order.
    var posted: [ProcessSignal] {
        state.withLock { $0.posted }
    }

    /// Delivers `signal` from `sender` to every other end.
    fileprivate func post(_ signal: ProcessSignal, from sender: String) {
        let receivers = state.withLock { state in
            state.posted.append(signal)
            return state.subscriptions.filter { $0.end != sender }.map(\.continuation)
        }
        for receiver in receivers {
            receiver.yield(signal)
        }
    }

    /// A subscription of `end`.
    fileprivate func subscribe(_ end: String) -> TrackedStream<ProcessSignal> {
        let pair = TrackedStream<ProcessSignal>.makeStream(bufferingPolicy: .unbounded)
        state.withLock { $0.subscriptions.append(BusSubscription(end: end, continuation: pair.continuation)) }
        return pair.stream
    }
}

/// What a `SignalBus` holds.
private struct BusState: Sendable {
    /// The subscriptions.
    var subscriptions: [BusSubscription] = []
    /// The posts.
    var posted: [ProcessSignal] = []
}

/// One subscription of one end.
private struct BusSubscription: Sendable {
    /// The end.
    let end: String
    /// Where its signals go.
    let continuation: TrackedStream<ProcessSignal>.Continuation
}

/// One process's end of a `SignalBus`.
private struct BusEnd: ProcessSignals {
    /// The process.
    let name: String
    /// The bus.
    let bus: SignalBus

    /// Posts to the other ends.
    func post(_ signal: ProcessSignal) {
        bus.post(signal, from: name)
    }

    /// The other ends' posts from now on.
    func incoming() -> TrackedStream<ProcessSignal> {
        bus.subscribe(name)
    }
}
