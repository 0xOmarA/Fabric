package import FabricPresentation
package import FabricCore
internal import FabricStrings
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

    /// Who a joined child is drawn as, as the sidebar draws it (`ConversationLook`); nil for a child the account is not in.
    package let face: ConversationFace?
    /// The photo that face shows, when there is one.
    package let photo: MxcUri?
    /// The space whose `m.space.child` listed it first in the walk below the browsed space (the browsed space for its own
    /// children, a subspace for that subspace's), nil when no listed edge reached it.
    package let parent: RoomId?

    /// A child of its parts.
    package init(
        id: RoomId, name: UserText?, topic: UserText?, memberCount: Int, isSpace: Bool, joined: Bool, via: [ServerName] = [], joinRule: JoinRule? = nil,
        allowedRooms: [RoomId] = [], inAllowedRoom: Bool = false, allowedName: UserText? = nil, knocked: Bool = false, face: ConversationFace? = nil,
        photo: MxcUri? = nil, parent: RoomId? = nil
    ) {
        self.parent = parent
        self.face = face
        self.photo = photo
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
    /// The rooms whose join failed, by name (the room's ID when it has none), in the question's order.
    package let failed: [String]
    /// The rooms whose join did not finish in time, by name, in the question's order.
    package let unfinished: [String]

    /// A report of its parts.
    package init(joined: Int, queued: Int, failed: [String] = [], unfinished: [String] = []) {
        self.joined = joined
        self.queued = queued
        self.failed = failed
        self.unfinished = unfinished
    }
}

/// The question Join All asks before it joins anything (the lead's decision of 2026-11-15 on the third audit's SB1):
/// every page of the space is loaded first, then the person sees how many rooms would be joined and their names, with
/// Join and Cancel. Join joins exactly `rooms`, never a room listed after the question was asked. Rooms that only take a
/// request are named apart in `asking` and are never asked for.
nonisolated package struct JoinAllQuestion: Sendable, Equatable {
    /// The rooms Join would join, in the list's order.
    package let rooms: [SpaceChild]
    /// The rooms that take only a request to join, which Join All leaves.
    package let asking: [SpaceChild]

    /// A question of its parts.
    package init(rooms: [SpaceChild], asking: [SpaceChild]) {
        self.rooms = rooms
        self.asking = asking
    }
}

/// What the explorer is doing.
nonisolated package enum SpaceExplorerActivity: Sendable, Equatable {
    /// A page of children is on its way.
    case loading
    /// Nothing runs.
    case idle
    /// One child is being joined, or asked to join.
    case joining(RoomId)
    /// Join All loads the space's remaining pages before it asks; nothing is joined, and Cancel stops it.
    case findingAll
    /// Join All asks whether to join the rooms of the question; nothing is joined until the person presses Join.
    case asking(JoinAllQuestion)
    /// The rooms of an answered question are being joined, one after another; this many remain.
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
    /// Join All found no room it could join: every room left takes a request or an invitation.
    case nothingToJoin
}

/// What the space explorer shows.
nonisolated package struct SpaceExplorerState: Sendable, Equatable {
    /// The children found so far.
    package let children: [SpaceChild]
    /// Whether a further page exists.
    package let hasMore: Bool
    /// The children the user joined from this list, each join answered by the server.
    package let joined: Set<RoomId>
    /// The children the user asked to join from this list.
    package var knocked: Set<RoomId>
    /// What runs.
    package let activity: SpaceExplorerActivity
    /// How the last action ended.
    package let notice: SpaceExplorerNotice?
    /// The children whose join from this list is queued and not answered yet: never shown as joined (C-153).
    package var queued: Set<RoomId> = []

    /// The first page is read again under the rows already shown, which stand as they are until it lands.
    package var rereadsShownRows: Bool {
        activity == .loading && !hasMore && !children.isEmpty
    }
}

