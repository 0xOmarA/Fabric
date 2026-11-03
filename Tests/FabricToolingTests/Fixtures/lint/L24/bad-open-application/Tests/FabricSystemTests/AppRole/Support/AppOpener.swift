import AppKit

/// Opens the app under test.
enum AppOpener {
    /// Opens the bundle.
    static func open(_ bundle: URL, configuration: NSWorkspace.OpenConfiguration) async throws {
        _ = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
    }

    /// Opens a document with the bundle.
    static func open(_ document: URL, with bundle: URL, configuration: NSWorkspace.OpenConfiguration) async throws {
        _ = try await NSWorkspace.shared.open([document], withApplicationAt: bundle, configuration: configuration)
    }
}
