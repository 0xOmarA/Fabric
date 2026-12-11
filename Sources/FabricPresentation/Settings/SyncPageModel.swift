package import FabricCore
package import Foundation
internal import Observation

/// Why a conversation's history could not be fetched the last time it was tried: the page words each one and offers
/// Try Again.
nonisolated package enum SyncPageFailure: Sendable, Hashable {
    /// The server refused it: the person may not read older history there.
    case refused
    /// The server answered again and again without older messages.
    case serverGaveNothing
    /// Requests failed again and again because the server could not be reached.
    case connection
    /// Requests failed again and again because the server failed (5xx, an answer Fabric could not read).
    case serverProblem
    /// This Mac could not store it.
    case storage
}

/// Where one conversation's history stands on this Mac.
nonisolated package enum SyncPageState: Sendable, Hashable {
    /// Every message the account may see is on this Mac.
    case done
    /// Fetched in part; the share of it on this Mac, 0 to 1.
    case inProgress(fraction: Double)
    /// The main timeline is complete and these threads are still being reconciled.
    case syncingThreads(remaining: Int)
    /// Nothing older than what the live sync brought has been fetched yet.
    case notStarted
    /// The last attempts failed for `SyncPageFailure`; Try Again asks again.
    case failed(SyncPageFailure)
}

/// One conversation's history as the sync page shows it.
nonisolated package struct SyncPageConversation: Sendable, Hashable, Identifiable {
    /// The conversation.
    package let room: RoomId
    /// Its name as the sidebar shows it.
    package let name: String
    /// How many messages of it are on this Mac.
    package let messagesOnDevice: Int
    /// The estimate of how many are still on the server only; nil when no estimate exists yet.
    package let estimatedRemaining: Int?
    /// Where it stands.
    package let state: SyncPageState
    /// How far back its history on this Mac reaches, when the sync knows; its share in progress is this span's share of
    /// the conversation's life, which the row says when no estimate of what is left exists (N28M-8).
    package let coveredBack: Date?

    /// The conversation's ID.
    package var id: RoomId { room }

    /// A conversation from its parts.
    package init(room: RoomId, name: String, messagesOnDevice: Int, estimatedRemaining: Int?, state: SyncPageState, coveredBack: Date? = nil) {
        self.room = room
        self.name = name
        self.messagesOnDevice = max(messagesOnDevice, 0)
        self.estimatedRemaining = estimatedRemaining.map { max($0, 0) }
        self.state = state
        self.coveredBack = coveredBack
    }

    /// The share of it on this Mac, 0 to 1: 1 when done, 0 when not started or failed with nothing fetched, the sync's
    /// share while in progress, held under 1 until the sync says it is done.
    package var fraction: Double {
        switch state {
        case .done: 1
        case .notStarted, .failed: 0
        case .inProgress(let fraction): min(max(fraction, 0), SyncPageOverview.notDoneCeiling)
        case .syncingThreads: SyncPageOverview.notDoneCeiling
        }
    }

    /// Its whole percentage, never 100 before it is done.
    package var percent: Int {
        SyncPageOverview.percent(of: fraction, done: state == .done)
    }
}

/// Why the sync is not fetching right now although conversations are left.
nonisolated package enum SyncPagePause: Sendable, Hashable {
    /// No connection to the server.
    case offline
    /// A limited connection (Low Data Mode, a phone's hotspot): older history waits for another connection.
    case limitedConnection
    /// Low Power Mode is on.
    case lowPowerMode
    /// The battery is low.
    case lowBattery
    /// The disk is almost full.
    case diskAlmostFull
}

/// What the sync as a whole is doing.
nonisolated package enum SyncPageActivity: Sendable, Hashable {
    /// Fetching.
    case running
    /// Conversations are left and the sync waits for `SyncPagePause` to end.
    case paused(SyncPagePause)
    /// Only conversations waiting to be tried again after a failure are left.
    case waitingToRetry
    /// Every conversation is done or failed.
    case complete
    /// This copy of Fabric does not sync history (a test copy).
    case off
}

