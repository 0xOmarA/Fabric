import Foundation

/// Locates the shared test fixtures in this checkout.
enum UITestRepository {
    /// The repository root, from this file's location (`Tests/FabricUITests/Design/Support/`).
    static let root = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
}
