package import FabricCore
package import Foundation
internal import FabricStrings

/// The Members tab's rows (DESIGN.md 3.13.5): Add People where the user may invite, the partial-list line, then the
/// groups in order (Asked to Join, Joined, Invited), each under its header.
///
/// ```swift
/// let members = DetailsMembersContent(addPeople: true, partial: false, groups: [DetailsMemberGroup(kind: .joined, members: joined)])
/// ```
nonisolated package struct DetailsMembersContent: Sendable, Hashable {
    /// Whether the Add People row shows (the user's power reaches the room's `invite` level).
    package let addPeople: Bool
    /// Whether the member list is partial: "Loading all members…" sits under Add People.
    package let partial: Bool
    /// The groups with members, in order.
    package let groups: [DetailsMemberGroup]

    /// Rows of these parts; empty groups are left out.
    package init(addPeople: Bool, partial: Bool, groups: [DetailsMemberGroup]) {
        self.addPeople = addPeople
        self.partial = partial
        self.groups = groups.filter { !$0.members.isEmpty }
    }

    /// Everyone the tab lists, which the tab's count shows.
    package var count: Int {
        groups.reduce(0) { $0 + $1.members.count }
    }

    /// The requests to join waiting.
    package var requests: Int {
        groups.first { $0.kind == .askedToJoin }?.members.count ?? 0
    }

    /// The table's rows, top to bottom.
    package var rows: [DetailsMemberListRow] {
        var rows: [DetailsMemberListRow] = []
        if addPeople {
            rows.append(.addPeople)
        }
        if partial {
            rows.append(.loadingAll)
        }
        for group in groups {
            rows.append(.header(group.kind, count: group.members.count))
            rows += group.members.map(DetailsMemberListRow.member)
        }
        return rows
    }
}

/// One row of the Members table.
nonisolated package enum DetailsMemberListRow: Sendable, Hashable {
    /// Add People, 52 pt.
    case addPeople
    /// "Loading all members…".
    case loadingAll
    /// A group's 28 pt header with its count.
    case header(DetailsMemberGroupKind, count: Int)
    /// A member, 52 pt.
    case member(DetailsMember)

    /// The row's height.
    package var height: CGFloat {
        switch self {
        case .addPeople, .member: DetailsMetrics.memberRow
        case .loadingAll: 24
        case .header: DetailsMetrics.groupHeader
        }
    }
}

/// A group of the Members tab.
nonisolated package struct DetailsMemberGroup: Sendable, Hashable {
    /// Which group.
    package let kind: DetailsMemberGroupKind
    /// Its people, in order.
    package let members: [DetailsMember]

    /// A group of `members`.
    package init(kind: DetailsMemberGroupKind, members: [DetailsMember]) {
        self.kind = kind
        self.members = members
    }
}

/// The Members tab's groups, in their order.
nonisolated package enum DetailsMemberGroupKind: Sendable, Hashable, CaseIterable {
    /// Members whose membership is `knock`.
    case askedToJoin
    /// Joined members.
    case joined
    /// Invited members and pending third-party invitations.
    case invited

    /// The header's words.
    var title: String {
        switch self {
        case .askedToJoin: L10n.detailsGroupAskedToJoin()
        case .joined: L10n.detailsGroupJoined()
        case .invited: L10n.detailsGroupInvited()
        }
    }
}

/// One person of the Members tab (3.13.5).
nonisolated package struct DetailsMember: Sendable, Hashable, Identifiable {
    /// The person.
    package let id: UserId
    /// The disambiguated name.
    package let name: String
    /// The 36 pt avatar.
    package let avatar: AvatarContent
    /// Whether this is the user: "(you)" follows the name.
    package let isYou: Bool
    /// Whether the person is verified: the seal follows the name.
    package let isVerified: Bool
    /// The short presence, nil when none was ever received.
    package let presence: DetailsPresence?
    /// The status message, if any.
    package let status: String?
    /// The role words trailing ("Admin"), if any.
    package let role: String?

    /// A member row.
    package init(
        id: UserId, name: String, avatar: AvatarContent, isYou: Bool = false, isVerified: Bool = false, presence: DetailsPresence? = nil,
        status: String? = nil, role: String? = nil
    ) {
        self.id = id
        self.name = name
        self.avatar = avatar
        self.isYou = isYou
        self.isVerified = isVerified
        self.presence = presence
        self.status = status
        self.role = role
    }

    /// The line under the name: the short presence and the status, "Online · In a meeting"; nil with neither.
    package var detail: String? {
        let parts = [presence?.shortText, status].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A person's presence as the details show it (3.13.12).
nonisolated package enum DetailsPresence: Sendable, Hashable {
    /// Every online state: the dot.
    case online
    /// `unavailable`: the ring.
    case away
    /// Offline with a last-active time, already worded ("Last active 2h ago").
    case lastActive(String)
    /// Offline with no last-active time.
    case offline(String)

    /// The short form a member row shows.
    package var shortText: String {
        switch self {
        case .online: L10n.detailsOnline()
        case .away: L10n.detailsAway()
        case .lastActive(let words), .offline(let words): words
        }
    }

    /// The avatar's mark.
    var mark: AvatarMark {
        switch self {
        case .online: .presence(.online)
        case .away: .presence(.away)
        case .lastActive, .offline: .none
        }
    }
}

/// What the profile panel and the person page show (DESIGN.md 3.13.3).
///
/// ```swift
/// let profile = ProfileContent(
///     context: .person("Alice Chen"), photo: .personMonogram(userID: alice, name: "Alice Chen"), name: "Alice Chen",
///     userID: alice, isVerified: false, presence: .online, status: nil, localTime: nil, buttons: [.call, .overflow], cards: cards)
/// ```
nonisolated package struct ProfileContent: Sendable, Hashable {
    /// The conversation the panel belongs to, named in its context row; nil for a page pushed inside the sheet.
    package let context: ProfileContext?
    /// The photo or monogram.
    package let photo: AvatarContent
    /// The display name.
    package let name: String
    /// The user ID.
    package let userID: String
    /// Whether the person is verified: the seal follows the name.
    package let isVerified: Bool
    /// The presence line, nil when none was ever received.
    package let presence: DetailsPresence?
    /// The status message, if any.
    package let status: String?
    /// The Local Time line's time ("4:12 PM"), nil where the line is absent.
    package let localTime: String?
    /// The buttons row's buttons, in order; empty on the user's own page.
    package let buttons: [ProfileButton]
    /// The cards under the buttons, top to bottom.
    package let cards: [DetailsCard]

    /// A profile of these parts.
    package init(
        context: ProfileContext?, photo: AvatarContent, name: String, userID: String, isVerified: Bool, presence: DetailsPresence?, status: String?,
        localTime: String?, buttons: [ProfileButton], cards: [DetailsCard]
    ) {
        self.context = context
        self.photo = photo
        self.name = name
        self.userID = userID
        self.isVerified = isVerified
        self.presence = presence
        self.status = status
        self.localTime = localTime
        self.buttons = buttons
        self.cards = cards
    }
}

/// The conversation a profile panel belongs to.
nonisolated package enum ProfileContext: Sendable, Hashable {
    /// A one-to-one conversation: `bubble.left` and the person's name.
    case person(String)
    /// A room: `number` or `lock` and its name.
    case room(name: String, isPublic: Bool)
}

/// A button of the profile's buttons row.
nonisolated package enum ProfileButton: Sendable, Hashable {
    /// Message (the person page).
    case message
    /// The call split button (the Person kind).
    case call
    /// The overflow (`ellipsis`).
    case overflow
}
