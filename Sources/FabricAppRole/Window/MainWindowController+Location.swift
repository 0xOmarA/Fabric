internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStrings
internal import FabricUI
internal import os

/// The composer's Location (DESIGN.md C57): one position read from the account's location source, shown in a sheet with
/// a description field, and sent as an `m.location` message to the composer's room only when the user confirms, placed
/// as its text would be (its thread, or the message it answers). A position macOS does not let Fabric read is explained
/// with the way to System Settings › Location Services; no position at all is said; neither sends anything.
extension MainWindowController {
    /// Reads one position for `composer` and shows it before anything is sent.
    func shareLocation(from composer: ComposerController) {
        // New Message's composer before its conversation exists has nowhere to send a location.
        guard let session, let room = composer.model.room else {
            return
        }
        let placement = composer.model.placement
        let sends = session.locationSends
        let settings = parts.systemSettings
        session.ui.spawn { [weak self] ui in
            switch await sends.fix() {
            case .fix(let fix):
                ui.confirmLocation(LocationPreview(fix), on: self?.window) { answer in
                    guard case .send(let description) = answer else {
                        return
                    }
                    ui.spawn { ui in
                        let outcome = await sends.send(fix, description: description, in: room, placement: placement)
                        self?.locationSent(outcome, ui: ui)
                    }
                }
            case .needsFullAccount(let action):
                self?.explainNeedsFullAccount(action)
            case .refused:
                let question = Confirmation(message: L10n.locationRefusedTitle(), detail: L10n.locationRefusedDetail(), confirmTitle: L10n.locationOpenSettings())
                ui.confirm(question, on: self?.window) { answer in
                    if answer == .confirmed {
                        settings.open(.locationPrivacy)
                    }
                }
            case .failed:
                ui.inform(L10n.locationUnavailable(), on: self?.window)
            }
        }
    }

    /// The send of a confirmed position ended with `outcome`: counted when sent, said when not.
    private func locationSent(_ outcome: PlacedSendOutcome, ui: AccountUIScope) {
        switch outcome {
        case .sent:
            statistics.locationsSent += 1
        case .needsFullAccount(let action):
            explainNeedsFullAccount(action)
        case .locationRefused, .locationFailed:
            ui.inform(L10n.locationUnavailable(), on: window)
        case .notRecorded:
            Log.ui.error("a location's message could not be recorded")
            ui.inform(L10n.locationNotRecorded(), on: window)
        }
    }
}
