internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore

/// Gathers the facts `UTDClassifier` decides from, inside the transaction that records the reason (EI 1.20).
///
/// Its own reads are the withheld notice of the session from the event's sender (and from the device its `sender_key`
/// names, when it names one), `identity_binding.device_since` (FabricAccount's row,
/// read as `IdentityBindingStore` reads the binding) and whether `olm_repair` holds a repair in flight for the
/// sending device the event names in its (deprecated, optional) `sender_key`; membership and backup come from
/// the sources.
///
/// ```swift
/// let facts = try UTDFactsReader.facts(for: ref, room: room, session: id, held: .absent, sources: sources, in: txn)
/// ```
enum UTDFactsReader {
    /// The facts about `event` of `room`, which names `session`, given what is held of the session.
    static func facts(
        for event: EncryptedEventRef, room: RoomId, session: FabricCore.MegolmSessionId, ciphertext: MegolmCiphertext,
        held: HeldSession, sources: DecryptionSources, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> UTDFacts {
        let withheld: WithheldCode? =
            switch try txn.lookup(event.sender) {
            case .interned(let sender):
                switch try WithheldNoticeStore.notice(
                    for: session, sentBy: sender, device: ciphertext.senderKey.flatMap { try? Curve25519PublicKey(base64: $0) }, in: txn)
                {
                case .found(let code): code
                case .confirmedAbsent: nil
                }
            case .notInterned:
                nil
            }
        return UTDFacts(
            session: held, withheld: withheld, membership: try sources.membership.membership(at: event, in: room, txn: txn),
            deviceSince: try deviceSince(in: txn), sentAt: event.originServerTimestamp,
            backup: try sources.backup.status(of: session, in: room, txn: txn), channel: try channel(of: ciphertext, in: txn))
    }

    /// `identity_binding.device_since`: unknown before the first committed sync batch.
    static func deviceSince(in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ServerInstant> {
        guard let row = try txn.query(DeviceSinceQuery.read, NoBindings()).first, let milliseconds = row.milliseconds else {
            return .unknown(.notYetLoaded)
        }
        return .known(ServerInstant(milliseconds: milliseconds))
    }

    /// Whether the device named by the event's `sender_key` has a channel repair in flight.
    private static func channel(of ciphertext: MegolmCiphertext, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> OlmChannelHealth
    {
        guard let text = ciphertext.senderKey, let curve = try? Curve25519PublicKey(base64: text) else {
            return .healthy
        }
        return try txn.query(RepairInFlightQuery.read, curve.bytes).isEmpty ? .healthy : .repairing
    }
}

/// `device_since`, absent before the first sync batch.
private struct DeviceSinceRow: SQLRowDecodable, Sendable {
    /// The milliseconds, when recorded.
    let milliseconds: Int64?

    /// Decodes `device_since`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        milliseconds = try row.optionalInt64(0)
    }
}

/// Reads `device_since`.
private enum DeviceSinceQuery: StoreQuery {
    /// The one row.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The column.
    typealias Row = DeviceSinceRow

    /// The SQL.
    var sql: StaticString { "SELECT device_since FROM identity_binding WHERE id = 1" }

    /// `account`, the owner of `identity_binding`.
    var module: SchemaModuleID { IdentityBindingStore.accountModule }
}

/// Whether a repair is in flight for one peer.
private enum RepairInFlightQuery: StoreQuery {
    /// The read.
    case read

    /// The peer's identity key bytes.
    typealias Bindings = [UInt8]
    /// A constant.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM olm_repair WHERE peer_curve = ? AND intent_id IS NOT NULL" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
