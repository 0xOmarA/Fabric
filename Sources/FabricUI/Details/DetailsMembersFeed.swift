package import FabricCore
package import FabricPresentation
package import FabricSync
internal import FabricStore
internal import FabricStrings
internal import Observation

/// Feeds the Members tab from the room's live member list (DESIGN.md 3.13.5, DC 9.3): at most once per frame it reads
/// the model's content and hands the tab its rows, the joined members (admins and moderators first, then the rest in
/// the list's order) and the invited ones, each with the role `RoomCapabilities.role(of:)` gives, and the partial-list
/// line while the list is partial. The model asks for the whole list when it opens on a partial one.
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
                requestFrame()
            }
        }
    }
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// Takes the rows.
    private let show: @MainActor (DetailsMembersContent) -> Void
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
        requestFrame()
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
        let rows = Self.rows(of: content, facts: facts)
        guard rows != shown else {
            return
        }
        shown = rows
        show(rows)
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        scheduler.requestFrame(for: self)
    }

    /// The Members tab's rows for `content` and `facts`.
    package static func rows(of content: MemberListContent, facts: DetailsMemberFacts) -> DetailsMembersContent {
        let items: [MemberListItem]
        let partial: Bool
        switch content {
        case .loaded(let output), .failedKeeping(let output, _):
            items = output.items
            if case .partial = output.coverage { partial = true } else { partial = false }
        case .loading, .failed:
            items = []
            partial = false
        }
        let members = items.map { member(of: $0, facts: facts) }
        let joined = zip(items, members).filter { $0.0.membership == .join }.map(\.1)
        let invited = zip(items, members).filter { $0.0.membership == .invite }.map(\.1)
        let knocking = zip(items, members).filter { $0.0.membership == .knock }.map(\.1)
        let ranked = joined.enumerated().sorted { left, right in
            let leftRank = rank(of: left.element.id, facts: facts)
            let rightRank = rank(of: right.element.id, facts: facts)
            return leftRank == rightRank ? left.offset < right.offset : leftRank < rightRank
        }.map(\.element)
        return DetailsMembersContent(
            addPeople: facts.canInvite, partial: partial,
            groups: [
                DetailsMemberGroup(kind: .askedToJoin, members: knocking), DetailsMemberGroup(kind: .joined, members: ranked),
                DetailsMemberGroup(kind: .invited, members: invited),
            ])
    }

    /// A member row of `item`.
    static func member(of item: MemberListItem, facts: DetailsMemberFacts) -> DetailsMember {
        let name = SenderText.text(of: item.label).revealForDisplay()
        return DetailsMember(
            id: item.id, name: name, avatar: .personMonogram(userID: item.id.rawValue, name: name), isYou: item.id == facts.own,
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
