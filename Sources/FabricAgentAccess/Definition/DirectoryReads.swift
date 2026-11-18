package import FabricAccount
package import FabricAPI
package import FabricCore
internal import FabricE2EE
internal import FabricJSON
package import FabricMCP
package import FabricProtocol
package import FabricRuntime
package import FabricSearch
package import FabricStore
package import FabricSync
internal import os
internal import Synchronization

/// The homeserver reads of one granted account as a body makes them (agent access 6.0, 6.2): the public room
/// directory, people search (the local people, the server's user directory and a typed ID's profile, as the
/// interface's people search merges them), profiles, alias resolution and room summaries. These are the authenticated
/// idempotent reads any process may make (BB 3.4): they touch neither store nor crypto, and each goes out through the
/// sender `DirectorySource` hands out for it, the newest episode's, so a read made after an episode switch uses the new
/// episode's sender. In `serving(.onDemand)` no episode runs until the call's demand starts one (2.4), and the read
/// waits for that episode's sender.
///
/// Each read runs under its own deadline on the injected clock: 8 seconds, 20 for the searches (people and the public
/// room directory). A non-owner never refreshes a token: a token the server rejects waits for the owner's refresh. When
/// the deadline passes while the read waits for a sender or for that refresh, it answers the retryable
/// `waiting_for_owner`; when it passes with the server not answering, `server_unreachable` naming the server. Any other
/// failure maps to a `ToolError` naming the server, never the server's own text.
///
/// Which servers a read may make the homeserver contact is the grant's `DirectoryReach` (audit A9, 6.2's table): under
/// Read Only, a read that would make the homeserver contact another server with a value the program chose (an alias
/// on another server, another server's directory, the profile of someone on another server the user shares no
/// conversation with, a room summary through another server) is refused as `other_server_not_allowed` before anything
/// is sent; an alias on another server is answered from the store when exactly one room the account has publishes it.
/// Reads that stay on the user's own server, or concern rooms and people the account already has, are unaffected.
///
/// ```swift
/// let page = try await context.directory().publicRooms(PublicRoomsQuery(search: nil, server: nil, limit: 20, since: nil))
/// ```
package struct DirectoryReads: Sendable {
    /// The bound of a lookup (a profile, an alias, a room summary).
    package static let lookupDeadline: Duration = .seconds(8)
    /// The bound of a search (people, the public room directory).
    package static let searchDeadline: Duration = .seconds(20)

    /// The account the reads are made for.
    private let account: AccountKey
    /// Its user.
    private let user: UserId
    /// Its device on this Mac.
    private let device: DeviceId
    /// Where each read's sender and the account's readers come from.
    private let source: any DirectorySource
    /// The clocks the deadlines run on.
    private let time: TimeSource
    /// Which servers the reads may make the homeserver contact.
    private let reach: DirectoryReach
    /// A member's or a guest's account, which chooses its media endpoints (ES 1.2.7).
    private let access: AccountAccess
    /// The grant's room filter: "shares a conversation with the user", for the reach above, counts only the
    /// conversations it shows (agent access 4.10).
    private let rooms: GrantRoomFilter

    /// The reads of `user`'s account `account` on `device`, a member's unless `access` says otherwise, through the senders
    /// `source` hands out, timed on `time`, reaching the servers `reach` allows, sharing what `rooms` shows.
    package init(
        account: AccountKey, user: UserId, device: DeviceId, source: any DirectorySource, time: TimeSource, reach: DirectoryReach,
        rooms: GrantRoomFilter, access: AccountAccess = .member
    ) {
        self.access = access
        self.rooms = rooms
        self.account = account
        self.user = user
        self.device = device
        self.source = source
        self.time = time
        self.reach = reach
    }

    /// The server the account signed in to.
    package var homeserver: ServerName {
        user.server
    }

    /// One page of a public room directory (`POST /publicRooms`): the account's own server's unless the query names
    /// another. A server that cannot be reached or refuses is `server_unreachable` naming it. A search.
    package func publicRooms(_ query: PublicRoomsQuery) async throws(ToolError) -> PublicRoomsPage {
        let server = query.server ?? user.server
        if case .ownServerOnly = reach, server != user.server {
            throw .otherServerNotAllowed
        }
        let own = OwnDevice(user: user, device: device, account: account)
        return try await within(Self.searchDeadline, naming: server) { sender throws(ToolError) in
            do throws(NetworkFailure) {
                return try await DirectoryReader(device: own, sender: sender).publicRooms(query)
            } catch {
                throw ToolError(directory: error, server: server, notFound: .serverUnreachable(server))
            }
        }
    }

    /// The people matching `text` (DC 14.6): the account's local people first, then the server's user directory, then
    /// a typed user ID's profile. A directory the server could not answer is reported in the result, not thrown, so
    /// the local half still answers. A search.
    ///
    /// Under `ownServerOnly`, a typed full ID on another server that no local or directory result names, and whom the
    /// user shares no conversation with, is not looked up: the search answers `other_server_not_allowed`.
    ///
    /// `contacts` is the grant's (`SharedPeople`, agent access 4.10): only the local people it keeps are listed as the
    /// account's own, and "shares a conversation" for the reach above means a conversation the grant shows; the server's
    /// directory and a typed ID's profile answer as the server does.
    package func people(matching text: UserText, contacts: PeopleContacts) async throws(ToolError) -> PeopleSearchResult {
        let account = account
        let user = user
        let source = source
        let reach = reach
        return try await within(Self.searchDeadline, naming: user.server) { sender throws(ToolError) in
            guard case .readers(let readers) = await source.readers(for: account) else {
                throw .accountUnavailable(.storage)
            }
            let searches = AccountSearches(account: account, user: user, readers: readers, sender: sender, damage: LoggedSearchDamage())
            let server = ReachingPeople(profiles: searches.profiles, user: user, reach: reach, contacts: contacts)
            let result: PeopleSearchResult
            do throws(StoreFailure) {
                result = try await PeopleSearch(directory: searches.directory, server: server, contacts: contacts).people(matching: text)
            } catch {
                throw ToolError(store: error)
            }
            if server.refusedAProfile {
                throw .otherServerNotAllowed
            }
            return result
        }
    }

    /// `person`'s profile display name as their server answers it (`GET /profile/{userId}`): found, `notFound` only for
    /// `M_NOT_FOUND`, and `failed` when the server answered with a failure. A lookup.
    package func profile(of person: UserId) async throws(ToolError) -> ProfileLookup {
        let account = account
        let user = user
        if case .ownServerOnly = reach, person.server != user.server {
            guard try await Self.reachable(person, from: user, account: account, readers: readers(), rooms: rooms) else {
                throw .otherServerNotAllowed
            }
        }
        return try await within(Self.lookupDeadline, naming: user.server) { sender throws(ToolError) in
            await ServerPeopleDirectory(account: account, user: user, sender: sender).profile(of: person)
        }
    }

    /// `person`'s display name as their server holds it, `nil` when they have none: `profile(of:)` with its answers as
    /// a body throws them, `person_not_found` for `M_NOT_FOUND`, a failure by its class naming `person`'s server, and a
    /// lookup that ended without an answer `server_unreachable`. A lookup.
    package func displayName(of person: UserId) async throws(ToolError) -> UserText? {
        switch try await profile(of: person) {
        case .found(let name): return name
        case .notFound: throw .personNotFound
        case .failed(let failure): throw ToolError(failureClass: failure, server: person.server)
        case .cancelled: throw .serverUnreachable(person.server)
        }
    }

    /// The room an alias names and the servers it names for joining, as the account's homeserver answers: an alias it
    /// does not know is `conversation_not_found`, an unreachable server `server_unreachable` naming the alias's. A
    /// lookup.
    ///
    /// Under `ownServerOnly`, an alias on another server is answered from the store when exactly one room the account
    /// has publishes it (`KnownRoomAddresses`), with no request; otherwise it is `other_server_not_allowed`.
    package func resolve(_ alias: RoomAlias) async throws(ToolError) -> ResolvedAlias {
        if case .ownServerOnly = reach, alias.server != user.server {
            return try await known(alias)
        }
        let own = OwnDevice(user: user, device: device, account: account)
        return try await within(Self.lookupDeadline, naming: alias.server) { sender throws(ToolError) in
            do throws(NetworkFailure) {
                return try await DirectoryReader(device: own, sender: sender).resolve(alias)
            } catch {
                throw ToolError(directory: error, server: alias.server, notFound: .conversationNotFound)
            }
        }
    }

    /// The event `id` of `room` as the user's own server answers `GET /rooms/{roomId}/event/{eventId}` (agent access 15,
    /// `get_message`): only for a conversation the grant already shows, so the request names the user's own server, a
    /// room the account has and an event the program named in it, and no other server. An event the server does not
    /// give, or one that is not the event asked for, is `event_not_found`. A lookup, under the same deadline as any.
    package func event(_ id: EventId, in room: VisibleRoom) async throws(ToolError) -> TimelineEvent {
        let account = account
        let user = user
        let received: ReceivedEvent = try await within(Self.lookupDeadline, naming: user.server) { sender throws(ToolError) in
            let options = ReadOptions(base: SendOptions(priority: .userInitiated, whenOffline: .failImmediately, trace: .random()), retry: .waitOutRateLimits)
            do throws(NetworkFailure) {
                return try await sender.read(GetOneRoomEvent(roomId: room.id, eventId: id), scope: .account(account), options: options).value
            } catch {
                throw ToolError(directory: error, server: user.server, notFound: .eventNotFound)
            }
        }
        guard case .valid(let event, _) = received.event, event.eventId == id, event.room == room.id else {
            throw .eventNotFound
        }
        return event
    }

    /// The summary of a room the account may not have joined (MSC3266's room summary), asked of the account's server
    /// through `via`: an unknown or invisible room is `conversation_not_found`. A lookup.
    /// Under `ownServerOnly`, a summary asked through another server, or of an alias on another server, is
    /// `other_server_not_allowed`.
    package func summary(of target: RoomOrAlias, via: [ServerName]) async throws(ToolError) -> RoomPreviewSummary {
        if case .ownServerOnly = reach {
            let named: [ServerName] =
                switch target {
                case .alias(let alias): via + [alias.server]
                case .room: via
                }
            guard named.allSatisfy({ $0 == user.server }) else {
                throw .otherServerNotAllowed
            }
        }
        let own = OwnDevice(user: user, device: device, account: account)
        let server: ServerName =
            switch target {
            case .alias(let alias): alias.server
            case .room: via.first ?? user.server
            }
        return try await within(Self.lookupDeadline, naming: server) { sender throws(ToolError) in
            do throws(NetworkFailure) {
                return try await DirectoryReader(device: own, sender: sender).summary(of: target, via: via)
            } catch {
                throw ToolError(directory: error, server: server, notFound: .conversationNotFound)
            }
        }
    }

    /// The bound of an attachment read (agent access 9): one file of at most 4 MiB.
    package static let attachmentDeadline: Duration = .seconds(60)

    /// The plaintext of the attachment at `media` (agent access 9): fetched with the account's credentials from the
    /// media endpoints its recorded server facts imply, an encrypted file decrypted in memory only after its hash
    /// matched, nothing written to a file (`AttachmentReads`). A file the server no longer holds is `event_not_found`;
    /// one larger than 4 MiB is `too_large` with its size; a file whose ciphertext does not match the event's hash, or
    /// whose encryption Fabric does not open, is an `internal_fault`, never bytes.
    ///
    /// Under `ownServerOnly`, a file whose `mxc` address is on another server is `other_server_not_allowed` before
    /// anything is sent (A9, 6.2's table): the homeserver would fetch it from that server unless it holds it already,
    /// which tells that server the message was read, and nothing tells Fabric whether it holds it (authenticated media
    /// has no cache-only read). A file on the user's own server is read as before.
    package func attachment(_ media: MediaSource) async throws(ToolError) -> AttachmentBytes {
        if case .ownServerOnly = reach, Self.server(of: media) != user.server {
            throw .otherServerNotAllowed
        }
        let account = account
        let access = access
        let readers: any AccountReaders = source
        let server = user.server
        return try await within(Self.attachmentDeadline, naming: server) { sender throws(ToolError) in
            let reads = AttachmentReads(sender: sender, scope: .account(account)) {
                guard case .readers(let pool) = await readers.readers(for: account),
                    let facts = try? await pool.read({ snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }).value
                else {
                    return .unknown
                }
                return facts.mediaEndpointGeneration(for: access)
            }
            do throws(AttachmentReadFailure) {
                return try await reads.read(media, trace: .random())
            } catch {
                switch error {
                case .network(let failure): throw ToolError(directory: failure, server: server, notFound: .eventNotFound)
                case .tooLarge(let bytes): throw .attachmentTooLarge(bytes: bytes)
                case .tampered: throw .internalFault(FaultReference.logged("an attachment's ciphertext did not match its hash"))
                case .unsupported: throw .internalFault(FaultReference.logged("an attachment's encryption is not one Fabric opens"))
                case .unreadable: throw .internalFault(FaultReference.logged("an attachment's bytes could not be read"))
                }
            }
        }
    }

    /// The server that holds the file `media` names.
    private static func server(of media: MediaSource) -> ServerName {
        switch media {
        case .plain(let uri): uri.server
        case .encrypted(let file): file.url.server
        }
    }

    /// The room the store says publishes `alias` on another server, when exactly one room the account has does; a read
    /// that makes no request (A9).
    private func known(_ alias: RoomAlias) async throws(ToolError) -> ResolvedAlias {
        let readers = try await readers()
        let rooms: [RoomId]
        do throws(StoreFailure) {
            rooms = try await readers.read { snapshot throws(StoreFailure) in try KnownRoomAddresses.rooms(publishing: alias, in: snapshot) }.value
        } catch {
            throw ToolError(store: error)
        }
        guard rooms.count == 1, let room = rooms.first else {
            throw .otherServerNotAllowed
        }
        return ResolvedAlias(room: room, servers: [])
    }

    /// The account's readers; a store that cannot be read now is `account_unavailable(storage)`.
    private func readers() async throws(ToolError) -> ReaderPool {
        guard case .readers(let readers) = await source.readers(for: account) else {
            throw .accountUnavailable(.storage)
        }
        return readers
    }

    /// Whether looking `person` up keeps to what the account already has: someone on the user's own server, or someone
    /// the store shows sharing a joined conversation with the user that `rooms` shows (`SharedPeople`, agent access
    /// 4.10), so a person seen only in hidden conversations is not looked up and reads like a stranger.
    static func reachable(
        _ person: UserId, from user: UserId, account: AccountKey, readers: ReaderPool, rooms: GrantRoomFilter
    ) async throws(ToolError) -> Bool {
        guard person.server != user.server else {
            return true
        }
        let shared = SharedPeople(scope: AccountReadScope(account: account, readers: readers, migrations: .empty, rooms: rooms))
        do throws(StoreFailure) {
            return try await shared.sharing([person]).contains(person)
        } catch {
            throw ToolError(store: error)
        }
    }

    /// Runs `read` through the sender the source hands out for the account, waiting for one, under `deadline`: when it
    /// passes first, `waiting_for_owner` while the read still waits for an owner (no sender yet, or a rejected token
    /// whose refresh the owner has not made), `server_unreachable` naming `server` otherwise.
    private func within<Value: Sendable>(
        _ deadline: Duration, naming server: ServerName, _ read: @escaping @Sendable (any RequestSender) async throws(ToolError) -> Value
    ) async throws(ToolError) -> Value {
        let source = source
        let account = account
        return try await CallDeadline.run(
            deadline, time: time, label: "access.directory",
            answering: { await source.awaitsOwner(of: account) ? .waitingForOwner : .serverUnreachable(server) }
        ) { () async throws(ToolError) -> Value in
            guard case .sender(let sender) = await source.requestSender(for: account) else {
                throw .waitingForOwner
            }
            return try await read(sender)
        }
    }
}

