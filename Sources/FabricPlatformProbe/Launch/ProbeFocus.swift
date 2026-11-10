internal import AppKit
internal import FabricCore

/// Whether a probe process may take the person's focus: activate itself, or open another instance of the bundle
/// activated. Never while the run asks for the built-in display (`WindowScreenRequest.allowsActivation`, over the
/// request this process was started with or took on from the suite's results folder, `ProbeWindowScreen`): the machine
/// queue sets it while the owner works at the Mac, and an activation takes his keyboard focus and puts the probe's
/// menus in his menu bar. Then the UI role, the glass shell and the activation relay show their windows on the built-in
/// display without coming to the front, and the platform checks whose subject is activation or key state are skipped
/// (`.takesFocus`). Every activation of the probe goes through here (`FocusSourceTests`, FabricToolingTests).
@MainActor
enum ProbeFocus {
    /// Whether this process may activate itself or an instance it opens.
    static var mayActivate: Bool {
        WindowScreenRequest.allowsActivation(ProbeWindowScreen.environment())
    }

    /// Activates this process when it may (`mayActivate`), and says whether it did.
    @discardableResult
    static func activate() -> Bool {
        guard mayActivate else {
            return false
        }
        NSApplication.shared.activate()
        return true
    }
}
