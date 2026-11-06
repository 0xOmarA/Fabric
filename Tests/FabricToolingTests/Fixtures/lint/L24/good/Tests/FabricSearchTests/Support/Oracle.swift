import Foundation

/// The Python oracle.
enum Oracle {
    /// Runs it.
    static func run() throws {
        try Process().run()
    }
}
