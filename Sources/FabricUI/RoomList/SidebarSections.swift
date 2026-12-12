package import FabricCore
package import FabricPresentation
internal import FabricStore
internal import FabricStrings
internal import FabricSync
package import Foundation

/// A section of the Home list (DESIGN.md 3.4.3), in the order the list shows them.
nonisolated package enum SidebarSectionID: Sendable, Hashable, Comparable {
    /// Pending invitations, newest first, then rooms the account asked to join.
    case invitations
    /// Rooms carrying `m.favourite`, in the tag's order.
    case favourites
    /// One user tag's rooms, keyed by the tag's display name (a bare `work` and `u.work` are one section).
    case userTag(String)
    /// Joined rooms that are not direct conversations and sit in no section above or below; in a space scope, the
    /// space's own joined children.
    case rooms
    /// In a space scope, one direct subspace's rooms and those of all its descendants (3.5.4).
    case subspace(SidebarSubspace)
    /// Joined direct conversations that sit in no tag section.
    case directMessages
    /// Rooms carrying `m.lowpriority`.
    case lowPriority

    /// Stable through label and display-order changes, including a renamed subspace.
    var disclosureKey: String {
        switch self {
        case .invitations: "invitations"
        case .favourites: "favourites"
        case .userTag(let name): "tag:" + name
        case .rooms: "rooms"
        case .subspace(let subspace): "space:" + subspace.space.rawValue
        case .directMessages: "direct"
        case .lowPriority: "low"
        }
    }

    /// Recovers a collapsed tag from its stable display-name key.
    static func disclosureTag(for key: String) -> Self? {
        let prefix = "tag:"
        return key.hasPrefix(prefix) ? .userTag(String(key.dropFirst(prefix.count))) : nil
    }

    /// Sections that can be reconstructed without knowing the current room list.
    static let baseDisclosures: [Self] = [.invitations, .favourites, .rooms, .directMessages, .lowPriority]

    /// The section's place: tag sections sort among themselves by display name, subspace sections in their space's
    /// order.
    private var rank: Int {
        switch self {
        case .invitations: 0
        case .favourites: 1
        case .userTag: 2
        case .rooms: 3
        case .subspace: 4
        case .directMessages: 5
        case .lowPriority: 6
        }
    }

    /// Sections order by rank, tag sections by display name, subspace sections by their place in the space.
    package static func < (lhs: SidebarSectionID, rhs: SidebarSectionID) -> Bool {
        switch (lhs, rhs) {
        case (.userTag(let left), .userTag(let right)): left.localizedStandardCompare(right) == .orderedAscending
        case (.subspace(let left), .subspace(let right)): left.position < right.position
        default: lhs.rank < rhs.rank
        }
    }

    /// The section's name.
    package var title: String {
        switch self {
        case .invitations: L10n.listSectionInvitations()
        case .favourites: L10n.listSectionFavourites()
        case .userTag(let name): name
        case .rooms: L10n.listSectionRooms()
        case .subspace(let subspace): subspace.name
        case .directMessages: L10n.listSectionDirectMessages()
        case .lowPriority: L10n.listSectionLowPriority()
        }
    }

    /// Whether the section starts collapsed (Low Priority, 3.4.3).
    package var collapsedByDefault: Bool {
        self == .lowPriority
    }
}

/// A subspace section's identity (3.5.4): the subspace, its place among its parent's children and the name its
/// header shows.
nonisolated package struct SidebarSubspace: Sendable, Hashable {
    /// Its place in the parent's `m.space.child` order.
    package let position: Int
    /// The subspace.
    package let space: RoomId
    /// The name its header shows.
    package let name: String

    /// A subspace section from its parts.
    package init(position: Int, space: RoomId, name: String) {
        self.position = position
        self.space = space
        self.name = name
    }
}

