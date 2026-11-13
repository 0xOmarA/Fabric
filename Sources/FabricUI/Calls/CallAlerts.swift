package import AppKit

/// The call window's one alert (DESIGN.md 3.25.6, [C68], [S30]): ScreenCaptureKit refused the capture with its
/// user-declined error, so the system's privacy setting refuses Fabric. The running app shows it as a sheet on the call
/// window; a test records it, since a sheet runs the system's modal session.
@MainActor
package protocol CallAlertPresenting: AnyObject {
    /// Shows "Fabric can't share your screen" on `window`: Cancel, then Open System Settings as the default button.
    func screenAccessRefused(on window: NSWindow?)
}

/// The standard alert as a sheet on the call window; Open System Settings opens the Screen & System Audio Recording
/// settings.
package final class SheetCallAlerts: CallAlertPresenting {
    /// The Privacy & Security pane's screen recording list.
    private static let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")

    /// Alerts on screen.
    package init() {}

    /// The alert as a sheet; nothing without a window, since the share was not started and the window says nothing more.
    package func screenAccessRefused(on window: NSWindow?) {
        guard let window else {
            return
        }
        let alert = Self.screenAccessAlert()
        SheetWindow.name(alert.window, alert.messageText)
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn, let settings = Self.settings else {
                return
            }
            NSWorkspace.shared.open(settings)
        }
    }

    /// The alert: its title, its informative text, Open System Settings (the default, trailing) and Cancel.
    package static func screenAccessAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = CallStrings.screenAccessTitle
        alert.informativeText = CallStrings.screenAccessDetail
        alert.addButton(withTitle: CallStrings.openSystemSettings)
        let cancel = alert.addButton(withTitle: CallStrings.screenAccessCancel)
        cancel.keyEquivalent = "\u{1b}"
        return alert
    }
}

/// The alerts a held display records instead of showing (tests and renders).
package final class RecordedCallAlerts: CallAlertPresenting {
    /// How often the screen recording alert was asked for.
    package private(set) var screenAccessRefusals = 0

    /// None yet.
    package init() {}

    /// Counts the alert.
    package func screenAccessRefused(on window: NSWindow?) {
        screenAccessRefusals += 1
    }
}
