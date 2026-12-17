package import FabricCore
package import FabricE2EE
package import FabricStore

extension RoomFacts {
    /// Whether the room's encrypted messages may be shared with people who join later (EI 1.30; DC 9.4 with
    /// `history_visibility.md`): EI's one rule (`HistorySharingRule.display`) over the room's sticky encryption state and
    /// its stated history visibility, read in one transaction, so the fact changes in the commit that changes either
    /// input and always agrees with the `shared_history` flag the next outbound session gets.
    ///
    /// ```swift
    /// if try facts.historySharing(of: room, in: snapshot) == .sharedWithNewMembers { ... }   // the details' subtitle
    /// ```
    package func historySharing<T: ReadableTransaction & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure)
        -> HistorySharingDisplay
    {
        let encryption: HistorySharingEncryption =
            switch try encryption(of: room, in: txn) {
            case .encrypted: .encrypted
            case .unencrypted: .unencrypted
            case .unknown: .unknown
            }
        return HistorySharingRule.display(encryption: encryption, visibility: try historyVisibility(of: room, in: txn))
    }
}
