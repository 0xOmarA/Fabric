import FabricCore
import Foundation
import OSLog

/// One `error` entry read back from this process's log store, keyed by what tells two log calls apart: a real second
/// call has its own timestamp, while a repeated read of one entry carries the same date, thread and text.
struct ProcessLogEntry: Hashable, Sendable {
    /// When the entry was written.
    let date: Date
    /// The thread that wrote it.
    let thread: UInt64
    /// Its composed text.
    let message: String
}

/// Reads this process's own `error` lines on one of Fabric's categories, in-process and without attaching (no prompt).
///
/// `OSLogStore(scope: .currentProcessIdentifier)` sometimes returns one entry twice when it is read while the process
/// is logging under load (a full unit run read one persisted entry back as two identical lines): a test that counts
/// the lines a call wrote counts each entry once, so `distinct(_:)` drops the repeated reads before anything counts.
enum ProcessLog {
    /// The text of this process's `error` entries on `category` since `start`, in log order, each entry once.
    static func errors(on category: LogCategory, since start: Date) throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@ AND category == %@", BuildIdentity.bundleIdentifier, category.rawValue)
        let entries = try store.getEntries(at: store.position(date: start), matching: predicate).compactMap { entry in
            guard let log = entry as? OSLogEntryLog, log.level == .error else {
                return nil as ProcessLogEntry?
            }
            return ProcessLogEntry(date: log.date, thread: log.threadIdentifier, message: log.composedMessage)
        }
        return distinct(entries).map(\.message)
    }

    /// `entries` in their order with every repeated read of an entry dropped: the first read of each stays.
    static func distinct(_ entries: [ProcessLogEntry]) -> [ProcessLogEntry] {
        var seen = Set<ProcessLogEntry>()
        return entries.filter { seen.insert($0).inserted }
    }
}
