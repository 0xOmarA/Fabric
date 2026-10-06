import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricSync

/// DC's room facts (`RoomFacts`, W2.6) as EI's `RoomFactsSource`, the forwarding conformance the account runtime
/// will provide: encryption from the sticky tri-state, recipients from the complete member list, history
/// visibility and own membership, all read inside the caller's transaction.
struct DCRoomFacts: RoomFactsSource {
    /// DC's facts for alice.
    let facts: RoomFacts

    /// Facts of `account`.
    init(account: UserId) {
        facts = RoomFacts(account: account)
    }

    /// The tri-state in a snapshot.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        Self.fact(try facts.encryption(of: room, in: snapshot))
    }

    /// The tri-state in the writer's transaction.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        Self.fact(try facts.encryption(of: room, in: txn))
    }

    /// Joined plus admitted invited members, from a complete list only.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        switch try facts.recipients(of: room, in: txn) {
        case .known(let set): .known(ShareRecipients(joined: set.joined, invited: set.invited))
        case .confirmedAbsent: .confirmedAbsent
        case .unknown(let reason): .unknown(reason)
        case .unavailable(let reason): .unavailable(reason)
        }
    }

    /// The history visibility.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        try facts.historyVisibility(of: room, in: txn)
    }

    /// Alice's membership.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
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
    static func fact(_ encryption: FabricSync.RoomEncryption) -> RoomEncryptionFact {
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
                RoomEncryptionParameters(
                    algorithm: settings.algorithm, period: declared(settings.rotation.period), messages: declared(settings.rotation.messages)),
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
