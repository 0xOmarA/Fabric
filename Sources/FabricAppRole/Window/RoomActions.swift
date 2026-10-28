internal import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricNotify
package import FabricPresentation
package import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// The Room menu's commands on one account (ES 1.8.8): Mark as Read, Leave and React, File › New Message, a timeline row's Delete,
/// recorded as commands in the account's inbox through whichever process owns it (backbone 3.4), and the reads of where Jump to First
/// Unread goes and of a row's View Source.
///
/// Mark as Read is an explicit user action, so it carries `ReadEvidence(userAction: .markRoomRead)` (PN 1.11.3,
/// lint L12: this file is on the read-evidence allowlist) with the receipt type the user chose for the account
/// (`notify_prefs`, public unless set private). Leave and Decline are queued on the room's lane, so they work offline
/// (DC 9.2), and are followed until the server answered them: left, or refused with the server's code
/// (`M_CANNOT_LEAVE_SERVER_NOTICE_ROOM` for the server notices room, `server_notices.md`), so the window acts on the
/// answer rather than on the queueing. A reaction is an `m.annotation` sent like any message, with its echo rendered from the submission at once (DC 12.8).
///
/// ```swift
/// try await actions.markRead(room)
/// if case .event(let event) = await actions.firstUnread(in: room) { timeline.focus(on: event) }
/// ```
nonisolated package struct RoomActions: Sendable {
    /// The account's own user.
    private let user: UserId
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's commands.
    private let commands: any CommandSubmitter
    /// The account's send path.
    private let sends: SendSubmitter
    /// Follows the leaves and declines to the server's answer.
    private let follower: IntentFollower
    /// Removes a refused leave or decline from the room's lane once the window said why.
    private let dismissal: FailedIntentDismissal

    /// The actions of the account of `user`, read through `readers`, submitted through `commands` and `sends`, and
    /// followed through `feed`; a refused leave is removed through `owner`.
    package init(user: UserId, readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter, sends: SendSubmitter, owner: OwnerAccess) {
        self.user = user
        self.readers = readers
        self.commands = commands
        self.sends = sends
        follower = IntentFollower(readers: readers, feed: feed)
        dismissal = FailedIntentDismissal(owner: owner)
    }

    /// Room › Mark as Read: one receipt at the room's newest event.
    package func markRead(_ room: RoomId) async throws(CommandSubmitFailure) {
        let receipt = await receiptKind()
        let mark = MarkRoomReadCommand(room: room, receipt: receipt, evidence: ReadEvidence(userAction: .markRoomRead))
        _ = try await commands.submit(try RoomCommands.command(mark, lane: .independent))
    }

    /// The standing bar's Accept: joins the room the account is invited to, by room ID (a guest's join can carry no
    /// `via` servers, DC 9.10), on the room's lane so it works offline.
    package func accept(_ room: RoomId) async throws(CommandSubmitFailure) {
        _ = try await commands.submit(try RoomCommands.command(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room))))
    }

    /// Room › Leave: leaves the room, and returns once the server answered (or the calling task is cancelled).
    package func leave(_ room: RoomId) async throws(CommandSubmitFailure) -> DepartureEnd {
        try await depart(room)
    }

    /// The standing bar's Decline: rejects the room's invite (a leave, `POST /rooms/{roomId}/leave`), and returns once the
    /// server answered (or the calling task is cancelled).
    package func decline(_ room: RoomId) async throws(CommandSubmitFailure) -> DepartureEnd {
        try await depart(room)
    }

    /// Queues the account's leave of `room` and follows it to the server's answer; a refusal is removed from the room's
    /// lane, since the window says why and the room's later sends must not wait behind it.
    private func depart(_ room: RoomId) async throws(CommandSubmitFailure) -> DepartureEnd {
        let receipt = try await commands.submit(try RoomCommands.command(MembershipCommand(room: room, action: .leave), lane: .serial(.room(room))))
        let intent = IntentID(receipt.id)
        let refusal: DepartureRefusal
        switch await follower.end(of: intent, shownBy: OwnDeparture(room: room, user: user)) {
        case .accepted: return .left
        case .failed(.connection(.refused(.cannotLeaveServerNoticeRoom))): refusal = .serverNoticeRoom
        case .failed(let failure): refusal = .other(failure)
        case .withdrawn, .stoppedWaiting: return .stoppedWaiting
        }
        await dismissal.dismiss(intent)
        return .refused(refusal)
    }

    /// File › New Message: a direct chat with `user` (`sync.openDM`, DC 9.5); returns the creation's intent, which
    /// names the chat once the server made it.
    package func openDirectMessage(with user: UserId) async throws(CommandSubmitFailure) -> IntentID {
        IntentID(try await commands.submit(try RoomCommands.command(OpenDMCommand(user: user), lane: .independent)).id)
    }

    /// Room › React: annotates `event` with `key`.
    package func react(to event: EventId, in room: RoomId, with key: String) async throws(CommandSubmitFailure) {
        let reaction: EventType
        do throws(IdentifierError) {
            reaction = try EventType("m.reaction")
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "m.reaction is not a valid event type")))
        }
        let relation = JSONObject(members: [
            JSONObject.Member(key: "rel_type", value: "m.annotation"), JSONObject.Member(key: "event_id", value: .string(event.rawValue)),
            JSONObject.Member(key: "key", value: .string(key)),
        ])
        let send = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: reaction,
            content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: .object(relation))]), kind: .reaction,
            target: .event(event))
        _ = try await sends.submit(send, origin: .ui)
    }

    /// A row's Delete: redacts `event` of `room` (`sync.redact` on the room's lane, DC 12.7), so a delete made offline is sent once
    /// the account is online again.
    package func redact(_ event: EventId, in room: RoomId) async throws(CommandSubmitFailure) {
        let redaction = RedactCommand(room: room, target: .event(event), reason: .none, transaction: .generate())
        _ = try await commands.submit(try RoomCommands.command(redaction, lane: .serial(.room(room))))
    }

    /// A row's View Source: the event's JSON exactly as the store holds it (the redacted form once redacted, the encrypted
    /// envelope of an encrypted event), or why it cannot be shown.
    package func source(of event: EventId) async -> EventSourceReading {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> EventSourceReading in
                guard case .interned(let reference) = try snapshot.lookup(event), let raw = try snapshot.query(EventSourceQuery.byEvent, Parameters(reference.nid)).first
                else {
                    return .notStored
                }
                return .source(String(decoding: raw, as: UTF8.self))
            }.value
        } catch {
            Log.ui.error("an event's source could not be read: \(String(describing: error), privacy: .public)")
            return .unreadable
        }
    }

    /// Go › Jump to First Unread: the first event of the main timeline after the read-marker line, where the line is
    /// (`FirstUnreadSearch`).
    package func firstUnread(in room: RoomId) async -> FirstUnread {
        await FirstUnreadSearch(user: user, readers: readers).firstUnread(in: room)
    }

    /// The receipt type the account sends: public unless the user chose private.
    private func receiptKind() async -> OwnReceiptKind {
        do {
            let visibility = try await readers.read { snapshot throws(StoreFailure) in try LedgerPreferences.read(in: snapshot).receipts }.value
            switch visibility {
            case .publicReceipt: return .read
            case .privateReceipt: return .readPrivate
            }
        } catch {
            Log.ui.error("the receipt preference could not be read: \(String(describing: error), privacy: .public)")
            return .read
        }
    }
}

