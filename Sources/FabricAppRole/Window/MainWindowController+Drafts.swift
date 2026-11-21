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
        let sessions = openedSessions()
        for session in sessions {
            session.keepDrafts()
        }
        guard let draftKeeper else {
            return true
        }
        let unsaved = await draftKeeper.saveHeld()
        guard !unsaved.isEmpty else {
            return true
        }
        Log.ui.error("drafts the file could not take are held at quit: \(unsaved.count, privacy: .public)")
        guard asking else {
            return true
        }
        let multiple = unsaved.count > 1
        let places = unsaved.compactMap { draft in
            sessions.first { $0.surface.key == draft.account }.flatMap { session in
                knownName(of: draft.room, in: session).map { name in
                    draft.thread == .main ? name : L10n.quitDraftNotSavedThread(room: name)
                }
            }
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let consequence = multiple ? L10n.quitDraftsNotSavedDetail() : L10n.quitDraftNotSavedDetail()
        let detail = places.isEmpty ? consequence
            : L10n.quitDraftNotSavedPlaces(consequence: consequence, places: ListFormatter.localizedString(byJoining: places))
        let question = Confirmation(
            message: multiple ? L10n.quitDraftsNotSavedQuestion(count: unsaved.count) : L10n.quitDraftNotSavedQuestion(),
            detail: detail, confirmTitle: L10n.quitDraftNotSavedConfirm(), destructive: true, defaultButton: .cancel)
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
