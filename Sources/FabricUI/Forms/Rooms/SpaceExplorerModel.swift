internal import FabricPresentation
package import FabricCore
package import FabricProtocol
package import FabricSync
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
    /// The hierarchy chunk's `join_rule` (`space_hierarchy.yaml`), nil when the chunk has none (read as `public`).
    package let joinRule: JoinRule?
    /// The chunk's `allowed_room_ids` (v1.15), empty when the chunk does not state them.
    package let allowedRooms: [RoomId]
    /// Whether the account is joined to one of `allowedRooms` other than the browsed space.
    package let inAllowedRoom: Bool
    /// The name of an allowed room the account is not in, for the "Only members of …" caption, when one is known.
    package let allowedName: UserText?
    /// Whether the account's own membership of the child is `knock` in the store: a request sent before this browser
    /// opened (or from another device), which the row shows as sent.
    package let knocked: Bool

    /// A child of its parts.
    package init(
        id: RoomId, name: UserText?, topic: UserText?, memberCount: Int, isSpace: Bool, joined: Bool, via: [ServerName] = [], joinRule: JoinRule? = nil,
        allowedRooms: [RoomId] = [], inAllowedRoom: Bool = false, allowedName: UserText? = nil, knocked: Bool = false
    ) {
        self.id = id
        self.name = name
        self.topic = topic
        self.memberCount = memberCount
        self.isSpace = isSpace
        self.joined = joined
        self.via = via
        self.joinRule = joinRule
        self.allowedRooms = allowedRooms
        self.inAllowedRoom = inAllowedRoom
        self.allowedName = allowedName
        self.knocked = knocked
    }

    /// What the child's row offers a member of `space` (DESIGN.md 3.16.3, [C60]): the rule `DirectoryJoinAction` reads
    /// from its join rule and allowed rooms, against the rooms the account is in. A `restricted` child is joined when its
    /// allowed rooms are not stated (the server checks), name the browsed space or name a room the account is in;
    /// otherwise the row says only members of an allowed room can join, and Join All leaves it. A `knock_restricted`
    /// child is joined on the same terms and asks otherwise; a `knock` child asks; an invite-only one needs an
    /// invitation.
    package func offer(in space: RoomId) -> SpaceChildOffer {
        switch DirectoryJoinAction(joinRule: joinRule, allowedRooms: allowedRooms) {
        case .join: .join
        case .joinRestricted(let allowed): allowed.isEmpty || allowed.contains(space) || inAllowedRoom ? .join : .membersOnly(allowedName)
        case .joinRestrictedOrKnock(let allowed): allowed.contains(space) || inAllowedRoom ? .join : .askToJoin
        case .knock: .askToJoin
        case .needsInvitation: .needsInvitation
        }
    }
}

/// What a space browser row offers before the account is in the child.
nonisolated package enum SpaceChildOffer: Sendable, Equatable {
    /// Join, which Join All also sends.
    case join
    /// Ask to Join: a knock with the person's message; Join All never sends it.
    case askToJoin
    /// Only an invitation lets the account in: the caption, no button.
    case needsInvitation
    /// A restricted child whose allowed rooms the account is in none of: "Only members of Fabric Team can join this
    /// conversation", naming an allowed room when its name is known, no button.
    case membersOnly(UserText?)
}

