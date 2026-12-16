package import FabricAPI
package import FabricCore
package import FabricSearch
package import FabricStore

/// One directory per account supplies the quick switcher, search panel, invites and profiles.
/// Local queries share the damage sink so even a failure first seen by a read triggers a rebuild.
/// People search adds matches from the server and profile lookups for typed IDs.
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

    /// Resolve names in the signed-in user's own directory.
    package var valueResolver: DirectoryValueResolver {
        DirectoryValueResolver(readers: readers, account: user, damage: damage)
    }

    /// People search: the local people first, then the server's user directory, and a typed user ID through its
    /// profile (DC 14.6), as the invite form suggests people.
    package var people: PeopleSearch {
        PeopleSearch(directory: directory, server: profiles)
    }
}
