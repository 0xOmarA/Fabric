package import FabricCore
package import FabricPresentation
package import FabricSync
internal import FabricProtocol
internal import FabricStore
internal import FabricStrings
internal import SwiftUI

/// Feeds the Members tab from the room's live member list (DESIGN.md 3.13.5, DC 9.3): at most once per frame it reads
/// the model's content and hands the tab its rows: the requests to join, the joined members (creators and admins first,
/// then moderators, then the rest in the list's order) and the invited ones, each with the role
/// `RoomCapabilities.role(of:)` gives and its photo, every group counted in full though the joined and invited are
/// paged, and the partial-list line while the list is partial. The model asks for the whole list when it opens on a
/// partial one; the tab asks for the next page (`loadMore()`) as it scrolls near the end of the rows loaded.
///
/// ```swift
/// let feed = DetailsMembersFeed(model: members, facts: facts, scheduler: scheduler, clock: clock) { rows in sheet.showMembers(rows) }
/// ```
package final class DetailsMembersFeed: FrameClient {
    /// The room's member list.
    package let model: MemberListModel
    /// What the rows read besides the members: the user, the Add People gate and the roles.
    package var facts: DetailsMemberFacts {
        didSet {
            if facts != oldValue {
                model.lead(leading)
                requestFrame()
            }
        }
    }
    /// The people the tab lists alone while set (the composer's Show People… list of people with devices they have not
    /// verified), led to the list's first pages so they load first; nil lists everyone.
    package var only: Set<UserId>? {
        didSet {
            if only != oldValue {
                model.lead(leading)
                requestFrame()
            }
        }
    }
    /// Reads the names of each member's devices they have not verified, which get no keys here, once per frame (the
    /// conversation's trust as the window last read it): their row says them. Setting it draws the rows again.
    package var withoutKeys: @MainActor () -> (UserId) -> [String] = { { _ in [] } } {
        didSet { requestFrame() }
    }
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The clock and cancellable delay for the first read's skeleton.
    private let clock: any Clock<Duration>
    /// Work for the current loading state.
    private let loadingWait = ModelTasks()
    /// Whether the model is reading the first page.
    private var loading = false
    /// Whether the first read has taken long enough to draw a skeleton.
    private var showSkeleton = false
    /// The query last typed, which may be ahead of the rows the store has read.
    private var requestedFilter = MemberFilter("")
    /// Formats the time on an Asked to Join row.
    private let requestTime: @MainActor (ServerInstant) -> String
    /// Takes the rows.
    private let show: @MainActor (DetailsMembersContent) -> Void
    /// Reads the presence the runtime holds, once per frame: the lookup it returns gives a member's latest report, whose
    /// state the row draws as Slack's dot after the name and whose status message its tooltip and label give; nil while
    /// none was received (and always for a guest, which receives none). Setting it draws the rows again.
    package var presence: @MainActor () -> (UserId) -> DetailsMemberPresence? = { { _ in nil } } {
        didSet { requestFrame() }
    }
    /// Reads whether the account verified each member, once per frame (EI's trust as the window last read it,
    /// DESIGN.md 3.14.5): a verified member's row draws the seal after the name and says "Verified". Setting it draws the
    /// rows again.
    package var verified: @MainActor () -> (UserId) -> Bool = { { _ in false } } {
        didSet { requestFrame() }
    }
    /// The rows shown last.
    package private(set) var shown: DetailsMembersContent?
    /// Whether a frame is asked for.
    private var frameRequest = ControllerFrameRequest.idle

    /// A feed of `model`'s members with `facts`, handing each new set of rows to `show` at `scheduler`'s frames.
    package init(
        model: MemberListModel, facts: DetailsMemberFacts, scheduler: any FrameScheduling, clock: any Clock<Duration>,
        requestTime: @escaping @MainActor (ServerInstant) -> String = DetailsMembersFeed.currentRequestTime,
        show: @escaping @MainActor (DetailsMembersContent) -> Void
    ) {
        self.model = model
        self.facts = facts
        self.scheduler = scheduler
        self.clock = clock
        self.show = show
        self.requestTime = requestTime
        model.lead(Self.privileged(facts))
        requestFrame()
    }

    /// Who the list leads with: the people `only` keeps, then the privileged members not among them; each once, or the
    /// list would show twice an admin it is filtered to.
    private var leading: [UserId] {
        let kept = only.map { $0.sorted { $0.rawValue < $1.rawValue } } ?? []
        return kept + Self.privileged(facts).filter { !(only?.contains($0) ?? false) }
    }

    /// The members the joined group leads with wherever the list's pages reach (3.13.5): the creators and the users the
    /// power levels name at the moderator level or above, creators and admins first, then moderators, each by user ID.
    package static func privileged(_ facts: DetailsMemberFacts) -> [UserId] {
        guard case .known(let power) = facts.capabilities.powerReading else {
            return []
        }
        let named: Set<UserId> = Set(power.levels.users.keys).union(power.creators.users)
        var ranked: [(user: UserId, rank: Int)] = []
        for user in named {
            let rank = rank(of: user, facts: facts)
            if rank < 2 {
                ranked.append((user, rank))
            }
        }
        ranked.sort { left, right in
            left.rank == right.rank ? left.user.rawValue < right.user.rawValue : left.rank < right.rank
        }
        return ranked.map(\.user)
    }

    /// Reads the model and hands on rows that differ from the last.
    package func frame(_ tick: FrameTick) {
        frameRequest = .idle
        showNow()
    }

    /// Hands on the rows the model holds now, if they differ from the last, without waiting for a frame: the details
    /// sheet's Members tab takes its first rows this way before the sheet appears.
    package func showNow() {
        let content = withObservationTracking {
            model.content
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        if case .loading = content {
            updateLoading(true)
        } else {
            updateLoading(false)
        }
        let rows = Self.rows(
            of: content, facts: facts, presence: presence(), verified: verified(), withoutKeys: withoutKeys(), only: only, showSkeleton: showSkeleton,
            requestedFilter: requestedFilter, requestTime: requestTime)
        guard rows != shown else {
            return
        }
        shown = rows
        show(rows)
    }

    /// Starts a single wait per first read and drops its skeleton as soon as that read ends.
    private func updateLoading(_ loading: Bool) {
        guard self.loading != loading else {
            return
        }
        self.loading = loading
        loadingWait.cancelAll()
        showSkeleton = false
        guard loading else {
            return
        }
        let clock = clock
        loadingWait.spawn { [weak self] in
            guard (try? await clock.sleep(for: .seconds(MotionToken.loadingDelay.seconds))) != nil, let self, self.loading else {
                return
            }
            self.showSkeleton = true
            self.requestFrame()
        }
    }

    /// Tries the local read again while the current failure can recover.
    package func retry() {
        guard shown?.feedback == .failed(canRetry: true) else {
            return
        }
        model.refresh()
    }

    /// Grows the page by one when more members follow the rows shown.
    package func loadMore() {
        model.loadMore()
    }

    /// Lists only the members Find members' `text` finds; every member for empty text.
    package func find(_ text: String) {
        let filter = MemberFilter(text)
        guard requestedFilter != filter else { return }
        requestedFilter = filter
        model.find(text)
        requestFrame()
    }

    /// Someone's presence changed: the rows are drawn again at the next frame, if they differ.
    package func presenceChanged() {
        requestFrame()
    }

    /// Someone's trust changed: the rows are drawn again at the next frame, if they differ.
    package func trustChanged() {
        requestFrame()
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        scheduler.requestFrame(for: self)
    }

    /// The Members tab's rows for `content` and `facts`, each member with the presence and status message `presence` gives and the seal
    /// where `verified` says the account verified them.
    package static func rows(
        of content: MemberListContent, facts: DetailsMemberFacts, presence: (UserId) -> DetailsMemberPresence? = { _ in nil },
        verified: (UserId) -> Bool = { _ in false }, withoutKeys: (UserId) -> [String] = { _ in [] }, only: Set<UserId>? = nil, showSkeleton: Bool = false,
        requestedFilter: MemberFilter? = nil, requestTime: (ServerInstant) -> String = DetailsMembersFeed.currentRequestTime
    ) -> DetailsMembersContent {
        let feedback: DetailsMembersContent.Feedback
        let output: MemberListOutput?
        switch content {
        case .loading:
            (feedback, output) = (showSkeleton ? .loading : .none, nil)
        case .failed(let failure):
            (feedback, output) = (.failed(canRetry: failure.failureClass(under: .salvageReadOnly) == .storageTransient), nil)
        case .failedKeeping(let kept, let failure):
            (feedback, output) = (.failed(canRetry: failure.failureClass(under: .salvageReadOnly) == .storageTransient), kept)
        case .loaded(let shown):
            (feedback, output) = (.none, shown)
        }
        if let output {
            return rows(
                of: output, facts: facts, presence: presence, verified: verified, withoutKeys: withoutKeys, only: only, feedback: feedback,
                requestedFilter: requestedFilter ?? output.filter, requestTime: requestTime)
        }
        let filtered = only != nil
        return DetailsMembersContent(
            addPeople: facts.canInvite && !filtered, partial: !filtered,
            groups: [.init(kind: .joined, members: [], total: filtered ? only?.count : facts.knownJoined)], filtered: filtered, feedback: feedback,
            joinedInRoom: filtered ? facts.roomJoined : nil)
    }

    /// The Members tab's rows for one page of the list.
    private static func rows(
        of output: MemberListOutput, facts: DetailsMemberFacts, presence: (UserId) -> DetailsMemberPresence?, verified: (UserId) -> Bool,
        withoutKeys: (UserId) -> [String], only: Set<UserId>?, feedback: DetailsMembersContent.Feedback, requestedFilter: MemberFilter,
        requestTime: (ServerInstant) -> String
    ) -> DetailsMembersContent {
        let keeps: (MemberListItem) -> Bool = { item in only?.contains(item.id) ?? true }
        let partial: Bool
        if case .partial = output.coverage { partial = true } else { partial = false }
        let items = output.items.filter(keeps)
        let members = items.map { member(of: $0, facts: facts, presence: presence, verified: verified, withoutKeys: withoutKeys, listsDevices: only != nil) }
        let leading = output.leading.filter(keeps).map {
            member(of: $0, facts: facts, presence: presence, verified: verified, withoutKeys: withoutKeys, listsDevices: only != nil)
        }
        let led = Set(leading.map(\.id))
        let joined = leading + zip(items, members).filter { $0.0.membership == .join && !led.contains($0.0.id) }.map(\.1)
        let invited = zip(items, members).filter { $0.0.membership == .invite }.map(\.1)
        let knocking = output.knocking.filter { $0.membership == .knock && keeps($0) }.map { item in
            let request = DetailsMember.Request(reason: item.requestReason?.revealForDisplay(), time: item.requestedAt.map(requestTime))
            var asking = member(of: item, facts: facts, presence: presence, verified: verified, withoutKeys: withoutKeys, listsDevices: only != nil, request: request)
                .answering(DetailsRequestAnswers.of(item.id, capabilities: facts.capabilities))
            // A request whose member event carries no display name keeps the short name the app gives such a person, and
            // says whose request it is with the full user ID beside it (C-112: the row read only "sam").
            if case .userId(let user) = item.label, asking.aside == nil {
                asking.aside = user.rawValue
            }
            return asking
        }
        let ranked = joined.enumerated().sorted { left, right in
            let leftRank = rank(of: left.element.id, facts: facts)
            let rightRank = rank(of: right.element.id, facts: facts)
            return leftRank == rightRank ? left.offset < right.offset : leftRank < rightRank
        }.map(\.element)
        let more: Bool
        if case .available = output.more, feedback == .none { more = true } else { more = false }
        let joinedTotal: Int
        switch output.present {
        case .counted(let present): joinedTotal = max(Int(present) - output.invited, 0)
        case .notCounted: joinedTotal = joined.count
        }
        let invitations = output.pendingInvites.entries
        let people = invitations.isEmpty
            ? [:] : Dictionary(output.leading.map { ($0.id, $0.label) } + output.items.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        let pending = invitations.map { entry in
            let sender = people[entry.inviter].map { SenderText.text(of: $0).revealForDisplay() } ?? entry.inviter.rawValue
            return DetailsPendingInvite(token: entry.token, name: entry.displayName.revealForDisplay(), revocable: facts.canInvite, inviter: sender)
        }
        // While only some people are listed, each group counts the people it shows: the room's totals would say more
        // people are listed than the filter keeps, and no more pages are asked for once the led people are loaded.
        let filtered = only != nil
        let searching = !output.filter.isEmpty
        let noMatches = searching && output.filter == requestedFilter && feedback == .none && ranked.isEmpty && invited.isEmpty && knocking.isEmpty
        return DetailsMembersContent(
            addPeople: facts.canInvite && !filtered && !searching, partial: (partial || feedback != .none) && !filtered,
            groups: [
                DetailsMemberGroup(kind: .askedToJoin, members: knocking, total: filtered ? knocking.count : output.knocks),
                DetailsMemberGroup(kind: .joined, members: ranked, total: filtered ? ranked.count : joinedTotal),
                DetailsMemberGroup(kind: .invited, members: invited, total: filtered ? invited.count : output.invited),
            ], more: more && !filtered, pendingInvites: filtered || searching ? [] : pending, filtered: filtered, feedback: noMatches ? .noMatches : feedback,
            joinedInRoom: filtered || searching ? facts.roomJoined : nil, filter: output.filter)
    }

    /// A member row of `item`, with the presence and status message `presence` gives a joined member (a request or an
    /// invitation shows neither, as Slack lists only its members' presence), verified where `verified` says so.
    static func member(
        of item: MemberListItem, facts: DetailsMemberFacts, presence: (UserId) -> DetailsMemberPresence?, verified: (UserId) -> Bool = { _ in false },
        withoutKeys: (UserId) -> [String] = { _ in [] }, listsDevices: Bool = false, request: DetailsMember.Request? = nil
    ) -> DetailsMember {
        let name = SenderText.text(of: item.label).revealForDisplay()
        let photo: MxcUri?
        switch item.avatar {
        case .media(let uri): photo = uri
        case .none: photo = nil
        }
        let reported = item.membership == .join ? presence(item.id) : nil
        let unverified = item.id == facts.own ? [] : withoutKeys(item.id)
        var member = DetailsMember(
            id: item.id, name: name, avatar: .defaultAvatar(userID: item.id), photo: photo, isYou: item.id == facts.own,
            isVerified: item.id != facts.own && verified(item.id), presence: reported?.presence, status: reported?.status,
            role: listsDevices && !unverified.isEmpty ? L10n.trustMemberDevicesNotVerified(devices: unverified.joined(separator: ", ")) : roleWords(of: item.id, facts: facts),
            unverifiedDevices: unverified, request: request)
        member.aside = item.aside?.text
        return member
    }

    /// Formats request times for a standalone Members feed.
    nonisolated package static func currentRequestTime(_ time: ServerInstant) -> String {
        RelativeTimeStyle(formatter: .current).listTime(of: time, now: .now)
    }

    /// Where a joined member sorts: creators and admins, then moderators, then the rest.
    private static func rank(of user: UserId, facts: DetailsMemberFacts) -> Int {
        guard case .known(let role) = facts.capabilities.role(of: user) else {
            return 2
        }
        switch role {
        case .creator, .admin: return 0
        case .moderator: return 1
        case .member: return 2
        }
    }

    /// The role words of `user` (3.13.5): Creator, Admin, Moderator, or none.
    static func roleWords(of user: UserId, facts: DetailsMemberFacts) -> String? {
        guard case .known(let role) = facts.capabilities.role(of: user) else {
            return nil
        }
        switch role {
        case .creator: return L10n.detailsRoleCreator()
        case .admin: return L10n.detailsRoleAdmin()
        case .moderator: return L10n.detailsRoleModerator()
        case .member: return nil
        }
    }
}

/// What a member's row shows of their latest presence report (3.13.12): the short presence, Slack's dot after the name,
/// and the status message (`status_msg`), which the row's tooltip and VoiceOver give after it ("Online, In a meeting").
nonisolated package struct DetailsMemberPresence: Sendable, Equatable {
    /// The short presence; nil for a state the row draws nothing for.
    package let presence: DetailsPresence?
    /// The status message; nil without one.
    package let status: String?

    /// A report's presence and status message.
    package init(presence: DetailsPresence?, status: String? = nil) {
        self.presence = presence
        self.status = status
    }
}

/// What the Members tab reads besides the member list.
nonisolated package struct DetailsMemberFacts: Sendable, Equatable {
    /// The user: "(you)" follows their name.
    package let own: UserId
    /// Whether Add People shows: the user's power reaches the room's `invite` level.
    package let canInvite: Bool
    /// The user's capabilities in the room, which give each member's role.
    package let capabilities: RoomCapabilities
    /// The joined count already read with the room facts.
    package let knownJoined: Int

    /// The room's joined members for the Members tab while a search or filter narrows the list (V2N-11), when known.
    var roomJoined: Int? {
        knownJoined > 0 ? knownJoined : nil
    }

    /// Facts of these parts.
    package init(own: UserId, canInvite: Bool, capabilities: RoomCapabilities, knownJoined: Int = 0) {
        self.own = own
        self.canInvite = canInvite
        self.capabilities = capabilities
        self.knownJoined = knownJoined
    }
}
