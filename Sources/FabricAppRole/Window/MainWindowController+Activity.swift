internal import AppKit
internal import FabricAccount
internal import FabricPresentation
internal import FabricCore
internal import FabricStrings
internal import FabricSync
internal import FabricUI

/// A conversation's Activity sheet (DESIGN 3.8.8.5): opened from the Activity row of its details, stacked on the details
/// sheet (or over the window from the profile panel), saving the conversation's choices in one edit of its account data.
extension MainWindowController {
    /// Opens `room`'s Activity sheet over what the details show, with the choices the details read.
    func presentActivityLines(of room: RoomId, in session: AccountSession) {
        guard parts.conversationActivityOffered, let facts = details.facts, session.capabilities.current.availability(of: .chooseActivityLines) == .offered else {
            return
        }
        let backend = session.surface.activityLines
        let capabilities = session.capabilities
        let ui = session.ui
        let relay = ActivitySaveRelay()
        let model = ConversationActivityModel(choices: facts.activity) { changes in relay.save?(changes) }
        relay.save = { [weak self, weak model] changes in
            self?.tasks.spawn { [weak self, weak model] in
                switch await backend.set(changes, in: room, capabilities: capabilities.current) {
                case .queued(let change):
                    self?.closeActivityLines(of: room)
                    switch await backend.follow(change) {
                    case .failed, .withdrawn: ui.inform(L10n.activitySaveFailed(), on: self?.details.sheetWindow ?? self?.window)
                    case .accepted, .stoppedWaiting: break
                    }
                case .unchanged:
                    self?.closeActivityLines(of: room)
                case .refused, .failed:
                    model?.failed()
                }
            }
        }
        present(
            .activityLines(model, room: room), titled: L10n.activitySheetTitle(), in: session.ui,
            controller: FormHosting.activityLines(model) { [weak self] in self?.closeActivityLines(of: room) })
    }

    /// The details read new facts of `room`: an open Activity sheet of it shows Settings' and the stored choices anew,
    /// keeping what the person changed in it.
    func activityLinesChanged(_ facts: DetailsRoomFacts, of room: RoomId) {
        if case .activityLines(let model, let shown)? = form?.kind, shown == room {
            model.show(facts.activity)
        }
    }

    /// Closes `room`'s Activity sheet, if it is the form shown.
    private func closeActivityLines(of room: RoomId) {
        if case .activityLines(_, let shown)? = form?.kind, shown == room {
            closeForm()
        }
    }
}

/// Hands the sheet's Save Changes to the window, which exists only once the model it builds is made.
@MainActor
private final class ActivitySaveRelay {
    /// The window's save.
    var save: (([ActivityLineKind: ActivityLineOverride?]) -> Void)?
}