/// Where `DirectoryReads` reaches an account's server (agent access 2.6, 6.2): `ProcessAccess` in the agent and the
/// hosts, doubles in the framework's unit tests.
package protocol DirectorySource: AccountReaders {
    /// The newest episode's request sender for `account`'s directory reads, with the account's credentials readable in
    /// that episode's credential store and never refreshed by a non-owner; waits until an episode runs (in
    /// `serving(.onDemand)` the one the call's demand starts), and answers `.cancelled` when the calling task is
    /// cancelled first.
    func requestSender(for account: AccountKey) async -> SenderLookup
    /// Whether a read of `account` that has not answered yet waits for an owner: no episode runs yet, or a token the
    /// server rejected waits for the owner's refresh.
    func awaitsOwner(of account: AccountKey) async -> Bool
}

/// The process's accounts as directory reads reach them: the newest episode's sender, waited for while none runs, and
/// whether a read waits for an owner (agent access 2.4, 6.2).
extension ProcessAccess: DirectorySource {}

/// Which servers a granted account's directory reads may make its homeserver contact (audit A9, 6.2's table).
package enum DirectoryReach: Sendable, Hashable {
    /// Any server: a Read and Send grant, which may already send what it read to anyone (owner decision 17).
    case anyServer
    /// Only the user's own server, except for rooms and people the account already has: a Read Only grant, so a value
    /// a message steered the program to choose never reaches another server.
    case ownServerOnly

    /// The reach of a grant of `scope`.
    package init(scope: AccessScope) {
        switch scope {
        case .read: self = .ownServerOnly
        case .readAndSend: self = .anyServer
        }
    }
}

