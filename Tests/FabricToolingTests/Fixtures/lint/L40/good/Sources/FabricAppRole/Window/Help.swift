import AppKit

/// The Help window, which the allowlist names, and the account's windows, which go through its scope.
@MainActor
enum Help {
    /// Shows Help.
    static func open(_ controller: NSWindowController) {
        controller.showWindow(nil)
    }

    /// Shows an account's window through its scope; names that only contain the calls are not calls.
    static func source(_ controller: NSWindowController, in ui: Scope, prompts: Prompts) {
        ui.open(controller, as: .sourceWindow)
        ui.attach(controller.window, to: nil, as: .detailsSheet) {}
        ui.confirm(question, on: nil) { _ in }
        ui.inform("said", on: nil)
        prompts.confirmed = true
        controller.reshowWindowLater()
        // controller.showWindow(nil); window.beginSheet(sheet); parts.prompts.inform(message, on: window)
        _ = "makeKeyAndOrderFront(nil) runModal() prompts.confirm("
    }
}
