package import FabricCore
package import FabricStore
package import Foundation

/// "Export Logs…" for a user who is not an administrator (PN 1.14): `OSLogStore.local()` refuses them, and a process
/// can read only its own store, so the app asks the agent for its entries and merges the two files by timestamp.
///
/// 1. The app writes its own entries to `app-<id>.log` in the data root's `log-export/` folder, then the request file
///    (`request`: the request's ID and the start of the window), then posts `logExportRequested`.
/// 2. The agent (`AgentLogExportResponder`) reads the request, writes its own entries since that start to
///    `agent-<id>.partial`, renames it to `agent-<id>.log`, so a file under the final name is always whole, and posts
///    `logExportWritten`.
/// 3. The app, woken by that signal or after `AppLogExport.agentWait` on its clock (no agent runs, or it is an older
///    build), merges whatever of the two files exists into the user's file and removes the folder's files.
///
/// A signal carries no data (backbone 2.5): a lost wakeup costs the wait, and the agent's file is still merged if it
/// is there by then. An administrator's export reads every process at once and skips the exchange.
///
/// ```swift
/// let export = AppLogExport(folder: LogExportFolder(paths: paths), source: OSLogExporter(), signals: DistributedProcessSignals(), time: time)
/// let summary = try await export.export(to: destination)
/// ```
package struct LogExportFolder: Sendable, Equatable {
    /// `<data root>/log-export/`.
    package let url: URL

    /// The folder of the data root `paths`.
    package init(paths: FabricPaths) {
        url = paths.root.appending(path: "log-export", directoryHint: .isDirectory)
    }

    /// The request the app wrote last.
    var request: URL {
        url.appending(path: "request", directoryHint: .notDirectory)
    }

    /// The app's own entries for request `id`.
    func appFile(_ id: LogExportRequestID) -> URL {
        url.appending(path: "app-\(id.text).log", directoryHint: .notDirectory)
    }

    /// The agent's entries for request `id`, complete.
    package func agentFile(_ id: LogExportRequestID) -> URL {
        url.appending(path: "agent-\(id.text).log", directoryHint: .notDirectory)
    }

    /// The agent's entries for request `id` while it writes them.
    func partialAgentFile(_ id: LogExportRequestID) -> URL {
        url.appending(path: "agent-\(id.text).partial", directoryHint: .notDirectory)
    }

    /// Creates the folder when it is missing.
    func create() throws(LogExportError) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw .destinationUnwritable
        }
    }

    /// Writes `request` as the folder's request, replacing an earlier one.
    func write(_ request: LogExportRequest) throws(LogExportError) {
        do {
            try Data(request.encoded.utf8).write(to: self.request, options: .atomic)
        } catch {
            throw .destinationUnwritable
        }
    }

    /// The request the folder holds, if it holds a readable one.
    package func readRequest() -> LogExportRequest? {
        guard let data = try? Data(contentsOf: request) else {
            return nil
        }
        return LogExportRequest(encoded: String(decoding: data, as: UTF8.self))
    }

    /// Removes every file of the folder: an export's leftovers once it merged them, and earlier exports' leftovers.
    func removeFiles() {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: url.path(percentEncoded: false)) else {
            return
        }
        for name in names {
            try? manager.removeItem(at: url.appending(path: name, directoryHint: .notDirectory))
        }
    }
}

/// One export's request: its ID and the start of the window both processes export.
package struct LogExportRequest: Sendable, Equatable {
    /// The request's ID, which names the files.
    package let id: LogExportRequestID
    /// The earliest entry to export.
    package let since: Date

    /// A request from its parts.
    package init(id: LogExportRequestID, since: Date) {
        self.id = id
        self.since = since
    }

    /// The request as the file holds it: the ID, then the start in seconds since 1970, on two lines.
    var encoded: String {
        "\(id.text)\n\(since.timeIntervalSince1970)\n"
    }

    /// The request a file's text holds, if it is one.
    init?(encoded text: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count == 2, let id = LogExportRequestID(text: String(lines[0])), let seconds = Double(lines[1]) else {
            return nil
        }
        self.init(id: id, since: Date(timeIntervalSince1970: seconds))
    }
}

/// A random request ID: 32 lower-case hex digits.
package struct LogExportRequestID: Sendable, Hashable {
    /// The digits.
    package let text: String

    /// A new random ID.
    package static func random() -> LogExportRequestID {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return LogExportRequestID(checked: LowerHex.encode(bytes))
    }

    /// The ID `text` spells, if it is 32 lower-case hex digits (file names are made from it).
    package init?(text: String) {
        guard text.utf8.count == 32, text.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else {
            return nil
        }
        self.text = text
    }

    /// An ID of digits already checked.
    private init(checked text: String) {
        self.text = text
    }
}

