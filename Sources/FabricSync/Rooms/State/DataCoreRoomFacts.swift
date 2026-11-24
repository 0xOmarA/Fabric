package import FabricCore
package import FabricE2EE
package import FabricProtocol
package import FabricStore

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
        case .known(.outsider): .known(.left)
        case .confirmedAbsent: .confirmedAbsent
        case .unknown(let reason): .unknown(reason)
        case .unavailable(let reason): .unavailable(reason)
        }
    }

    /// DC's tri-state in EI's terms: every field kept (the evidence kind, the rotation limits, the downgrade), so a send
    /// test and the app read one mapping.
    package static func fact(_ encryption: RoomEncryption) -> RoomEncryptionFact {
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
