package import FabricCore
package import FabricStore

/// The repository of `otk_report` (EI 1.5, 1.13): the last authoritative count of unclaimed one-time keys on
/// the server, where it came from, and whether a confirmation was already asked for in the current streak of
/// responses that omit the count.
///
/// ```swift
/// try OneTimeKeyReportStore.record(count, source: .uploadResponse, confirmation: .none, in: &txn)
/// ```
package enum OneTimeKeyReportStore {
    /// The report as `source` sees it.
    package static func report<Source: CryptoStateSource & ~Copyable>(
        in source: borrowing Source
    ) throws(StoreFailure) -> OneTimeKeyReportRead {
        guard let row = try source.query(ReportQuery.read, NoBindings()).first else {
            return .confirmedAbsent
        }
        return .found(row.report)
    }

    /// Records an authoritative count observed in this commit.
    package static func record(
        _ count: Int64, source: CountSource, confirmation: CountConfirmation, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(ReportUpsert.upsert, Parameters(max(count, 0), source, confirmation), effect: .bookkeeping)
    }

    /// Sets the confirmation state of an existing report; a store without a report changes nothing.
    package static func setConfirmation(_ confirmation: CountConfirmation, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(ConfirmationUpdate.set, confirmation, effect: .bookkeeping)
    }
}

/// `otk_report.source`: where an authoritative count came from (EI 1.13).
package enum CountSource: Int64, PersistedCode, CaseIterable, Sendable {
    /// A sync response whose request was issued after the last upload response committed.
    case syncResponse = 1
    /// The response of `POST /keys/upload`, which always carries the counts.
    case uploadResponse = 2
}

/// `otk_report.confirm_state`: the one confirmation per streak of responses without a count (EI 1.13).
///
/// `requested` means a confirmation (an empty `POST /keys/upload`) was asked for in the current streak; it
/// stays set after that upload answers, so later responses of the same streak ask for nothing more. It is
/// cleared when a sync reports counts, when a pre-key message consumes a key, and when an upload that carried
/// keys completes, which are the events after which the server's count may have moved.
package enum CountConfirmation: Int64, PersistedCode, CaseIterable, Sendable {
    /// No confirmation was asked for in the current streak.
    case none = 1
    /// One was asked for.
    case requested = 2
}

/// What a transaction knows about the server's count.
package enum OneTimeKeyReportRead: Sendable, Equatable {
    /// A count was recorded.
    case found(OneTimeKeyReport)
    /// No upload response or accepted sync count was ever recorded (a device before its first upload).
    case confirmedAbsent
}

/// The last authoritative count.
package struct OneTimeKeyReport: Sendable, Equatable {
    /// Unclaimed `signed_curve25519` keys on the server.
    package let signedCount: Int64
    /// Where the count came from.
    package let source: CountSource
    /// The commit that recorded it.
    package let observed: CommitSeq
    /// Whether the current streak already asked for a confirmation.
    package let confirmation: CountConfirmation
}

/// The one `otk_report` row.
private struct ReportRow: SQLRowDecodable, Sendable {
    /// The decoded report.
    let report: OneTimeKeyReport

    /// Decodes `signed_count, source, observed_seq, confirm_state`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        report = OneTimeKeyReport(
            signedCount: try row.count(0), source: try row.code(CountSource.self, 1), observed: try row.commitSeq(2),
            confirmation: try row.code(CountConfirmation.self, 3))
    }
}

/// Reads the report.
private enum ReportQuery: StoreQuery {
    /// The one row.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = ReportRow

    /// The SQL.
    var sql: StaticString { "SELECT signed_count, source, observed_seq, confirm_state FROM otk_report WHERE id = 1" }

    /// Runs per sync batch.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts or replaces the report, observed in this commit.
private enum ReportUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// Count, source and confirmation.
    typealias Bindings = Parameters<Int64, CountSource, CountConfirmation>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO otk_report (id, signed_count, source, observed_seq, confirm_state)
        VALUES (1, ?1, ?2, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1), ?3)
        ON CONFLICT (id) DO UPDATE SET
          signed_count = excluded.signed_count, source = excluded.source, observed_seq = excluded.observed_seq,
          confirm_state = excluded.confirm_state
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Sets the confirmation state.
private enum ConfirmationUpdate: StoreStatement {
    /// The update.
    case set

    /// The new state.
    typealias Bindings = CountConfirmation

    /// The SQL.
    var sql: StaticString { "UPDATE otk_report SET confirm_state = ? WHERE id = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
