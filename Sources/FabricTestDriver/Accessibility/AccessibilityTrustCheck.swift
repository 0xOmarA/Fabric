internal import ApplicationServices
internal import FabricTestChannel
internal import Foundation

/// Whether macOS trusts the driver for Accessibility, and the one-time step that grants it.
///
/// The grant is keyed by the designated requirement of the signed `Fabric Test Driver.app` (bundle identifier plus the
/// owner's Apple Development certificate, no cdhash), so it survives every rebuild by `scripts/bundle-test-driver.sh`.
/// The driver is started through LaunchServices, which makes it its own responsible process: the grant of the terminal
/// or of `swift test` never leaks into it, and its own grant is what is checked. The check never prompts unless the
/// owner starts the driver with `--request-accessibility`, which only adds the driver to the Accessibility list,
/// switched off.
enum AccessibilityTrustCheck {
    /// The trust state right now, without a prompt.
    static func current() -> AccessibilityTrust {
        AXIsProcessTrustedWithOptions([promptOption: false] as CFDictionary) ? .granted : .notGranted
    }

    /// Asks macOS to list the driver under Privacy & Security > Device Control and Data Access (macOS 27's Accessibility
    /// page) and to show its prompt; used only for the owner's one-time grant.
    static func requestListing() -> AccessibilityTrust {
        AXIsProcessTrustedWithOptions([promptOption: true] as CFDictionary) ? .granted : .notGranted
    }

    /// Bounds every Accessibility message, so an unresponsive application costs at most two seconds per read.
    static func configure() {
        _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 2)
    }

    /// The exact one-time step for the owner, naming the bundle at `bundlePath`.
    ///
    /// On this Mac's macOS 27 the permission is no longer a row called Accessibility: it is Privacy & Security > Device
    /// Control and Data Access, where the owner granted the driver on 2026-10-28. Step 1 asks macOS to list the driver,
    /// which also opens the right page.
    static func instruction(bundlePath: String) -> String {
        "One-time step: 1. run `open \"\(bundlePath)\" --args --request-accessibility`, which makes macOS list "
            + "\"Fabric Test Driver\" and open the right page itself. 2. In System Settings > Privacy & Security > "
            + "Device Control and Data Access (the Accessibility permission on macOS 27), switch Fabric Test Driver on; "
            + "if it is not listed, click + and choose \(bundlePath). The grant is tied to the bundle identifier "
            + "app.fabric.mac.testdriver and the Apple Development certificate, so it survives rebuilds. Do not give "
            + "the permission to Terminal, Xcode or any other app."
    }

    /// The value of `kAXTrustedCheckOptionPrompt`, spelled out because the imported global is an unmanaged, mutable C
    /// variable that strict concurrency and memory safety refuse.
    private static let promptOption = "AXTrustedCheckOptionPrompt"
}