/// Writes one process's view of the unified log to a file: `OSLogExporter` in production, a test's own entries in tests.
package protocol ProcessLogSource: Sendable {
    /// Every Fabric process's entries since `start`; throws `storeUnavailable(.allProcesses)` for a user who is not an
    /// administrator.
    func exportEveryProcess(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary
    /// This process's own entries since `start`.
    func exportThisProcess(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary
}

extension OSLogExporter: ProcessLogSource {
    /// `export(.allProcesses, since:to:)`.
    package func exportEveryProcess(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        try await export(.allProcesses, since: start, to: destination)
    }

    /// `export(.thisProcess, since:to:)`.
    package func exportThisProcess(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        try await export(.thisProcess, since: start, to: destination)
    }
}

/// The agent's side of the exchange (step 2 above): on every `logExportRequested` from another process, writes its own
/// entries for the request the folder holds, once per request, and posts `logExportWritten`.
///
/// The subscription is made when the value is made, before the role's tasks start, so a request posted while they
/// start is not missed.
///
/// ```swift
/// let responder = AgentLogExportResponder(folder: LogExportFolder(paths: paths), source: OSLogExporter(), signals: platformSignals)
/// group.addTask { await responder.run() }
/// ```
package struct AgentLogExportResponder: Sendable {
    /// The exchange's folder.
    private let folder: LogExportFolder
    /// This process's entries.
    private let source: any ProcessLogSource
    /// The platform's signals, which carry the app's request and the answer.
    private let signals: any ProcessSignals
    /// The requests, subscribed when the value was made.
    private let incoming: TrackedStream<ProcessSignal>

    /// A responder over `folder`, writing `source`'s entries, subscribed to `signals` now.
    package init(folder: LogExportFolder, source: any ProcessLogSource, signals: any ProcessSignals) {
        self.folder = folder
        self.source = source
        self.signals = signals
        incoming = signals.incoming()
    }

    /// Answers requests until the signals end or the calling task is cancelled.
    package func run() async {
        for await signal in incoming where signal == .logExportRequested {
            await answer()
        }
    }

    /// Writes the entries of the request the folder holds, unless it was answered already, and posts the answer.
    func answer() async {
        guard let request = folder.readRequest() else {
            Log.platform.notice("log export requested with no readable request; nothing written")
            return
        }
        let final = folder.agentFile(request.id)
        guard !FileManager.default.fileExists(atPath: final.path(percentEncoded: false)) else {
            return
        }
        let partial = folder.partialAgentFile(request.id)
        let summary: LogExportSummary
        do throws(LogExportError) {
            summary = try await source.exportThisProcess(since: request.since, to: partial)
        } catch {
            Log.platform.error("log export: the agent's entries could not be written: \(String(describing: error), privacy: .public)")
            try? FileManager.default.removeItem(at: partial)
            return
        }
        do {
            try FileManager.default.moveItem(at: partial, to: final)
        } catch {
            Log.platform.error("log export: the agent's file could not be completed")
            try? FileManager.default.removeItem(at: partial)
            return
        }
        Log.platform.notice("log export: the agent wrote \(summary.entries, privacy: .public) lines")
        signals.post(.logExportWritten)
    }
}

/// The app's side of the exchange (steps 1 and 3 above).
package struct AppLogExport: Sendable {
    /// How long the app waits for the agent's file before it exports its own entries alone.
    package static let agentWait: Duration = .seconds(10)

    /// The exchange's folder.
    package let folder: LogExportFolder
    /// The unified log as this process reads it.
    private let source: any ProcessLogSource
    /// The platform's signals: the request goes out on them and the agent's answer comes back.
    private let signals: any ProcessSignals
    /// The clocks the wait runs on.
    private let time: TimeSource

    /// An export over `folder`, reading `source`, asking the agent through `signals`, waiting on `time`.
    package init(folder: LogExportFolder, source: any ProcessLogSource, signals: any ProcessSignals, time: TimeSource) {
        self.folder = folder
        self.source = source
        self.signals = signals
        self.time = time
    }

    /// The last 24 hours of every Fabric process the user may read, written to `destination`.
    package func export(to destination: URL) async throws(LogExportError) -> LogExportSummary {
        try await export(since: Date().addingTimeInterval(-Double(OSLogExporter.window.components.seconds)), to: destination)
    }

    /// The entries since `start` of every process if the store allows it; otherwise this process's and, when it answers
    /// within `agentWait`, the agent's, merged by timestamp.
    package func export(since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        do throws(LogExportError) {
            return try await source.exportEveryProcess(since: start, to: destination)
        } catch .storeUnavailable(.allProcesses) {
            // Not an administrator: the exchange below.
        }
        try folder.create()
        folder.removeFiles()
        defer { folder.removeFiles() }
        let request = LogExportRequest(id: .random(), since: start)
        let own = folder.appFile(request.id)
        _ = try await source.exportThisProcess(since: start, to: own)
        let answers = signals.incoming()
        try folder.write(request)
        signals.post(.logExportRequested)
        await waitForAgent(answers)
        let agent = folder.agentFile(request.id)
        guard FileManager.default.fileExists(atPath: agent.path(percentEncoded: false)) else {
            Log.platform.notice("log export: no answer from the agent; the file holds this process's entries alone")
            let lines = try await LogExportMerge.merge([own], into: destination)
            return LogExportSummary(scope: .thisProcess, entries: lines)
        }
        let lines = try await LogExportMerge.merge([own, agent], into: destination)
        return LogExportSummary(scope: .thisProcessAndAgent, entries: lines)
    }

    /// Returns at the agent's `logExportWritten` on `answers` or after `agentWait`, whichever is first: two tracked
    /// children of the clock's activity, the first to end decides.
    private func waitForAgent(_ answers: TrackedStream<ProcessSignal>) async {
        let clock = OpenedClock.continuous(of: time)
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            group.addTask("logExport.answer") {
                for await signal in answers where signal == .logExportWritten {
                    return
                }
            }
            group.addTask("logExport.wait") {
                try? await clock.sleep(for: Self.agentWait)
            }
            await group.next()
            group.cancelAll()
        }
    }
}