/// One page of a space's children.
nonisolated package struct SpaceChildrenPage: Sendable, Equatable {
    /// The children of the page.
    package let children: [SpaceChild]
    /// The token of the next page, absent on the last page.
    package let nextBatch: String?
    /// The browsed space's own main address, from its own chunk of the hierarchy, when the page carries it.
    package let spaceAddress: String?

    /// A page of its parts.
    package init(children: [SpaceChild], nextBatch: String?, spaceAddress: String? = nil) {
        self.children = children
        self.nextBatch = nextBatch
        self.spaceAddress = spaceAddress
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
    /// Asks to join `child` (a knock through its `via`) with `reason`.
    func knock(_ child: SpaceChild, reason: StatedReason) async -> JoinAnswer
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
    /// One child is being joined, or asked to join.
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
    /// The children the user asked to join from this list.
    package var knocked: Set<RoomId>
    /// What runs.
    package let activity: SpaceExplorerActivity
    /// How the last action ended.
    package let notice: SpaceExplorerNotice?
}

/// The model of the space explorer (ES 1.8.1): pages of children, a join or a request to join per child, and "Join all
/// rooms of this space", which joins one child at a time so one slow or refused join never holds the others, and ends
/// with one report that counts what joined, what is queued and what failed. Join All joins only the children whose row
/// offers Join (DESIGN.md 3.16.3): it never knocks, and sends nothing for a child that asks or needs an invitation.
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
    /// The space's main address, read from the space's own chunk of the hierarchy, which the header shows when the
    /// space has no topic (DESIGN.md 3.16.3).
    package private(set) var spaceAddress: String?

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
        super.init(SpaceExplorerState(children: [], hasMore: false, joined: [], knocked: [], activity: .idle, notice: nil))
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

    /// Whether `child` is joined or asked for from this list, or was joined before.
    private func entered(_ child: SpaceChild) -> Bool {
        child.joined || child.knocked || state.joined.contains(child.id) || state.knocked.contains(child.id)
    }

    /// Joins one child whose row offers Join.
    package func join(_ child: SpaceChild) {
        guard state.activity == .idle, !entered(child), child.offer(in: space) == .join else {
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

    /// Asks to join one child whose row offers Ask to Join, with `message` as the knock's reason (none when blank).
    package func knock(_ child: SpaceChild, message: String) {
        guard state.activity == .idle, !entered(child), child.offer(in: space) == .askToJoin else {
            return
        }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason: StatedReason = text.isEmpty ? .none : .stated(text)
        move(to: copy(activity: .joining(child.id), notice: nil))
        let browser = browser
        joins.start(limit: Self.limit, operation: { await browser.knock(child, reason: reason) }) { [weak self] end in
            guard let self else {
                return
            }
            var knocked = state.knocked
            var notice: SpaceExplorerNotice?
            switch end {
            case .finished(.joined), .finished(.queued): knocked.insert(child.id)
            case .finished(.failed(let failure)): notice = .failed(failure)
            case .finished(.refused(let refusal)): notice = .failed(RoomAdminFailure(refusal.reason))
            case .timedOut: notice = .timedOut
            }
            var next = copy(activity: .idle, notice: notice)
            next.knocked = knocked
            move(to: next)
        }
    }

    /// Takes `child` off the list once its removal from the space is queued (DESIGN.md 3.16.5: Remove from Space clears
    /// the child's edge at once, with no confirmation).
    package func removed(_ child: RoomId) {
        move(
            to: SpaceExplorerState(
                children: state.children.filter { $0.id != child }, hasMore: state.hasMore, joined: state.joined, knocked: state.knocked,
                activity: state.activity, notice: state.notice))
    }

    /// The children Join All joins: those not entered yet whose row offers Join.
    package var joinable: [SpaceChild] {
        state.children.filter { !entered($0) && $0.offer(in: space) == .join }
    }

    /// Joins every child whose row offers Join and the user is not in yet, one after another; while the space has pages
    /// not loaded yet, they are loaded first, so the children past the first page are joined too.
    package func joinAll() {
        guard state.activity == .idle else {
            return
        }
        if let after = nextBatch {
            joinsAfterLoading = true
            fetch(after: after, appending: state.children)
            return
        }
        queue = joinable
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
        move(to: SpaceExplorerState(children: earlier, hasMore: after != nil, joined: state.joined, knocked: state.knocked, activity: .loading, notice: nil))
        let browser = browser
        let space = space
        loads.start(limit: Self.limit, operation: { await browser.children(of: space, after: after) }) { [weak self] end in
            guard let self else {
                return
            }
            switch end {
            case .finished(.page(let page)):
                nextBatch = page.nextBatch
                spaceAddress = page.spaceAddress ?? spaceAddress
                move(
                    to: SpaceExplorerState(
                        children: Self.merging(page.children, after: earlier), hasMore: page.nextBatch != nil, joined: state.joined, knocked: state.knocked,
                        activity: .idle, notice: nil))
                if joinsAfterLoading {
                    joinsAfterLoading = false
                    joinAll()
                }
            case .finished(.failed(let failure)):
                joinsAfterLoading = false
                move(
                    to: SpaceExplorerState(
                        children: earlier, hasMore: after != nil, joined: state.joined, knocked: state.knocked, activity: .idle, notice: .failed(failure)))
            case .timedOut:
                joinsAfterLoading = false
                move(
                    to: SpaceExplorerState(
                        children: earlier, hasMore: after != nil, joined: state.joined, knocked: state.knocked, activity: .idle, notice: .timedOut))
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
        SpaceExplorerState(
            children: state.children, hasMore: state.hasMore, joined: joined ?? state.joined, knocked: state.knocked, activity: activity, notice: notice)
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
