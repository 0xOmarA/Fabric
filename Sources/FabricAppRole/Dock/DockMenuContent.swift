package import FabricCore
internal import FabricPresentation
internal import FabricStrings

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
/// While the list of accounts cannot be read, the menu lists the accounts last read and starts with a line that says
/// the list can't be read; an unreadable list is never read as no account signed in.
///
/// An account whose store cannot be read or which is locked lists none of its conversations, and its Show All Mentions
/// entry is disabled, not removed (owner decision 15). With several accounts each conversation carries its account's
/// name as a subtitle. Each section merges the accounts' lists by recency; equal recencies take each account's list
/// in turn (its first, then the next account's first, and so on), so one account's older conversations never push out
/// another account's newest.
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
        let notice: [DockMenuEntry] = facts.accountsReadable ? [] : [.accountsUnreadable, .separator]
        return notice + accountEntries(facts)
    }

    /// The entries of `facts`' accounts and New Message.
    private static func accountEntries(_ facts: DockMenuFacts) -> [DockMenuEntry] {
        guard !facts.accounts.isEmpty else {
            return [.newMessage(enabled: facts.newMessageEnabled)]
        }
        let several = facts.accounts.count > 1
        let names = Dictionary(facts.accounts.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
        let readable = facts.accounts.filter { $0.standing == .readable }
        var entries: [DockMenuEntry] = []
        let undelivered = newestFirst(readable.map(\.undelivered))
        if !undelivered.isEmpty {
            entries.append(.header(.notDelivered))
            entries += undelivered.map { conversation in
                .conversation(conversation, section: .notDelivered, subtitle: several ? names[conversation.account] : nil)
            }
            entries.append(.separator)
        }
        entries.append(.header(.mentions))
        entries += newestFirst(readable.map(\.mentions)).map { conversation in
            .conversation(conversation, section: .mentions, subtitle: several ? names[conversation.account] : nil)
        }
        if several {
            entries.append(
                .showAllMentions(
                    .accounts(facts.accounts.map { account in DockAccountChoice(account: account.key, name: account.name, user: account.user, standing: account.standing) })
                ))
        } else if let only = facts.accounts.first {
            entries.append(.showAllMentions(.single(account: only.key, enabled: only.standing == .readable)))
        }
        entries.append(.separator)
        entries.append(.newMessage(enabled: facts.newMessageEnabled))
        return entries
    }

    /// The first `sectionLimit` of the accounts' lists (each newest first, in the account menu's order) merged newest
    /// first; equal recencies go by place in their account's list, then by account.
    private static func newestFirst(_ lists: [[DockConversation]]) -> [DockConversation] {
        let placed = lists.enumerated().flatMap { account, list in
            list.enumerated().map { rank, conversation in (conversation: conversation, rank: rank, account: account) }
        }
        let ordered = placed.sorted { left, right in
            (-left.conversation.recency, left.rank, left.account) < (-right.conversation.recency, right.rank, right.account)
        }
        return Array(ordered.prefix(sectionLimit).map(\.conversation))
    }
}

