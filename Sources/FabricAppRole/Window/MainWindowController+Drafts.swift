internal import AppKit
internal import FabricCore
internal import FabricStrings
internal import FabricUI
internal import os

/// What Quit does with the message boxes' text (ES 1.8.6 rule 8): it never goes without a word.
extension MainWindowController {
    /// Hands every message box's text to the drafts and tries each draft the file does not have once more. A draft that
    /// still cannot be saved is asked about when `asking` (a quit the person chose; the end of the session asks
    /// nothing): "Quit Anyway" loses it, Cancel keeps Fabric open with the text in its box. Returns whether to quit.
    package func keepDraftsBeforeQuit(asking: Bool) async -> Bool {
        for session in openedSessions() {
            session.keepDrafts()
        }
        guard let draftKeeper else {
            return true
        }
        let unsaved = await draftKeeper.saveHeld()
        guard unsaved > 0 else {
            return true
        }
        Log.ui.error("drafts the file could not take are held at quit: \(unsaved, privacy: .public)")
        guard asking else {
            return true
        }
        let question = Confirmation(
            message: L10n.quitDraftNotSavedQuestion(), detail: L10n.quitDraftNotSavedDetail(), confirmTitle: L10n.quitDraftNotSavedConfirm(),
            destructive: true)
        let prompts = parts.prompts
        let window = window
        // The person answers at their own pace: an external wait, which a settling test does not wait out.
        return await ExternalWait.wait(on: "ui.quitDraftNotSaved") { (answered: TrackedResumer<Bool, Never>) in
            prompts.confirm(question, on: window) { answer in
                _ = answered.resume(returning: answer == .confirmed)
            }
        }
    }
}
