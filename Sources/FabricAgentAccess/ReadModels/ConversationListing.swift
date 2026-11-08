package import FabricCore
package import FabricProtocol
internal import FabricE2EE
internal import FabricSearch
package import FabricStore
package import FabricSync

/// The account-wide read model `list_conversations` and the conversations resource read (agent access 15.2, 6.0, 6.5):
/// the account's room list in the sidebar's order (invitations first, then favourites, rooms and low priority, as
/// `room_list_entry`'s sort key orders them), each room with the facts its row shows and who sent its latest message
/// and when, that message's sending device read through EI's trust graph (`SenderDeviceTrust`) so a preview from a
/// device its owner has not cross-signed is never shown (owner decision 16, answer 5). The grant's room filter is
/// applied inside the read with the resolver's own rule (`RoomVisibilityReading`), so a room the grant hides never
/// reaches an output and no count includes it; rooms the list holds after a removal or a ban, and knocks, are not
/// conversations a listing names, so they are left out too.
///
/// ```swift
/// let page = try await context.account().read(ConversationListing.self).page(after: nil, limit: 30, filter: .all, matching: nil)
/// ```
package struct ConversationListing: AgentReadable {
    /// The account's readers, migrations and the grant's room filter.
    private let scope: AccountReadScope

    /// The listing over `scope`.
    package init(scope: AccountReadScope) {
        self.scope = scope
    }

    /// Up to `limit` conversations after `position` (the start when `nil`) that `filter` keeps and, with `matching`,
    /// whose name or members match the text on this Mac (the quick switcher's local directory; the text is never sent
    /// to a server); `more` when the list goes on after the last one, which includes a conversation the last room-list
    /// page read but the limit left out, so the next page, starting after the last one returned, reaches it.
    package func page(after position: ListingPosition?, limit: Int, filter: ConversationFilter, matching text: UserText?) async throws(StoreFailure)
        -> ListingPage
    {
        let matched: Set<RoomId>? =
            if let text { Set(try await DirectorySearch(readers: scope.readers, damage: LoggedSearchDamage()).rooms(matching: text, limit: PageLimit.maximum)) } else {
                nil
            }
        let pages = RoomListPages(reader: RepositoryReader(readers: scope.readers, area: .roomList, migrations: scope.migrations))
        guard let probe = try? PageLimit(min(max(limit * 2, 20), PageLimit.maximum)) else {
            return ListingPage(conversations: [], more: false)
        }
        var cursor = position.map { RoomListCursor(sortKey: $0.sortKey) }
        var kept: [ListedConversationFacts] = []
        let filterRule = scope.rooms
        let account = scope.account
        let user = try await ownUser()
        while kept.count < limit {
            let read: ValuePage<RoomListRow, RoomListCursor>
            if let cursor {
                read = try await pages.page(after: cursor, limit: probe).value
            } else {
                read = try await pages.firstPage(limit: probe).value
            }
            let shown = try await scope.readers.read { snapshot throws(StoreFailure) -> [ListedConversationFacts] in
                let trust = try SenderDeviceTrust.read(account: account, in: snapshot)
                var shown: [ListedConversationFacts] = []
                for row in read.items {
                    if let matched, !matched.contains(row.room) {
                        continue
                    }
                    guard let facts = try Self.facts(of: row, user: user, rule: filterRule, trust: trust, in: snapshot), filter.keeps(facts) else {
                        continue
                    }
                    shown.append(facts)
                }
                return shown
            }.value
            var left = false
            for facts in shown {
                if kept.count < limit {
                    kept.append(facts)
                } else {
                    left = true
                }
            }
            switch read.continuation {
            case .end:
                return ListingPage(conversations: kept, more: left)
            case .more(let after):
                if kept.count >= limit {
                    return ListingPage(conversations: kept, more: true)
                }
                cursor = after
            }
        }
        return ListingPage(conversations: kept, more: true)
    }

    /// The account's own user as the store's binding names it.
    private func ownUser() async throws(StoreFailure) -> UserId? {
        try await scope.readers.read { snapshot throws(StoreFailure) -> UserId? in
            guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
                return nil
            }
            return user
        }.value
    }

    /// One list row's facts, or `nil` for a row that is no conversation a tool may name or that the grant hides.
    private static func facts(
        of row: RoomListRow, user: UserId?, rule: GrantRoomFilter, trust: SenderDeviceTrust, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ListedConversationFacts? {
        guard case .member = row.standing, let user else {
            return nil
        }
        let visibility = try RoomVisibilityReading.read(row.room, in: snapshot)
        guard visibility.shown(in: [.joined, .invited], under: rule), let membership = visibility.membership else {
            return nil
        }
        guard case .summarised(let summary) = try RoomSummaryRead.summary(of: row.room, in: snapshot) else {
            return nil
        }
        let roomFacts = RoomFacts(account: user)
        var inviter: UserId?
        if case .known(.invited(.named(let named))) = try roomFacts.ownMembership(of: row.room, in: snapshot) {
            inviter = named
        }
        var directWith: UserId?
        if summary.directness == .direct, membership == .joined {
            let others = try roomFacts.members(of: row.room, in: snapshot).members.filter { $0.membership == .join && $0.user != user }.map(\.user)
            directWith = others.count == 1 ? others.first : nil
        }
        let unread: ListingUnread
        switch row.unread {
        case .counted(let totals): unread = ListingUnread(messages: totals.unread, mentions: totals.highlight, marked: totals.marked == .yes)
        case .notCounted: unread = ListingUnread(messages: 0, mentions: 0, marked: false)
        }
        let latest: EventId?
        switch summary.latest {
        case .event(let event): latest = event
        case .none, .outgoing: latest = nil
        }
        let sent = try latest.flatMap { event throws(StoreFailure) in try trust.latest(event, in: snapshot) }
        return ListedConversationFacts(
            room: row.room, position: ListingPosition(sortKey: row.cursor.sortKey), name: summary.displayName, isSpace: summary.kind == .space,
            direct: summary.directness == .direct, membership: membership, encrypted: visibility.encrypted || summary.encryption != .unencrypted && summary.encryption != .unknown,
            section: row.section, unread: unread, activity: summary.activity.timestamp > 0 ? ServerInstant(milliseconds: summary.activity.timestamp) : nil,
            preview: summary.preview, latestEvent: latest, latestSent: sent, tags: summary.tags.entries.map(\.name), invitedBy: inviter, directWith: directWith)
    }
}

