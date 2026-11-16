package import FabricAPI
package import FabricCore
package import FabricSearch
package import FabricStore
package import Foundation

/// The local and server searches of one account as the window uses them (DC 14.5, 14.6; SEARCH-05, SEARCH-06): message
/// search, the room and people directories, and people search merging the local people with the server's user
/// directory (`POST /user_directory/search`) and a typed user ID's profile, all reporting FTS5 damage to one sink.
///
/// Built here, once per account, so the quick switcher, the search pane, the invite form and a profile view cannot
/// drift apart: each of them used to compose its own search, and the people search and the room directory reported
/// damage to a sink that only logged it, so a damaged directory leaf that only queries see was never rebuilt
/// (CR-W6-3). The production sink is `AccountSearchDamage`, which writes the rebuild request through the account's
/// owner.
///
/// ```swift
/// let people = try await searches.people.people(matching: UserText("ann"))
/// ```
package struct AccountSearches: Sendable {
    /// The account's reader pool, which every local query reads.
    private let readers: ReaderPool
    /// The account's user, which never names an unnamed room in the room directory.
    private let user: UserId
    /// Where every search reports FTS5 damage.
    private let damage: any SearchDamageSink
    /// The server side of people search.
    package let profiles: ServerPeopleDirectory

    /// The searches of `account`, whose user is `user`, reading the store through `readers`, reaching the server
    /// through `sender` and reporting damage to `damage`.
    package init(account: AccountKey, user: UserId, readers: ReaderPool, sender: any RequestSender, damage: any SearchDamageSink) {
        self.readers = readers
        self.damage = damage
        self.user = user
        profiles = ServerPeopleDirectory(account: account, user: user, sender: sender)
    }

    /// Room and people search over the local directories (the quick switcher's rooms).
    package var directory: DirectorySearch {
        DirectorySearch(readers: readers, damage: damage, account: user)
    }

    /// The resolver of the query language's people and conversations over the directories, and the window's lists
    /// after `from:`, `with:`, `mentions:` and `in:` (DC 14.6): for the window every conversation, for a connected
    /// program only those `visibility` names; use weighed at `now` from `use` (`NoSearchUse` until the search store
    /// keeps openings).
    package func valueResolver(
        use: any SearchUseHistory, visibility: ConversationVisibility, now: @escaping @Sendable () -> Date
    ) -> DirectoryValueResolver {
        DirectoryValueResolver(readers: readers, account: user, damage: damage, use: use, visibility: visibility, now: now)
    }

    /// People search: the local people first, then the server's user directory, and a typed user ID through its
    /// profile (DC 14.6), as the invite form suggests people.
    package var people: PeopleSearch {
        PeopleSearch(directory: directory, server: profiles)
    }

    /// A new message search session of one view; a session keeps the newest query's sequence, so each view has its
    /// own (DC 14.5).
    package func messageSession() -> SearchSession {
        SearchSession(readers: readers, damage: damage)
    }
}
