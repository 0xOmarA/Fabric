package import FabricCore
package import FabricE2EE
package import FabricNotify
package import FabricProtocol
package import FabricSearch
package import FabricStore
package import FabricSync

/// DC's room facts (`RoomFacts`) as EI's `RoomFactsSource` (backbone 10.2, G2; EI 5.2 D1): the forwarding
/// conformance the account runtime provides, so EI reads encryption, recipients, history visibility and own
/// membership from DC's rows inside the caller's transaction.
package struct DataCoreRoomFacts: RoomFactsSource {
    /// DC's facts for the account's user.
    private let facts: RoomFacts

    /// Facts of `account`.
    package init(account: UserId) {
        facts = RoomFacts(account: account)
    }

    /// The sticky tri-state in a snapshot.
    package func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        Self.fact(try facts.encryption(of: room, in: snapshot))
    }

    /// The sticky tri-state in the writer's transaction.
    package func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        Self.fact(try facts.encryption(of: room, in: txn))
    }

    /// Joined plus admitted invited members, from a complete member list only.
    package func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        switch try facts.recipients(of: room, in: txn) {
        case .known(let set): .known(ShareRecipients(joined: set.joined, invited: set.invited))
        case .confirmedAbsent: .confirmedAbsent
        case .unknown(let reason): .unknown(reason)
        case .unavailable(let reason): .unavailable(reason)
        }
    }

    /// The history visibility as stated.
    package func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        try facts.historyVisibility(of: room, in: txn)
    }

    /// The refresh DC's room waits for after a lagging `state_after`.
    package func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        try facts.pendingStateRefresh(of: room, in: txn)
    }

    /// The account's own membership.
    package func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        switch try facts.ownMembership(of: room, in: txn) {
        case .known(.joined): .known(.joined)
        case .known(.invited): .known(.invited)
        case .known(.knocked): .known(.knocked)
        case .known(.left): .known(.left)
        case .known(.banned): .known(.banned)
        case .confirmedAbsent: .confirmedAbsent
        case .unknown(let reason): .unknown(reason)
        case .unavailable(let reason): .unavailable(reason)
        }
    }

    /// DC's tri-state in EI's terms.
    private static func fact(_ encryption: FabricSync.RoomEncryption) -> RoomEncryptionFact {
        switch encryption {
        case .unknown:
            return .unknown
        case .unencrypted(let confirmation):
            let evidence: PlaintextEvidence =
                switch confirmation.evidence {
                case .stateEndpoint404, .stateEndpointEvent: .stateEndpoint
                case .initialSyncSnapshot, .fullStateSnapshot, .streamStateEvent, .createdWithInitialState: .completeSnapshot
                }
            return .unencrypted(confirmedBy: PlaintextConfirmation(evidence: evidence, commit: confirmation.commit))
        case .encrypted(let settings, let downgrade):
            return .encrypted(
                RoomEncryptionParameters(algorithm: settings.algorithm, period: declared(settings.rotation.period), messages: declared(settings.rotation.messages)),
                downgrade: downgrade == .none ? .none : .stateMissingOrInvalid)
        }
    }

    /// One rotation limit.
    private static func declared(_ setting: RotationSetting) -> DeclaredRotation {
        switch setting {
        case .specDefault: .specDefault
        case .declared(let value): .declared(value)
        }
    }
}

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
