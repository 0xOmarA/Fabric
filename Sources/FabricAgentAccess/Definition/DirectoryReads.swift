package import FabricAccount
package import FabricAPI
package import FabricCore
internal import FabricE2EE
package import FabricMCP
internal import FabricRuntime
package import FabricSearch
package import FabricStore
package import FabricSync
internal import os

/// The homeserver reads of one granted account as a body makes them (agent access 6.0, 6.2): the public room
/// directory, people search (the local people, the server's user directory and a typed ID's profile, as the
/// interface's people search merges them) and profiles. Reads any process may make: they go out through the running
/// episode's request sender whoever owns the account, and a failure maps to a `ToolError` naming the server, never the
/// server's own text.
///
/// ```swift
/// let page = try await context.account().directory().publicRooms(PublicRoomsQuery(search: nil, server: nil, limit: 20, since: nil))
/// ```
package struct DirectoryReads: Sendable {
    /// The account the reads are made for.
    private let account: AccountKey
    /// Its user.
    private let user: UserId
    /// Its device on this Mac.
    private let device: DeviceId
    /// The episode's request sender.
    private let sender: any RequestSender
    /// The account's readers, for the local half of people search.
    private let readers: ReaderPool

    /// The reads of `user`'s account `account` on `device`, through `sender`, with the local people read from `readers`.
    package init(account: AccountKey, user: UserId, device: DeviceId, sender: any RequestSender, readers: ReaderPool) {
        self.account = account
        self.user = user
        self.device = device
        self.sender = sender
        self.readers = readers
    }

    /// The server the account signed in to.
    package var homeserver: ServerName {
        user.server
    }

    /// One page of a public room directory (`POST /publicRooms`): the account's own server's unless the query names
    /// another. A server that cannot be reached or refuses is `server_unreachable` naming it.
    package func publicRooms(_ query: PublicRoomsQuery) async throws(ToolError) -> PublicRoomsPage {
        let reader = DirectoryReader(device: OwnDevice(user: user, device: device, account: account), sender: sender)
        let server = query.server ?? user.server
        do throws(NetworkFailure) {
            return try await reader.publicRooms(query)
        } catch {
            throw ToolError(directory: error, server: server, notFound: .serverUnreachable(server))
        }
    }

    /// The people matching `text` (DC 14.6): the account's local people first, then the server's user directory, then
    /// a typed user ID's profile. A directory the server could not answer is reported in the result, not thrown, so
    /// the local half still answers.
    package func people(matching text: UserText) async throws(ToolError) -> PeopleSearchResult {
        let searches = AccountSearches(account: account, user: user, readers: readers, sender: sender, damage: LoggedSearchDamage())
        do throws(StoreFailure) {
            return try await searches.people.people(matching: text)
        } catch {
            throw ToolError(store: error)
        }
    }

    /// `user`'s profile display name as their server answers it (`GET /profile/{userId}`).
    package func profile(of person: UserId) async -> ProfileLookup {
        await ServerPeopleDirectory(account: account, user: user, sender: sender).profile(of: person)
    }
}

/// The damage sink of the searches agent access runs (agent access 6.4): the agent writes nothing to an account store
/// for a read, so a damaged search table found by a tool's read is logged for the interface's own search, which reports
/// it to the owner, to rebuild.
struct LoggedSearchDamage: SearchDamageSink {
    /// Logs the damaged family.
    func damaged(_ target: SearchRebuildTarget) async {
        Log.agentAccess.error("a search a tool ran found damaged search tables: \(String(describing: target), privacy: .public)")
    }
}

/// What a body reads of a granted account's standing (agent access 15.1, 15.12): its registry row's kind, device and
/// stage, its capabilities, and whether its store and keys can be read now.
package struct AccountStanding: Sendable, Equatable {
    /// The account's state as `list_accounts` reports it.
    package let state: AccountState
    /// A member's or a guest's account.
    package let kind: AccountKindValue
    /// The account's device on this Mac, when the registry still holds it.
    package let device: DeviceId?
    /// The account's capabilities, when its facts can be read.
    package let capabilities: AccountCapabilities?

    /// A standing from its parts.
    package init(state: AccountState, kind: AccountKindValue, device: DeviceId?, capabilities: AccountCapabilities?) {
        self.state = state
        self.kind = kind
        self.device = device
        self.capabilities = capabilities
    }
}

/// An account's state as `list_accounts` reports it (agent access 15.1).
package enum AccountState: String, SchemaEnumValue {
    /// Signed in, its store readable and its keys available.
    case ready
    /// The server signed it out; the user signs in again in Fabric.
    case signedOut = "signed_out"
    /// It needs the user in Fabric (a registry row this build does not know).
    case needsAttention = "needs_attention"
    /// Its store or its keys cannot be read now (a locked Keychain): listed, not failed.
    case unavailable
}

/// A member's or a guest's account (agent access 15.1).
package enum AccountKindValue: String, SchemaEnumValue {
    /// A full account.
    case member
    /// A guest account.
    case guest
}

/// A string enum of agent access's outputs: `SchemaEnum` with the hashing outputs compare by.
package protocol SchemaEnumValue: SchemaEnum, Hashable {}
