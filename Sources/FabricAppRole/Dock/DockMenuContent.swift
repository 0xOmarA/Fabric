package import FabricCore

/// The most recent account snapshot and whether New Message is available. An unreadable registry
/// keeps the previous snapshot and adds a notice to the menu.
nonisolated package struct DockMenuFacts: Sendable, Equatable {
    /// Maximum failed conversations shown in the menu, also the per-account read limit.
    static let sectionLimit = 5

    /// Signed-in accounts in switcher order.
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

    /// Newest failures across readable accounts. Ties take each account's first room, then each second room, and so on.
    package var undelivered: [DockConversation] {
        let rooms = accounts.lazy.filter { $0.standing == .readable }.enumerated().flatMap { account, row in
            row.undelivered.enumerated().map { rank, room in (room: room, rank: rank, account: account) }
        }
        let ordered = rooms.sorted { a, b in
            if a.room.recency != b.room.recency { return a.room.recency > b.room.recency }
            return (a.rank, a.account) < (b.rank, b.account)
        }
        return ordered.prefix(Self.sectionLimit).map(\.room)
    }
}

/// One signed-in account as the Dock reads it.
nonisolated package struct DockAccount: Sendable, Equatable {
    /// The account.
    package let key: AccountKey
    /// Its display name, or its user ID while it has none.
    package let name: String
    /// Whether its conversations may be listed.
    package let standing: DockAccountStanding
    /// Its conversations holding a message that was not delivered, newest first (none unless readable).
    package let undelivered: [DockConversation]

    /// An account from its parts.
    package init(key: AccountKey, name: String, standing: DockAccountStanding = .readable, undelivered: [DockConversation] = []) {
        self.key = key
        self.name = name
        self.standing = standing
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
    /// The store's commit number, replaced with the order of observation before merging accounts.
    package let recency: Int64

    /// A conversation from its parts.
    package init(account: AccountKey, room: RoomId, name: String, recency: Int64) {
        self.account = account
        self.room = room
        self.name = name
        self.recency = recency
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
            return DockAccount(key: account.key, name: account.name, undelivered: undelivered)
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
        guard listed.count >= DockMenuFacts.sectionLimit, listed.allSatisfy({ $0.position > position }) else {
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
