package import FabricCore
package import FabricPresentation
internal import FabricSync
package import FabricWork
internal import os

/// The window's requests for a room's whole member list (DC 9.3 "fetch on open"): each submits `sync.loadMembers` for
/// the room through the account's commands, so the owner (this process or another) reads `GET /members?at=` once and
/// the list arrives through the feed. The owner's import queues nothing when the list is already complete and reuses a
/// loading that is live, so asking again is harmless.
///
/// ```swift
/// let members = MemberListModel(room: room, reader: surface.readers, feed: surface.feed, scheduler: scheduler, loading: surface.memberLoading)
/// ```
nonisolated package struct AccountMemberLoading: MemberListLoading {
    /// The account's commands.
    private let commands: any CommandSubmitter

    /// Requests through `commands`.
    package init(commands: any CommandSubmitter) {
        self.commands = commands
    }

    /// Submits `sync.loadMembers` for `room`; a store that cannot take it is logged, and the list stays labelled
    /// partial (the next opening asks again).
    package func loadAllMembers(of room: RoomId) async {
        do {
            _ = try await commands.submit(try RoomCommands.command(LoadMembersCommand(room: room), lane: .independent))
        } catch {
            Log.ui.error("the request for a room's members was not recorded: \(String(describing: error), privacy: .public)")
        }
    }
}
