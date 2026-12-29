internal import AppKit
internal import FabricCore
internal import FabricStrings
internal import FabricUI
internal import os

/// What Quit does with the message boxes' text (ES 1.8.6 rule 8): it never goes without a word.
extension MainWindowController {
    func saveDraftsForUpdate() async -> Bool {
        await checkpointDrafts(openedSessions()).isEmpty
    }

    private func checkpointDrafts(_ sessions: [AccountSession]) async -> Set<TimelineKey> {
        let pending = sessions.flatMap { $0.keepDrafts() }
        if !pending.isEmpty {
            await BoundedWait.first(of: {
                for editor in pending { await editor.sendsSettled() }
            }, within: AppComposition.quitQuestionReadBound, on: parts.time, orElse: ())
        }
        let stillRecording = pending.compactMap { $0.handingOffSend ? $0.draftKey : nil }
        let unsaved = await draftKeeper?.saveHeld() ?? []
        return unsaved.union(stillRecording)
    }

    /// Hands every message box's text to the drafts and tries each draft the file does not have once more. A draft that
    /// still cannot be saved is asked about when `asking` (a quit the person chose; the end of the session asks
    /// nothing): "Quit Anyway" loses it, Cancel keeps Fabric open with the text in its box. Returns whether to quit.
    package func keepDraftsBeforeQuit(asking: Bool) async -> Bool {
        let sessions = openedSessions()
        let unsaved = await checkpointDrafts(sessions)
        guard !unsaved.isEmpty else {
            return true
        }
        Log.ui.error("drafts the file could not take are held at quit: \(unsaved.count, privacy: .public)")
        guard asking else {
            return true
        }
        let multiple = unsaved.count > 1
        let names = unsaved.compactMap { draft -> String? in
            guard let session = sessions.first(where: { $0.surface.key == draft.account }),
                let name = knownName(of: draft.room, in: session)
            else { return nil }
            return draft.thread == .main ? name : L10n.quitDraftNotSavedThread(room: UserText(name))
        }
        let places = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let listedPlaces = UserText(ListFormatter.localizedString(byJoining: places))
        let consequence = multiple ? L10n.quitDraftsNotSavedDetail() : L10n.quitDraftNotSavedDetail()
        let detail = places.isEmpty ? consequence
            : L10n.quitDraftNotSavedPlaces(consequence: consequence, places: listedPlaces)
        let question = Confirmation(
            message: L10n.quitDraftsNotSavedQuestion(count: unsaved.count),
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
