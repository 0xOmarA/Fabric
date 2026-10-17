import FabricTestHarness
import Foundation
import OSLog

/// The unified log's entries of a run, read back from `OSLogStore` as backbone 7.6's audit asks (BB-A17).
///
/// `OSLogStore.local()` is the machine's store, readable by an administrator without any prompt; the audit keeps the
/// entries of the processes it started (every subsystem, so a secret leaking through a system framework's own logging
/// is found too).
struct AuditLog: Sendable {
    /// Fabric's logging subsystem (backbone 7.1, the release channel's bundle identifier).
    static let fabricSubsystem = "app.fabric.mac"

    /// The entries kept, oldest first.
    let entries: [AuditEntry]

    /// The entries since `start` of the processes in `pids`.
    static func read(since start: Date, pids: Set<Int32>) throws -> AuditLog {
        let store = try OSLogStore.local()
        let position = store.position(date: start)
        var kept: [AuditEntry] = []
        let matching = NSPredicate(format: "processIdentifier IN %@", pids.map { NSNumber(value: $0) })
        for entry in try store.getEntries(at: position, matching: matching) {
            guard let process = entry as? any OSLogEntryFromProcess, pids.contains(process.processIdentifier) else {
                continue
            }
            let level = (entry as? OSLogEntryLog)?.level ?? .undefined
            let subsystem = (entry as? any OSLogEntryWithPayload)?.subsystem ?? ""
            kept.append(
                AuditEntry(date: entry.date, pid: process.processIdentifier, subsystem: subsystem, level: AuditLevel(level), message: entry.composedMessage))
        }
        return AuditLog(entries: kept)
    }

    /// Waits until every one of `canaries` shows up in the entries of `pids` since `start`, then returns those entries:
    /// a canary logged last tells that the store holds the run up to it.
    static func waitForCanaries(_ canaries: [String], since start: Date, pids: Set<Int32>, timeout: Duration = .seconds(60)) async throws -> AuditLog {
        try await eventuallyFinds("the unified log holds the audit canaries", timeout: timeout, interval: .seconds(1)) {
            let log = try read(since: start, pids: pids)
            return canaries.allSatisfy { canary in log.entries.contains { $0.message.contains(canary) } } ? log : nil
        }
    }

    /// The entries whose message contains any of `secrets`, with the secret each holds.
    func leaks(of secrets: [AuditSecret]) -> [AuditLeak] {
        entries.flatMap { entry in
            secrets.filter { entry.message.contains($0.text) }.map { AuditLeak(secret: $0.name, entry: entry) }
        }
    }

    /// The persisted lines (`notice` or above) of the window between `start` and `end`.
    func persistedLines(from start: Date, to end: Date) -> [AuditEntry] {
        entries.filter { $0.date >= start && $0.date <= end && $0.level.isPersistedByDefault }
    }
}

/// One entry of the run.
struct AuditEntry: Sendable, CustomStringConvertible {
    /// When it was logged.
    let date: Date
    /// The process.
    let pid: Int32
    /// Its subsystem, empty for entries without one.
    let subsystem: String
    /// Its level.
    let level: AuditLevel
    /// The message as the store composes it.
    let message: String

    /// `<pid> <subsystem> <level>: <message>`.
    var description: String {
        "\(pid) \(subsystem) \(level): \(message.prefix(300))"
    }
}

/// The level of an entry, as backbone 7.1 uses them.
enum AuditLevel: Sendable, Equatable {
    /// `debug`.
    case debug
    /// `info`.
    case info
    /// `notice` (the default level).
    case notice
    /// `error`.
    case error
    /// `fault`.
    case fault
    /// Not a log message (an activity or a signpost).
    case other

    /// The level of a store entry.
    init(_ level: OSLogEntryLog.Level) {
        switch level {
        case .debug: self = .debug
        case .info: self = .info
        case .notice: self = .notice
        case .error: self = .error
        case .fault: self = .fault
        case .undefined: self = .other
        @unknown default: self = .other
        }
    }

    /// Whether the unified log persists the level without a bundle's preferences (`notice` and above, backbone 7.1).
    var isPersistedByDefault: Bool {
        switch self {
        case .notice, .error, .fault: true
        case .debug, .info, .other: false
        }
    }
}

/// A value that must never reach the logs.
struct AuditSecret: Sendable, Equatable {
    /// What it is, for the failure message.
    let name: String
    /// The text searched for.
    let text: String
}

/// A secret found in an entry.
struct AuditLeak: Sendable, CustomStringConvertible {
    /// The secret's name.
    let secret: String
    /// The entry.
    let entry: AuditEntry

    /// `<secret> in <entry>`.
    var description: String {
        "\(secret) in \(entry)"
    }
}