/// The sections of a space scope as the list lays them out (3.4.3 item 5, 3.5.4): Rooms for the children the space
/// lists itself and one section per direct subspace for the rooms below it. Outside a space scope (`none`) every room
/// that sits in no other section is in Rooms.
nonisolated package struct SidebarSpace: Sendable, Equatable {
    /// No space scope.
    package static let none = SidebarSpace(children: nil, subspaces: [])

    /// The children the space lists itself; nil outside a space scope.
    private let children: Set<RoomId>?
    /// Each subspace section with its rooms, in the space's order.
    private let subspaces: [(section: SidebarSubspace, rooms: Set<RoomId>)]

    /// The current full identities of this scope's subspaces.
    var disclosureSections: [SidebarSectionID] { subspaces.map { .subspace($0.section) } }

    /// The list's form of `sections`, its subspaces named in `locale`.
    package init(_ sections: SpaceSections, locale: Locale) {
        self.init(
            children: sections.children,
            subspaces: sections.subspaces.enumerated().map { index, subspace in
                let name = subspace.name.map { RoomListText.title($0, locale: locale) } ?? subspace.space.rawValue
                return (SidebarSubspace(position: index, space: subspace.space, name: name), subspace.rooms)
            })
    }

    /// Whether the room is a child of this space or one of its subspaces.
    package func contains(_ room: RoomId) -> Bool {
        children?.contains(room) == true || subspaces.contains { $0.rooms.contains(room) }
    }

    /// Sections from their parts.
    private init(children: Set<RoomId>?, subspaces: [(section: SidebarSubspace, rooms: Set<RoomId>)]) {
        self.children = children
        self.subspaces = subspaces
    }

    /// The sections a room that would be in Rooms shows in: Rooms when the scope is no space or the space lists it
    /// itself, and the section of each subspace that holds it (a room two subspaces list is in both); Rooms when none
    /// does.
    package func sections(of room: RoomId) -> [SidebarSectionID] {
        guard let children else {
            return [.rooms]
        }
        let below = subspaces.filter { $0.rooms.contains(room) }.map { SidebarSectionID.subspace($0.section) }
        return children.contains(room) || below.isEmpty ? [.rooms] + below : below
    }

    /// Spaces are equal when they lay rooms out alike.
    package static func == (lhs: SidebarSpace, rhs: SidebarSpace) -> Bool {
        lhs.children == rhs.children && lhs.subspaces.map(\.section) == rhs.subspaces.map(\.section)
            && lhs.subspaces.map(\.rooms) == rhs.subspaces.map(\.rooms)
    }
}

/// One of the account's pages a link at the top of the Home list opens, as Slack's sidebar lists Threads, Drafts &
/// sent and Directories above its sections (the reference Slack, 2026-12-05; its Huddles and Saved have no Fabric page).
nonisolated package enum SidebarLink: Sendable, Hashable, CaseIterable {
    /// The threads the account took part in, in every room: Slack's Threads.
    case threads
    /// The account's unsent drafts and the messages it sent: Slack's Drafts & sent.
    case draftsAndSent
    /// The public room directory: Slack's Directories.
    case directories

    /// The link's words, which VoiceOver reads as its name.
    package var title: String {
        switch self {
        case .threads: L10n.sidebarLinkThreads()
        case .draftsAndSent: L10n.sidebarLinkDraftsAndSent()
        case .directories: L10n.sidebarLinkDirectories()
        }
    }

    /// Slack's icon for the link.
    var glyph: SlackGlyph {
        switch self {
        case .threads: .threadsLink
        case .draftsAndSent: .draftsLink
        case .directories: .directoriesLink
        }
    }
}

/// One row of the sectioned list: a section header, a conversation in a section, the row that adds rooms to one, a
/// link to one of the account's pages, the rule under the links, or the hint an empty section shows.
nonisolated package enum SidebarRow: Sendable, Identifiable, Equatable {
    /// A section header.
    case header(SidebarHeader)
    /// A conversation in a section.
    case room(RoomListItem, in: SidebarSectionID)
    /// The row at the end of an expanded section that adds rooms to it, as Slack's Add channels ends its Channels: only
    /// the rooms section has one.
    case add(SidebarSectionID)
    /// A link at the top of the Home list to one of the account's pages, as Slack's Threads, Drafts & sent and
    /// Directories.
    case link(SidebarLink)
    /// The rule between the links and the sections, Slack's divider above Starred.
    case divider
    /// What an expanded section with no conversation shows under its header, as Slack's empty Starred says "Drag and
    /// drop important stuff here": only Favourites has one.
    case hint(SidebarSectionID)

    /// The row's identity: a room listed in two tag sections is two rows.
    package var id: SidebarRowID {
        switch self {
        case .header(let header): .header(header.section)
        case .room(let item, let section): .room(item.id, section)
        case .add(let section): .add(section)
        case .link(let link): .link(link)
        case .divider: .divider
        case .hint(let section): .hint(section)
        }
    }

    /// The section the row is in; nil for a link and the divider, which are in none.
    package var section: SidebarSectionID? {
        switch self {
        case .header(let header): header.section
        case .room(_, let section), .add(let section), .hint(let section): section
        case .link, .divider: nil
        }
    }

    /// The room of a conversation row.
    package var item: RoomListItem? {
        if case .room(let item, _) = self {
            return item
        }
        return nil
    }
}

