internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// Polls from the composer's poll editor (DESIGN.md C44, C57 Add menu › Poll).
extension MainWindowController {
    /// Starts `poll` from `composer`, placed as its text would be (a reply, a thread): the editor closes once the poll is
    /// recorded; a poll that cannot be recorded leaves the editor as it was and says so.
    func startPoll(_ poll: PollStartDraft, from composer: ComposerController) {
        guard let session, let room = composer.model.room else {
            composer.pollNotStarted()
            return
        }
        let placement = composer.model.placement
        let sends = session.pollSends
        session.ui.spawn { [weak self] ui in
            switch await sends.send(poll, in: room, placement: placement) {
            case .sent:
                composer.pollStarted()
            case .needsFullAccount(let action):
                composer.pollNotStarted()
                self?.explainNeedsFullAccount(action)
            case .notRecorded, .locationRefused, .locationFailed:
                composer.pollNotStarted()
                ui.inform(L10n.pollNotStarted(), on: self?.window)
            }
        }
    }
}
