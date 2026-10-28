internal import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricNotify
package import FabricPresentation
internal import FabricProtocol
package import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// The Room menu's commands on one account (ES 1.8.8): Mark as Read, Mark as Unread, Pin and Unpin, Move to and
/// Remove from Low Priority, Leave and React, File › New Message, a timeline row's Delete, recorded as commands in the
/// account's inbox through whichever process owns it (backbone 3.4), and the reads of where Jump to First Unread goes
/// and of a row's View Source.
///
/// Mark as Read is an explicit user action, so it carries `ReadEvidence(userAction: .markRoomRead)` (PN 1.11.3,
/// lint L12: this file is on the read-evidence allowlist) with the receipt type the user chose for the account
/// (`notify_prefs`, public unless set private). Leave and Decline are queued on the room's lane, so they work offline
/// (DC 9.2), and are followed until the server answered them: left, or refused with the server's code
/// (`M_CANNOT_LEAVE_SERVER_NOTICE_ROOM` for the server notices room, `server_notices.md`), so the window acts on the
/// answer rather than on the queueing. A reaction is an `m.annotation` sent like any message, with its echo rendered from the submission at once (DC 12.8).
///
/// Reactions go through one headless place (`event_annotations.md`): the key is qualified with the emoji presentation
/// selector (`ReactionKey.outgoing`), `toggleReaction` takes a reaction the user already gave with that key back (a
/// confirmed one is redacted, one still on its way is withdrawn and never reaches the server) and otherwise adds it, and
/// `react` adds only a key the user has not given, so Fabric never sends a second annotation with one key ("Avoiding
/// duplicate annotations"). Whether the user gave a key is read in one snapshot of the store together with this
/// process's submissions and the inbox (`EchoSource`), so a second click before the first reaction was imported still
/// sees it. A reaction whose redaction is on its way counts as taken back.
///
/// An unsent message ([S12], `instant_messaging.md` 143 to 147) is sent again with `retryOutgoing` (Try Again) or
/// dropped with `discardOutgoing` (Delete Message), each naming the row's `TransactionId`.
///
/// Mark as Unread sets the room's `m.marked_unread` room account data to `{"unread": true}` (spec `read_markers.md`,
/// "Unread markers": clients update the marker by modifying that event and SHOULD NOT change `m.fully_read`), so it
/// sends no receipt and leaves the read position where it is; opening the room clears it again (DC 11.3). It is plain
/// room account data, so it works on every server and for a guest, whose flag DC 9.10 keeps on the Mac.
///
/// Pin, Unpin, Move to Low Priority and Remove from Low Priority edit the room's `m.tag` through the per-tag
/// endpoints (spec `tags.md`; `PUT` and `DELETE /user/{userId}/rooms/{roomId}/tags/{tag}`), each as a shared-document
/// edit on the room's tag lane (DC 13.2), so they queue offline and reach the server in the order given. Pin writes
/// `m.favourite` with the `order` `PinOrder` chose (inside [0, 1], `tag.yaml`); because the room list takes favourites
/// before low priority (DC 10.5), Pin first removes `m.lowpriority` and Move to Low Priority first removes
/// `m.favourite`, or the room would stay where it was and the action would seem to do nothing. The removal is queued
/// whether or not the store shows the tag: the store learns a tag only from the server's echo, so a Pin made right
/// after a Move to Low Priority could read a copy without `m.lowpriority` yet; the edit itself reads the server's copy
/// first and sends no request for a tag that is not there (DC 13.2). Guests cannot tag rooms (ES 1.4.7): W14.3's
/// Conversation menu and W14.4's sidebar leave these four out through `AccountCapabilities.tagRoom`
/// (40-edge-and-surface.md, the guest table), so this type does not ask.
///
/// ```swift
/// try await actions.markRead(room)
/// try await actions.pin(room, order: placed)
/// if case .event(let event) = await actions.firstUnread(in: room) { timeline.focus(on: event) }
/// ```
nonisolated package struct RoomActions: Sendable {
    /// The most rows Jump to First Unread walks back before it settles for the oldest it reached.
    package static let firstUnreadReach = 10_000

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
    /// The account's outgoing items not yet in the store (this process's submissions, the inbox) with the store's rows.
    private let echoes: any EchoSource

    /// The actions of the account of `user`, read through `readers` and `echoes`, submitted through `commands` and
    /// `sends`, and followed through `feed`; a refused leave is removed through `owner`.
    package init(
        user: UserId, readers: ReaderPool, echoes: any EchoSource, feed: ChangeFeed, commands: any CommandSubmitter, sends: SendSubmitter,
        owner: OwnerAccess
    ) {
        self.user = user
        self.readers = readers
        self.echoes = echoes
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

    /// Room › Mark as Unread: sets the room's `m.marked_unread` flag (`sync.setMarkedUnread`, DC 11.5) on an
    /// independent lane, as the reset on opening is; no receipt and no `m.fully_read` move (`read_markers.md`).
    package func markUnread(_ room: RoomId) async throws(CommandSubmitFailure) {
        _ = try await commands.submit(try RoomCommands.command(SetMarkedUnreadCommand(room: room, flag: .yes), lane: .independent))
    }

    /// Pin: tags the room `m.favourite` at `order`, first removing `m.lowpriority` (a no-op where the room has none),
    /// so a Low Priority room leaves Low Priority and Unpin later returns it to the main list.
    package func pin(_ room: RoomId, order: TagOrder) async throws(CommandSubmitFailure) {
        try await edit(room, [.remove(.lowPriority), .add(.favourite, order)])
    }

    /// Unpin: removes `m.favourite`.
    package func unpin(_ room: RoomId) async throws(CommandSubmitFailure) {
        try await edit(room, [.remove(.favourite)])
    }

    /// Move to Low Priority: tags the room `m.lowpriority` without an order, first removing `m.favourite` (a no-op
    /// where the room has none), because favourites take precedence in the list's sections (DC 10.5).
    package func moveToLowPriority(_ room: RoomId) async throws(CommandSubmitFailure) {
        try await edit(room, [.remove(.favourite), .add(.lowPriority, nil)])
    }

    /// Remove from Low Priority: removes `m.lowpriority`.
    package func removeFromLowPriority(_ room: RoomId) async throws(CommandSubmitFailure) {
        try await edit(room, [.remove(.lowPriority)])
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

    /// Room › React: annotates `event` with `key` (qualified with the emoji presentation selector), unless the account
    /// already reacted to it with that key, confirmed or on its way, in which case nothing is sent.
    package func react(to event: EventId, in room: RoomId, with key: String) async throws(CommandSubmitFailure) {
        let qualified = ReactionKey.outgoing(key)
        guard case .none = try await ownReaction(on: event, in: room, key: qualified) else {
            return
        }
        try await annotate(event, in: room, key: qualified)
    }

    /// A reaction pill's click, the picker's choice and Room › React: takes back the account's reaction to `event` with
    /// `key` when it has one (a confirmed annotation is redacted on the room's lane; one still on its way is withdrawn
    /// with a redaction of the pending item, which cancels it while no bytes are frozen and otherwise redacts it once
    /// sent), and adds it otherwise. Never a second annotation with one key.
    package func toggleReaction(on event: EventId, in room: RoomId, key: String) async throws(CommandSubmitFailure) {
        let qualified = ReactionKey.outgoing(key)
        switch try await ownReaction(on: event, in: room, key: qualified) {
        case .none: try await annotate(event, in: room, key: qualified)
        case .confirmed(let annotation): try await submitRedaction(of: .event(annotation), in: room)
        case .outgoing(let transaction): try await submitRedaction(of: .pending(transaction), in: room)
        }
    }

    /// Takes back the reaction a pill shows as the account's: redacts its annotation, or withdraws the item on its way.
    package func removeReaction(_ own: OwnReactionMark, in room: RoomId) async throws(CommandSubmitFailure) {
        switch own {
        case .none: return
        case .reacted(let annotation): try await submitRedaction(of: .event(annotation), in: room)
        case .sending(let transaction): try await submitRedaction(of: .pending(transaction), in: room)
        }
    }

    /// Try Again on an unsent message ([S12]): its failed or parked send runs again with its attempts reset and the same
    /// transaction ID and bytes (`sync.retryOutgoing`, C54), and the row shows "Sending…".
    package func retryOutgoing(_ item: TransactionId, in room: RoomId) async throws(CommandSubmitFailure) {
        _ = try await commands.submit(try RoomCommands.command(RetryOutgoingCommand(room: room, item: item), lane: .independent))
    }

    /// Delete Message on an unsent message ([S12]): the item and its echo go (`sync.cancelOutgoing`, DC 12.7), and the room's
    /// later items move up; it also dismisses a refused redaction (CR-W14-20). An item whose bytes may have reached the
    /// server is left for a redaction.
    package func discardOutgoing(_ item: TransactionId, in room: RoomId) async throws(CommandSubmitFailure) {
        _ = try await commands.submit(try RoomCommands.command(CancelOutgoingCommand(room: room, item: item), lane: .independent))
    }

    /// The account's reaction to `event` with the grouping key of `key`, read in one snapshot: the store's group (a
    /// confirmed annotation whose redaction is on its way counts as none), else an outgoing reaction with that key among
    /// this process's submissions, the inbox and the store's rows.
    private func ownReaction(on event: EventId, in room: RoomId, key: String) async throws(CommandSubmitFailure) -> OwnReaction {
        let grouping = ReactionKey.grouping(key)
        let user = user
        let stored: OwnReaction
        do {
            stored = try await readers.read { snapshot throws(StoreFailure) -> OwnReaction in
                guard let group = try RelationsRead.reactions(on: event, in: snapshot).first(where: { $0.groupKey == grouping }) else {
                    return .none
                }
                if case .confirmed(let annotation) = group.own,
                    try OutgoingRedactions.pending(in: room, account: user, in: snapshot)[annotation] != nil
                {
                    return .none
                }
                return group.own
            }.value
        } catch {
            throw .storage(error)
        }
        guard case .none = stored else {
            return stored
        }
        let items: [OutgoingItem]
        do {
            items = try await echoes.echoes(in: room)
        } catch {
            throw .storage(error)
        }
        let pending = items.first { item in
            item.kind == .reaction && item.target == .event(event)
                && ReactionKey.key(ofReaction: item.content).map(ReactionKey.grouping) == grouping
        }
        return pending.map { .outgoing($0.transaction) } ?? .none
    }

    /// Sends the `m.annotation` of `event` with `key` as it is.
    private func annotate(_ event: EventId, in room: RoomId, key: String) async throws(CommandSubmitFailure) {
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

    /// Queues the redaction of `target` on the room's lane without a reason.
    private func submitRedaction(of target: SendTarget, in room: RoomId) async throws(CommandSubmitFailure) {
        let redaction = RedactCommand(room: room, target: target, reason: .none, transaction: .generate())
        _ = try await commands.submit(try RoomCommands.command(redaction, lane: .serial(.room(room))))
    }

    /// A row's Delete, or a moderator's removal of another member's message: redacts `event` of `room` with `reason`, which
    /// the redaction carries as its `reason` (`sync.redact` on the room's lane, DC 12.7; `redaction.yaml`), so a delete made
    /// offline is sent once the account is online again.
    package func redact(_ event: EventId, in room: RoomId, reason: StatedReason) async throws(CommandSubmitFailure) {
        let redaction = RedactCommand(room: room, target: .event(event), reason: reason, transaction: .generate())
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

    /// Go › Jump to First Unread: the first event of the main timeline after the user's read position, walking back
    /// from the live end page by page (at most `firstUnreadReach` rows, then the oldest reached).
    package func firstUnread(in room: RoomId) async -> FirstUnread {
        let position: ReadPositionResult
        do {
            position = try await readers.read { snapshot throws(StoreFailure) -> ReadPositionResult in
                guard case .interned(let nid) = try snapshot.lookup(room) else {
                    return .beforeEverything
                }
                return try ReadPosition.effective(room: nid, scope: .main, account: user, in: snapshot)
            }.value
        } catch {
            Log.ui.error("the read position could not be read: \(String(describing: error), privacy: .public)")
            return .none
        }
        let windows = TimelineWindows(reader: RepositoryReader(readers: readers, area: .timeline, migrations: .empty))
        var walked: [TimelineRow] = []
        var request: WindowRequest
        do {
            request = .latest(try WindowRows(TimelineWindow.maximumRows))
        } catch {
            return .none
        }
        while walked.count < Self.firstUnreadReach {
            let page: [TimelineRow]
            do {
                guard case .window(let window) = try await windows.window(room: room, request).value else {
                    break
                }
                page = window.items
            } catch {
                Log.ui.error("the timeline could not be read for its first unread event: \(String(describing: error), privacy: .public)")
                return .none
            }
            walked = page + walked
            guard let oldest = page.first, Self.reachesBack(page, to: position) == .stillAfter else {
                break
            }
            do {
                request = .before(oldest.cursor, try WindowRows(TimelineWindow.maximumRows))
            } catch {
                break
            }
        }
        return Self.firstEvent(of: walked, after: position)
    }

    /// Submits `patches` of `room`'s tags in order, each on the tag document's lane.
    private func edit(_ room: RoomId, _ patches: [TagPatch]) async throws(CommandSubmitFailure) {
        for patch in patches {
            let keyed: KeyedDocumentEdit
            do throws(IdentifierError) {
                keyed = try KeyedDocumentEdit(.roomTags(room, patch))
            } catch {
                throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "a room tag edit has no document key")))
            }
            _ = try await commands.submit(try RoomCommands.command(EditSharedDocumentCommand(keyed), lane: keyed.lane))
        }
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

    /// Whether `page`, the oldest rows walked so far, reaches back to `position`.
    private static func reachesBack(_ page: [TimelineRow], to position: ReadPositionResult) -> WalkReach {
        guard case .at(let read) = position, let oldest = page.first else {
            return .stillAfter
        }
        return oldest.cursor.order <= read.key ? .reached : .stillAfter
    }

    /// The first event row of `rows` after `position`, or the oldest event when all of them are after it.
    private static func firstEvent(of rows: [TimelineRow], after position: ReadPositionResult) -> FirstUnread {
        let unread = rows.filter { row in
            guard case .event = row.content else {
                return false
            }
            guard case .at(let read) = position else {
                return true
            }
            return row.cursor.order > read.key
        }
        guard let first = unread.first, case .event(let event) = first.content else {
            return .none
        }
        return .event(event.id)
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

/// Where Jump to First Unread goes.
nonisolated package enum FirstUnread: Sendable, Equatable {
    /// This event.
    case event(EventId)
    /// Nothing is unread, or the timeline cannot be read.
    case none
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

/// Whether a walk back reached the read position.
nonisolated private enum WalkReach: Equatable {
    /// The oldest row walked is at or before it.
    case reached
    /// Every row walked is after it.
    case stillAfter
}
