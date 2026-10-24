package import FabricCore
internal import FabricJSON
internal import FabricNotify
internal import FabricProtocol
package import FabricStore
package import FabricSync
package import FabricWork
internal import os

/// The Room menu's commands on one account (ES 1.8.8): Mark as Read, Leave and React, File › New Message, a timeline row's Delete,
/// recorded as commands in the account's inbox through whichever process owns it (backbone 3.4), and the reads of where Jump to First
/// Unread goes and of a row's View Source.
///
/// Mark as Read is an explicit user action, so it carries `ReadEvidence(userAction: .markRoomRead)` (PN 1.11.3,
/// lint L12: this file is on the read-evidence allowlist) with the receipt type the user chose for the account
/// (`notify_prefs`, public unless set private). Leave is queued on the room's lane, so it works offline (DC 9.2). A
/// reaction is an `m.annotation` sent like any message, with its echo rendered from the submission at once (DC 12.8).
///
/// ```swift
/// try await actions.markRead(room)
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

    /// The actions of the account of `user`, read through `readers`, submitted through `commands` and `sends`.
    package init(user: UserId, readers: ReaderPool, commands: any CommandSubmitter, sends: SendSubmitter) {
        self.user = user
        self.readers = readers
        self.commands = commands
        self.sends = sends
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

    /// Room › Leave: leaves the room, or rejects its invite.
    package func leave(_ room: RoomId) async throws(CommandSubmitFailure) {
        _ = try await commands.submit(try RoomCommands.command(MembershipCommand(room: room, action: .leave), lane: .serial(.room(room))))
    }

    /// File › New Message: a direct chat with `user` (`sync.openDM`, DC 9.5); returns the creation's intent, which
    /// names the chat once the server made it.
    package func openDirectMessage(with user: UserId) async throws(CommandSubmitFailure) -> IntentID {
        IntentID(try await commands.submit(try RoomCommands.command(OpenDMCommand(user: user), lane: .independent)).id)
    }

    /// Conversation › Pin: tags the room `m.favourite`, first taking `m.lowpriority` off a Low Priority conversation, so a
    /// later Unpin returns it to the main list, not to Low Priority (DESIGN.md 3.29). Each tag edit is its own
    /// `PUT` or `DELETE /user/{userId}/rooms/{roomId}/tags/{tag}` (`tags.yaml`), queued on the room's tags lane in order,
    /// so it works offline.
    package func pin(_ room: RoomId) async throws(CommandSubmitFailure) {
        let tags = await storedTags(of: room)
        if tags.contains(.lowPriority) {
            try await editTags(of: room, .remove(.lowPriority))
        }
        try await editTags(of: room, .add(.favourite, nil))
    }

    /// Conversation › Unpin: takes `m.favourite` off the room.
    package func unpin(_ room: RoomId) async throws(CommandSubmitFailure) {
        try await editTags(of: room, .remove(.favourite))
    }

    /// Conversation › Move to Low Priority: tags the room `m.lowpriority`, first taking `m.favourite` off a pinned
    /// conversation, because favourites take precedence in the list (DC 10.5).
    package func moveToLowPriority(_ room: RoomId) async throws(CommandSubmitFailure) {
        let tags = await storedTags(of: room)
        if tags.contains(.favourite) {
            try await editTags(of: room, .remove(.favourite))
        }
        try await editTags(of: room, .add(.lowPriority, nil))
    }

    /// Conversation › Remove from Low Priority: takes `m.lowpriority` off the room.
    package func removeFromLowPriority(_ room: RoomId) async throws(CommandSubmitFailure) {
        try await editTags(of: room, .remove(.lowPriority))
    }

    /// The room's stored tags; none when they cannot be read (the edit then only adds or removes its own tag).
    package func storedTags(of room: RoomId) async -> StoredRoomTags {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try ConversationMenuReads.tags(of: room, in: snapshot) }.value
        } catch {
            Log.ui.error("a room's tags could not be read: \(String(describing: error), privacy: .public)")
            return StoredRoomTags(names: [])
        }
    }

    /// Records one tag edit of `room` (`sync.sharedDocumentEdit` over `.roomTags`, DC 13.3) on the room's tags lane.
    private func editTags(of room: RoomId, _ patch: TagPatch) async throws(CommandSubmitFailure) {
        let keyed: KeyedDocumentEdit
        do {
            keyed = try KeyedDocumentEdit(.roomTags(room, patch))
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "a room tag edit has no document key")))
        }
        _ = try await commands.submit(try RoomCommands.command(EditSharedDocumentCommand(keyed), lane: keyed.lane))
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
