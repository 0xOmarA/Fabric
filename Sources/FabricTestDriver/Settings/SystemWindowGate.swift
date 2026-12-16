internal import AppKit
internal import FabricCore
internal import FabricTestChannel

/// Whether the driver may open another app's window.
///
/// Windows: a System Settings pane (`SystemSettingsUI.withPane`), Control Center (`ControlCenterUI.withFocusList`), a
/// menu-bar extra's panel (`TreeDump`'s `pressMenuExtra`) and the Notification Center history
/// (`NotificationCenterHistory.open`, which presses the menu-bar clock). Opening any of them takes the person's focus:
/// `NSWorkspace.open` of a pane's URL activates System Settings, and a menu-bar extra's panel takes the keyboard while
/// it is open. Those apps also show their windows where they choose, on the main display, and the driver cannot place
/// them before they show. So whenever the run asks for the built-in display (`WindowScreenRequest.allowsActivation`,
/// from the request the suite passes on when it launches the driver), with one display or more, each such session
/// answers `failed` and opens nothing. The reason is `skipped(windowOffTheBuiltInDisplay)` while a display other than the
/// built-in one is attached (`WindowScreenRequest.forbidsUnplacedWindows`), and `skipped(takesFocus)` with the built-in
/// display alone.
///
/// The driver posts no global input at all: no key, and its pointer gestures go to the scratch bundle's process alone
/// (`PointerEvents`). Lint L45 refuses a global event post anywhere in the repository.
///
/// The platform checks that need these sessions are skipped before they start for the same reasons
/// (`Tests/Platform/Support/UnplacedWindows.swift`: `.takesFocus` whenever the run asks, and
/// `.opensSystemSettingsOrControlCenter` beside another display); this gate is the backstop for every other path into
/// them (a journal restore before or after any check, `ScratchBundle.ensureNotificationsAuthorized` while
/// notifications are denied, a `dumpTree` sent by hand, a notification lookup that would fall back to the history),
/// which then fails instead of taking the person's focus or showing the window.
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

    /// The answer of a session that would open `what` while the run asks for the built-in display, nil while it may
    /// open it.
    func refusal(opening what: String) -> DriverResult? {
        guard !WindowScreenRequest.allowsActivation(environment) else {
            return nil
        }
        if WindowScreenRequest.forbidsUnplacedWindows(environment, displays: displays()) {
            return .failed(
                reason: "skipped(windowOffTheBuiltInDisplay): \(what) was not opened; it would show on the main display and take the person's "
                    + "focus, and the run asks for the built-in display while another display is attached")
        }
        return .failed(
            reason: "skipped(takesFocus): \(what) was not opened; opening it takes the person's focus, and the run asks for the built-in display")
    }
}
