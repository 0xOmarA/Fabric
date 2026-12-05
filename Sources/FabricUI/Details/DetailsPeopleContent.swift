package import FabricCore
package import Foundation
internal import FabricStrings

/// The Members tab's rows (DESIGN.md 3.13.5): Add People where the user may invite, the partial-list line, then the
/// groups in 3.13.5's order (Asked to Join, Joined, Invited) whatever order they are given in, each under its header
/// with the group's whole count; joined members alone take no header, as Slack's channel members. A long list is paged: the rows hold what is loaded, `more` says more follow, and the
/// counts are every member's, loaded or not.
///
/// ```swift
/// let members = DetailsMembersContent(addPeople: true, partial: false, groups: [DetailsMemberGroup(kind: .joined, members: joined)])
/// ```
nonisolated package struct DetailsMembersContent: Sendable, Hashable {
    /// Feedback for the member list's first or most recent read.
    nonisolated package enum Feedback: Sendable, Hashable {
        /// The read supplied rows or confirmed an empty list.
        case none
        /// The first read is pending and its skeleton delay elapsed.
        case loading
        /// The read failed. A transient store failure permits retry.
        case failed(canRetry: Bool)
        /// The current Find members query has completed with no matches.
        case noMatches
    }

    /// The inline feedback that accompanies the list.
    package let feedback: Feedback
    /// Whether the Add People row shows (the user's power reaches the room's `invite` level).
    package let addPeople: Bool
    /// Whether the member list is partial: "Loading all members…" sits under Add People.
    package let partial: Bool
    /// The groups with members loaded, in 3.13.5's order.
    package let groups: [DetailsMemberGroup]
    /// Whether more members follow the loaded rows: the table asks for them as it nears its end.
    package let more: Bool
    /// Everyone the tab lists, loaded or not, which the tab's count shows.
    package let count: Int
    /// The requests to join waiting, loaded or not.
    package let requests: Int
    /// The joined members, loaded or not: the Members tab's number, as the header's "N members" (N28L-6: the number took a
    /// person still asking to join for a member). While a search or the unverified-people filter narrows the list it is
    /// the room's number all the same (V2N-11: a search that found nobody made the tab read "Members 0" for a room of 3).
    package let joined: Int
    /// The pending invitations by email, listed in the Invited group after the invited members.
    package let pendingInvites: [DetailsPendingInvite]
    /// Whether the tab lists only the people with devices that are not verified (the composer's Show People…).
    package let filtered: Bool

    /// Rows of these parts; groups with no member loaded are left out, though their members count. `pendingInvites`
    /// join the Invited group, whose header counts them with its members. `joinedInRoom`, when given, is the room's joined
    /// members for the tab while the groups count only what a search or filter keeps.
    package init(
        addPeople: Bool, partial: Bool, groups: [DetailsMemberGroup], more: Bool = false, pendingInvites: [DetailsPendingInvite] = [],
        filtered: Bool = false, feedback: Feedback = .none, joinedInRoom: Int? = nil
    ) {
        self.feedback = feedback
        self.pendingInvites = pendingInvites
        self.filtered = filtered
        self.addPeople = addPeople
        self.partial = partial
        self.more = more
        let order = DetailsMemberGroupKind.allCases
        self.groups = groups.filter { !$0.members.isEmpty }.sorted { (order.firstIndex(of: $0.kind) ?? 0) < (order.firstIndex(of: $1.kind) ?? 0) }
        count = groups.reduce(0) { $0 + $1.total } + pendingInvites.count
        requests = groups.filter { $0.kind == .askedToJoin }.reduce(0) { $0 + $1.total }
        joined = joinedInRoom ?? groups.filter { $0.kind == .joined }.reduce(0) { $0 + $1.total }
    }

    /// The table's rows, top to bottom.
    package var rows: [DetailsMemberListRow] {
        var rows: [DetailsMemberListRow] = []
        if addPeople {
            rows.append(.addPeople)
        }
        if filtered {
            rows.append(.filterLine)
        }
        if partial {
            rows.append(.loadingAll)
        }
        // Slack lists a channel's members under no header: the header shows only where another group (asked to join,
        // invited) sets the joined members apart.
        let headed = groups.count > 1 || groups.first?.kind != .joined || !pendingInvites.isEmpty
        for group in groups {
            if headed {
                rows.append(.header(group.kind, count: group.total + (group.kind == .invited ? pendingInvites.count : 0)))
            }
            rows += group.members.map(DetailsMemberListRow.member)
            if group.kind == .invited {
                rows += pendingInvites.map(DetailsMemberListRow.pendingInvite)
            }
        }
        if !pendingInvites.isEmpty, !groups.contains(where: { $0.kind == .invited }) {
            rows.append(.header(.invited, count: pendingInvites.count))
            rows += pendingInvites.map(DetailsMemberListRow.pendingInvite)
        }
        return rows
    }
}

