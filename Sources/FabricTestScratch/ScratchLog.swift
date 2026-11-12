internal import Foundation
internal import os

/// Logging of the scratch facility, which depends on Foundation only and so cannot use FabricCore's `Log`.
enum ScratchLog {
    /// The facility's logger.
    static let logger = Logger(subsystem: "app.fabric.mac.tests", category: "scratch")

    /// Deletes `url` and logs a failure instead of throwing: a folder left behind is removed by the next sweep,
    /// and a cleanup must never replace the error or result of the test it cleans up after.
    static func remove(_ url: URL, what: String) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
        } catch {
            logger.error(
                "could not delete the \(what, privacy: .public) \(url.path(percentEncoded: false), privacy: .private): \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)"
            )
        }
    }
}
