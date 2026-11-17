package import FabricCore
package import FabricE2EE
package import FabricNotify
internal import FabricProtocol
package import FabricSearch
package import FabricStore
package import FabricSync

/// Whether the account could see an encrypted event when it was sent (EI 5.2 D1's `membershipAt`), which tells
/// `sentBeforeJoin` apart from a key that has not arrived yet.
///
/// DC keeps no membership timeline per event, so the answer rests on what is certain: a room whose history
/// visibility is `shared` or `world_readable` lets every member read all of its history, so the event was
/// visible; under `joined` or `invited` the answer depends on the event's position against the own join, which
/// is not stored, so it is `unknown` and the undecryptable reason stays unclassified rather than wrongly blamed on
/// a missing key.
package struct HistoryVisibilityMembership: EventMembershipSource {
    /// DC's facts.
    private let facts: RoomFacts

    /// A source for `account`.
    package init(account: UserId) {
        facts = RoomFacts(account: account)
    }

    /// Visible under shared history; unknown otherwise.
    package func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<MembershipAtEvent>
    {
        switch try facts.historyVisibility(of: room, in: txn) {
        case .known(.shared), .known(.worldReadable), .confirmedAbsent: .known(.visible)
        case .known(.joined), .known(.invited), .known(.unknown): .unknown(.partialData)
        case .unknown(let reason): .unknown(reason)
        case .unavailable(let reason): .unavailable(reason)
        }
    }
}

/// PN's `NotificationRelevance` (backbone 10.2, EI 5.2 P7): an encrypted event is a notification candidate when the
/// ledger holds a candidate for it that is still waiting for its key, so late keys decrypt it first and the agent
/// fetches its session from the backup on demand (EI 1.20, 1.27); any other event is muted.
package struct LedgerRelevance: NotificationRelevance {
    /// A source over the ledger's rows.
    package init() {}

    /// A candidate when the ledger waits for its key.
    package func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<EventRelevance>
    {
        guard case .interned(let roomNid) = try txn.lookup(room) else {
            return .known(.muted)
        }
        let waiting = try txn.query(WaitingCandidateQuery.byEvent, Parameters(roomNid.value, event.nid.value))
        return .known(waiting.isEmpty ? .muted : .candidate)
    }
}

/// FabricSearch's receive clock over the homeserver clock: the latest instant a response was received at. Before
/// any response carried a `Date` there is no limit to clamp future timestamps to, so the latest representable
/// instant is answered, which leaves every timestamp as sent.
package struct HomeserverReceiveClock: SearchReceiveClock {
    /// The account's homeserver clock.
    private let clock: any FabricE2EE.HomeserverClock

    /// A clock over `clock`.
    package init(clock: any FabricE2EE.HomeserverClock) {
        self.clock = clock
    }

    /// The homeserver's time now, or no limit while it is unknown.
    package func receiveLimit() -> ServerInstant {
        switch clock.now() {
        case .known(let instant): instant
        case .confirmedAbsent, .unknown, .unavailable: ServerInstant(milliseconds: Int64.max)
        }
    }
}

/// The ledger's view of the account's homeserver clock (FabricNotify's `HomeserverClock`), over EI's
/// `ObservedHomeserverClock` that the account's sender feeds with every response's `Date`.
package struct LedgerHomeserverClock: FabricNotify.HomeserverClock {
    /// The account's homeserver clock.
    private let clock: any FabricE2EE.HomeserverClock

    /// A clock over `clock`.
    package init(clock: any FabricE2EE.HomeserverClock) {
        self.clock = clock
    }

    /// The homeserver's time now.
    package var now: Knowledge<ServerInstant> {
        clock.now()
    }
}

/// The ledger's candidates waiting for decryption of one event.
enum WaitingCandidateQuery: StoreQuery {
    /// By room and event.
    case byEvent

    /// The room nid and the event nid.
    typealias Bindings = Parameters<Int64, Int64>
    /// The state code.
    typealias Row = Int64

    /// The SQL; state 1 is `awaitingDecryption`, source 1 a timeline event.
    var sql: StaticString { "SELECT state FROM notify_candidate WHERE room_nid = ?1 AND subject_nid = ?2 AND source = 1 AND state = 1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
