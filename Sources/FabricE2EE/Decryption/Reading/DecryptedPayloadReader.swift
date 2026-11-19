package import FabricCore
package import FabricCrypto
package import FabricStore

/// Read access to decryption results for rendering, previews, search, relations and notification bodies, in any
/// process (EI 5.1; DC 21.2; backbone 10.2).
///
/// It reads stored rows only and never decrypts, so a cold start over already decrypted events performs zero
/// Megolm decryptions (C74) and every surface shows the same result (no per-view re-decryption, Law 4). A
/// decrypted event comes with what its authenticity is computed from at read time (EI 1.23, E4): the session's
/// provenance and the sender recorded at decryption; the trust graph (W7.3) turns those into
/// `MessageAuthenticity`. An event with neither a decryption nor an undecryptable row is `noRecord`: DC knows from
/// its own row whether it is unencrypted, redacted or not processed yet. An undecryptable event whose key this
/// device is asking its other devices for reads as `askingOtherDevices` over its stored reason.
///
/// ```swift
/// switch try reader.read(event, in: snapshot) {
/// case .decrypted(let decrypted): let contents = try decrypted.payload.contents()
/// case .undecryptable(let reason): ...
/// case .noRecord: ...
/// }
/// ```
package struct DecryptedPayloadReader: Sendable {
    /// The reader.
    package init() {}

    /// The decryption state of `event` in a reader snapshot.
    package func read(_ event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> DecryptedRead {
        let read = try read(event, from: snapshot)
        guard case .undecryptable(let reason) = read, reason.askable, try KeyRequestStore.asking(for: event, in: snapshot) else {
            return read
        }
        return .undecryptable(.askingOtherDevices(reason))
    }

    /// The decryption state of `event` inside a write transaction (projections: summary preview, counts, inline
    /// search indexing).
    package func read(_ event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> DecryptedRead {
        let read = try read(event, from: txn)
        guard case .undecryptable(let reason) = read, reason.askable, try KeyRequestStore.asking(for: event, in: txn) else {
            return read
        }
        return .undecryptable(.askingOtherDevices(reason))
    }

    /// The decryption state of `event` in `source`.
    private func read<Source: CryptoStateSource & ~Copyable>(_ event: EventNid, from source: borrowing Source)
        throws(StoreFailure) -> DecryptedRead
    {
        switch try DecryptedEventStore.event(event, in: source) {
        case .found(let stored):
            if case .otherUsersDevice = stored.sender.binding {
                return .undecryptable(.invalid(.senderMismatch))
            }
            let session = try SessionProvenanceRead.session(stored.session, in: source)
            if session.provenance != .ownOutbound, session.verificationViolated {
                return .undecryptable(.invalid(.senderIdentityChanged))
            }
            return .decrypted(
                DecryptedEvent(
                    payload: stored.payload, session: stored.session, index: stored.index,
                    provenance: session.provenance, sender: stored.sender,
                    version: stored.decryptedAt))
        case .confirmedAbsent:
            switch try UndecryptableStore.reason(of: event, in: source) {
            case .found(let reason): return .undecryptable(reason)
            case .confirmedAbsent: return .noRecord
            }
        }
    }
}

/// The decryption state of one event.
package enum DecryptedRead: Sendable {
    /// Decrypted.
    case decrypted(DecryptedEvent)
    /// Undecryptable for this reason.
    case undecryptable(UndecryptableReason)
    /// No decryption record: not encrypted, redacted (its rows were deleted), or not processed yet.
    case noRecord
}

/// A decrypted event as readers see it. Unloggable: it holds the payload.
package struct DecryptedEvent: Sendable, CustomReflectable {
    /// The payload.
    package let payload: DecryptedPayload
    /// The session it used.
    package let session: FabricCore.MegolmSessionId
    /// The message index it used.
    package let index: MessageIndex
    /// The session's most authentic provenance, which authenticity derives from.
    package let provenance: SessionProvenance
    /// The sending device as recorded at decryption.
    package let sender: RecordedSender
    /// The commit that stored this result: an opaque version that changes whenever the result changes (DC 8.3
    /// `content_version`).
    package let version: CommitSeq

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Reads a session's provenance without opening its ratchet.
enum SessionProvenanceRead {
    /// The provenance of `session`; a decrypted event's session is never deleted, so its absence is corruption.
    static func session<Source: CryptoStateSource & ~Copyable>(_ session: FabricCore.MegolmSessionId, in source: borrowing Source)
        throws(StoreFailure) -> SessionReading
    {
        guard let row = try source.query(ProvenanceQuery.bySession, session.rawValue).first else {
            throw .corruptRow(RowLocation(module: .e2ee, column: "decrypted_event.session_id", defect: .outOfRange))
        }
        return row
    }
}

/// Decodes `provenance, provenance_ref`.
extension StoredProvenance: SQLRowDecodable {
    /// Decodes the two columns.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        self.init(kind: try row.code(SessionProvenanceKind.self, 0), payload: ProvenancePayload(bytes: try row.blob(1)))
    }
}

/// Reads one session's provenance and whether its sender has pin state 4, `verifiedThenChanged`.
private enum ProvenanceQuery: StoreQuery {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String
    /// The provenance.
    typealias Row = SessionReading

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.provenance, m.provenance_ref, COALESCE(p.state = 4, 0)
        FROM inbound_megolm AS m LEFT JOIN identity_pin AS p ON p.user_nid = m.sender_user_nid
        WHERE m.session_id = ?
        """
    }

    /// Read for every rendered decrypted event.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The provenance and verification state needed to decide whether a decrypted message can be shown.
struct SessionReading: SQLRowDecodable {
    /// The strongest provenance held for the session in this snapshot.
    let provenance: SessionProvenance
    /// The account previously verified the session owner's identity, which has since changed.
    let verificationViolated: Bool

    /// Decodes the stored provenance and the current identity pin's verification flag.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        provenance = try SessionProvenance(stored: StoredProvenance(row: row))
        verificationViolated = try row.int64(2) != 0
    }
}
