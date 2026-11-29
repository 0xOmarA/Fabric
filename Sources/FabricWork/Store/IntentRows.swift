package import FabricCore
package import FabricJSON
package import FabricStore

/// An intent row without its sealed payload: what the scheduler reads for every live intent (DC 5.2).
package struct IntentHeader: SQLRowDecodable, Sendable, Equatable {
    /// `intent_id`.
    package let id: IntentID
    /// `kind`, which this build may not know.
    package let kind: IntentKindID
    /// `idempotency_key`.
    package let key: IdempotencyKey
    /// `lane` and `lane_seq`.
    package let lane: StoredLane
    /// `state`.
    package let state: IntentState
    /// `step`, which this build may not know.
    package let step: String
    /// `payload_version`, which may be newer than this build reads.
    package let payloadVersion: PayloadVersion
    /// `attempts` of the current step.
    package let attempts: Int64
    /// `park_reason`.
    package let parkReason: ReasonColumn<ParkReason>
    /// `terminal_reason`.
    package let terminalReason: ReasonColumn<TerminalReason>
    /// What the server said when it refused the intent, kept in `terminal_reason` after the code (C-426).
    package let refusalWords: UserText?
    /// The account limit the server refused for, kept with its refusal (C-303); nil for any other end.
    package let refusalLimit: RefusalLimit?
    /// `created_commit`.
    package let createdCommit: Int64
    /// `trace`.
    package let trace: TraceID

    /// Decodes the thirteen header columns of `IntentHeaderQuery` and `IntentRecordQuery`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawID = try row.blob(0)
        kind = IntentKindID(try row.text(1))
        key = IdempotencyKey(stored: try row.blob(2))
        let laneText = try row.optionalText(3)
        let lanePosition = try row.optionalInt64(4)
        state = try row.code(IntentState.self, 5)
        step = try row.text(6)
        let rawVersion = try row.int64(7)
        attempts = try row.int64(8)
        parkReason = ReasonColumn(try row.optionalText(9))
        let storedEnd = try row.optionalText(10)
        terminalReason = ReasonColumn(storedEnd)
        refusalWords = TerminalReason.serverWords(stored: storedEnd)
        refusalLimit = TerminalReason.refusalLimit(stored: storedEnd)
        createdCommit = try row.int64(11)
        let rawTrace = try row.blob(12)
        switch (laneText, lanePosition) {
        case (.none, .none): lane = .independent
        case (.some(let text), .some(let position)): lane = .serial(text: text, position: position)
        default: throw row.failure(3, .outOfRange)
        }
        do {
            id = try IntentID(bytes: rawID)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        do {
            payloadVersion = try PayloadVersion(rawVersion)
        } catch {
            throw row.failure(7, .outOfRange)
        }
        do {
            trace = try TraceID(bytes: rawTrace)
        } catch {
            throw row.failure(12, .outOfRange)
        }
    }
}

/// An intent row with its sealed payload.
package struct IntentRecord: SQLRowDecodable, Sendable {
    /// The header columns.
    package let header: IntentHeader
    /// `payload`, sealed under the intent ID.
    let payload: SealedBlob

    /// Decodes the header columns and the payload in column 13.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        header = try IntentHeader(row: row)
        payload = try row.sealed(13)
    }
}

extension IntentHeader {
    /// The kind of the intent's lane; a lane this build does not know reads `independent`, which no kind bounds.
    package var laneKind: LaneKind {
        switch lane {
        case .independent: .independent
        case .serial(let text, _): LaneKind(storedText: text) ?? .independent
        }
    }
}

/// The lane columns of a row.
package enum StoredLane: Sendable, Hashable {
    /// `lane` and `lane_seq` are NULL.
    case independent
    /// A serial lane: its stored key text and the row's position in it.
    case serial(text: String, position: Int64)
}

/// A reason column (`park_reason`, `terminal_reason`): absent, decoded, or text this build cannot read (a
/// newer build's reason), which makes the row foreign rather than failing the whole query.
package enum ReasonColumn<Reason: JSONDecodable & Equatable>: Sendable, Equatable {
    /// SQL NULL: the row is in a state without this reason.
    case absent
    /// The decoded reason.
    case known(Reason)
    /// Stored text this build does not understand.
    case unreadable(String)

    /// Decodes the column's text.
    init(_ text: String?) {
        guard let text else {
            self = .absent
            return
        }
        do {
            self = .known(try StoredReasonText.decode(Reason.self, text))
        } catch {
            self = .unreadable(text)
        }
    }
}

/// One `intent_dependency` row.
package struct DependencyRow: SQLRowDecodable, Sendable, Hashable {
    /// The waiting intent.
    package let dependent: IntentID
    /// The intent it waits for.
    package let target: IntentID
    /// How it waits.
    package let kind: DependencyKind

    /// Decodes `intent_id, depends_on, kind`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawDependent = try row.blob(0)
        let rawTarget = try row.blob(1)
        kind = try row.code(DependencyKind.self, 2)
        do {
            dependent = try IntentID(bytes: rawDependent)
            target = try IntentID(bytes: rawTarget)
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}

/// How one intent waits for another (backbone 4.1), persisted in `intent_dependency.kind`.
package enum DependencyKind: Int64, Sendable, Hashable, CaseIterable, PersistedCode {
    /// B runs after A succeeded; A failing or being cancelled parks B with `dependencyFailed(A)`.
    case mustSucceedFirst = 1
    /// B runs once A completed one attempt, so a slow remote server never blocks a room (C31).
    case mustAttemptFirst = 2
}
