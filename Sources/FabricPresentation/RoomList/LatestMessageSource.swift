package import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricSync

/// Checks the stored preview against the current decryption and reads event types the summary leaves to presentation.
///
/// ```swift
/// let latest = LatestMessageReader(own: device, expected: try ClearArrival.expectedRooms(in: snapshot))   // once per page
/// let preview = try latest.preview(of: summary, in: room, snapshot: snapshot)
/// ```
nonisolated struct LatestMessageReader {
    /// This device of the account, whose trust decides the authenticity of its own user's messages.
    let own: OwnDevice
    /// The rooms this Mac expects encrypted, read once for the page (`ClearArrival.expectedRooms`).
    let expected: Set<RoomId>

    /// Name an attachment only on the DMs page, where the preview is actually visible.
    /// This never changes the stored summary or another consumer of it.
    func preview(
        of summary: RoomSummaryRecord, in room: RoomId, group: Bool = false, namesFiles: Bool = false, snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> RoomPreview {
        var detail: ClearPreview
        switch summary.preview {
        case .text(let text): detail = .text(text)
        case .media: detail = .media
        case .undecryptable: return .undecryptable
        case .redacted: return .redacted
        case .none:
            if case .outgoing(let transaction) = summary.latest { return .outgoing(transaction) }
            return try described(summary, in: room, snapshot: snapshot)
        }
        if case .outgoing = summary.latest { return .yours(detail) }
        guard case .event(let event) = summary.latest, case .interned(let reference) = try snapshot.lookup(event),
            let row = try snapshot.query(latestSenderQuery, reference.nid).first
        else {
            return detail.standalone
        }
        if row.refusedEdit {
            return .undecryptable
        }
        let senderNid: UserNid
        do {
            senderNid = try UserNid(row.sender)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "event.sender_nid", defect: .outOfRange))
        }
        guard case .interned(let sender) = try snapshot.identifier(of: senderNid) else {
            return detail.standalone
        }
        // A request in the clear is told by the msgtype the sender's statement reads along; an encrypted one by the
        // payload the authenticity check reads anyway: no room runs a statement more for it, and only a request's room
        // reads its flow.
        if row.type == "m.room.message", case .request(let to) = VerificationRequestLines.RequestContent(msgtype: row.msgtype, to: row.to) {
            return .event(.verification(try line(of: event, sender: sender, to: to, in: room, snapshot: snapshot)))
        }
        var clearContent: JSONView?
        if row.type == "m.room.encrypted" {
            switch try DecryptedPayloadReader().read(reference.nid, in: snapshot) {
            case .decrypted(let decrypted):
                if let contents = try? decrypted.payload.contents(), contents.type.rawValue == "m.room.message" {
                    clearContent = try? contents.content.document().root
                    if case .request(let to) = VerificationRequestLines.requestTarget(of: clearContent) {
                        return .event(.verification(try line(of: event, sender: sender, to: to, in: room, snapshot: snapshot)))
                    }
                }
            case .undecryptable:
                return .undecryptable
            case .noRecord:
                break
            }
        } else {
            let clear = try ClearArrival.room(room, display: summary.encryption, expected: expected, in: snapshot)
            if try clear.marks(reference.nid, type: row.type, stateKey: .absent, relation: .none, in: snapshot) {
                return .notEncrypted(detail)
            }
        }
        if namesFiles, case .media = detail,
            let attachment = try snapshot.query(attachmentQuery, reference.nid).first,
            let data = clearContent ?? (try? JSONDocument.parse(attachment.raw).root["content"]),
            let message = try? RoomMessageContent(json: data) {
            // Use the same safe leaf name as the file card. Never reveal a
            // superseded name, a path, or an unchecked encrypted payload.
            switch message.kind {
            case .image(let media), .video(let media), .file(let media):
                detail = .file(media.fileName(body: message.body))
            default: break
            }
        }
        if sender == own.user { return .yours(detail) }
        if group { return .groupMessage(sender: try Self.name(of: sender, in: room, snapshot: snapshot), detail) }
        return detail.standalone
    }

    /// What a latest event the summary previews as nothing says (DC 10.3: "one that presentation describes from its
    /// type"), read from its stored form, which a state event and an unencrypted call invite keep in the clear: a
    /// member's join, own leave or invitation of someone else, and a call invite with its media. An encrypted call
    /// invite, another membership (a ban, a knock, a removal) and every other event describe nothing.
    private func described(_ summary: RoomSummaryRecord, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> RoomPreview
    {
        guard case .event(let event) = summary.latest, case .interned(let reference) = try snapshot.lookup(event),
            let row = try snapshot.query(latestEventQuery, reference.nid).first
        else {
            return .none
        }
        let root = try? JSONDocument.parse(row.raw).root
        let content = root?["content"]
        switch (row.type, row.stateKey) {
        case ("m.room.member", .some(let key)):
            guard let member = try? UserId(key), let membership = try? content?["membership"]?.string() else {
                return .none
            }
            let who = try person(member, in: room, snapshot: snapshot)
            switch membership {
            case "join": return .event(.joined(who))
            case "invite" where who != .you: return .event(.invited(who))
            case "leave" where member.rawValue == (try? root?["sender"]?.string()): return .event(.left(who))
            default: return .none
            }
        case ("m.call.invite", .none):
            guard let sender = try? UserId((try? root?["sender"]?.string()) ?? "") else {
                return .none
            }
            let sdp = (try? content?["offer"]?["sdp"]?.string()) ?? ""
            return .event(.callStarted(try person(sender, in: room, snapshot: snapshot), video: sdp.contains("m=video")))
        default:
            return .none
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

/// An ordinary inbound message has no author prefix.
nonisolated private extension ClearPreview {
    var standalone: RoomPreview {
        switch self {
        case .text(let text): .text(text)
        case .file(let name): .file(name)
        case .media: .media
        }
    }
}

/// Read only a current attachment, by primary key, after the usual preview checks.
/// An encrypted file uses only the payload already checked by DecryptedPayloadReader.
nonisolated private let attachmentQuery: some StoreQuery<EventNid, LatestEventRow> = SyncModule.query(
    """
    SELECT type, state_key, CASE WHEN type = 'm.room.message' THEN raw ELSE x'' END
    FROM event WHERE event_nid = ?1 AND state_key IS NULL AND type IN ('m.room.message', 'm.room.encrypted')
      AND NOT EXISTS (SELECT 1 FROM event_effective WHERE event_nid = ?1 AND edit_nid IS NOT NULL)
    """
)

/// Reads the sender of one event.
/// Binds the event.
/// Sender, type, verification request fields, and whether the stored preview includes a refused edit.
/// The latest event and the trust of its effective edit, in the same statement. The edit pointer and
/// decryption are primary-key probes. A legacy `owner` in sender evidence records a session-owner mismatch.
/// Pin state 4 is `verifiedThenChanged`. Provenance 2 is this Mac's own outbound session.
nonisolated private let latestSenderQuery: some StoreQuery<EventNid, LatestSenderRow> = SyncModule.query(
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
)

/// Reads the type, state key and stored bytes of one event, for the latest event the list describes.
/// Binds the event.
/// The event's type, state key and bytes.
/// By primary key.
nonisolated private let latestEventQuery: some StoreQuery<EventNid, LatestEventRow> = SyncModule.query(
    "SELECT type, state_key, raw FROM event WHERE event_nid = ?1"
)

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
