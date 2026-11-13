package import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricStore
internal import FabricSync

/// Where a room's latest message came from, as far as its preview cares (owner decision 16, answer 5; EI 1.23;
/// CR-W7-22): a message from a device its owner has not cross-signed is never previewed, so the room list says the
/// sender sent a message from an unverified device instead of its text, as its notification does (PN 1.7.10). A latest
/// event the summary leaves to presentation (a membership change or a call, DC 10.3's `.none`) is described by its type.
nonisolated package enum LatestMessageSource: Sendable, Hashable {
    /// Any other message, or one the list does not preview as text or media.
    case ordinary
    /// A decrypted message whose sending device its owner has not cross-signed, with the sender's name in the room
    /// (the user ID while the room names nobody).
    case unverifiedDevice(UserText)
    /// A membership change or a call, which the row says as its transcript row does.
    case described(LatestEventLine)
}

/// Reads `LatestMessageSource` of a room's latest event at read time, through EI's `TrustReader`, so a device its owner
/// cross-signs or lists later shows the text again at the next read of the list, which that `trust` change starts.
///
/// ```swift
/// let source = try LatestMessageReader(own: device).source(of: summary, in: room, snapshot: snapshot)
/// ```
nonisolated struct LatestMessageReader {
    /// This device of the account, whose trust decides the authenticity of its own user's messages.
    let own: OwnDevice

    /// The source of `summary`'s latest event in `room`: read only when the list would preview it as text or media, or
    /// when the summary leaves the event to presentation to describe.
    func source(of summary: RoomSummaryRecord, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> LatestMessageSource
    {
        switch summary.preview {
        case .text, .media: break
        case .none: return try described(summary, in: room, snapshot: snapshot)
        case .undecryptable, .redacted: return .ordinary
        }
        guard case .event(let event) = summary.latest, case .interned(let reference) = try snapshot.lookup(event),
            let raw = try snapshot.query(LatestSenderQuery.ofEvent, reference.nid).first
        else {
            return .ordinary
        }
        if let line = try verificationLine(of: event, nid: reference.nid, in: room, snapshot: snapshot) {
            return .described(.verification(line))
        }
        let senderNid: UserNid
        do {
            senderNid = try UserNid(raw)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "event.sender_nid", defect: .outOfRange))
        }
        guard case .interned(let sender) = try snapshot.identifier(of: senderNid),
            case .decrypted(.notCrossSigned) = try TrustReader(device: own).authenticity(of: reference.nid, sentBy: sender, in: snapshot)
        else {
            return .ordinary
        }
        return .unverifiedDevice(try Self.name(of: sender, in: room, snapshot: snapshot))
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

    /// The line of a latest event that is an in-room verification request (3.14.7), in the clear or decrypted, with its
    /// flow's outcome on this Mac; nil for any other event.
    private func verificationLine(of event: EventId, nid: EventNid, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> VerificationRequestLine?
    {
        guard let row = try snapshot.query(LatestEventQuery.ofEvent, nid).first, row.stateKey == nil, let root = try? JSONDocument.parse(row.raw).root,
            let sender = try? UserId((try? root["sender"]?.string()) ?? "")
        else {
            return nil
        }
        let request: VerificationRequestLines.RequestContent
        switch row.type {
        case "m.room.message":
            guard let content = root["content"] else {
                return nil
            }
            request = VerificationRequestLines.requestTarget(of: content.raw.bytes)
        case "m.room.encrypted":
            guard case .decrypted(let decrypted) = try DecryptedPayloadReader().read(nid, in: snapshot), let contents = try? decrypted.payload.contents(),
                contents.type.rawValue == "m.room.message"
            else {
                return nil
            }
            request = VerificationRequestLines.requestTarget(of: contents.content.bytes)
        default:
            return nil
        }
        guard case .request(let to) = request else {
            return nil
        }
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
    /// The sender's integer.
    typealias Row = Int64

    /// The SQL; by primary key.
    var sql: StaticString { "SELECT sender_nid FROM event WHERE event_nid = ?1" }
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
