internal import AppKit
internal import FabricCore

/// Whether the driver may open another app's window.
///
/// Windows: a System Settings pane (`SystemSettingsUI.withPane`), Control Center (`ControlCenterUI.withFocusList`), a
/// menu-bar extra's panel (`TreeDump`'s `pressMenuExtra`) and the Notification Center history
/// (`NotificationCenterHistory.open`, which presses the menu-bar clock). Those apps show their windows where they
/// choose, on the main display, and the driver cannot place them before they show. So while the run asks for the
/// built-in display beside another one (`WindowScreenRequest.forbidsUnplacedWindows`, from the request the suite passes
/// on when it launches the driver), each such session answers `failed`, naming `skipped(windowOffTheBuiltInDisplay)`,
/// and opens nothing.
///
/// The driver posts no global input at all: no key, and its pointer gestures go to the scratch bundle's process alone
/// (`PointerEvents`). `GlobalInputTests` (FabricToolingTests) refuses a global event post anywhere in the repository.
///
/// The platform checks that need these sessions are skipped before they start for the same reason
/// (`Tests/Platform/Support/UnplacedWindows.swift`); this gate is the backstop for every other path into them (a
/// journal restore, `ScratchBundle.ensureNotificationsAuthorized` while notifications are denied, a `dumpTree` sent by
/// hand, a notification lookup that would fall back to the history), which then fails instead of showing the window.
/// `DriverBackstopTests` (FabricToolingTests) fails when a backstop stops consulting it.
///
/// ```swift
/// if let refusal = SystemWindowGate.process.refusal(opening: "System Settings") {
///     return refusal
/// }
/// ```
struct SystemWindowGate {
    /// The driver's environment.
    let environment: [String: String]
    /// The attached displays, true for the Mac's built-in one, read at each session.
    let displays: () -> [Bool]

    /// The driver's own: its environment over the attached displays (`NSScreen.screens`, built-in when
    /// `CGDisplayIsBuiltin` holds for its display id).
    static var process: SystemWindowGate {
        SystemWindowGate(environment: ProcessInfo.processInfo.environment) {
            NSScreen.screens.map { screen in
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                return number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 } ?? false
            }
        }
    }

    /// The answer of a session that would open `what` while the run rules such windows out, nil while it may open it.
    func refusal(opening what: String) -> DriverResult? {
        guard WindowScreenRequest.forbidsUnplacedWindows(environment, displays: displays()) else {
            return nil
        }
        return .failed(
            reason: "skipped(windowOffTheBuiltInDisplay): \(what) was not opened; it would show on the main display, and the run asks for the "
                + "built-in display beside another one")
    }
}