/// The sync page's whole model for one account: what the sync is doing and every joined conversation, as the page lists
/// them (failed first, then in progress, not started, done; within a group by name).
///
/// ```swift
/// let overview = SyncPageOverview(activity: .running, conversations: rows)
/// overview.counts.done          // conversations done
/// overview.percent              // the whole account, 0 to 100
/// ```
nonisolated package struct SyncPageOverview: Sendable, Hashable {
    /// The largest share a conversation or the account shows before it is done, so the page never says 100% while work
    /// is left.
    static let notDoneCeiling = 0.994

    /// What the sync is doing.
    package let activity: SyncPageActivity
    /// Every joined conversation, in the page's order.
    package let conversations: [SyncPageConversation]

    /// The overview of `conversations`, put in the page's order.
    package init(activity: SyncPageActivity, conversations: [SyncPageConversation]) {
        self.activity = activity
        self.conversations = conversations.sorted(by: Self.pageOrder)
    }

    /// How many conversations stand where.
    package struct Counts: Sendable, Hashable {
        /// Done.
        package var done = 0
        /// In progress.
        package var inProgress = 0
        /// Not started.
        package var notStarted = 0
        /// Failed.
        package var failed = 0

        /// All of them.
        package var total: Int { done + inProgress + notStarted + failed }

        /// Counts of their parts.
        package init(done: Int = 0, inProgress: Int = 0, notStarted: Int = 0, failed: Int = 0) {
            self.done = done
            self.inProgress = inProgress
            self.notStarted = notStarted
            self.failed = failed
        }
    }

    /// How many conversations stand where.
    package var counts: Counts {
        var counts = Counts()
        for conversation in conversations {
            switch SyncPageGroup(conversation.state) {
            case .done: counts.done += 1
            case .inProgress: counts.inProgress += 1
            case .notStarted: counts.notStarted += 1
            case .failed: counts.failed += 1
            }
        }
        return counts
    }

    /// Whether every conversation is done.
    package var allDone: Bool {
        conversations.allSatisfy { $0.state == .done }
    }

    /// The account's share, 0 to 1: the mean of the conversations' shares, each conversation weighing the same so one
    /// huge conversation does not hold the bar still while a hundred small ones finish; 1 only when every one is done.
    package var fraction: Double {
        guard !allDone else {
            return 1
        }
        let sum = conversations.reduce(0.0) { sum, conversation in sum + conversation.fraction }
        return min(sum / Double(conversations.count), Self.notDoneCeiling)
    }

    /// The account's whole percentage, 0 to 100, never 100 while a conversation is left.
    package var percent: Int {
        Self.percent(of: fraction, done: allDone)
    }

    /// Whether the window shows its small sync status: while the sync runs or waits with conversations left.
    package var showsWindowStatus: Bool {
        switch activity {
        case .running, .paused, .waitingToRetry: !allDone
        case .complete, .off: false
        }
    }

    /// The rooms whose last attempts failed, in the page's order, which Try All Again asks for.
    package var failedRooms: [RoomId] {
        conversations.compactMap { conversation in
            if case .failed = conversation.state {
                return conversation.room
            }
            return nil
        }
    }

    /// `fraction` as a whole percentage, rounded down, so 99.6% of something not done reads 99.
    static func percent(of fraction: Double, done: Bool) -> Int {
        done ? 100 : min(Int((max(fraction, 0) * 100).rounded(.down)), 99)
    }

    /// The page's order: failed, in progress, not started, done; within a group by name as the person reads it, then by
    /// room ID so equal names keep one order.
    static func pageOrder(_ left: SyncPageConversation, _ right: SyncPageConversation) -> Bool {
        let leftGroup = SyncPageGroup(left.state)
        let rightGroup = SyncPageGroup(right.state)
        if leftGroup != rightGroup {
            return leftGroup.rawValue < rightGroup.rawValue
        }
        switch left.name.localizedStandardCompare(right.name) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return left.room.rawValue < right.room.rawValue
        }
    }
}

