internal import FabricCore
internal import FabricJSON
internal import FabricStore
internal import FabricWork

/// The error codes a send's terminal reason carries when Fabric ends it before the server answered: the code a
/// server would have used for the same refusal, so "not sent" reads the same whichever side refused.
enum SendCodes {
    /// The event or file is too large.
    static let tooLarge = "M_TOO_LARGE"
    /// The user may not send in the room.
    static let forbidden = "M_FORBIDDEN"
    /// The event the item relates to no longer exists.
    static let notFound = "M_NOT_FOUND"
    /// The room's encryption algorithm is not implemented.
    static let unsupportedAlgorithm = "M_UNSUPPORTED_ALGORITHM"

    /// The terminal reason of a refusal with `code`; a code that is not valid text is a Fabric bug.
    static func terminal(_ code: String) -> TerminalReason {
        do {
            return .rejected(try ErrorCode(code))
        } catch {
            return .localFault
        }
    }
}

/// The size check of DC 12.4 `prepare`: the encoded content plus the envelope must stay under the 65,536 bytes
/// a server accepts for an event.
enum SendSize {
    /// The largest event a server accepts, in bytes.
    static let limit: Int64 = 65_536
    /// What the envelope adds besides the type, room and sender: event ID, timestamps, hashes, signatures,
    /// `unsigned`, the depth and the auth and prev events of the server's PDU.
    static let envelopeAllowance: Int64 = 1_024

    /// The size of an event of `type` with `content`, sent by `sender` in `room`.
    static func of(_ content: JSONObject, type: EventType, room: RoomId, sender: UserId) -> Int64 {
        let parts = [content.jsonValue().encoded().count, type.rawValue.utf8.count, room.rawValue.utf8.count, sender.rawValue.utf8.count]
        return parts.reduce(envelopeAllowance) { total, part in
            let (sum, overflow) = total.addingReportingOverflow(Int64(part))
            return overflow ? .max : sum
        }
    }
}

/// Resolves a pending relation target to the event it became (DC 12.2): the target's row once it is `sent`, or
/// the `event_txn` link once the row was reconciled.
enum TargetResolution {
    /// Where the target is.
    static func resolve(_ target: TransactionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> TargetState {
        if case .found(let record) = try OutgoingRows.record(of: target, in: txn) {
            guard case .sent(let event) = record.phase else {
                return .notSentYet
            }
            return .event(event)
        }
        guard let nid = try txn.query(EventTransactionQuery.byTransaction, target.rawValue).first,
            case .interned(let event) = try txn.identifier(of: nid)
        else {
            return .gone
        }
        return .event(event)
    }
}

/// Where a pending target is.
enum TargetState: Sendable, Equatable {
    /// It was sent as this event.
    case event(EventId)
    /// It is still in the queue.
    case notSentYet
    /// It was cancelled.
    case gone
}

/// Whether the key-share intents an encrypted event waits for have settled (EI 1.17): settled when every one
/// succeeded or is gone; one that failed sends the event back to `prepareShares`, which shares again.
enum ShareSettlement {
    /// The settlement of `dependencies` inside the writer's transaction.
    static func of(_ dependencies: [IntentID], in txn: borrowing WriteTransaction) throws(StoreFailure) -> ShareProgress {
        var progress = ShareProgress.settled
        for dependency in dependencies {
            guard case .found(let header) = try IntentRecords.header(of: dependency, in: txn) else {
                continue
            }
            switch header.state {
            case .succeeded, .cancelled: continue
            case .failed: return .failed
            case .pending, .awaitingObservation, .parked: progress = .pending
            }
        }
        return progress
    }

    /// What the encrypt step does with `progress` after waiting `waited` in time online: a pending settlement past
    /// `bound` gives up, so an encrypted send never waits for its key shares without end (UNSTABLE-10).
    static func step(_ progress: ShareProgress, waited: Duration, bound: Duration) -> SettlementStep {
        switch progress {
        case .settled: .proceed
        case .failed: .prepareAgain
        case .pending: waited < bound ? .wait : .giveUp
        }
    }

    /// The settlement of `dependencies` in a snapshot.
    static func of(_ dependencies: [IntentID], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ShareProgress {
        var progress = ShareProgress.settled
        for dependency in dependencies {
            guard case .found(let header) = try IntentRecords.header(of: dependency, in: snapshot) else {
                continue
            }
            switch header.state {
            case .succeeded, .cancelled: continue
            case .failed: return .failed
            case .pending, .awaitingObservation, .parked: progress = .pending
            }
        }
        return progress
    }
}

/// How far an event's key shares got.
enum ShareProgress: Sendable, Equatable {
    /// Every share intent settled.
    case settled
    /// Some are still running.
    case pending
    /// One failed for good.
    case failed
}

/// Reads `event_txn` (DC 3.3).
enum EventTransactionQuery: StoreQuery {
    /// The event of a transaction ID.
    case byTransaction

    /// The transaction ID.
    typealias Bindings = String
    /// The event's integer.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM event_txn WHERE txn_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// What the encrypt step does with its key shares' settlement.
enum SettlementStep: Sendable, Equatable {
    /// Every share settled: encrypt.
    case proceed
    /// A share failed: prepare the shares again.
    case prepareAgain
    /// Shares are pending within the bound: wait.
    case wait
    /// Shares stayed pending past the bound: the send fails as not sent, with Try Again.
    case giveUp
}
