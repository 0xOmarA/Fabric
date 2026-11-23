internal import FabricCore
package import FabricSearch
internal import FabricStore
internal import Foundation

/// What the owner's search file loop runs with: the process's `SearchFileOwner` and the owner's parts it works over.
struct SearchFileOwnerLoopParts: Sendable {
    /// The owner's side of the search file.
    let owner: any SearchFileOwner
    /// The owner's search file.
    let handle: SearchFileHandle
    /// The account store's readers.
    let readers: ReaderPool
    /// The account store's writer for the move's completion stamp.
    let storeState: any SearchFileStateWriting
    /// The lease's change feed.
    let feed: ChangeFeed
    /// The homeserver's receive clock.
    let clock: any SearchReceiveClock
    /// What the move's pace reads.
    let world: any SearchMoveWorld
    /// The owner's activity.
    let activity: Activity
}

/// The owner's search file work as one of the owner's loops (`docs/research/search-spec-proposal.md#the-search-engine-contract`): while the
/// owner holds the account and the switch chose the search file, the file is kept current after every store commit and
/// the account's history moved into it (`SearchFileOwner.run`). It ends with the lease, like every owner loop; a
/// restart subscribes to the commits again and the owner recovers what the last run left.
struct SearchFileOwnerLoop: SupervisedLoop {
    /// `searchFile`.
    static let name = LoopName("searchFile")

    /// What it runs with.
    let parts: SearchFileOwnerLoopParts

    /// Runs the owner's search work until cancelled.
    func run(liveness: LivenessReporter) async throws(LoopExit) {
        liveness.progressed()
        await parts.owner.run(
            SearchFileOwnerWork(
                handle: parts.handle, readers: parts.readers, storeState: parts.storeState, plaintext: DecryptedPayloadSearchSource(), clock: parts.clock,
                commits: parts.feed.subscribeToEveryCommit(), world: parts.world, activity: parts.activity))
    }
}

/// What the move's pace reads in the owner's process (search-spec-proposal.md#the-search-engine-contract): the power as the history fetch reads
/// it (Low Power Mode and a serious thermal state hold the move; the power source is not readable yet, so the move
/// paces as on battery, as the fetch does), how long ago the person last typed or clicked in the app (nothing in the
/// agent, which has no window), no search running (the seam does not report searches to the owner yet), and the
/// account's conversations the app's window shows, the shown one first. Conditions that hold the move are read again
/// every `recheck`; waits are on the owner's continuous clock.
struct OwnerSearchMoveWorld: SearchMoveWorld {
    /// How often held conditions are read again.
    static let recheck = Duration.seconds(30)

    /// The account.
    let account: AccountKey
    /// The process's attention facts.
    let attention: AttentionSource
    /// The process's clocks.
    let time: TimeSource
    /// Where the power is read.
    var power: SearchMovePowerReading = .system

    /// The conditions now.
    func conditions() async -> SearchMoveConditions {
        SearchMoveConditions(power: power.reading(), sinceInput: sinceInput(), searching: false)
    }

    /// Waits `recheck`, after which the conditions may have changed.
    func conditionsChange() async {
        try? await time.continuous.sleep(for: Self.recheck)
    }

    /// Waits `duration` on the owner's continuous clock.
    func sleep(for duration: Duration) async {
        try? await time.continuous.sleep(for: duration)
    }

    /// The account's conversations the app's window shows, the shown one first, each once; none in the agent.
    func openConversations() async -> [RoomId] {
        guard case .app(let app) = attention.published else {
            return []
        }
        var rooms: [RoomId] = []
        for timeline in app.shownTimelines where timeline.account == account && !rooms.contains(timeline.room) {
            rooms.append(timeline.room)
        }
        return rooms
    }

    /// Since the last input, in the app only.
    private func sinceInput() -> Duration? {
        guard case .app = attention.published else {
            return nil
        }
        return attention.idleSource.idleNow()
    }

    /// This Mac's power as the move reads it.
    static func systemPower() -> SearchMovePower {
        let process = ProcessInfo.processInfo
        if process.isLowPowerModeEnabled {
            return .lowPower
        }
        switch process.thermalState {
        case .serious, .critical: return .thermallyLimited
        case .nominal, .fair: return .battery
        @unknown default: return .battery
        }
    }
}

/// Where the search move reads the power: this Mac's Low Power Mode and thermal state in every production composition
/// root; a fixed reading in a process a test builds, so the move's pace never depends on how warm the machine that runs
/// the tests is (a loaded Mac's serious thermal state held the move for good).
package enum SearchMovePowerReading: Sendable, Equatable {
    /// `ProcessInfo`'s Low Power Mode and thermal state.
    case system
    /// Always this reading.
    case fixed(SearchMovePower)

    /// The reading now.
    func reading() -> SearchMovePower {
        switch self {
        case .system: OwnerSearchMoveWorld.systemPower()
        case .fixed(let power): power
        }
    }
}
