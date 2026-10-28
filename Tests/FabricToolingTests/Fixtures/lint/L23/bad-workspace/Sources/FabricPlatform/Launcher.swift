import AppKit

/// Opens the application and a document.
func launch(_ bundle: URL, _ document: URL) {
    let configuration = NSWorkspace.OpenConfiguration()
    NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { _, _ in }
    NSWorkspace.shared.open([document], withApplicationAt: bundle, configuration: configuration) { _, _ in }
    NSWorkspace.shared.recycle([document]) { _, _ in }
}
