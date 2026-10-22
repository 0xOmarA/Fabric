import FabricCore
import Foundation
import OSLog

/// Reads this process's own `fault` lines on one of Fabric's categories, in-process and without attaching (no
/// prompt), so a test can show that a code path did or did not log a fault.
///
/// `OSLogStore(scope: .currentProcessIdentifier)` may return one entry twice when read under load; the tests only ask
/// whether any line names their own intent, so a repeated read changes nothing.
enum FaultLog {
    /// The text of this process's `fault` entries on `category` since `start`, in log order.
    static func faults(on category: LogCategory, since start: Date) throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@ AND category == %@", BuildIdentity.bundleIdentifier, category.rawValue)
        return try store.getEntries(at: store.position(date: start), matching: predicate).compactMap { entry in
            guard let log = entry as? OSLogEntryLog, log.level == .fault else {
                return nil
            }
            return log.composedMessage
        }
    }
}
