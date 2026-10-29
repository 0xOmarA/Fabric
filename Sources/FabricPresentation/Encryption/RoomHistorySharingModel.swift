package import FabricCore
package import FabricE2EE
package import FabricStore
internal import FabricSync
internal import Observation

/// Whether one room's encrypted messages may be shared with people who join later, live (EI 1.30; DESIGN 3.13's
/// encryption row and page, W14.8): the spec's indication, read from DC's room facts by EI's one rule
/// (`RoomFacts.historySharing`), so it agrees with the `shared_history` flag of the room's next outbound session.
///
/// The value follows a synced change of `m.room.encryption` or `m.room.history_visibility` in the commit that carries
/// it; a commit that leaves it equal notifies no observer. Before the first read it is `unknown`, which the details
/// show as no indication, as they show `notShared`.
///
/// ```swift
/// let sharing = RoomHistorySharingModel(room: room, own: me, reader: pool, feed: feed, scheduler: scheduler)
/// if sharing.current == .sharedWithNewMembers { row.subtitle = "Earlier messages may be shared with new members" }
/// ```
package final class RoomHistorySharingModel: Observable {
    /// The room.
    package let room: RoomId
    /// The live query.
    private let query: LiveQuery<RoomHistorySharingDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The value shown.
    private var stored = HistorySharingDisplay.unknown

    /// The fact of `room` as the account of `own` sees it.
    package init(room: RoomId, own: UserId, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling) {
        self.room = room
        query = LiveQuery(
            definition: RoomHistorySharingDefinition(), parameters: RoomHistorySharingParameters(room: room, own: own), reader: reader, feed: feed,
            scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// The value now.
    package var current: HistorySharingDisplay {
        registrar.access(self, keyPath: \.current)
        return stored
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// Takes one application: a changed value is published, an equal one or a failed read keeps what is shown without
    /// notifying.
    private func applied(_ application: QueryApplication<HistorySharingDisplay>) {
        guard case .output(let value, _) = application, value != stored else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.current) {
            stored = value
        }
    }
}

/// The fact's live query: the room's state.
nonisolated package struct RoomHistorySharingDefinition: LiveQueryDefinition {
    /// Room state (encryption and history visibility).
    package var interest: Set<InputKind> {
        [.roomState]
    }

    /// Changes inside the room concern it.
    package func touches(_ changes: DirtySet, parameters: RoomHistorySharingParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest, room: parameters.room)
    }

    /// The fact in one snapshot.
    package func read(_ parameters: RoomHistorySharingParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> HistorySharingDisplay
    {
        try RoomFacts(account: parameters.own).historySharing(of: parameters.room, in: snapshot)
    }

    /// The fact as read.
    package func build(_ page: HistorySharingDisplay, parameters: RoomHistorySharingParameters, prior: Prior<HistorySharingDisplay>)
        -> HistorySharingDisplay
    {
        page
    }
}

/// Which room's fact, for which account.
nonisolated package struct RoomHistorySharingParameters: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The account's user.
    package let own: UserId
}
