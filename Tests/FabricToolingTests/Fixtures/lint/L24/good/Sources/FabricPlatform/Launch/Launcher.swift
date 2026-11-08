import Foundation

/// Production code starts processes; L24 judges only test code.
enum Launcher {
    /// Starts a helper.
    static func start() throws {
        try Process().run()
    }
}
