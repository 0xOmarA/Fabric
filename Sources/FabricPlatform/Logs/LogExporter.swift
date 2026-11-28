internal import FabricCore
package import Foundation
package import OSLog
internal import Synchronization

/// "Export Logs…" (backbone 7.6, PN 1.14): the subsystem's entries of the last 24 hours from the unified log,
/// scanned for secrets and streamed to a file one line at a time, so memory stays bounded however many entries
/// there are (MEM-09).
///
/// For an administrator `OSLogStore.local()` holds every process of the subsystem, the agent and earlier and crashed
/// app instances included (`allProcesses`); the export keeps the entries of the bundle's own executables (`processes`),
/// since a test build shares its subsystem with every test executable on the Mac (measured 2026-11-15: 577,000 entries
/// of other test processes in an hour against 407 of the bundle's, and an export of a test copy took over five minutes
/// for a million lines that were not its own). Otherwise only the process's own store can be read (`thisProcess`): the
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
    /// The process names an export of every process keeps (`bundleProcesses` by default).
    package let processes: [String]

    /// An exporter of `subsystem` (Fabric's by default; a test's own in tests) whose export of every process keeps the
    /// entries of `processes`.
    package init(subsystem: String = BuildIdentity.bundleIdentifier, processes: [String] = OSLogExporter.bundleProcesses) {
        self.subsystem = subsystem
        self.processes = processes
    }

    /// The names of the bundle's processes: this process's, which the app and the agent share (one executable), and the
    /// bundled `fabric-mcp` helper's.
    package static var bundleProcesses: [String] {
        let own = ProcessInfo.processInfo.processName
        return own == bridgeProcess ? [own] : [own, bridgeProcess]
    }

    /// The process name of the bundled helper (`Contents/Helpers/fabric-mcp`).
    static let bridgeProcess = "fabric-mcp"

    /// The last 24 hours from every process if the store allows it, otherwise from this process.
    @concurrent package func exportRecent(to destination: URL) async throws(LogExportError) -> LogExportSummary {
        try await exportEveryProcessIfAllowed(since: Date().addingTimeInterval(-Double(Self.window.components.seconds)), to: destination)
    }

    /// The entries since `start` from every process if the store allows it, otherwise from this process: the choice
    /// `exportRecent(to:)` makes, for any start.
    @concurrent package func exportEveryProcessIfAllowed(since start: Date, to destination: URL) async throws(LogExportError)
        -> LogExportSummary
    {
        do {
            return try await export(.allProcesses, since: start, to: destination)
        } catch .storeUnavailable(.allProcesses) {
            return try await export(.thisProcess, since: start, to: destination)
        }
    }

    /// Writes the subsystem's entries of `scope` since `start` to `destination`, replacing it. The read starts at
    /// `start`'s position, and every entry dated before `start` is still left out: the current process's store hands
    /// out all of the process's entries wherever the position is.
    @concurrent package func export(_ scope: LogScope, since start: Date, to destination: URL) async throws(LogExportError) -> LogExportSummary {
        let reach = LogExportReach.current
        let end = Date()
        let store = try Self.store(scope)
        let entries: AnySequence<OSLogEntry>
        do {
            entries = try store.getEntries(at: store.position(date: start), matching: predicate(scope))
        } catch {
            throw .readFailed
        }
        return try LogExportFile.write(entries, scope: scope, to: destination) { entry in
            guard let log = entry as? OSLogEntryLog, log.date >= start else { return nil }
            reach?.reached(log.date, from: start, to: end)
            return LogExportEntry(log)
        }
    }

    /// The store query's filter for `scope`: entries whose subsystem is exactly `subsystem`, and in an export of every
    /// process only those of `processes`, each passed as an argument, so no character of them is read as predicate
    /// syntax. The store applies it before it makes an entry, so the entries of other processes cost next to nothing.
    package func predicate(_ scope: LogScope) -> NSPredicate {
        switch scope {
        case .allProcesses: NSPredicate(format: "subsystem == %@ AND process IN %@", subsystem, processes)
        case .thisProcess, .thisProcessAndAgent: NSPredicate(format: "subsystem == %@", subsystem)
        }
    }

    /// The store of `scope`.
    private static func store(_ scope: LogScope) throws(LogExportError) -> OSLogStore {
        do {
            switch scope {
            case .allProcesses: return try OSLogStore.local()
            // In a merged export this process reads its own store; the agent's part is the file the agent wrote.
            case .thisProcess, .thisProcessAndAgent: return try OSLogStore(scope: .currentProcessIdentifier)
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
    /// The exporting app and the agent, which wrote its own entries when the app asked (`AppLogExport`).
    case thisProcessAndAgent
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

/// One unified-log entry as an export writes it: the fields of an `OSLogEntryLog`, kept apart from the store that
/// read it, so the writing and the secret scan run on any entries (tests hand in their own) and the store adapter
/// only reads.
package struct LogExportEntry: Sendable, Equatable {
    /// When the entry was logged.
    package let date: Date
    /// The logging process's identifier.
    package let processIdentifier: Int32
    /// The logging process's name.
    package let process: String
    /// The logger's category.
    package let category: String
    /// The entry's level.
    package let level: LogExportLevel
    /// The composed message, secrets not yet replaced.
    package let message: String

    /// An entry from its fields.
    package init(date: Date, processIdentifier: Int32, process: String, category: String, level: LogExportLevel, message: String) {
        self.date = date
        self.processIdentifier = processIdentifier
        self.process = process
        self.category = category
        self.level = level
        self.message = message
    }

    /// The fields of a unified-log entry.
    init(_ entry: OSLogEntryLog) {
        self.init(
            date: entry.date, processIdentifier: entry.processIdentifier, process: entry.process, category: entry.category,
            level: LogExportLevel(entry.level), message: entry.composedMessage)
    }
}

/// The level of an exported entry, as the unified log states it.
package enum LogExportLevel: Sendable, Equatable {
    /// No level.
    case undefined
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
    /// A level this SDK does not name, by its raw value.
    case other(Int)

    /// The level of a unified-log entry; a level a later SDK adds keeps its raw value, so the export still tells it
    /// apart.
    package init(_ level: OSLogEntryLog.Level) {
        switch level {
        case .undefined: self = .undefined
        case .debug: self = .debug
        case .info: self = .info
        case .notice: self = .notice
        case .error: self = .error
        case .fault: self = .fault
        @unknown default: self = .other(level.rawValue)
        }
    }

    /// The level's name in an export line.
    package var name: String {
        switch self {
        case .undefined: "undefined"
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        case .other(let raw): "level\(raw)"
        }
    }
}

/// Writes export files from entries, whatever read them.
package enum LogExportFile {
    /// Writes `entries` to `destination`, replacing it, one scanned line each in the order given, and reports them
    /// as an export of `scope`. Memory stays bounded by the writer's buffer however many entries there are.
    package static func write(_ entries: some Sequence<LogExportEntry>, scope: LogScope, to destination: URL) throws(LogExportError)
        -> LogExportSummary
    {
        try write(entries, scope: scope, to: destination) { $0 }
    }

    /// Writes the entry `entry` makes of each of `sources` (none for a source it returns `nil` for), as
    /// `write(_:scope:to:)` does. Taking the next source, making its entry and writing its line all run inside one
    /// autorelease pool per source: a store's sequence and its entries' properties hand out autoreleased
    /// Objective-C objects, and an export is one job that never returns to a run loop, so without the pool every
    /// one of them would live until the export ends, however many entries it reads (MEM-09).
    package static func write<Source>(
        _ sources: some Sequence<Source>, scope: LogScope, to destination: URL, entry: (Source) -> LogExportEntry?
    ) throws(LogExportError) -> LogExportSummary {
        let writer = try LogExportWriter(destination: destination)
        var remaining = sources.makeIterator()
        var count = 0
        var progress = LogExportProgress.reading
        while progress == .reading {
            progress = try autoreleasepool { () throws(LogExportError) -> LogExportProgress in
                guard let source = remaining.next() else { return .exhausted }
                if let made = entry(source) {
                    try writer.append(LogExportLine.format(made))
                    count &+= 1
                }
                return .reading
            }
        }
        try writer.finish()
        return LogExportSummary(scope: scope, entries: count)
    }
}

/// How far an export has read through its period, for the form's progress bar (V1N-14: a long read showed one still
/// line for minutes). The store hands out entries in time order, so the date of the last entry read says what share of
/// the period lies behind it. The export records into the reach of its task (`current`); the form reads `share` on its
/// own clock.
///
/// ```swift
/// let reach = LogExportReach()
/// let outcome = await LogExportReach.$current.withValue(reach) { await exporter.export(to: file) }
/// ```
package final class LogExportReach: Sendable {
    /// The reach the export running in this task records into, if a form follows it.
    @TaskLocal package static var current: LogExportReach?

    /// The share read, from 0 to 1, or nil before the first entry.
    private let read = Mutex<Double?>(nil)

    /// A reach with nothing read.
    package init() {}

    /// The share of the period read so far, nil before the first entry.
    package var share: Double? {
        read.withLock { $0 }
    }

    /// Records that the entries up to `date` of the period from `start` to `end` are read; the share never goes back.
    package func reached(_ date: Date, from start: Date, to end: Date) {
        let span = end.timeIntervalSince(start)
        guard span > 0 else {
            return
        }
        let share = min(max(date.timeIntervalSince(start) / span, 0), 1)
        read.withLock { $0 = max($0 ?? 0, share) }
    }
}

/// Whether `LogExportFile.write` has more sources to take.
private enum LogExportProgress {
    /// The last pool took a source; the next may have another.
    case reading
    /// The sources ran out.
    case exhausted
}

/// One exported line.
enum LogExportLine {
    /// The line of `entry`, secrets replaced, ending in a line break.
    static func format(_ entry: LogExportEntry) -> String {
        let fields = [
            entry.date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), String(entry.processIdentifier),
            escape(entry.process), escape(entry.category), entry.level.name, escape(LogExportSecretScanner.redact(entry.message)),
        ]
        return fields.joined(separator: "\t") + "\n"
    }

    /// `text` with backslashes, tabs and line breaks escaped. The four are ASCII, one byte each in UTF-8 and never part
    /// of another character's bytes, so the text is escaped byte by byte (a CR LF pair becomes `\r\n`), and a text
    /// holding none of them, nearly every one, is returned as it is.
    static func escape(_ text: String) -> String {
        let utf8 = text.utf8
        guard utf8.contains(where: { escaped($0) != nil }) else {
            return text
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(utf8.count + 16)
        for byte in utf8 {
            if let letter = escaped(byte) {
                bytes.append(UInt8(ascii: "\\"))
                bytes.append(letter)
            } else {
                bytes.append(byte)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The letter after the backslash that stands for `byte`, or nil when `byte` stays as it is.
    private static func escaped(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "\\"): UInt8(ascii: "\\")
        case UInt8(ascii: "\t"): UInt8(ascii: "t")
        case UInt8(ascii: "\n"): UInt8(ascii: "n")
        case UInt8(ascii: "\r"): UInt8(ascii: "r")
        default: nil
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