/// The model of the space explorer (ES 1.8.1): pages of children, a join or a request to join per child, and "Join all
/// rooms of this space". Join All asks first: it loads the space's remaining pages (`findingAll`, joining nothing, and
/// `cancelJoinAll()` stops it), then asks with the count and the rooms' names (`asking`); only `confirmJoinAll()` joins,
/// and it joins exactly the question's rooms, one at a time so one slow or refused join never holds the others, ending
/// with one report that counts what joined and what is queued and names what failed or did not finish. Join All joins
/// only the children whose row offers Join (DESIGN.md 3.16.3): it never knocks, and sends nothing for a child that asks
/// or needs an invitation; the children that ask are named apart in the question.
///
/// A room appears once however many pages list it (`spaces.md`: "a given child room might appear multiple times in the
/// response as a grandchild"): a later page's copy of a room already listed is dropped, so "Join all" joins it once.
///
/// ```swift
/// model.load()
/// model.joinAll()          // loads every page, then asks
/// model.confirmJoinAll()   // joins the rooms the question named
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

    /// Loads the first page; rows already shown stay until it arrives, so a reopened explorer never shows skeletons.
    package func load() {
        nextBatch = nil
        fetch(after: nil, appending: [], showing: state.children)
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
        child.joined || child.knocked || state.joined.contains(child.id) || state.knocked.contains(child.id) || state.queued.contains(child.id)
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
            var queued = state.queued
            var notice: SpaceExplorerNotice?
            switch end {
            case .finished(.joined): joined.insert(child.id)
            case .finished(.queued): queued.insert(child.id)
            case .finished(.failed(let failure)): notice = .failed(failure)
            case .finished(.refused(let refusal)): notice = .failed(RoomAdminFailure(refusal.reason))
            case .timedOut: notice = .timedOut
            }
            move(to: copy(joined: joined, queued: queued, activity: .idle, notice: notice))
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
                activity: state.activity, notice: state.notice, queued: state.queued))
    }

    /// The children Join All joins: those not entered yet whose row offers Join.
    package var joinable: [SpaceChild] {
        state.children.filter { !entered($0) && $0.offer(in: space) == .join }
    }

    /// The children Join All names apart and never asks for: those not entered yet whose row offers Ask to Join.
    private var asking: [SpaceChild] {
        state.children.filter { !entered($0) && $0.offer(in: space) == .askToJoin }
    }

    /// Starts Join All: loads the space's pages not loaded yet (`findingAll`), then asks (`asking`) with the rooms it
    /// would join. Joins nothing.
    package func joinAll() {
        guard state.activity == .idle else {
            return
        }
        findRest()
    }

    /// Loads the next page for Join All's question, or asks once every page is loaded.
    private func findRest() {
        guard let after = nextBatch else {
            let question = JoinAllQuestion(rooms: joinable, asking: asking)
            move(to: copy(activity: question.rooms.isEmpty ? .idle : .asking(question), notice: question.rooms.isEmpty ? .nothingToJoin : nil))
            return
        }
        fetch(after: after, appending: state.children, activity: .findingAll)
    }

    /// Cancel on Join All's question, or while its pages load: nothing is joined, and the rooms loaded so far stay listed.
    package func cancelJoinAll() {
        switch state.activity {
        case .findingAll:
            loads.cancel()
            move(to: copy(activity: .idle, notice: nil))
        case .asking:
            move(to: copy(activity: .idle, notice: nil))
        case .idle, .loading, .joining, .joiningAll:
            return
        }
    }

    /// Join on Join All's question: joins exactly the rooms it named that are still not entered, one after another.
    package func confirmJoinAll() {
        guard case .asking(let question) = state.activity else {
            return
        }
        queue = question.rooms.filter { !entered($0) }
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
            var queued = state.queued
            switch end {
            case .finished(.joined):
                report.joined += 1
                joined.insert(child.id)
            case .finished(.queued):
                report.queued += 1
                queued.insert(child.id)
            case .finished(.failed), .finished(.refused): report.failed.append(Self.name(of: child))
            case .timedOut: report.unfinished.append(Self.name(of: child))
            }
            move(to: copy(joined: joined, queued: queued, activity: state.activity, notice: nil))
            nextJoin()
        }
    }

    /// What a room is called in Join All's question and report: its name, else its ID.
    package static func name(of child: SpaceChild) -> String {
        child.name?.revealForDisplay() ?? L10n.roomTitleUnnamed()
    }

    /// Requests a page and appends it to `earlier`; `activity` says whether Join All's question waits for it.
    private func fetch(after: String?, appending earlier: [SpaceChild], showing shown: [SpaceChild]? = nil, activity: SpaceExplorerActivity = .loading) {
        let forQuestion = activity == .findingAll
        let held = shown ?? earlier
        move(to: SpaceExplorerState(children: held, hasMore: after != nil, joined: state.joined, knocked: state.knocked, activity: activity, notice: nil, queued: state.queued))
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
                        activity: .idle, notice: nil, queued: state.queued))
                if forQuestion {
                    // A page that adds no room ends the walk: a server repeating itself never holds the question.
                    if state.children.count == earlier.count {
                        nextBatch = nil
                    }
                    findRest()
                }
            case .finished(.failed(let failure)):
                move(
                    to: SpaceExplorerState(
                        children: held, hasMore: after != nil, joined: state.joined, knocked: state.knocked, activity: .idle, notice: .failed(failure), queued: state.queued))
            case .timedOut:
                move(
                    to: SpaceExplorerState(
                        children: held, hasMore: after != nil, joined: state.joined, knocked: state.knocked, activity: .idle, notice: .timedOut, queued: state.queued))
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
        joined: Set<RoomId>? = nil, queued: Set<RoomId>? = nil, activity: SpaceExplorerActivity, notice: SpaceExplorerNotice?
    ) -> SpaceExplorerState {
        SpaceExplorerState(
            children: state.children, hasMore: state.hasMore, joined: joined ?? state.joined, knocked: state.knocked, activity: activity, notice: notice,
            queued: queued ?? state.queued)
    }
}

/// The running count of a "Join all".
nonisolated private struct JoinAllTally {
    /// Joined rooms.
    var joined = 0
    /// Queued joins.
    var queued = 0
    /// Failed rooms, by name.
    var failed: [String] = []
    /// Unfinished joins, by name.
    var unfinished: [String] = []

    /// The report of what has been counted.
    var report: JoinAllReport {
        JoinAllReport(joined: joined, queued: queued, failed: failed, unfinished: unfinished)
    }
}