/// The page's groups, in its order.
nonisolated package enum SyncPageGroup: Int, CaseIterable, Sendable {
    /// Failed, with the reason and Try Again.
    case failed
    /// In progress, with a percentage.
    case inProgress
    /// Not started.
    case notStarted
    /// Done.
    case done

    /// The group `state` falls in; a conversation in progress with under 1% fetched waits with those not started, so
    /// "In progress" lists only conversations that are moving.
    package init(_ state: SyncPageState) {
        switch state {
        case .failed: self = .failed
        case .inProgress(let fraction) where fraction < 0.01: self = .notStarted
        case .inProgress, .syncingThreads: self = .inProgress
        case .notStarted: self = .notStarted
        case .done: self = .done
        }
    }
}

/// Where the sync page reads one account's overview and asks for a retry: the account's history sync, through an
/// adapter that names the conversations; a fixed one in tests and design renders.
///
/// ```swift
/// if let ticks = await source.changes() { for await _ in ticks { page.show(await source.overview()) } }
/// source.retry([room])
/// ```
nonisolated package protocol SyncPageSource: Sendable {
    /// The overview now, nil while it cannot be read.
    func overview() async -> SyncPageOverview?
    /// One element per possible change of the overview until the sync it follows ends (an account's lease); nil when
    /// nothing will ever change (a fixed overview).
    func changes() async -> TrackedStream<Void>?
    /// Asks again at once for each of `rooms` whose last attempts failed.
    func retry(_ rooms: [RoomId]) async
}

/// One account's sync overview as the Settings page and the window's status follow it: nothing until the source's first
/// overview, then each change. Try Again goes to the source.
///
/// ```swift
/// let watch = SyncPageWatch(source: source)
/// watch.overview?.percent      // read inside a view's body, which then follows it
/// watch.retry(overview.failedRooms)
/// ```
package final class SyncPageWatch: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// Where the overviews come from.
    private let source: any SyncPageSource
    /// The listener.
    private let tasks: ModelTasks
    /// The last overview, nil until the first arrived.
    private var stored: SyncPageOverview?

    /// A watch over `source`, counted in `census`; it starts listening at once, and follows the next sync whenever one
    /// ends (a new lease), until the watch goes away.
    package init(source: any SyncPageSource, census: ResourceCensus = .standalone()) {
        self.source = source
        tasks = ModelTasks(census: census)
        tasks.spawn { [weak self] in
            while !Task.isCancelled {
                let ticks = await source.changes()
                self?.show(await source.overview())
                guard let ticks else {
                    return
                }
                for await _ in ticks {
                    self?.show(await source.overview())
                }
            }
        }
    }

    /// The last overview, or nil until the first arrived.
    package var overview: SyncPageOverview? {
        registrar.access(self, keyPath: \.overview)
        return stored
    }

    /// Asks again for `rooms` at once.
    package func retry(_ rooms: [RoomId]) {
        guard !rooms.isEmpty else {
            return
        }
        let source = source
        tasks.spawn {
            await source.retry(rooms)
        }
    }

    /// Waits until the listener and every Try Again returned; the listener returns for a source with no changes (tests).
    package func settled() async {
        _ = await tasks.settled()
    }

    /// Shows `overview`, unless it is absent or the one shown.
    private func show(_ overview: SyncPageOverview?) {
        guard let overview, overview != stored else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.overview) {
            stored = overview
        }
    }
}

/// A source with one fixed overview: what a copy of Fabric whose history sync does not run shows (`off`), and what
/// tests and design renders show.
///
/// ```swift
/// let watch = SyncPageWatch(source: FixedSyncPageSource.off)
/// ```
nonisolated package struct FixedSyncPageSource: SyncPageSource {
    /// The overview.
    private let fixed: SyncPageOverview

    /// A source of `overview`.
    package init(_ overview: SyncPageOverview) {
        fixed = overview
    }

    /// The overview of a copy whose history sync does not run.
    package static let off = FixedSyncPageSource(SyncPageOverview(activity: .off, conversations: []))

    /// The overview.
    package func overview() async -> SyncPageOverview? {
        fixed
    }

    /// Nothing changes.
    package func changes() async -> TrackedStream<Void>? {
        nil
    }

    /// Nothing to ask again.
    package func retry(_ rooms: [RoomId]) async {}
}