/// A sectioned row's identity.
nonisolated package enum SidebarRowID: Sendable, Hashable {
    /// A section's header.
    case header(SidebarSectionID)
    /// A room in a section.
    case room(RoomId, SidebarSectionID)
    /// A section's Add row.
    case add(SidebarSectionID)
    /// A link to one of the account's pages.
    case link(SidebarLink)
    /// The rule under the links.
    case divider
    /// An empty section's hint.
    case hint(SidebarSectionID)
}

/// A section header as drawn (C33).
nonisolated package struct SidebarHeader: Sendable, Equatable {
    /// The section.
    package let section: SidebarSectionID
    /// Whether it is collapsed.
    package let collapsed: Bool
    /// Whether no gap is above it: the list's first section, or the first under the links' rule, which Slack's Starred
    /// follows with none.
    package let first: Bool
    /// How many conversations it holds, for VoiceOver ("Favourites, 2 conversations, expanded").
    package let count: Int
    /// Whether it holds a Bold (unread, alerts on) row: a collapsed section's name then reads Bold, as Slack's.
    package let unread: Bool

    /// A header from its parts.
    package init(section: SidebarSectionID, collapsed: Bool, first: Bool, count: Int, unread: Bool = false) {
        self.section = section
        self.collapsed = collapsed
        self.first = first
        self.count = count
        self.unread = unread
    }
}

/// What the list shows of its rooms: the filter the user chose on top of the scope (DESIGN.md 3.5.7).
nonisolated package struct SidebarFilter: Sendable, Equatable {
    /// Whether only unread rows show.
    package var unread = false
    /// The user tag the list is narrowed to, by display name.
    package var tag: String?

    /// No filter.
    package init(unread: Bool = false, tag: String? = nil) {
        self.unread = unread
        self.tag = tag
    }

    /// Whether any filter is on.
    package var isOn: Bool {
        unread || tag != nil
    }

    /// What VoiceOver announces when the list's filter becomes this one (DESIGN.md 3.5.10, 3.32.6): "Unread only",
    /// "Tagged Work", both, or "All conversations" when none is on.
    package var announcement: String {
        let parts = [unread ? L10n.a11yUnreadOnly() : nil, tag.map { L10n.a11yTaggedFilter(tag: UserText($0)) }].compactMap(\.self)
        return parts.isEmpty ? L10n.a11yAllConversations() : parts.joined(separator: ", ")
    }
}

