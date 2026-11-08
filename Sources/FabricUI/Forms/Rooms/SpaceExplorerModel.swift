internal import FabricPresentation
package import FabricCore
internal import Foundation

/// One room or subspace of a space.
nonisolated package struct SpaceChild: Sendable, Equatable {
    /// The room.
    package let id: RoomId
    /// Its name, when it has one.
    package let name: UserText?
    /// Its topic, when it has one.
    package let topic: UserText?
    /// How many members it has.
    package let memberCount: Int
    /// Whether it is a space itself.
    package let isSpace: Bool
    /// Whether the user is in it already.
    package let joined: Bool
    /// The servers its parent's `m.space.child` event names to join through (`m.space.child.yaml` `via`), which a
    /// join passes on (`appendices.md` routing); empty when the edge names none Fabric could read.
    package let via: [ServerName]

    /// A child of its parts.
    package init(id: RoomId, name: UserText?, topic: UserText?, memberCount: Int, isSpace: Bool, joined: Bool, via: [ServerName] = []) {
        self.id = id
        self.name = name
        self.topic = topic
        self.memberCount = memberCount
        self.isSpace = isSpace
        self.joined = joined
        self.via = via
    }
}

/// One page of a space's children.
nonisolated package struct SpaceChildrenPage: Sendable, Equatable {
    /// The children of the page.
    package let children: [SpaceChild]
    /// The token of the next page, absent on the last page.
    package let nextBatch: String?

    /// A page of its parts.
    package init(children: [SpaceChild], nextBatch: String?) {
        self.children = children
        self.nextBatch = nextBatch
    }
}

/// The answer to a request for children.
nonisolated package enum SpaceChildrenAnswer: Sendable, Equatable {
    /// A page.
    case page(SpaceChildrenPage)
    /// The request failed.
    case failed(RoomAdminFailure)
}

/// Browses a space's hierarchy (`GET /hierarchy`, DC's `SpaceHierarchyCache`) and joins its children.
nonisolated package protocol SpaceBrowsing: Sendable {
    /// The children of `space`, after the page that ended at `after`.
    func children(of space: RoomId, after: String?) async -> SpaceChildrenAnswer
    /// Joins `child`; a rate-limited join is queued, never blocks the others.
    func join(_ child: SpaceChild) async -> JoinAnswer
}

/// What "Join all" achieved.
nonisolated package struct JoinAllReport: Sendable, Equatable {
    /// Rooms the user is in now.
    package let joined: Int
    /// Joins queued behind the server's rate limit or the room's other work; they complete by themselves.
    package let queued: Int
    /// Rooms whose join failed.
    package let failed: [RoomId]
    /// Joins that did not finish in time.
    package let unfinished: Int
}

/// What the explorer is doing.
nonisolated package enum SpaceExplorerActivity: Sendable, Equatable {
    /// A page of children is on its way.
    case loading
    /// Nothing runs.
    case idle
    /// One child is being joined.
    case joining(RoomId)
    /// Every child not joined yet is being joined, one after another; this many remain.
    case joiningAll(remaining: Int)
}

/// What went wrong or what ended.
nonisolated package enum SpaceExplorerNotice: Sendable, Equatable {
    /// Loading or joining failed.
    case failed(RoomAdminFailure)
    /// No answer in time.
    case timedOut
    /// "Join all" ended.
    case joinedAll(JoinAllReport)
}

/// What the space explorer shows.
nonisolated package struct SpaceExplorerState: Sendable, Equatable {
    /// The children found so far.
    package let children: [SpaceChild]
    /// Whether a further page exists.
    package let hasMore: Bool
    /// The children the user joined or queued from this list.
    package let joined: Set<RoomId>
    /// What runs.
    package let activity: SpaceExplorerActivity
    /// How the last action ended.
    package let notice: SpaceExplorerNotice?
}

