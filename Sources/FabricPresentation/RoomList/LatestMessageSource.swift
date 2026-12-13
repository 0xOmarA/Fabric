package import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricStore
internal import FabricSync

/// How the room preview presents the latest event.
nonisolated package enum LatestMessageSource: Sendable, Hashable {
    /// Any other message, or one the list does not preview as text or media.
    case ordinary
    /// The stored preview is unsafe to display under the current sender checks.
    case refused
    /// A membership change or a call, which the row says as its transcript row does.
    case described(LatestEventLine)
    /// A message that arrived in clear in a room this Mac knows to be encrypted (`ClearArrival`): its preview is prefixed
    /// "Not encrypted", as its row is marked.
    case notEncrypted
    /// The account's own message, which Slack's DMs list prefixes "You:".
    case yours
    /// The author of a regular message in a group DM, where the row title alone cannot identify them.
    case groupMember(UserText)
}

/// Checks the stored preview against the current decryption and reads event types the summary leaves to presentation.
///
/// ```swift
/// let latest = LatestMessageReader(own: device, expected: try ClearArrival.expectedRooms(in: snapshot))   // once per page
/// let source = try latest.source(of: summary, in: room, snapshot: snapshot)
/// ```
nonisolated struct LatestMessageReader {
    /// This device of the account, whose trust decides the authenticity of its own user's messages.
    let own: OwnDevice
    /// The rooms this Mac expects encrypted, read once for the page (`ClearArrival.expectedRooms`).
    let expected: Set<RoomId>

    /// The source of `summary`'s latest event in `room`: read only when the list would preview it as text or media, or
    /// when the summary leaves the event to presentation to describe.
    func source(of summary: RoomSummaryRecord, in room: RoomId, group: Bool = false, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> LatestMessageSource
    {
        switch summary.preview {
        case .text, .media: break
        case .none: return try described(summary, in: room, snapshot: snapshot)
        case .undecryptable, .redacted: return .ordinary
        }
        // Keep the same author and line breaks from the local echo through server confirmation.
        if case .outgoing = summary.latest { return .yours }
        guard case .event(let event) = summary.latest, case .interned(let reference) = try snapshot.lookup(event),
            let row = try snapshot.query(LatestSenderQuery.ofEvent, reference.nid).first
        else {
            return .ordinary
        }
        if row.refusedEdit {
            return .refused
        }
        let senderNid: UserNid
        do {
            senderNid = try UserNid(row.sender)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "event.sender_nid", defect: .outOfRange))
        }
        guard case .interned(let sender) = try snapshot.identifier(of: senderNid) else {
            return .ordinary
        }
        // A request in the clear is told by the msgtype the sender's statement reads along; an encrypted one by the
        // payload the authenticity check reads anyway: no room runs a statement more for it, and only a request's room
        // reads its flow.
        if row.type == "m.room.message", case .request(let to) = VerificationRequestLines.RequestContent(msgtype: row.msgtype, to: row.to) {
            return .described(.verification(try line(of: event, sender: sender, to: to, in: room, snapshot: snapshot)))
        }
        if row.type == "m.room.encrypted" {
            switch try DecryptedPayloadReader().read(reference.nid, in: snapshot) {
            case .decrypted(let decrypted):
                if let contents = try? decrypted.payload.contents(), contents.type.rawValue == "m.room.message",
                    case .request(let to) = VerificationRequestLines.requestTarget(of: contents.content.bytes)
                {
                    return .described(.verification(try line(of: event, sender: sender, to: to, in: room, snapshot: snapshot)))
                }
            case .undecryptable:
                return .refused
            case .noRecord:
                break
            }
        } else {
            let clear = try ClearArrival.room(room, display: summary.encryption, expected: expected, in: snapshot)
            if try clear.marks(reference.nid, type: row.type, stateKey: .absent, relation: .none, in: snapshot) {
                return .notEncrypted
            }
        }
        if sender == own.user { return .yours }
        if group { return .groupMember(try Self.name(of: sender, in: room, snapshot: snapshot)) }
        return .ordinary
    }

    /// What a latest event the summary previews as nothing says (DC 10.3: "one that presentation describes from its
    /// type"), read from its stored form, which a state event and an unencrypted call invite keep in the clear: a
    /// member's join, own leave or invitation of someone else, and a call invite with its media. An encrypted call
    /// invite, another membership (a ban, a knock, a removal) and every other event describe nothing.
    private func described(_ summary: RoomSummaryRecord, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> LatestMessageSource
    {
        guard case .event(let event) = summary.latest, case .interned(let reference) = try snapshot.lookup(event),
            let row = try snapshot.query(LatestEventQuery.ofEvent, reference.nid).first
        else {
            return .ordinary
        }
        let root = try? JSONDocument.parse(row.raw).root
        let content = root?["content"]
        switch (row.type, row.stateKey) {
        case ("m.room.member", .some(let key)):
            guard let member = try? UserId(key), let membership = try? content?["membership"]?.string() else {
                return .ordinary
            }
            let who = try person(member, in: room, snapshot: snapshot)
            switch membership {
            case "join": return .described(.joined(who))
            case "invite" where who != .you: return .described(.invited(who))
            case "leave" where member.rawValue == (try? root?["sender"]?.string()): return .described(.left(who))
            default: return .ordinary
            }
        case ("m.call.invite", .none):
            guard let sender = try? UserId((try? root?["sender"]?.string()) ?? "") else {
                return .ordinary
            }
            let sdp = (try? content?["offer"]?["sdp"]?.string()) ?? ""
            return .described(.callStarted(try person(sender, in: room, snapshot: snapshot), video: sdp.contains("m=video")))
        default:
            return .ordinary
        }
    }

    /// The line of the latest event, an in-room verification request (3.14.7) sent by `sender` to `to`, with its flow's
    /// outcome on this Mac.
    private func line(of event: EventId, sender: UserId, to: UserId?, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> VerificationRequestLine
    {
        let read = try VerificationRequestLines.read(of: event, sender: sender, to: to, own: own, in: snapshot)
        return VerificationRequestLine(direction: read.direction, peer: try Self.name(of: read.peer, in: room, snapshot: snapshot), outcome: read.outcome)
    }

    /// `user` as a preview names them: "You" for the account's own user, otherwise their name in `room`.
    private func person(_ user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewPerson {
        user == own.user ? .you : .named(try Self.name(of: user, in: room, snapshot: snapshot))
    }

    /// `user`'s name in `room`, their user ID while the room names nobody.
    private static func name(of user: UserId, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UserText {
        switch try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
        case .named(let name): name
        case .notNamed: UserText(user.rawValue)
        }
    }
}

/// Reads the sender of one event.
nonisolated enum LatestSenderQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// Sender, type, verification request fields, and whether the stored preview includes a refused edit.
    typealias Row = LatestSenderRow

    /// The latest event and the trust of its effective edit, in the same statement. The edit pointer and
    /// decryption are primary-key probes. A legacy `owner` in sender evidence records a session-owner mismatch.
    /// Pin state 4 is `verifiedThenChanged`. Provenance 2 is this Mac's own outbound session.
    var sql: StaticString {
        """
        SELECT e.sender_nid, e.type, json_extract(CAST(e.raw AS TEXT), '$.content.msgtype'),
               json_extract(CAST(e.raw AS TEXT), '$.content.to'),
               EXISTS (
                 SELECT 1 FROM event_effective AS f
                 LEFT JOIN decrypted_event AS d ON d.event_nid = f.edit_nid
                 LEFT JOIN inbound_megolm AS m ON m.session_id = d.session_id
                 LEFT JOIN identity_pin AS p ON p.user_nid = m.sender_user_nid
                 WHERE f.event_nid = e.event_nid AND f.edit_nid IS NOT NULL
                   AND (json_extract(CAST(d.sender_evidence AS TEXT), '$.owner') IS NOT NULL
                        OR (m.provenance <> 2 AND p.state = 4)
                        OR (d.event_nid IS NULL AND EXISTS (SELECT 1 FROM undecryptable AS u WHERE u.event_nid = f.edit_nid)))
               )
        FROM event AS e WHERE e.event_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads the type, state key and stored bytes of one event, for the latest event the list describes.
nonisolated enum LatestEventQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The event's type, state key and bytes.
    typealias Row = LatestEventRow

    /// The SQL; by primary key.
    var sql: StaticString { "SELECT type, state_key, raw FROM event WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The latest event's sender, type, and a clear message's `msgtype` and `to`.
nonisolated struct LatestSenderRow: SQLRowDecodable {
    /// The sender's integer.
    let sender: Int64
    /// The outer type.
    let type: String
    /// The clear content's `msgtype`, if it has a text one.
    let msgtype: String?
    /// The clear content's `to`, if it has a text one.
    let to: String?

    /// Whether the preview's confirmed edit is unsafe to display.
    let refusedEdit: Bool

    /// Decodes the latest event fields and the edit refusal flag.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sender = try row.int64(0)
        type = try row.text(1)
        msgtype = try row.optionalText(2)
        to = try row.optionalText(3)
        refusedEdit = try row.int64(4) != 0
    }
}

/// One stored event as the list describes it.
nonisolated struct LatestEventRow: SQLRowDecodable {
    /// Its type.
    let type: String
    /// Its state key, for a state event.
    let stateKey: String?
    /// The stored bytes (the redacted form once redacted).
    let raw: [UInt8]

    /// Decodes `type, state_key, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        type = try row.text(0)
        stateKey = try row.optionalText(1)
        raw = try row.blob(2)
    }
}
