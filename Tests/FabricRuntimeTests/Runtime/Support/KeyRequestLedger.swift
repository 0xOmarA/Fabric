import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore

/// The lease's `key_request` ledger (EI 1.5, 1.22), read for the key request an undecryptable event opened.
///
/// The ledger, not the `intent` table, is what a test reads: the runtime's work runner is live, and with no other own
/// cross-signed device to ask, `e2ee.requestKey` cancels its request and deletes its intent row as soon as it runs,
/// which may be before or after the test looks. The ledger row stays either way: `pending` while the intent has not
/// run, `cancelled` once it has; neither outcome sends anything, so both count as one opened request.
enum KeyRequestLedger {
    /// What the ledger of `runtime` records of the requests: how many rows it holds, and whether the one of `session`
    /// was opened for `room` and ended as nothing but waiting or cancelled for want of a device to ask.
    static func reading(of session: FabricCore.MegolmSessionId, in room: RoomId, through runtime: AccountRuntime) async throws -> KeyRequestLedgerReading {
        try await runtime.readers.read { snapshot throws(StoreFailure) -> KeyRequestLedgerReading in
            let rows = try snapshot.query(KeyRequestRows.all, NoBindings()).first ?? 0
            guard case .interned(let roomNid) = try snapshot.lookup(room),
                case .found(let request) = try KeyRequestStore.request(for: session, in: snapshot)
            else {
                return KeyRequestLedgerReading(rows: rows, session: .notOpened)
            }
            guard request.room == roomNid else {
                return KeyRequestLedgerReading(rows: rows, session: .openedForAnotherRoom)
            }
            switch request.state {
            case .pending, .cancelled: return KeyRequestLedgerReading(rows: rows, session: .openedAndNotSent)
            case .sent: return KeyRequestLedgerReading(rows: rows, session: .sent)
            case .fulfilled, .cancelling: return KeyRequestLedgerReading(rows: rows, session: .fulfilled)
            }
        }.value
    }
}

/// The ledger's rows and the request of one session.
struct KeyRequestLedgerReading: Sendable, Equatable {
    /// The rows of `key_request`, one per session ever requested.
    let rows: Int64
    /// The session's request.
    let session: SessionKeyRequest
}

/// Where one session's key request stands in the ledger.
enum SessionKeyRequest: Sendable, Equatable {
    /// No row.
    case notOpened
    /// A row naming another room than the one the test expects.
    case openedForAnotherRoom
    /// Opened for the room and not sent: still waiting for the key (`pending`) or ended because no other own device
    /// can be asked (`cancelled`); which of the two depends only on whether the work runner reached it yet.
    case openedAndNotSent
    /// Sent to other own devices, which these scenarios do not have.
    case sent
    /// Fulfilled by a key, which these scenarios never deliver.
    case fulfilled
}

/// Counts the ledger's rows.
private enum KeyRequestRows: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM key_request" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