/// The server side of a people search as a grant reaches it (A9): the user directory search, which the user's own
/// server answers from what it holds, and a typed ID's profile under `ownServerOnly` only for someone on the user's own
/// server or sharing a conversation the grant shows (`contacts`, agent access 4.10); any other profile is not asked, and
/// the refusal is remembered for the search to answer.
final class ReachingPeople: PeopleDirectorySource {
    /// The server's people directory.
    private let profiles: ServerPeopleDirectory
    /// The account's user.
    private let user: UserId
    /// The grant's reach.
    private let reach: DirectoryReach
    /// The people sharing a conversation the grant shows.
    private let contacts: PeopleContacts
    /// Whether a profile was refused.
    private let refused = Mutex(false)

    /// The directory `profiles` as `reach` and `contacts` allow it.
    init(profiles: ServerPeopleDirectory, user: UserId, reach: DirectoryReach, contacts: PeopleContacts) {
        self.profiles = profiles
        self.user = user
        self.reach = reach
        self.contacts = contacts
    }

    /// Whether the search asked for a profile `reach` does not allow.
    var refusedAProfile: Bool {
        refused.withLock { $0 }
    }

    /// The server's user directory, unchanged: the search text goes only to the user's own server.
    func searchDirectory(_ term: UserText, limit: Int) async throws(PeopleDirectoryFailure) -> [DirectoryPerson] {
        try await profiles.searchDirectory(term, limit: limit)
    }

    /// The profile of `person` when `reach` allows it; otherwise none is asked and the refusal is remembered.
    func profile(of person: UserId) async -> ProfileLookup {
        if case .ownServerOnly = reach, person.server != user.server, (try? await contacts.among([person]))?.contains(person) != true {
            refused.withLock { $0 = true }
            return .cancelled
        }
        return await profiles.profile(of: person)
    }
}

/// The damage sink of the searches agent access runs (agent access 6.4): the agent writes nothing to an account store
/// for a read, so a damaged search table found by a tool's read is logged for the interface's own search, which reports
/// it to the owner, to rebuild.
struct LoggedSearchDamage: SearchDamageSink {
    /// Logs the damaged family.
    func damaged(_ target: SearchRebuildTarget) async {
        Log.agentAccess.error("a search a tool ran found damaged search tables: \(cases: target)")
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