/// What the Dock menu is built from.
nonisolated package struct DockMenuFacts: Sendable, Equatable {
    /// Every signed-in account, in the account menu's order.
    package let accounts: [DockAccount]
    /// Whether File › New Message is enabled now (3.29).
    package let newMessageEnabled: Bool
    /// Whether the list of accounts could be read the last time: while it cannot, `accounts` are the ones read last.
    package let accountsReadable: Bool

    /// Facts from their parts.
    package init(accounts: [DockAccount], newMessageEnabled: Bool, accountsReadable: Bool = true) {
        self.accounts = accounts
        self.newMessageEnabled = newMessageEnabled
        self.accountsReadable = accountsReadable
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
    /// The order key, larger is newer: the newest highlight's `origin_server_ts` for a mention; for an undelivered one,
    /// the commit that created its newest blocked or failed message as the store reads it, which `DockFailureOrder`
    /// replaces with the Dock read that first showed that message, since a store's commit numbers mean nothing in
    /// another account's store.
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
    /// The line that says the list of accounts can't be read now, which the user cannot choose.
    case accountsUnreadable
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
    /// Its user ID.
    package let user: UserId
    /// Whether its store reads, or why it cannot be chosen now.
    package let standing: DockAccountStanding

    /// A choice from its parts.
    package init(account: AccountKey, name: String, user: UserId, standing: DockAccountStanding) {
        self.account = account
        self.name = name
        self.user = user
        self.standing = standing
    }

    /// Whether its Mentions view can open now.
    package var enabled: Bool {
        standing == .readable
    }

    /// The item's second line, naming the account once (C-222): the user ID under a display name, nothing under a title
    /// that is already the ID, and why an account cannot be chosen, Locked or not readable now, in place of the ID.
    package var subtitle: String? {
        switch standing {
        case .readable: name == user.rawValue ? nil : user.rawValue
        case .locked: L10n.dockAccountLocked()
        case .storeUnavailable: L10n.dockAccountUnreadable()
        }
    }
}

/// The order of the Not Delivered section across accounts (DESIGN.md 3.28.2: newest failure first).
///
/// A store numbers its own commits, so the commit that created a conversation's newest blocked or failed message orders
/// that account's conversations but means nothing beside another account's, and no store keeps the time of a failure.
/// The Dock reads every account after each commit of any of them, so it stamps each conversation with the number of the
/// read that first showed its newest such message: a message that fails while Fabric runs is shown by the next read, so
/// a later failure in any account sorts first. Conversations first shown by one read (the first read after launch, a
/// store that opens or a lock that lifts) share its number and keep their store's own order, the accounts taking turns.
/// A conversation keeps its number while its newest failure stays the same or an older one is left (Try Again sent the
/// newest), and an account that cannot be read keeps the numbers of its conversations for when it can.
///
/// A store lists only its five newest such conversations, so a conversation a read shows for the first time may have
/// failed long before and been below the five, coming back when Try Again sent a newer one. When the store's last read
/// was full and every conversation it showed is newer, the newcomer takes the oldest number among them, never a new
/// one, so it stays below them as the store orders it; otherwise it was not red at that read, and it takes this read's.
///
/// ```swift
/// var order = DockFailureOrder()
/// accounts = order.stamp(read)
/// ```
nonisolated package struct DockFailureOrder: Sendable {
    /// When each conversation's newest failure was first shown.
    private var seen: [DockFailureKey: DockFailureSighting] = [:]
    /// The reads stamped so far.
    private var reads: Int64 = 0

    /// An order that has seen no read.
    package init() {}

    /// `accounts` as one read found them, each readable account's undelivered conversations carrying the number of the
    /// read that first showed their newest failure as their recency.
    package mutating func stamp(_ accounts: [DockAccount]) -> [DockAccount] {
        reads += 1
        var next: [DockFailureKey: DockFailureSighting] = [:]
        let stamped = accounts.map { account -> DockAccount in
            guard account.standing == .readable else {
                for (key, sighting) in seen where key.account == account.key {
                    next[key] = sighting
                }
                return account
            }
            let listed = seen.filter { $0.key.account == account.key }.map(\.value)
            let undelivered = account.undelivered.map { conversation -> DockConversation in
                let key = DockFailureKey(account: account.key, room: conversation.room)
                let read = Self.read(of: conversation.recency, known: seen[key], listed: listed, now: reads)
                next[key] = DockFailureSighting(position: conversation.recency, read: read)
                return DockConversation(account: conversation.account, room: conversation.room, name: conversation.name, recency: read)
            }
            return DockAccount(
                key: account.key, user: account.user, name: account.name, standing: account.standing, mentions: account.mentions,
                undelivered: undelivered)
        }
        seen = next
        return stamped
    }

    /// The number of the read that first showed the failure at `position`: the one it was known by while its newest
    /// failure is no newer; for a conversation the account's last read (`listed`) did not show, the oldest number of
    /// that read's conversations when the read was full and all of them are newer (it may have been below the five);
    /// else `now`.
    private static func read(of position: Int64, known: DockFailureSighting?, listed: [DockFailureSighting], now: Int64) -> Int64 {
        if let known {
            return position <= known.position ? known.read : now
        }
        guard listed.count >= DockMenuContent.sectionLimit, listed.allSatisfy({ $0.position > position }) else {
            return now
        }
        return listed.map(\.read).min() ?? now
    }
}

/// One account's conversation in `DockFailureOrder`.
nonisolated private struct DockFailureKey: Sendable, Hashable {
    /// The account.
    let account: AccountKey
    /// The conversation.
    let room: RoomId
}

/// What `DockFailureOrder` last knew of a conversation.
nonisolated private struct DockFailureSighting: Sendable {
    /// The commit, in its account's store, that created its newest blocked or failed message.
    let position: Int64
    /// The read that first showed that message.
    let read: Int64
}