/// Which person or line a row of the Members tab is, whatever its content: a member by user ID, a group's header by its
/// group, a pending invitation by itself. Two lists keep a row when both hold its slot.
nonisolated enum DetailsMemberListSlot: Hashable {
    /// Add People.
    case addPeople
    /// "Loading all members…".
    case loadingAll
    /// The line over a filtered list.
    case filterLine
    /// A group's header.
    case header(DetailsMemberGroupKind)
    /// A member.
    case member(UserId)
    /// A pending invitation by email.
    case pendingInvite(DetailsPendingInvite)

    /// The slot of `row`.
    init(_ row: DetailsMemberListRow) {
        switch row {
        case .addPeople: self = .addPeople
        case .loadingAll: self = .loadingAll
        case .filterLine: self = .filterLine
        case .header(let kind, _): self = .header(kind)
        case .member(let member): self = .member(member.id)
        case .pendingInvite(let invite): self = .pendingInvite(invite)
        }
    }
}

/// One row of the Members table.
nonisolated package enum DetailsMemberListRow: Sendable, Hashable {
    /// Add People, 60 pt.
    case addPeople
    /// "Loading all members…".
    case loadingAll
    /// The line over a list of only the people with devices that are not verified, which lists everyone again.
    case filterLine
    /// A group's 28 pt header with its count.
    case header(DetailsMemberGroupKind, count: Int)
    /// A member, 60 pt.
    case member(DetailsMember)
    /// A pending invitation by email, 60 pt.
    case pendingInvite(DetailsPendingInvite)

    /// The row's height.
    package var height: CGFloat {
        switch self {
        case .addPeople, .member, .pendingInvite: DetailsMetrics.memberRow
        case .loadingAll, .filterLine: 24
        case .header: DetailsMetrics.groupHeader
        }
    }
}