/// The model of the space explorer (ES 1.8.1): pages of children, a join per child, and "Join all rooms of this
/// space", which joins one child at a time so one slow or refused join never holds the others, and ends with one
/// report that counts what joined, what is queued and what failed.
///
/// A room appears once however many pages list it (`spaces.md`: "a given child room might appear multiple times in the
/// response as a grandchild"): a later page's copy of a room already listed is dropped, so "Join all" joins it once.
///
/// ```swift
/// model.load()
/// model.joinAll()
/// ```
package final class SpaceExplorerModel: StateModel<SpaceExplorerState> {
    /// How long a request may take before the explorer says so.
    package static let limit = Duration.seconds(60)

    /// The space explored.
    package let space: RoomId
    /// Browses and joins.
    private let browser: any SpaceBrowsing
    /// Bounds page loads.
    private let loads: AttemptRunner<SpaceChildrenAnswer>
    /// Bounds joins.
    private let joins: AttemptRunner<JoinAnswer>
    /// The token of the next page.
    private var nextBatch: String?
    /// The children still to join in a "Join all", and what has happened so far.
    private var queue: [SpaceChild] = []
    /// The progress of the running "Join all".
    private var report = JoinAllTally()
    /// Whether a "Join all" waits for the space's further pages, so it joins every child and not only those loaded.
    private var joinsAfterLoading = false

    /// An explorer of `space`.
    package init(space: RoomId, browser: any SpaceBrowsing, time: TimeSource) {
        self.space = space
        self.browser = browser
        loads = AttemptRunner(time: time)
        joins = AttemptRunner(time: time)
        super.init(SpaceExplorerState(children: [], hasMore: false, joined: [], activity: .idle, notice: nil))
        settles(on: loads)
        settles(on: joins)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        loads.runningTasks + joins.runningTasks
    }

    /// Loads the first page.
    package func load() {
        nextBatch = nil
        joinsAfterLoading = false
        fetch(after: nil, appending: [])
    }

    /// Loads the next page.
    package func loadMore() {
        guard let after = nextBatch, state.activity == .idle else {
            return
        }
        fetch(after: after, appending: state.children)
    }

    /// Joins one child.
    package func join(_ child: SpaceChild) {
        guard state.activity == .idle, !child.joined, !state.joined.contains(child.id) else {
            return
        }
        move(to: copy(activity: .joining(child.id), notice: nil))
        let browser = browser
        joins.start(limit: Self.limit, operation: { await browser.join(child) }) { [weak self] end in
            guard let self else {
                return
            }
            var joined = state.joined
            var notice: SpaceExplorerNotice?
            switch end {
            case .finished(.joined), .finished(.queued): joined.insert(child.id)
            case .finished(.failed(let failure)): notice = .failed(failure)
            case .finished(.refused(let refusal)): notice = .failed(RoomAdminFailure(refusal.reason))
            case .timedOut: notice = .timedOut
            }
            move(to: copy(joined: joined, activity: .idle, notice: notice))
        }
    }

    /// Joins every child the user is not in yet, one after another; while the space has pages not loaded yet, they are
    /// loaded first, so the children past the first page are joined too.
    package func joinAll() {
        guard state.activity == .idle else {
            return
        }
        if let after = nextBatch {
            joinsAfterLoading = true
            fetch(after: after, appending: state.children)
            return
        }
        queue = state.children.filter { !$0.joined && !state.joined.contains($0.id) }
        report = JoinAllTally()
        nextJoin()
    }

    /// Joins the next child of the queue, or ends with the report.
    private func nextJoin() {
        guard !queue.isEmpty else {
            move(to: copy(activity: .idle, notice: .joinedAll(report.report)))
            return
        }
        let child = queue.removeFirst()
        move(to: copy(activity: .joiningAll(remaining: queue.count + 1), notice: nil))
        let browser = browser
        joins.start(limit: Self.limit, operation: { await browser.join(child) }) { [weak self] end in
            guard let self else {
                return
            }
            var joined = state.joined
            switch end {
            case .finished(.joined):
                report.joined += 1
                joined.insert(child.id)
            case .finished(.queued):
                report.queued += 1
                joined.insert(child.id)
            case .finished(.failed), .finished(.refused): report.failed.append(child.id)
            case .timedOut: report.unfinished += 1
            }
            move(to: copy(joined: joined, activity: state.activity, notice: nil))
            nextJoin()
        }
    }

    /// Requests a page and appends it to `earlier`.
    private func fetch(after: String?, appending earlier: [SpaceChild]) {
        move(to: SpaceExplorerState(children: earlier, hasMore: after != nil, joined: state.joined, activity: .loading, notice: nil))
        let browser = browser
        let space = space
        loads.start(limit: Self.limit, operation: { await browser.children(of: space, after: after) }) { [weak self] end in
            guard let self else {
                return
            }
            switch end {
            case .finished(.page(let page)):
                nextBatch = page.nextBatch
                move(
                    to: SpaceExplorerState(
                        children: Self.merging(page.children, after: earlier), hasMore: page.nextBatch != nil, joined: state.joined, activity: .idle,
                        notice: nil))
                if joinsAfterLoading {
                    joinsAfterLoading = false
                    joinAll()
                }
            case .finished(.failed(let failure)):
                joinsAfterLoading = false
                move(to: SpaceExplorerState(children: earlier, hasMore: after != nil, joined: state.joined, activity: .idle, notice: .failed(failure)))
            case .timedOut:
                joinsAfterLoading = false
                move(to: SpaceExplorerState(children: earlier, hasMore: after != nil, joined: state.joined, activity: .idle, notice: .timedOut))
            }
        }
    }

    /// `earlier` followed by the rooms of `page` not listed yet, each once.
    private static func merging(_ page: [SpaceChild], after earlier: [SpaceChild]) -> [SpaceChild] {
        var seen = Set(earlier.map(\.id))
        var merged = earlier
        for child in page where seen.insert(child.id).inserted {
            merged.append(child)
        }
        return merged
    }

    /// The state with some parts replaced.
    private func copy(
        joined: Set<RoomId>? = nil, activity: SpaceExplorerActivity, notice: SpaceExplorerNotice?
    ) -> SpaceExplorerState {
        SpaceExplorerState(children: state.children, hasMore: state.hasMore, joined: joined ?? state.joined, activity: activity, notice: notice)
    }
}

/// The running count of a "Join all".
nonisolated private struct JoinAllTally {
    /// Joined rooms.
    var joined = 0
    /// Queued joins.
    var queued = 0
    /// Failed rooms.
    var failed: [RoomId] = []
    /// Unfinished joins.
    var unfinished = 0

    /// The report of what has been counted.
    var report: JoinAllReport {
        JoinAllReport(joined: joined, queued: queued, failed: failed, unfinished: unfinished)
    }
}
