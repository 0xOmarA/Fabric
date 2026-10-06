internal import FabricCore
package import Foundation
internal import OSLog

/// "Export Logs…" (backbone 7.6, PN 1.14): the subsystem's entries of the last 24 hours from the unified log,
/// scanned for secrets and streamed to a file one line at a time, so memory stays bounded however many entries
/// there are (MEM-09).
///
/// For an administrator `OSLogStore.local()` holds every process of the subsystem, the agent and earlier and crashed
/// app instances included (`allProcesses`). Otherwise only the process's own store can be read (`thisProcess`): the
/// app exports its own entries, the agent writes its own to the path the app's request names (after
/// `logExportRequested`), and `LogExportMerge` merges the files by timestamp. `exportRecent` tries the first and falls
/// back to the second, reporting which one it wrote.
///
/// Each line is `<UTC timestamp>\t<pid>\t<process>\t<category>\t<level>\t<message>`; the timestamp has a fixed width,
/// so lines sort by it as text, and tabs, line breaks and backslashes in a message are escaped, so one entry is one
/// line. Every message passes `LogExportSecretScanner` before it is written.
///
/// ```swift
/// let summary = try await OSLogExporter().exportRecent(to: staging.appending(path: "fabric.log"))
/// ```
package struct OSLogExporter: Sendable {
    /// How far back an export reaches.
    package static let window: Duration = .seconds(86_400)

    /// The subsystem exported.
    package let subsystem: String

    /// An exporter of `subsystem` (Fabric's by default; a test's own in tests).
    package init(subsystem: String = BuildIdentity.bundleIdentifier) {
        self.subsystem = subsystem
    }

    /// The last 24 hours from every process if the store allows it, otherwise from this process.
    @concurrent package func exportRecent(to destination: URL) async throws(LogExportError) -> LogExportSummary {
        let start = Date().addingTimeInterval(-Double(Self.window.components.seconds))
        do {
            return try await export(.allProcesses, since: start, to: destination)
        } catch .storeUnavailable(.allProcesses) {
            return try await export(.thisProcess, since: start, to: destination)
        }
    }

    /// Writes the subsystem's entries of `scope` since `start` to `destination`, replacing it.
    @concurrent package func export(_ scope: LogScope, since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        let store = try Self.store(scope)
        let entries: AnySequence<OSLogEntry>
        do {
            entries = try store.getEntries(at: store.position(date: start), matching: NSPredicate(format: "subsystem == %@", subsystem))
        } catch {
            throw .readFailed
        }
        let writer = try LogExportWriter(destination: destination)
        var count = 0
        for entry in entries {
            guard let log = entry as? OSLogEntryLog else {
                continue
            }
            try autoreleasepool { () throws(LogExportError) in
                try writer.append(LogExportLine.format(log))
            }
            count &+= 1
        }
        try writer.finish()
        return LogExportSummary(scope: scope, entries: count)
    }

    /// The store of `scope`.
    private static func store(_ scope: LogScope) throws(LogExportError) -> OSLogStore {
        do {
            switch scope {
            case .allProcesses: return try OSLogStore.local()
            case .thisProcess: return try OSLogStore(scope: .currentProcessIdentifier)
            }
        } catch {
            throw .storeUnavailable(scope)
        }
    }
}

/// Which processes' entries an export holds.
package enum LogScope: Sendable, Equatable {
    /// Every process of the subsystem, earlier and crashed instances included (administrators).
    case allProcesses
    /// Only the exporting process.
    case thisProcess
}

/// What an export wrote.
package struct LogExportSummary: Sendable, Equatable {
    /// The processes it covers.
    package let scope: LogScope
    /// The number of lines.
    package let entries: Int

    /// A summary from its parts.
    package init(scope: LogScope, entries: Int) {
        self.scope = scope
        self.entries = entries
    }
}

/// One exported line.
enum LogExportLine {
    /// The line of `entry`, secrets replaced, ending in a line break.
    static func format(_ entry: OSLogEntryLog) -> String {
        let fields = [
            entry.date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), String(entry.processIdentifier),
            escape(entry.process), escape(entry.category), level(entry.level), escape(LogExportSecretScanner.redact(entry.composedMessage)),
        ]
        return fields.joined(separator: "\t") + "\n"
    }

    /// `text` with backslashes, tabs and line breaks escaped.
    static func escape(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "\\": escaped += "\\\\"
            case "\t": escaped += "\\t"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\r\n": escaped += "\\r\\n"
            default: escaped.append(character)
            }
        }
        return escaped
    }

    /// The name of a level.
    static func level(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .undefined: "undefined"
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        @unknown default: "level\(level.rawValue)"
        }
    }
}

/// Why an export failed.
package enum LogExportError: Error, Sendable, Equatable {
    /// The store of this scope cannot be opened (`allProcesses` for a user who is not an administrator).
    case storeUnavailable(LogScope)
    /// The store refused the read.
    case readFailed
    /// The destination cannot be created or written.
    case destinationUnwritable
    /// An input of a merge cannot be read.
    case inputUnreadable
}
