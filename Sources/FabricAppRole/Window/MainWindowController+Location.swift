internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricUI
internal import os

/// The composer's Location (DESIGN.md C57): one position read from the account's location source, sent at once as an
/// `m.location` message to the composer's room, placed as its text would be (its thread, or the message it answers). A
/// position macOS does not let Fabric read, or none at all, is said instead, and nothing is sent.
extension MainWindowController {
    /// Reads one position and sends it from `composer`.
    func shareLocation(from composer: ComposerController) {
        // New Message's composer before its conversation exists has nowhere to send a location.
        guard let session, let room = composer.model.room else {
            return
        }
        let placement = composer.model.placement
        let sends = session.locationSends
        session.ui.spawn { [weak self] ui in
            let outcome = await sends.send(in: room, placement: placement)
            self?.statistics.locationsSent += outcome == .sent ? 1 : 0
            switch outcome {
            case .sent:
                break
            case .needsFullAccount(let action):
                self?.explainNeedsFullAccount(action)
            case .locationRefused:
                ui.inform(L10n.locationRefused(), on: self?.window)
            case .locationFailed:
                ui.inform(L10n.locationUnavailable(), on: self?.window)
            case .notRecorded:
                Log.ui.error("a location's message could not be recorded")
                ui.inform(L10n.locationNotRecorded(), on: self?.window)
            }
        }
    }
}