/// A group of the Members tab.
nonisolated package struct DetailsMemberGroup: Sendable, Hashable {
    /// Which group.
    package let kind: DetailsMemberGroupKind
    /// Its people loaded so far, in order.
    package let members: [DetailsMember]
    /// How many people the group holds, loaded or not; never fewer than `members`.
    package let total: Int

    /// A group of `members` out of `total` (all of them when nil).
    package init(kind: DetailsMemberGroupKind, members: [DetailsMember], total: Int? = nil) {
        self.kind = kind
        self.members = members
        self.total = max(total ?? members.count, members.count)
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
    /// The name alone (`PersonName`).
    package let name: String
    /// What the row shows dimmed beside the name (`PersonAside`'s text): the user ID while another member of the room
    /// has exactly this name.
    package var aside: String? = nil
    /// The 36 pt avatar: the monogram the row draws until the photo arrives, and in its place without one.
    package let avatar: AvatarContent
    /// The person's photo, from their member event, if any.
    package let photo: MxcUri?
    /// Whether this is the user: "(you)" follows the name.
    package let isYou: Bool
    /// Whether the person is verified: the seal follows the name.
    package let isVerified: Bool
    /// The names of the person's devices they have not verified, which get no keys here: their row says them (DESIGN
    /// 3.11.8); empty for none.
    package let unverifiedDevices: [String]
    /// Whether the person has a device they have not verified.
    package var hasDeviceWithoutKeys: Bool {
        !unverifiedDevices.isEmpty
    }
    /// The short presence, nil when none was ever received.
    package let presence: DetailsPresence?
    /// The status message, if any.
    package let status: String?
    /// The role words trailing ("Admin"), if any.
    package let role: String?
    /// The person's reason and its formatted time for a request to join.
    package let request: Request?

    /// The visible and spoken details of a current join request.
    nonisolated package struct Request: Sendable, Hashable {
        /// The request note as the person wrote it.
        package let reason: String?
        /// The time formatted like the conversation list.
        package let time: String?

        /// Uses the one visible line the row can display.
        package var line: String { [reason, time].compactMap { $0 }.joined(separator: " · ") }
    }

    /// The answers the user may give a person asking to join (Approve, Decline); none for anyone else.
    package let answers: DetailsRequestAnswers

    /// A member row.
    package init(
        id: UserId, name: String, avatar: AvatarContent, photo: MxcUri? = nil, isYou: Bool = false, isVerified: Bool = false,
        presence: DetailsPresence? = nil, status: String? = nil, role: String? = nil, answers: DetailsRequestAnswers = .none,
        unverifiedDevices: [String] = [], request: Request? = nil
    ) {
        self.request = request
        self.answers = answers
        self.unverifiedDevices = unverifiedDevices
        self.id = id
        self.name = name
        self.avatar = avatar
        self.photo = photo
        self.isYou = isYou
        self.isVerified = isVerified
        self.presence = presence
        self.status = status
        self.role = role
    }

    /// The status message the row's tooltip and VoiceOver give; nil without one. The row draws no line under the name,
    /// as Slack's member list rows are one line (`channel-header/041`, `042`), and the presence is Slack's dot after the
    /// name, not words.
    package var detail: String? {
        status.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// What VoiceOver reads after the name: the short presence and the status, "Online, In a meeting".
    package var spokenDetail: [String] {
        [presence?.shortText, detail].compactMap { $0 }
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
///     context: .person("Alice Chen"), photo: .defaultAvatar(userID: alice), name: "Alice Chen",
///     userID: alice, isVerified: false, presence: .online, status: nil, localTime: nil, buttons: [.call(.menu(.enabled)), .overflow], cards: cards)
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
    /// The Local Time line, nil where the line is absent.
    package let localTime: ProfileLocalTime?
    /// The profile lookup could not reach the person's server.
    package let serverUnavailable: Bool
    /// The sentence that says the person is from another server and has the same name as someone the account shares a
    /// conversation with (`PersonAsides.lookAlike`); nil otherwise.
    package let lookAlike: String?
    /// The buttons row's buttons, in order; empty on the user's own page.
    package let buttons: [ProfileButton]
    /// The cards under the buttons, top to bottom.
    package let cards: [DetailsCard]
    /// What of the user's own profile the page offers to change; empty for anyone else.
    package var edits: ProfileEdits = []

    /// A profile of these parts.
    package init(
        context: ProfileContext?, photo: AvatarContent, name: String, userID: String, isVerified: Bool, presence: DetailsPresence?, status: String?,
        localTime: ProfileLocalTime?, buttons: [ProfileButton], cards: [DetailsCard], serverUnavailable: Bool = false, lookAlike: String? = nil
    ) {
        self.lookAlike = lookAlike
        self.context = context
        self.photo = photo
        self.name = name
        self.userID = userID
        self.isVerified = isVerified
        self.presence = presence
        self.status = status
        self.localTime = localTime
        self.serverUnavailable = serverUnavailable
        self.buttons = buttons
        self.cards = cards
    }
}

extension ProfileContent {
    /// `next` with this profile's edits.
    private func keepingEdits(_ next: ProfileContent) -> ProfileContent {
        var next = next
        next.edits = edits
        return next
    }

    /// Gives a person page the Message action once it can open an existing chat.
    package func withMessageAction() -> ProfileContent {
        guard !buttons.contains(.message) else { return self }
        return keepingEdits(ProfileContent(
            context: context, photo: photo, name: name, userID: userID, isVerified: isVerified, presence: presence, status: status, localTime: localTime,
            buttons: [.message] + buttons, cards: cards, serverUnavailable: serverUnavailable, lookAlike: lookAlike))
    }

    /// Updates the Shared Conversations disclosure without changing the identity or other commands.
    package func with(sharedConversationsCount count: String?) -> ProfileContent {
        let updated = cards.map { card in
            DetailsCard(caption: card.caption, rows: card.rows.map { row in
                guard case .disclosure(let item) = row, item.command == .sharedConversations else { return row }
                return .disclosure(DetailsDisclosureRow(symbol: item.symbol, title: item.title, value: count, subtitle: item.subtitle, command: item.command))
            })
        }
        return keepingEdits(ProfileContent(
            context: context, photo: photo, name: name, userID: userID, isVerified: isVerified, presence: presence, status: status, localTime: localTime,
            buttons: buttons, cards: updated, serverUnavailable: serverUnavailable, lookAlike: lookAlike))
    }

    /// The call split button's state, `.hidden` where the profile has none.
    package var call: CallToolbarItem {
        for button in buttons {
            if case .call(let item) = button {
                return item
            }
        }
        return .hidden
    }

    /// This profile with its call split button in the state `call`: the button replaced, or gone for `.hidden`. A profile
    /// with no call button gains none, since the membership that withheld it has not changed.
    package func with(call: CallToolbarItem) -> ProfileContent {
        let shown: [ProfileButton] = buttons.compactMap { button in
            guard case .call = button else {
                return button
            }
            return call == .hidden ? nil : .call(call)
        }
        return keepingEdits(ProfileContent(
            context: context, photo: photo, name: name, userID: userID, isVerified: isVerified, presence: presence, status: status, localTime: localTime,
            buttons: shown, cards: cards, serverUnavailable: serverUnavailable, lookAlike: lookAlike))
    }

    /// This profile with `name` in place of its name.
    package func with(name: String) -> ProfileContent {
        keepingEdits(ProfileContent(
            context: context, photo: photo, name: name, userID: userID, isVerified: isVerified, presence: presence, status: status, localTime: localTime,
            buttons: buttons, cards: cards, serverUnavailable: serverUnavailable, lookAlike: lookAlike))
    }

    /// This profile with `photo` in place of its photo.
    package func with(photo: AvatarContent) -> ProfileContent {
        keepingEdits(ProfileContent(
            context: context, photo: photo, name: name, userID: userID, isVerified: isVerified, presence: presence, status: status, localTime: localTime,
            buttons: buttons, cards: cards, serverUnavailable: serverUnavailable, lookAlike: lookAlike))
    }

    /// This profile with the presence line, status message and Local Time line given in place of its own.
    package func with(presence: DetailsPresence?, status: String?, localTime: ProfileLocalTime?) -> ProfileContent {
        keepingEdits(ProfileContent(
            context: context, photo: photo, name: name, userID: userID, isVerified: isVerified, presence: presence, status: status, localTime: localTime,
            buttons: buttons, cards: cards, serverUnavailable: serverUnavailable, lookAlike: lookAlike))
    }
}

/// A profile's Local Time line (DESIGN.md 3.13.13, Slack's "8:59 PM local time"): the person's time now, and how far
/// their time zone is ahead of the Mac's (behind when negative), which adds ", 9 hours ahead" or ", 3 hours behind".
///
/// ```swift
/// ProfileLocalTime(time: "4:12 PM", minutesAhead: 540).line(locale: locale)   // "4:12 PM local time, 9 hours ahead"
/// ```
nonisolated package struct ProfileLocalTime: Sendable, Hashable {
    /// The person's time now ("4:12 PM").
    package let time: String
    /// How many minutes the person's zone is ahead of the Mac's now; negative behind, 0 the same.
    package let minutesAhead: Int

    /// A line of `time`, `minutesAhead` minutes ahead of the Mac.
    package init(time: String, minutesAhead: Int = 0) {
        self.time = time
        self.minutesAhead = minutesAhead
    }

    /// How far the zones are apart, in `locale`'s numbers: "1 hour", "9 hours", "5.5 hours"; nil when they agree.
    package func difference(locale: Locale) -> String? {
        guard minutesAhead != 0 else {
            return nil
        }
        let minutes = abs(minutesAhead)
        if minutes == 60 {
            return L10n.detailsHourOne()
        }
        let hours = Double(minutes) / 60
        return L10n.detailsHoursMany(hours: hours.formatted(.number.precision(.fractionLength(0...2)).locale(locale)))
    }

    /// The line shown: "4:12 PM local time", with ", 9 hours ahead" or ", 3 hours behind" when the zones differ.
    package func line(locale: Locale) -> String {
        guard let difference = difference(locale: locale) else {
            return L10n.detailsLocalTime(time: time)
        }
        return minutesAhead > 0 ? L10n.detailsLocalTimeAhead(time: time, difference: difference) : L10n.detailsLocalTimeBehind(time: time, difference: difference)
    }

    /// What VoiceOver reads: "Local time, 4:12 PM, 9 hours ahead".
    package func spoken(locale: Locale) -> String {
        guard let difference = difference(locale: locale) else {
            return L10n.a11yLocalTime(time: time)
        }
        return minutesAhead > 0 ? L10n.a11yLocalTimeAhead(time: time, difference: difference) : L10n.a11yLocalTimeBehind(time: time, difference: difference)
    }
}

/// The conversation a profile panel belongs to.
nonisolated package enum ProfileContext: Sendable, Hashable {
    /// A one-to-one conversation: `bubble.left` and the person's name.
    case person(String)
    /// A room: `number` or `lock` and its name.
    case room(name: String, isPublic: Bool)
}

/// What of the user's own profile a profile page offers to change.
nonisolated package struct ProfileEdits: OptionSet, Sendable, Hashable {
    package let rawValue: Int
    package init(rawValue: Int) { self.rawValue = rawValue }
    /// Edit after the name.
    package static let name = ProfileEdits(rawValue: 1)
    /// Upload Photo over the photo.
    package static let photo = ProfileEdits(rawValue: 2)
}

/// A button of the profile's buttons row.
nonisolated package enum ProfileButton: Sendable, Hashable {
    /// Message (the person page).
    case message
    /// Set a status (the user's own page).
    case setStatus
    /// The call split button (the Person kind), in the state the header's call split button has.
    case call(CallToolbarItem)
    /// The overflow, Slack's vertical ⋮.
    case overflow
}
