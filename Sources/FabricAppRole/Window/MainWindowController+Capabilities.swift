internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricUI
internal import os

/// The account's capabilities at the window's always-there controls (ES 1.4.7): where a guest reaches for an action it
/// is not offered (⌘N, New Room, a dropped or pasted file, Report, Explore Space), the window explains in one sheet that
/// the action needs a full account, and nothing is submitted. Context menus and inspector buttons leave such actions
/// out instead. The explanation sheet with Create Account… is W14.11's; until then the sentence is said in the window's
/// informational sheet.
extension MainWindowController {
    /// Whether the shown account is offered `action`; when it is not, the window explains why and the caller stops.
    func offered(_ action: AccountAction, in session: AccountSession) -> Bool {
        switch session.capabilities.availability(of: action) {
        case .offered:
            return true
        case .needsFullAccount:
            explainNeedsFullAccount(action)
            return false
        case .notOfferedByServer(let refusal):
            Log.ui.notice("\(String(describing: action), privacy: .public) is not offered by the server: \(String(describing: refusal), privacy: .public)")
            return false
        }
    }

    /// Says that `action` needs a full account.
    func explainNeedsFullAccount(_ action: AccountAction) {
        statistics.fullAccountExplanations += 1
        parts.prompts.inform(GuestCopy.needsFullAccount(action), on: window)
    }
}