/// How the user's leave or declined invite ended.
nonisolated package enum DepartureEnd: Sendable, Equatable {
    /// The server took it: the account is no longer in the room.
    case left
    /// The server refused it; the account is still joined or invited.
    case refused(DepartureRefusal)
    /// It was withdrawn before the server answered, or nobody waits any more; a queued leave still completes by itself.
    case stoppedWaiting
}

/// Which departure the user asked for, which words what the window says of a refusal.
nonisolated package enum Departure: Sendable, Equatable {
    /// Room › Leave or `/leave` in a joined room.
    case leave
    /// The standing bar's Decline of an invite.
    case decline
}

/// Why the server refused a leave or a declined invite.
nonisolated package enum DepartureRefusal: Sendable, Equatable {
    /// `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM`: the server keeps the account in its server notices room (`server_notices.md`).
    case serverNoticeRoom
    /// Any other failure, as the room forms word it.
    case other(RoomAdminFailure)
}

/// What reading an event's source found.
nonisolated package enum EventSourceReading: Sendable, Equatable {
    /// The stored JSON text.
    case source(String)
    /// The store holds no such event (it was evicted or never arrived).
    case notStored
    /// The store cannot be read now.
    case unreadable
}

/// The stored bytes of one event.
nonisolated enum EventSourceQuery: StoreQuery {
    /// By event integer.
    case byEvent

    /// The event.
    typealias Bindings = Parameters<EventNid>
    /// Its stored bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT raw FROM event WHERE event_nid = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
}
