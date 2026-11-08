package import FabricPresentation
internal import SwiftUI

/// Follows a Shared Conversations list (DESIGN.md 3.13.11): hands its rows to `changed` now and at every change of the
/// model's state, on a later main-actor turn, so the page shows the server's pages as they merge in.
///
/// ```swift
/// let follower = MutualRoomsFollower(model: surface.makeMutualRooms(with: bob, capabilities: capabilities)) { list in page.show(list) }
/// follower.model.load()
/// ```
package final class MutualRoomsFollower {
    /// The list.
    package let model: MutualRoomsModel
    /// Takes each state that shows rows.
    private let changed: @MainActor (MutualRoomsList) -> Void
    /// The turns that read the state again.
    private let tasks = ModelTasks()

    /// Follows `model`, handing each state that shows rows to `changed`.
    package init(model: MutualRoomsModel, changed: @escaping @MainActor (MutualRoomsList) -> Void) {
        self.model = model
        self.changed = changed
        follow()
    }

    /// Hands the state on now and again at its next change.
    private func follow() {
        let state = withObservationTracking {
            model.state
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.spawn { [weak self] in
                    self?.follow()
                }
            }
        }
        if case .shown(let list) = state {
            changed(list)
        }
    }
}
