internal import CoreGraphics
internal import FabricTestChannel

/// Whether macOS lets the driver capture the screen, and the one-time step that grants it (DESIGN.md 4.4, 2.9.11).
///
/// Like the Accessibility grant, the Screen Recording grant is keyed to the signed driver's designated requirement, so
/// every rebuild keeps it. The check never prompts: `CGPreflightScreenCaptureAccess` only reads the state. Only the
/// owner's `--request-screen-recording` start asks macOS to list the driver, and nothing answers a prompt for them; no
/// script or test passes that option (PermissionRequestOptionTests, product owner 2026-11-09).
enum ScreenRecordingCheck {
    /// The grant now, without a prompt.
    static func current() -> ScreenRecordingTrust {
        CGPreflightScreenCaptureAccess() ? .granted : .notGranted
    }

    /// Asks macOS to list the driver under Screen & System Audio Recording; for the owner's one-time grant only.
    static func requestListing() -> ScreenRecordingTrust {
        CGRequestScreenCaptureAccess() ? .granted : .notGranted
    }

    /// The exact one-time step for the owner, naming the bundle at `bundlePath`.
    static func instruction(bundlePath: String) -> String {
        "One-time step: run `open \"\(bundlePath)\" --args --request-screen-recording`, which makes macOS list "
            + "\"Fabric Test Driver\" and open the page itself; then in System Settings > Privacy & Security > "
            + "Screen & System Audio Recording switch Fabric Test Driver on (click + and choose \(bundlePath) if it is "
            + "not listed). If macOS offers to quit and reopen the app, choose Later. The grant is tied to the bundle "
            + "identifier app.fabric.mac.testdriver and the Apple Development certificate, so it survives rebuilds. "
            + "Do not give the permission to Terminal, Xcode or any other app."
    }
}
