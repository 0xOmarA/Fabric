package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// A room's pinned events as DC reads them (DC 9.11; `m.room.pinned_events.yaml`, `server_notices.md`): the current
/// `m.room.pinned_events` list in the event's order, later copies of an entry and entries that are not event IDs
/// dropped (`PinnedEventsContent`, `displayOrder`), each entry with what the store knows of it.
///
/// Every entry is classified by `PinClassifier`, the one classifier the active server notices read too
/// (`ActiveServerNoticesReading`), so the Pinned Messages list and the notices banner can never both show, or both
/// miss, a pin. An entry the store lacks is `unknown` until the caller fetches it by ID (`AccountPins.resolve`); an
/// outcome the event loader remembers for good (404, 403: the user may not see it) makes it `notDisplayable(.notVisible)`.
///
/// ```swift
/// let pins = try PinnedEventsReading(plaintext: DecryptedRelationPlaintext()).pins(of: room, in: snapshot)
/// list.show(pins.ordinary)          // never the notices room's active notices
/// fetch(pins.unknown)
/// ```
package struct PinnedEventsReading: Sendable {
    /// The decrypted content of encrypted pins.
    private let classifier: PinClassifier

    /// A read whose encrypted pins are read through `plaintext`.
    package init(plaintext: any RelationPlaintextSource) {
        classifier = PinClassifier(plaintext: plaintext)
    }

    /// The pins of `room` now; a room the store does not know, or without a valid `m.room.pinned_events`, has none.
    package func pins(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomPins {
        guard case .interned(let roomNid) = try snapshot.lookup(room) else {
            return RoomPins(room: room, entries: [])
        }
        let content = try RoomSettingsReading.stateContent(room: roomNid, type: StateTypes.pinnedEvents, stateKey: "", in: snapshot)
        let noticesRoom = try ServerNoticeRoom.of(roomNid, in: snapshot)
        var entries: [PinnedEntry] = []
        let pinned = content.flatMap { try? PinnedEventsContent(json: $0) }?.displayOrder ?? []
        for event in pinned {
            entries.append(PinnedEntry(event: event, standing: try classifier.standing(of: event, in: room, roomNid: roomNid, noticesRoom: noticesRoom, snapshot)))
        }
        return RoomPins(room: room, entries: entries)
    }

    /// The events `room`'s current `m.room.pinned_events` names, in its display order, without classifying them: what a
    /// timeline row reads to say whether its event is pinned (DESIGN.md 3.8.5, Pin or Unpin). None without a valid list.
    package static func pinnedEvents(of room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [EventId] {
        let content = try RoomSettingsReading.stateContent(room: room, type: StateTypes.pinnedEvents, stateKey: "", in: snapshot)
        return content.flatMap { try? PinnedEventsContent(json: $0) }?.displayOrder ?? []
    }

    /// Who sent `room`'s current `m.room.pinned_events`, the last person to change the pins, whose name a pinned row's
    /// "Pinned by" line shows; nil without the event or a readable sender.
    package static func pinner(of room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UserId? {
        guard let row = try snapshot.query(StateContentQuery.byKey, Parameters(room, StateTypes.pinnedEvents, "")).first,
            let document = try? RawJSON(bytes: row.raw).document(), let text = try? document.root["sender"]?.string()
        else {
            return nil
        }
        return try? UserId(text)
    }

    /// Whether `user` may pin and unpin in `room`: DC 9.7's answer for the state event `m.room.pinned_events` (effective
    /// power at least the level `RoomPowerLevels.requiredLevel(toSend:as: .state)` gives it, and a joined account).
    /// `unknown` while the room's power levels are not loaded, so a surface keeps the action and the server decides.
    package static func mayEditPins(as user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CapabilityVerdict {
        mayEditPins(with: try RoomFacts(account: user).capabilities(of: room, in: snapshot))
    }

    /// The same answer from a room's capabilities already read (a timeline row's Pin or Unpin, DESIGN.md 3.8.5).
    package static func mayEditPins(with capabilities: RoomCapabilities) -> CapabilityVerdict {
        guard let type = try? EventType(StateTypes.pinnedEvents) else {
            return .unknown(.power(.notYetLoaded))
        }
        return capabilities.sendState(type, stateKey: "")
    }
}

/// The state type of the pinned list.
extension StateTypes {
    /// `m.room.pinned_events`.
    static let pinnedEvents = "m.room.pinned_events"
}

/// One room's pinned list, read at one snapshot.
package struct RoomPins: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Every entry, in the event's order.
    package let entries: [PinnedEntry]

    /// The entries the normal Pinned Messages list shows: every entry but the active server notices, which the notices
    /// room shows through its own banner (`server_notices.md`). Entries that are not displayable stay, so the surface
    /// can say why or leave them out.
    package var ordinary: [PinnedEntry] {
        entries.filter { entry in
            if case .activeNotice = entry.standing { false } else { true }
        }
    }

    /// The active server notices among the entries, in pin order.
    package var activeNotices: [ActiveServerNotice] {
        entries.compactMap { entry in
            if case .activeNotice(let notice) = entry.standing { notice } else { nil }
        }
    }

    /// The entries the store lacks, which the caller fetches by ID.
    package var unknown: [EventId] {
        entries.compactMap { entry in
            if case .unknown = entry.standing { entry.event } else { nil }
        }
    }

    /// The IDs of the active server notices, which the normal pinned list leaves out in the notices room.
    package var activeNoticeEvents: Set<EventId> {
        Set(activeNotices.map(\.event))
    }
}

/// One entry of a pinned list.
package struct PinnedEntry: Sendable, Equatable {
    /// The pinned event.
    package let event: EventId
    /// What the store knows of it.
    package let standing: PinStanding
}

/// What the store knows of a pinned event.
package enum PinStanding: Sendable, Equatable {
    /// Stored and displayable as an ordinary pin.
    case local(StoredPin)
    /// Not stored and never fetched for good: the caller fetches it by ID.
    case unknown
    /// Not shown in a pinned list, for this reason.
    case notDisplayable(PinUndisplayable)
    /// An active server notice of the server-notices room: shown by the notices surface, never as an ordinary pin.
    case activeNotice(ActiveServerNotice)
}

/// A stored ordinary pin: what a list row shows before it reads the event itself.
package struct StoredPin: Sendable, Equatable {
    /// The sender.
    package let sender: UserId
    /// Its `origin_server_ts` in milliseconds.
    package let originServerTimestamp: Int64

    /// A stored pin.
    package init(sender: UserId, originServerTimestamp: Int64) {
        self.sender = sender
        self.originServerTimestamp = originServerTimestamp
    }
}

/// Why a pinned event is not displayable (`m.room.pinned_events.yaml`: "clients are responsible for determining if a
/// particular event in the pinned list is displayable").
package enum PinUndisplayable: Sendable, Equatable {
    /// Its content was redacted.
    case redacted
    /// A state event, which has no message to show.
    case stateEvent
    /// An `m.server_notice` message outside the server-notices room, which clients ignore (DC 9.9).
    case ignoredServerNotice
    /// An `m.server_notice` message of the notices room whose notice members do not decode.
    case malformedServerNotice
    /// The server refused it (403) or does not have it (404): the user may not see it.
    case notVisible
}

/// An active server notice (`server_notices.md`; `m.room.message$m.server_notice.yaml`): a pinned `m.server_notice`
/// message of the room tagged `m.server_notice`.
package struct ActiveServerNotice: Sendable, Equatable {
    /// The server-notices room.
    package let room: RoomId
    /// The notice event.
    package let event: EventId
    /// Its `body`, the text to show (user text, never logged).
    package let body: UserText
    /// Its `server_notice_type`.
    package let noticeType: ServerNoticeType
    /// Its `admin_contact`, when given.
    package let adminContact: String?
    /// Its `limit_type`, when given.
    package let limitType: UsageLimitType?
    /// Its `origin_server_ts` in milliseconds, by which the notices card picks the newest (DESIGN.md 3.20.5).
    package let originServerTimestamp: Int64

    /// A notice from its members.
    package init(
        room: RoomId, event: EventId, body: UserText, noticeType: ServerNoticeType, adminContact: String?, limitType: UsageLimitType?,
        originServerTimestamp: Int64
    ) {
        self.room = room
        self.event = event
        self.body = body
        self.noticeType = noticeType
        self.adminContact = adminContact
        self.limitType = limitType
        self.originServerTimestamp = originServerTimestamp
    }
}

/// The one classification of a pinned event (DC 9.11), shared by the pinned list and the active server notices: the
/// stored event, decrypted when encrypted and read through its winning edit, against the room's server-notices status
/// (`ServerNoticeRoom`, DC 9.9).
struct PinClassifier: Sendable {
    /// The decrypted content of encrypted events.
    let plaintext: any RelationPlaintextSource

    /// The standing of `event`, pinned in `room` (`roomNid`) whose status is `noticesRoom`.
    func standing(
        of event: EventId, in room: RoomId, roomNid: RoomNid, noticesRoom: ServerNoticeRoom, _ snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> PinStanding {
        guard case .interned(let reference) = try snapshot.lookup(event), reference.container == roomNid,
            let stored = try snapshot.query(RelationEventQuery.byNid, reference.nid).first
        else {
            return try Self.remembered(event, in: room, snapshot)
        }
        guard case .none = stored.redaction else {
            return .notDisplayable(.redacted)
        }
        guard case .message = stored.category else {
            return .notDisplayable(.stateEvent)
        }
        let payload = try readable(stored, snapshot)
        guard payload.type == "m.room.message", (try? payload.content?["msgtype"]?.string()) == ServerNoticeRule.messageType else {
            return .local(try storedPin(stored, snapshot))
        }
        guard case .tagged = noticesRoom else {
            return .notDisplayable(.ignoredServerNotice)
        }
        guard let content = payload.content, let message = try? RoomMessageContent(json: content), case .serverNotice(let notice) = message.kind
        else {
            return .notDisplayable(.malformedServerNotice)
        }
        return .activeNotice(
            ActiveServerNotice(
                room: room, event: event, body: UserText(message.body), noticeType: notice.noticeType, adminContact: notice.adminContact,
                limitType: notice.limitType, originServerTimestamp: stored.originTimestamp))
    }

    /// The standing of an event the store lacks: what the event loader remembered of it, else unknown.
    private static func remembered(_ event: EventId, in room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PinStanding {
        switch try KnownFetch.read(event, in: room, snapshot) {
        case .remembered(.notFound), .remembered(.forbidden): .notDisplayable(.notVisible)
        case .remembered(.failing), .unknown, .stored: .unknown
        }
    }

    /// The type and content an event shows: its decrypted payload when encrypted (an undecrypted one reads as the
    /// encrypted envelope, an ordinary pin until its key arrives), the `m.new_content` of its winning edit when edited.
    private func readable(_ event: RelationEvent, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PinPayload {
        let original = try payload(of: event, snapshot)
        guard let effective = try snapshot.query(StoredEffectiveQuery.ofEvent, event.nid).first, let edit = effective.edit,
            let editEvent = try snapshot.query(RelationEventQuery.byNid, edit).first,
            let replacement = try payload(of: editEvent, snapshot).content?["m.new_content"], replacement.kind == .object
        else {
            return original
        }
        return PinPayload(type: original.type, content: replacement)
    }

    /// The readable type and content of one stored event.
    private func payload(of event: RelationEvent, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PinPayload {
        guard event.isEncrypted else {
            return PinPayload(type: event.type, content: event.content.view)
        }
        switch try snapshot.plaintext(of: event.nid, from: plaintext) {
        case .decrypted(let decrypted): return PinPayload(type: decrypted.type, content: try? decrypted.content.document().root)
        case .notDecrypted: return PinPayload(type: event.type, content: nil)
        }
    }

    /// The row facts of an ordinary stored pin.
    private func storedPin(_ event: RelationEvent, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StoredPin {
        guard case .interned(let sender) = try snapshot.identifier(of: event.sender) else {
            throw .corruptRow(RowLocation(module: .sync, column: "event.sender_nid", defect: .outOfRange))
        }
        return StoredPin(sender: sender, originServerTimestamp: event.originTimestamp)
    }
}

/// The type and content an event shows.
private struct PinPayload {
    /// The (decrypted) event type.
    let type: String
    /// The content, nil when it cannot be read.
    let content: JSONView?
}
