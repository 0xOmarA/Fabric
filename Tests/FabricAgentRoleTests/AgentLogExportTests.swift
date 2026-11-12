@testable import FabricAgentRole
import FabricCore
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// "Export Logs…" holds the background agent's entries for a user who is not an administrator (PN 1.14): the agent's
/// log-export companion, among the companions `AgentMain.run` runs beside the lifecycle (`AgentMain.companions` over the
/// role's composed process and system), answers the shipping app's export (`AppLogExport`, which
/// `InterfaceParts.production` gives the menu and Settings), and the file the user chose holds both processes' lines in
/// time order.
@Suite(.scratchDirectory)
struct AgentLogExportTests {
    /// The agent's companion writes its own entries for the app's request and says so; the app merges them without
    /// waiting out `AppLogExport.agentWait` (no clock moves), and the file holds every line of both, the agent's included,
    /// from the start the app asked for.
    @Test func theAgentsCompanionAnswersTheAppsExportAndItsLinesAreInTheFile() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let bus = ProcessBus()
        let agentLogs = OwnEntries(AgentExportSamples.entries(process: "agent", pid: 20, firstSecond: 1))
        let appLogs = OwnEntries(AgentExportSamples.entries(process: "app", pid: 10, firstSecond: 0))
        let system = try TestAgentSystem.make(named: "log-export", starts: StartCount(), clock: clock, platformSignals: bus.end("agent"), logs: agentLogs)
        let process = try await AgentProcess.compose(system: system)
        let relay = ActivationRelay(store: process.agentStore, signals: process.signals, launcher: system.launcher, time: clock.timeSource)
        let companions = AgentMain.companions(process: process, system: system, relay: relay, activations: ActivationFeed(), events: AgentEventFeed())
        let companion = try #require(companions.first { $0.label == "agent.logExport" })
        let export = AppLogExport(folder: LogExportFolder(paths: process.paths), source: appLogs, signals: bus.end("app"), time: clock.timeSource)
        let destination = process.paths.root.appending(path: "fabric-logs.txt")
        let answering = clock.activity.root(companion.label) { await companion.work() }

        // Act
        let exporting = clock.activity.root("test.export") { () async -> LogExportSummary? in
            try? await export.export(since: AgentExportSamples.start, to: destination)
        }
        await clock.settle()
        let summary = await exporting.value
        answering.cancel()
        _ = await answering.value
        let processes = try String(contentsOf: destination, encoding: .utf8).split(separator: "\n").map { $0.split(separator: "\t")[2] }

        // Assert
        #expect(summary == LogExportSummary(scope: .thisProcessAndAgent, entries: 2 * AgentExportSamples.linesPerProcess))
        #expect(processes == ["app", "agent", "app", "agent", "app", "agent"])
        #expect(agentLogs.startsAsked == [AgentExportSamples.start])
        #expect(bus.posted == [.logExportRequested, .logExportWritten])
    }
}

/// The lines the agent test exports.
enum AgentExportSamples {
    /// Lines each process logs.
    static let linesPerProcess = 3
    /// The start of the export window: 2026-10-03T04:00:00Z.
    static let start = Date(timeIntervalSince1970: 1_791_000_000)

    /// One process's lines two seconds apart from `firstSecond` after `start`.
    static func entries(process: String, pid: Int32, firstSecond: Int) -> [LogExportEntry] {
        (0..<linesPerProcess).map { index in
            LogExportEntry(
                date: start.addingTimeInterval(Double(firstSecond + 2 * index)), processIdentifier: pid, process: process, category: "platform",
                level: .notice, message: "\(process) \(index)")
        }
    }
}

/// A process whose own unified-log entries are fixed and whose store refuses a read of every process (not an
/// administrator); it records the starts it was asked for.
final class OwnEntries: ProcessLogSource {
    /// The entries.
    private let entries: [LogExportEntry]
    /// The starts asked for.
    private let starts = Mutex<[Date]>([])

    /// A process of `entries`.
    init(_ entries: [LogExportEntry]) {
        self.entries = entries
    }

    /// The starts this process's export was asked for.
    var startsAsked: [Date] {
        starts.withLock { $0 }
    }

    /// Refused: this user is not an administrator.
    func exportEveryProcess(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        throw .storeUnavailable(.allProcesses)
    }

    /// The entries since `start`, through the production writer.
    func exportThisProcess(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        starts.withLock { $0.append(start) }
        return try LogExportFile.write(entries.filter { $0.date >= start }, scope: .thisProcess, to: destination)
    }
}

/// The platform signals of two processes in this one: a post reaches the other end's subscriptions only, as
/// `DistributedProcessSignals` delivers; every post is recorded.
final class ProcessBus: Sendable {
    /// Subscriptions by end, and the posts.
    private let state = Mutex<(subscriptions: [(end: String, continuation: TrackedStream<ProcessSignal>.Continuation)], posted: [ProcessSignal])>(
        ([], []))

    /// A bus with no end.
    init() {}

    /// The end of the process `name`.
    func end(_ name: String) -> any ProcessSignals {
        ProcessBusEnd(name: name, bus: self)
    }

    /// The posts so far.
    var posted: [ProcessSignal] {
        state.withLock { $0.posted }
    }

    /// Delivers `signal` from `sender` to the other ends.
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
        state.withLock { $0.subscriptions.append((end, pair.continuation)) }
        return pair.stream
    }
}

/// One end of a `ProcessBus`.
private struct ProcessBusEnd: ProcessSignals {
    /// The process.
    let name: String
    /// The bus.
    let bus: ProcessBus

    /// Posts to the other end.
    func post(_ signal: ProcessSignal) {
        bus.post(signal, from: name)
    }

    /// The other end's posts from now on.
    func incoming() -> TrackedStream<ProcessSignal> {
        bus.subscribe(name)
    }
}
