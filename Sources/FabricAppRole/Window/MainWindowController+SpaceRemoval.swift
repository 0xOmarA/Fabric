internal import AppKit
internal import FabricCore
internal import FabricSync
internal import FabricUI

/// Remove from Space in the space browser (DESIGN.md 3.16.5): offered on each row's context menu to people whose power
/// allows `m.space.child` in the space, it clears the child's edge (and the child's `m.space.parent` where the account
/// may send it) through `SpacePlacement`, at once and without a question, because the room can be added back.
extension MainWindowController {
    /// Gives `page`, the browser of `space`, its Remove from Space once the account's power in the space is read; a
    /// person below the space's `m.space.child` level never sees it.
    func offerRemoval(from space: RoomId, on page: SpaceBrowserPageController, in session: AccountSession) {
        let forms = session.surface.forms
        let placement = session.surface.admin.spacePlacement
        session.ui.spawn { [weak self, weak page] ui in
            guard await forms.mayAddRooms(to: space), let page else {
                return
            }
            page.remove = { [weak self, weak page] child in
                ui.spawn { ui in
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
    }
}
