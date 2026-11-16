internal import AppKit
internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricSync
internal import FabricUI
internal import os

/// Room Settings' "Visible in the Room Directory" switch (DESIGN 3.18.4, 3.18.11, 3.18.12; `GET` and `PUT
/// /directory/list/room/{roomId}`). The switch shows the server's answer: the listing is read from the server when the
/// Settings tab first draws its cards, and read again once a change ended, so it never shows a guess. It is absent for a
/// guest (the directory routes are not on `guest_access.md`'s list) and while the server has not answered the read
/// (a failed read is tried again the next time the cards are drawn, at the pace of the room's own changes); without
/// power for `m.room.canonical_alias` it shows the server's answer read-only, with the card's read-only line. A change
/// shows at once and queues like any room edit (`sync.roomAdmin`, offline included); a refusal or failure puts the
/// switch back to the server's answer and says why under the card with Try Again, which sends the change again. The
/// switch and Try Again refuse a click that only brings Fabric forward (`FirstClick.swift`). Its handlers hold the
/// window and the tab weakly, as every card's do.
extension MainWindowController {
    /// The read of `room`'s directory listing the next drawing of the cards needs: nil for a guest, who is never shown
    /// the switch, and once the server's answer is known.
    func directoryListingRead(of room: RoomId, session: AccountSession) -> (@Sendable () async -> Result<DirectoryVisibility, NetworkFailure>)? {
        guard !Self.isGuest(session), details.directory.room != room || details.directory.server == nil else {
            return nil
        }
        let admin = session.surface.admin.roomSettings
        return { await admin.directoryVisibility(of: room) }
    }

    /// The Room Directory card, from the read `read` when one was made: nil for a guest and while the server's answer
    /// is not known.
    func directoryCard(
        read: Result<DirectoryVisibility, NetworkFailure>?, actions: RoomAdminActions, tab: RoomSettingsTabController, room: RoomId, session: AccountSession
    ) -> NSView? {
        guard !Self.isGuest(session) else {
            return nil
        }
        switch read {
        case .success(let visibility)?:
            details.directory.room = room
            details.directory.server = visibility
        case .failure(let failure)?:
            Log.ui.notice("the room's directory listing could not be read: \(cases: failure)")
        case nil:
            break
        }
        guard details.directory.room == room, let server = details.directory.server else {
            return nil
        }
        let shown = details.directory.pending ?? server
        let editable = (try? EventType("m.room.canonical_alias")).map { details.facts?.capabilities.sendState($0, stateKey: "") == .allowed } ?? false
        let wanted: DirectoryVisibility = shown == .listed ? .unlisted : .listed
        let row = SettingsRow.toggle(
            title: L10n.roomAdminDirectorySwitch(), line: L10n.roomAdminDirectoryLine(server: session.surface.account.userId.server.rawValue),
            isOn: shown == .listed, action: editable ? #selector(RoomAdminActions.fire(_:)) : nil)
        let handlers: [@MainActor () -> Void] =
            editable
            ? [{ [weak self, weak tab] in
                if let tab {
                    self?.setDirectoryListing(wanted, tab: tab, room: room)
                }
            }] : []
        var footer: NSView?
        if let problem = details.directory.problem, let retry = details.directory.retry, editable {
            let line = FormWeatherLine(problem, buttonTitle: L10n.roomAdminTryAgain(), target: actions, action: #selector(RoomAdminActions.fire(_:)))
            line.button?.tag = actions.add { [weak self, weak tab] in
                if let tab {
                    self?.setDirectoryListing(retry, tab: tab, room: room)
                }
            }
            footer = line
        }
        return adminCard(L10n.roomAdminDirectoryTitle(), rows: [row], handlers: handlers, actions: actions, readOnly: !editable, footer: footer)
    }

    /// Lists `room` in the directory or takes it out: the switch shows `wanted` at once, the change queues, and once it
    /// ended the listing is read from the server again; a refusal or failure is said under the card.
    func setDirectoryListing(_ wanted: DirectoryVisibility, tab: RoomSettingsTabController, room: RoomId) {
        guard let session, details.room == room else {
            return
        }
        details.directory.pending = wanted
        details.directory.problem = nil
        details.directory.retry = nil
        loadRoomAdmin(into: tab, room: room, session: session)
        let admin = session.surface.admin.roomSettings
        session.ui.spawn { [weak self, weak tab, weak session] _ in
            let end: CommandEnd
            switch await admin.setDirectoryVisibility(wanted, of: room) {
            case .queued(let change): end = await admin.follow(change)
            case .refused: end = .failed(.storage)
            case .failed(let failure): end = .failed(failure)
            }
            let answer = await admin.directoryVisibility(of: room)
            guard let self, let tab, let session, self.session === session, self.details.room == room else {
                return
            }
            self.details.directory.pending = nil
            if case .success(let visibility) = answer {
                self.details.directory.room = room
                self.details.directory.server = visibility
            }
            if case .failed(let failure) = end {
                Log.ui.notice("a directory listing change failed: \(cases: failure)")
                self.details.directory.problem = RoomAdminCopy.failure(failure)
                self.details.directory.retry = wanted
            }
            self.loadRoomAdmin(into: tab, room: room, session: session)
        }
    }

    /// Whether `session`'s account is a guest.
    private static func isGuest(_ session: AccountSession) -> Bool {
        if case .guest = session.capabilities.current.tokenAccess {
            return true
        }
        return false
    }
}

/// What Room Settings' directory switch shows for the open details' room.
struct DirectorySwitchState {
    /// The room the answer is for.
    var room: RoomId?
    /// The server's last answer.
    var server: DirectoryVisibility?
    /// A change being sent, which the switch shows until it ended.
    var pending: DirectoryVisibility?
    /// Why the last change failed, said under the card.
    var problem: String?
    /// The change Try Again sends.
    var retry: DirectoryVisibility?
}
