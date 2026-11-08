import AppKit

/// Attaches sheets of an account without its scope.
@MainActor
final class SpaceSheet: NSViewController {
    /// Begins the sheets.
    func begin(on window: NSWindow, sheet: NSWindow, alert: NSAlert, other: NSViewController) {
        window.beginSheet(sheet)
        alert.beginSheetModal(for: window) { _ in }
        window.beginCriticalSheet(sheet)
        _ = alert.runModal()
        presentAsSheet(other)
        presentAsModalWindow(other)
    }
}
