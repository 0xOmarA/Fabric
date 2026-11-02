package import FabricCore
package import FabricStore
package import FabricSync
internal import Observation

/// What the account may do in one room, live (DC 9.7, the W2.6 repair; owner decision 15): the one fact the message
/// menu, the composer, the member menu, Room Settings and the call controls read for the room's power rules.
///
/// The value follows the room's `m.room.create`, `m.room.power_levels`, encryption and the account's own membership in
/// the commit that changes them, so a promotion or a demotion shows at the next frame. A commit that changes neither
/// leaves the value as it was and notifies no observer, and the power inputs are parsed again only when their rows
/// change (`RoomPowerMemo`). Before the first read, and while the room's state has not arrived, every answer is
/// unknown: surfaces keep what they would offer and the server decides, except Delete on an own event, which the
/// timeline offers only once `redact(.own)` is known `allowed` (DC 9.7, R078: a removal cannot be taken back).
///
/// ```swift
/// let capabilities = RoomCapabilitiesModel(room: room, own: me, reader: pool, feed: feed, scheduler: scheduler)
/// if capabilities.current.redact(.own) == .allowed { menu.offer(.delete) }
/// ```
package final class RoomCapabilitiesModel: Observable {
    /// The room.
    package let room: RoomId
    /// The live query.
    private let query: LiveQuery<RoomCapabilitiesDefinition>
    /// The query's parsed power inputs.
    private let memo: RoomPowerMemo
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The capabilities shown.
    private var stored: RoomCapabilities

    /// The capabilities of the account of `own` in `room`.
    package init(room: RoomId, own: UserId, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling) {
        self.room = room
        stored = .notRead(user: own)
        let memo = RoomPowerMemo()
        self.memo = memo
        query = LiveQuery(
            definition: RoomCapabilitiesDefinition(memo: memo), parameters: RoomCapabilitiesParameters(room: room, own: own),
            reader: reader, feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// The capabilities now.
    package var current: RoomCapabilities {
        registrar.access(self, keyPath: \.current)
        return stored
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// The tasks the query owns: its listener and any running read (tests wait for a read to be handed back before
    /// they run the frame that applies it).
    package var runningTasks: Int {
        query.runningTasks
    }

    /// Returns once the query owns at most `limit` tasks (its reads handed back), or when the calling task is cancelled
    /// (tests).
    @discardableResult
    package func untilRunning(atMost limit: Int) async -> TasksWaitEnd {
        await query.untilRunning(atMost: limit)
    }

    /// How many times the power inputs were parsed rather than reused (tests and diagnostics).
    package var powerComputations: Int {
        memo.computations
    }

    /// Takes one application of the query: a changed value is published, an equal one or a failed read keeps what is
    /// shown without notifying.
    private func applied(_ application: QueryApplication<RoomCapabilities>) {
        guard case .output(let capabilities, _) = application, capabilities != stored else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.current) {
            stored = capabilities
        }
    }
}

/// The capabilities' live query: room state (the create event, the power levels and the encryption) and membership
/// inside the room.
nonisolated package struct RoomCapabilitiesDefinition: LiveQueryDefinition {
    /// The parsed power inputs, kept across reads of this query's one store.
    let memo: RoomPowerMemo

    /// Room state and membership.
    package var interest: Set<InputKind> {
        [.roomState, .membership]
    }

    /// Changes inside the room concern it.
    package func touches(_ changes: DirtySet, parameters: RoomCapabilitiesParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest, room: parameters.room)
    }

    /// The capabilities in one snapshot.
    package func read(_ parameters: RoomCapabilitiesParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomCapabilities {
        try RoomFacts(account: parameters.own).capabilities(of: parameters.room, in: snapshot, memo: memo)
    }

    /// The capabilities as read.
    package func build(_ page: RoomCapabilities, parameters: RoomCapabilitiesParameters, prior: Prior<RoomCapabilities>) -> RoomCapabilities {
        page
    }
}

/// Which room's capabilities, for which account.
nonisolated package struct RoomCapabilitiesParameters: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The account's user.
    package let own: UserId
}
