internal import AppKit
internal import FabricCore
internal import FabricSync
internal import FabricUI

/// Remove from Space in the space browser (DESIGN.md 3.16.5): offered on each row's context menu to people whose power
/// allows `m.space.child` in the space, who also find Add Conversations… in its footer (C-156), it clears the child's edge (and the child's `m.space.parent` where the account
/// may send it) through `SpacePlacement`, at once and without a question, because the room can be added back.
extension MainWindowController {
    /// Gives `page`, the browser of `space`, its Remove from Space and its Add Conversations… once the account's power in
    /// the space is read; a person below the space's `m.space.child` level sees neither.
    func offerRemoval(from space: RoomId, on page: SpaceBrowserPageController, in session: AccountSession) {
        let placement = session.surface.admin.spacePlacement
        let offer: (Bool) -> Void = { [weak self, weak page] may in
            guard let page else { return }
            guard may else {
                page.addConversations = nil
                page.remove = nil
                return
            }
            page.addConversations = { [weak self] in
                self?.openSpaceDetails(space, then: .addConversations)
            }
            page.remove = { [weak self, weak page] child in
                session.ui.spawn { ui in
                    switch await placement.remove(child.id, from: space) {
                    case .queued:
                        page?.model.removed(child.id)
                    case .refused(let refusal):
                        ui.inform(RoomCopy.placement(refusal), on: self?.form?.window ?? self?.window)
                    case .failed(let failure):
                        ui.inform(RoomAdminCopy.failure(failure), on: self?.form?.window ?? self?.window)
                    }
                }
            }
        }
        // The answer read while the space's rows were read builds the footer with the page; a fresh read follows it.
        if let known = session.spaceAddRights[space] { offer(known) }
        session.readSpaceAddRights(space) { may in offer(may) }
    }
}
