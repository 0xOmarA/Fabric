package import FabricCore
internal import FabricPresentation

/// What the Dock menu lists, in order (DESIGN.md 3.28.2), from what each signed-in account's store says.
///
/// | Entry | When |
/// |---|---|
/// | "Not Delivered" header, up to five conversations, separator | a readable account holds a message in a red phase of 3.11 |
/// | "Mentions" header | an account is signed in |
/// | up to five conversations with highlights | newest highlight first, every readable account |
/// | Show All Mentions | an account is signed in; a submenu of the accounts when there are several |
/// | separator, New Message | always; New Message enabled exactly when File › New Message is |
///
/// An account whose store cannot be read or which is locked lists none of its conversations, and its Show All Mentions
/// entry is disabled, not removed (owner decision 15). With several accounts each conversation carries its account's
/// name as a subtitle.
///
/// ```swift
/// let entries = DockMenuContent.entries(facts)
/// ```
nonisolated package enum DockMenuContent {
    /// How many conversations each section lists.
    package static let sectionLimit = 5
    /// `sectionLimit` as a store read's page size.
    static let pageRows = PageRows(clamping: sectionLimit)

    /// The entries of the menu for `facts`.
    package static func entries(_ facts: DockMenuFacts) -> [DockMenuEntry] {
        guard !facts.accounts.isEmpty else {
            return [.newMessage(enabled: facts.newMessageEnabled)]
        }
        let several = facts.accounts.count > 1
        let names = Dictionary(facts.accounts.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
        let readable = facts.accounts.filter { $0.standing == .readable }
        var entries: [DockMenuEntry] = []
        let undelivered = newestFirst(readable.flatMap(\.undelivered))
        if !undelivered.isEmpty {
            entries.append(.header(.notDelivered))
            entries += undelivered.map { conversation in
                .conversation(conversation, section: .notDelivered, subtitle: several ? names[conversation.account] : nil)
            }
            entries.append(.separator)
        }
        entries.append(.header(.mentions))
        entries += newestFirst(readable.flatMap(\.mentions)).map { conversation in
            .conversation(conversation, section: .mentions, subtitle: several ? names[conversation.account] : nil)
        }
        if several {
            entries.append(
                .showAllMentions(
                    .accounts(facts.accounts.map { account in DockAccountChoice(account: account.key, name: account.name, user: account.user, enabled: account.standing == .readable) })
                ))
        } else if let only = facts.accounts.first {
            entries.append(.showAllMentions(.single(account: only.key, enabled: only.standing == .readable)))
        }
        entries.append(.separator)
        entries.append(.newMessage(enabled: facts.newMessageEnabled))
        return entries
    }

    /// The first `sectionLimit` of `conversations`, newest first; equal times keep the accounts' order.
    private static func newestFirst(_ conversations: [DockConversation]) -> [DockConversation] {
        let ordered = conversations.enumerated().sorted { left, right in
            left.element.recency != right.element.recency ? left.element.recency > right.element.recency : left.offset < right.offset
        }
        return Array(ordered.prefix(sectionLimit).map(\.element))
    }
}

/// What the Dock menu is built from.
nonisolated package struct DockMenuFacts: Sendable, Equatable {
    /// Every signed-in account, in the account menu's order.
    package let accounts: [DockAccount]
    /// Whether File › New Message is enabled now (3.29).
    package let newMessageEnabled: Bool

    /// Facts from their parts.
    package init(accounts: [DockAccount], newMessageEnabled: Bool) {
        self.accounts = accounts
        self.newMessageEnabled = newMessageEnabled
    }
}

/// One signed-in account as the Dock reads it.
nonisolated package struct DockAccount: Sendable, Equatable {
    /// The account.
    package let key: AccountKey
    /// Its user.
    package let user: UserId
    /// Its display name, or its user ID while it has none.
    package let name: String
    /// Whether its conversations may be listed.
    package let standing: DockAccountStanding
    /// Its conversations with highlights, newest first (none unless readable).
    package let mentions: [DockConversation]
    /// Its conversations holding a message that was not delivered, newest first (none unless readable).
    package let undelivered: [DockConversation]

    /// An account from its parts.
    package init(key: AccountKey, user: UserId, name: String, standing: DockAccountStanding, mentions: [DockConversation], undelivered: [DockConversation]) {
        self.key = key
        self.user = user
        self.name = name
        self.standing = standing
        self.mentions = mentions
        self.undelivered = undelivered
    }
}

/// Whether the Dock may list an account's conversations (3.28.2's temporary states).
nonisolated package enum DockAccountStanding: Sendable, Equatable {
    /// The store reads and the account is not locked.
    case readable
    /// The store cannot be read now (the window's store page, or the keychain unavailable).
    case storeUnavailable
    /// The account is locked (`session(.restricted(.locked))`): no name or preview of it shows.
    case locked
}

/// One conversation a Dock section lists.
nonisolated package struct DockConversation: Sendable, Equatable {
    /// Its account.
    package let account: AccountKey
    /// The room.
    package let room: RoomId
    /// Its name as the list shows it.
    package let name: String
    /// The order key, larger is newer: the newest highlight's `origin_server_ts` for a mention, the newest failed
    /// message's position for an undelivered one.
    package let recency: Int64

    /// A conversation from its parts.
    package init(account: AccountKey, room: RoomId, name: String, recency: Int64) {
        self.account = account
        self.room = room
        self.name = name
        self.recency = recency
    }
}

/// One entry of the Dock menu.
nonisolated package enum DockMenuEntry: Sendable, Equatable {
    /// A section header the user cannot choose.
    case header(DockSection)
    /// A conversation of a section, with its account's name when several accounts are signed in.
    case conversation(DockConversation, section: DockSection, subtitle: String?)
    /// Show All Mentions.
    case showAllMentions(DockShowAll)
    /// A separator.
    case separator
    /// New Message.
    case newMessage(enabled: Bool)
}

/// The Dock menu's sections.
nonisolated package enum DockSection: Sendable, Equatable {
    /// Conversations holding a message that was not delivered.
    case notDelivered
    /// Conversations with highlights.
    case mentions
}

/// What Show All Mentions is.
nonisolated package enum DockShowAll: Sendable, Equatable {
    /// One account signed in: the item opens its Mentions view.
    case single(account: AccountKey, enabled: Bool)
    /// Several: a submenu of the accounts in the account menu's order.
    case accounts([DockAccountChoice])
}

/// One account of Show All Mentions' submenu.
nonisolated package struct DockAccountChoice: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// Its display name, or its user ID.
    package let name: String
    /// Its user ID, the item's subtitle.
    package let user: UserId
    /// Whether its Mentions view can open now.
    package let enabled: Bool

    /// A choice from its parts.
    package init(account: AccountKey, name: String, user: UserId, enabled: Bool) {
        self.account = account
        self.name = name
        self.user = user
        self.enabled = enabled
    }
}