/// Where a listing page ends: the room list's sort key of its last row, which the next page starts after.
package struct ListingPosition: Sendable, Hashable {
    /// The sort key's bytes.
    package let sortKey: [UInt8]

    /// A position.
    package init(sortKey: [UInt8]) {
        self.sortKey = sortKey
    }
}

/// One page of the listing.
package struct ListingPage: Sendable {
    /// The conversations, in the sidebar's order.
    package let conversations: [ListedConversationFacts]
    /// Whether the list goes on after the last one.
    package let more: Bool
}

/// The room-total counts of a listed conversation.
package struct ListingUnread: Sendable, Hashable {
    /// Unread messages.
    package let messages: Int64
    /// Mentions of the user.
    package let mentions: Int64
    /// Whether the user marked it unread.
    package let marked: Bool
}

/// One conversation's facts as the room list holds them.
package struct ListedConversationFacts: Sendable {
    /// The room.
    package let room: RoomId
    /// Its position, after which the next page starts.
    package let position: ListingPosition
    /// Its display name before localisation.
    package let name: RoomDisplayName
    /// Whether it is a space.
    package let isSpace: Bool
    /// Whether it is a direct chat.
    package let direct: Bool
    /// The account's membership.
    package let membership: OwnMembership
    /// Whether it is encrypted, or its encryption is not known yet.
    package let encrypted: Bool
    /// Its section of the sidebar.
    package let section: ListSection
    /// Its counts.
    package let unread: ListingUnread
    /// When it last had activity on its server's clock.
    package let activity: ServerInstant?
    /// What its preview shows.
    package let preview: SummaryPreview
    /// The event the preview shows.
    package let latestEvent: EventId?
    /// Who sent that event and when, and whether its sending device is one its owner has not cross-signed.
    package let latestSent: SentEventFacts?
    /// Its tags.
    package let tags: [TagName]
    /// Who invited the account, for an invitation.
    package let invitedBy: UserId?
    /// The one other member of a joined direct chat.
    package let directWith: UserId?
}

/// Which conversations `list_conversations` keeps (agent access 15.2): spaces only with `all`.
package enum ConversationFilter: String, Sendable, Hashable, CaseIterable {
    /// Every conversation, spaces included.
    case all
    /// Those with unread messages or marked unread.
    case unread
    /// Direct chats.
    case direct
    /// Group conversations.
    case groups
    /// Invitations waiting for an answer.
    case invites
    /// The favourites section.
    case favourites
    /// The low priority section.
    case lowPriority = "low_priority"

    /// Whether the filter keeps `facts`.
    func keeps(_ facts: ListedConversationFacts) -> Bool {
        if facts.isSpace {
            return self == .all
        }
        switch self {
        case .all: return true
        case .unread: return facts.unread.messages > 0 || facts.unread.marked
        case .direct: return facts.direct
        case .groups: return !facts.direct
        case .invites: return facts.membership == .invited
        case .favourites: return facts.section == .favourites
        case .lowPriority: return facts.section == .lowPriority
        }
    }
}
