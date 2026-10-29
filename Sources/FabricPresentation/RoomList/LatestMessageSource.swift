package import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricSync

/// Where a room's latest message came from, as far as its preview cares (owner decision 16, answer 5; EI 1.23;
/// CR-W7-22): a message from a device its owner has not cross-signed is never previewed, so the room list says the
/// sender sent a message from an unverified device instead of its text, as its notification does (PN 1.7.10).
nonisolated package enum LatestMessageSource: Sendable, Hashable {
    /// Any other message, or one the list does not preview as text or media.
    case ordinary
    /// A decrypted message whose sending device its owner has not cross-signed, with the sender's name in the room
    /// (the user ID while the room names nobody).
    case unverifiedDevice(UserText)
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

    /// The source of `summary`'s latest event in `room`: read only when the list would preview it as text or media.
    func source(of summary: RoomSummaryRecord, in room: RoomId, snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> LatestMessageSource
    {
        switch summary.preview {
        case .text, .media: break
        case .undecryptable, .redacted, .none: return .ordinary
        }
        guard case .event(let event) = summary.latest, case .interned(let reference) = try snapshot.lookup(event),
            let raw = try snapshot.query(LatestSenderQuery.ofEvent, reference.nid).first
        else {
            return .ordinary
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
        switch try RoomSummaryRead.memberName(of: sender, in: room, snapshot: snapshot) {
        case .named(let name): return .unverifiedDevice(name)
        case .notNamed: return .unverifiedDevice(UserText(sender.rawValue))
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
