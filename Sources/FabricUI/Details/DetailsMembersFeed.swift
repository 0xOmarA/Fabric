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
/// let feed = DetailsMembersFeed(model: members, facts: facts, scheduler: scheduler) { rows in sheet.showMembers(rows) }
/// ```
package final class DetailsMembersFeed: FrameClient {
    /// The room's member list.
    package let model: MemberListModel
    /// What the rows read besides the members: the user, the Add People gate and the roles.
    package var facts: DetailsMemberFacts {
        didSet {
            if facts != oldValue {
                model.lead(Self.privileged(facts))
                requestFrame()
            }
        }
    }
    /// Where frames come from.
    private let scheduler: any FrameScheduling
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
    package init(model: MemberListModel, facts: DetailsMemberFacts, scheduler: any FrameScheduling, show: @escaping @MainActor (DetailsMembersContent) -> Void) {
        self.model = model
        self.facts = facts
        self.scheduler = scheduler
        self.show = show
        model.lead(Self.privileged(facts))
        requestFrame()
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
        let content = withObservationTracking {
            model.content
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        let rows = Self.rows(of: content, facts: facts, presence: presence(), verified: verified())
        guard rows != shown else {
            return
        }
        shown = rows
        show(rows)
    }

    /// Grows the page by one when more members follow the rows shown.
    package func loadMore() {
        model.loadMore()
    }

    /// Lists only the members Find members' `text` finds; every member for empty text.
    package func find(_ text: String) {
        model.find(text)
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
        verified: (UserId) -> Bool = { _ in false }
    ) -> DetailsMembersContent {
        guard case .loaded(let output) = content else {
            if case .failedKeeping(let output, _) = content {
                return rows(of: output, facts: facts, presence: presence, verified: verified)
            }
            return DetailsMembersContent(addPeople: facts.canInvite, partial: false, groups: [])
        }
        return rows(of: output, facts: facts, presence: presence, verified: verified)
    }

    /// The Members tab's rows for one page of the list.
    private static func rows(
        of output: MemberListOutput, facts: DetailsMemberFacts, presence: (UserId) -> DetailsMemberPresence?, verified: (UserId) -> Bool
    ) -> DetailsMembersContent {
        let partial: Bool
        if case .partial = output.coverage { partial = true } else { partial = false }
        let items = output.items
        let members = items.map { member(of: $0, facts: facts, presence: presence, verified: verified) }
        let leading = output.leading.map { member(of: $0, facts: facts, presence: presence, verified: verified) }
        let led = Set(leading.map(\.id))
        let joined = leading + zip(items, members).filter { $0.0.membership == .join && !led.contains($0.0.id) }.map(\.1)
        let invited = zip(items, members).filter { $0.0.membership == .invite }.map(\.1)
        let knocking = output.knocking.filter { $0.membership == .knock }.map { item in
            member(of: item, facts: facts, presence: presence, verified: verified).answering(DetailsRequestAnswers.of(item.id, capabilities: facts.capabilities))
        }
        let ranked = joined.enumerated().sorted { left, right in
            let leftRank = rank(of: left.element.id, facts: facts)
            let rightRank = rank(of: right.element.id, facts: facts)
            return leftRank == rightRank ? left.offset < right.offset : leftRank < rightRank
        }.map(\.element)
        let more: Bool
        if case .available = output.more { more = true } else { more = false }
        let joinedTotal: Int
        switch output.present {
        case .counted(let present): joinedTotal = max(Int(present) - output.invited, 0)
        case .notCounted: joinedTotal = joined.count
        }
        let pending = output.pendingInvites.entries.map { entry in
            DetailsPendingInvite(token: entry.token, name: entry.displayName.revealForDisplay(), revocable: facts.canInvite)
        }
        return DetailsMembersContent(
            addPeople: facts.canInvite, partial: partial,
            groups: [
                DetailsMemberGroup(kind: .askedToJoin, members: knocking, total: output.knocks),
                DetailsMemberGroup(kind: .joined, members: ranked, total: joinedTotal),
                DetailsMemberGroup(kind: .invited, members: invited, total: output.invited),
            ], more: more, pendingInvites: pending)
    }

    /// A member row of `item`, with the presence and status message `presence` gives a joined member (a request or an
    /// invitation shows neither, as Slack lists only its members' presence), verified where `verified` says so.
    static func member(
        of item: MemberListItem, facts: DetailsMemberFacts, presence: (UserId) -> DetailsMemberPresence?, verified: (UserId) -> Bool = { _ in false }
    ) -> DetailsMember {
        let name = SenderText.text(of: item.label).revealForDisplay()
        let photo: MxcUri?
        switch item.avatar {
        case .media(let uri): photo = uri
        case .none: photo = nil
        }
        let reported = item.membership == .join ? presence(item.id) : nil
        return DetailsMember(
            id: item.id, name: name, avatar: .defaultAvatar(userID: item.id.rawValue), photo: photo, isYou: item.id == facts.own,
            isVerified: item.id != facts.own && verified(item.id), presence: reported?.presence, status: reported?.status,
            role: roleWords(of: item.id, facts: facts))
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

    /// Facts of these parts.
    package init(own: UserId, canInvite: Bool, capabilities: RoomCapabilities) {
        self.own = own
        self.canInvite = canInvite
        self.capabilities = capabilities
    }
}