/// The Home list's sections (DESIGN.md 3.4.3): which section each room goes in and the rows the list draws, collapsed
/// sections keeping their selected and unread rows.
///
/// ```swift
/// let rows = SidebarLayout.rows(of: items, collapsed: [.lowPriority], selected: shown, filter: SidebarFilter())
/// ```
nonisolated package enum SidebarLayout {
    /// The sections of `items` in list order, each with its rooms: Rooms, Direct messages and a space's subspace
    /// sections by their indexed names, ignoring case and comparing numbers by value, the unread server notices room still
    /// leading Direct messages; Favourites, Low Priority and Invitations in the room list order (DC's order keeps
    /// favourites and Low Priority in their tags' order, invitations newest first); a tag section in its tag's
    /// `order`, rooms without one after those with one, then by recent activity (3.5.7, `tags.md`), whatever DC section
    /// each room is in. Under a tag filter (`tagFilter`), a held row that carries the tag is listed in the tag's section
    /// (3.4.6).
    package static func sections(
        of items: [RoomListItem], tagFilter: String? = nil, space: SidebarSpace = .none, locale: Locale = .autoupdatingCurrent
    ) -> [(SidebarSectionID, [RoomListItem])] {
        var sections: [SidebarSectionID: [RoomListItem]] = [:]
        var tagOrders: [SidebarSectionID: [RoomId: Double]] = [:]
        for item in items {
            for (section, order) in placements(of: item, tagFilter: tagFilter, space: space) {
                sections[section, default: []].append(item)
                if let order {
                    tagOrders[section, default: [:]][item.id] = order
                }
            }
        }
        return sections.keys.sorted().map { section in
            var rooms = sections[section] ?? []
            switch section {
            case .rooms, .directMessages, .subspace: rooms = byName(rooms, locale: locale)
            case .invitations, .favourites, .userTag, .lowPriority: break
            }
            if section == .directMessages {
                let leading = rooms.filter { $0.section == .serverNotices && isUnread($0) }
                rooms = leading + rooms.filter { room in !leading.contains { $0.id == room.id } }
            }
            if section == .invitations {
                rooms = rooms.filter { $0.standing != .knocked } + rooms.filter { $0.standing == .knocked }
            }
            if case .userTag(let name) = section {
                rooms = rooms.filter { item in item.pagedTags.map { $0[name] != nil } ?? true }
                if rooms.allSatisfy({ $0.pagedTags?[name] != nil }) {
                    rooms = rooms.sorted { left, right in
                        (left.pagedTags?[name] ?? []).lexicographicallyPrecedes(right.pagedTags?[name] ?? [])
                    }
                } else {
                    rooms = tagOrdered(rooms, orders: tagOrders[section] ?? [:])
                }
            }
            return (section, rooms)
        }
    }

    /// Uses the same name keys that chose the page. Rows supplied without a database key can still be laid out by title.
    static func byName(_ rooms: [RoomListItem], locale: Locale) -> [RoomListItem] {
        if rooms.allSatisfy({ !$0.sidebarOrder.isEmpty }) {
            return rooms.sorted { $0.sidebarOrder.lexicographicallyPrecedes($1.sidebarOrder) }
        }
        let keyed = rooms.map { (RoomListText.title($0.title, locale: locale), $0) }
        return keyed.sorted { lhs, rhs in
            switch lhs.0.compare(rhs.0, options: [.caseInsensitive, .numeric], range: nil, locale: locale) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.1.id.rawValue < rhs.1.id.rawValue
            }
        }.map(\.1)
    }

    /// `rooms` in a tag's order: rooms with an `order` first, lowest first; then the rest, the most recently active
    /// first; equal keys keep the room list's order.
    static func tagOrdered(_ rooms: [RoomListItem], orders: [RoomId: Double]) -> [RoomListItem] {
        let positions = Dictionary(rooms.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rooms.sorted { lhs, rhs in
            switch (orders[lhs.id], orders[rhs.id]) {
            case (let left?, let right?) where left != right: return left < right
            case (.some, nil): return true
            case (nil, .some): return false
            default:
                if lhs.activity != rhs.activity {
                    return lhs.activity > rhs.activity
                }
                return positions[lhs.id, default: 0] < positions[rhs.id, default: 0]
            }
        }
    }

    /// The sections a room shows in, with its order under a tag section's tag: an invitation in Invitations; a held
    /// row in Rooms or Direct Messages only, or in the filtered tag's section when it carries the tag; a room with
    /// user tags in each of their sections and in Favourites when a favourite, never in Rooms, a subspace's section or
    /// Direct Messages; otherwise its list section, where a space scope's Rooms gives way to its subspace sections
    /// (`space`). A space shows only as an invitation.
    package static func placements(of item: RoomListItem, tagFilter: String? = nil, space: SidebarSpace = .none) -> [(SidebarSectionID, Double?)] {
        if item.section == .invites {
            return [(.invitations, nil)]
        }
        guard item.kind != .space else {
            return []
        }
        let plain: SidebarSectionID = item.directness == .direct || item.section == .serverNotices ? .directMessages : .rooms
        if case .held = item.standing {
            if let tagFilter, let tag = item.userTags.first(where: { $0.displayName == tagFilter }) {
                return [(.userTag(tagFilter), tag.order)]
            }
            return [(plain, nil)]
        }
        var tagged: [SidebarSectionID: Double?] = [:]
        for tag in item.userTags {
            let section = SidebarSectionID.userTag(tag.displayName)
            let known = tagged[section] ?? nil
            tagged[section] = known.map { order in tag.order.map { min(order, $0) } ?? order } ?? tag.order
        }
        var placements = tagged.keys.sorted().map { ($0, tagged[$0] ?? nil) }
        switch item.section {
        case .favourites: placements.insert((.favourites, nil), at: 0)
        case .lowPriority: placements.append((.lowPriority, nil))
        case .rooms, .serverNotices, .invites:
            if placements.isEmpty {
                placements += plain == .rooms ? space.sections(of: item.id).map { ($0, nil) } : [(plain, nil)]
            }
        }
        return placements
    }

    /// The rows the list draws: each non-empty section's header and its rooms, a collapsed section keeping only its
    /// selected row and its Bold (unread, alerts on) rows; under `filter`, sections keep only unread rows (and
    /// invitations) and the selected row, a tag filter showing that tag's section alone; sections left empty are not
    /// shown. The selected row is `selected`'s copy in `selectedIn` (a room in two sections is selected in one of
    /// them), or every copy of it while the section is not known. With `adding` (the list's find field empty), the
    /// rooms section ends in its Add row while it is expanded and no filter is on, as Slack's Channels end in Add
    /// channels. With `links` (the Home list with its find field empty) and no filter on, a list with conversations
    /// starts with a link to each page and the rule under them, and Favourites shows with none too, its hint under its
    /// header while it is expanded, as Slack's sidebar shows Threads, Drafts & sent and Directories over its divider and
    /// always shows Starred.
    package static func rows(
        of items: [RoomListItem], collapsed: Set<SidebarSectionID>, selected: RoomId?, selectedIn: SidebarSectionID? = nil, filter: SidebarFilter,
        space: SidebarSpace = .none, locale: Locale = .autoupdatingCurrent, adding: Bool = false, links: [SidebarLink] = []
    ) -> [SidebarRow] {
        var rows: [SidebarRow] = []
        var sections = sections(of: items, tagFilter: filter.tag, space: space, locale: locale)
        let linking = !links.isEmpty && !filter.isOn && !items.isEmpty
        if linking {
            rows = links.map(SidebarRow.link) + [.divider]
            if !sections.contains(where: { $0.0 == .favourites }) {
                sections.insert((.favourites, []), at: sections.firstIndex { .favourites < $0.0 } ?? sections.count)
            }
        }
        for (section, rooms) in sections {
            if let tag = filter.tag, section != .userTag(tag) {
                continue
            }
            let keepsSelected = selectedIn == nil || selectedIn == section
            let isSelected = { (item: RoomListItem) in keepsSelected && item.id == selected }
            let isCollapsed = collapsed.contains(section)
            let inSection: [RoomListItem]
            if case .userTag = section {
                inSection = rooms
            } else {
                inSection = rooms.filter { item in
                    isSelected(item) || (!item.tagPageOnly && (!item.unreadBeyondPage || isCollapsed || filter.unread))
                }
            }
            let listed = filter.unread ? inSection.filter { isSelected($0) || isUnread($0) } : inSection
            guard !listed.isEmpty || (linking && section == .favourites) else {
                continue
            }
            let shown = isCollapsed ? listed.filter { isSelected($0) || RowNameWeight.isBold($0) } : listed
            let unread = listed.contains(where: RowNameWeight.isBold)
            let first = rows.last.map { $0 == .divider } ?? true
            rows.append(.header(SidebarHeader(section: section, collapsed: isCollapsed, first: first, count: listed.count, unread: unread)))
            rows += shown.map { .room($0, in: section) }
            if listed.isEmpty, !isCollapsed {
                rows.append(.hint(section))
            }
            if adding, section == .rooms, !isCollapsed, !filter.isOn {
                rows.append(.add(section))
            }
        }
        return rows
    }

    /// The DMs rows (DESIGN.md 3.5.5), with the dated previews first. When filtering for unread,
    /// the selected row stays visible.
    package static func directMessageRows(of items: [RoomListItem], selected: RoomId?, filter: SidebarFilter, keepingOrder: Bool = false) -> [SidebarRow] {
        let direct = items.filter { $0.directness == .direct || $0.section == .serverNotices }
        let listed = filter.unread ? direct.filter { $0.id == selected || isUnread($0) } : direct
        // Fresh previews have fresh timestamps. Sorting them here would undo a pointer or focus hold.
        if keepingOrder { return listed.map { .room($0, in: .directMessages) } }
        return listed.sorted { lhs, rhs in
            let left = lhs.directMessageDate
            let right = rhs.directMessageDate
            if (left?.preview != nil) != (right?.preview != nil) {
                return left?.preview != nil
            }
            if left?.timestamp != right?.timestamp {
                return (left?.timestamp ?? Int64.min) > (right?.timestamp ?? Int64.min)
            }
            return lhs.id.rawValue < rhs.id.rawValue
        }.map { .room($0, in: .directMessages) }
    }

    /// Whether a row is unread in any of the marks table's states (3.4.4): a count, a quiet unread, a marked room, or
    /// an invitation; a held row or a knocked one (a request, not an invitation) never is.
    package static func isUnread(_ item: RoomListItem) -> Bool {
        guard item.standing == .member else {
            return false
        }
        if item.section == .invites {
            return true
        }
        switch item.badge {
        case .highlight, .notify, .quiet, .markedUnread: return true
        case .none, .notCounted: return false
        }
    }
}
