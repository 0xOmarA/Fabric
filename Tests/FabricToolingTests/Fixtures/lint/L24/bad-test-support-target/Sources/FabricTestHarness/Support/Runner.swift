import Foundation

/// A runner in a test-support target.
enum Runner {
    /// Starts a tool.
    static func start() throws {
        try Process().run()
    }
}
