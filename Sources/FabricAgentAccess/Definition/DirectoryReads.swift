package import FabricAccount
package import FabricAPI
package import FabricCore
internal import FabricE2EE
package import FabricMCP
package import FabricProtocol
package import FabricRuntime
package import FabricSearch
internal import FabricStore
package import FabricSync
internal import os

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
    /// A member's or a guest's account, which chooses its media endpoints (ES 1.2.7).
    private let access: AccountAccess

    /// The reads of `user`'s account `account` on `device`, a member's unless `access` says otherwise, through the senders
    /// `source` hands out, timed on `time`.
    package init(account: AccountKey, user: UserId, device: DeviceId, source: any DirectorySource, time: TimeSource, access: AccountAccess = .member) {
        self.access = access
        self.account = account
        self.user = user
        self.device = device
        self.source = source
        self.time = time
    }

    /// The server the account signed in to.
    package var homeserver: ServerName {
        user.server
    }

    /// One page of a public room directory (`POST /publicRooms`): the account's own server's unless the query names
    /// another. A server that cannot be reached or refuses is `server_unreachable` naming it. A search.
    package func publicRooms(_ query: PublicRoomsQuery) async throws(ToolError) -> PublicRoomsPage {
        let server = query.server ?? user.server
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
    package func people(matching text: UserText) async throws(ToolError) -> PeopleSearchResult {
        let account = account
        let user = user
        let source = source
        return try await within(Self.searchDeadline, naming: user.server) { sender throws(ToolError) in
            guard case .readers(let readers) = await source.readers(for: account) else {
                throw .accountUnavailable(.storage)
            }
            let searches = AccountSearches(account: account, user: user, readers: readers, sender: sender, damage: LoggedSearchDamage())
            do throws(StoreFailure) {
                return try await searches.people.people(matching: text)
            } catch {
                throw ToolError(store: error)
            }
        }
    }

    /// `person`'s profile display name as their server answers it (`GET /profile/{userId}`): found, `notFound` only for
    /// `M_NOT_FOUND`, and `failed` when the server answered with a failure. A lookup.
    package func profile(of person: UserId) async throws(ToolError) -> ProfileLookup {
        let account = account
        let user = user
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
    package func resolve(_ alias: RoomAlias) async throws(ToolError) -> ResolvedAlias {
        let own = OwnDevice(user: user, device: device, account: account)
        return try await within(Self.lookupDeadline, naming: alias.server) { sender throws(ToolError) in
            do throws(NetworkFailure) {
                return try await DirectoryReader(device: own, sender: sender).resolve(alias)
            } catch {
                throw ToolError(directory: error, server: alias.server, notFound: .conversationNotFound)
            }
        }
    }

    /// The summary of a room the account may not have joined (MSC3266's room summary), asked of the account's server
    /// through `via`: an unknown or invisible room is `conversation_not_found`. A lookup.
    package func summary(of target: RoomOrAlias, via: [ServerName]) async throws(ToolError) -> RoomPreviewSummary {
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
    package func attachment(_ media: MediaSource) async throws(ToolError) -> AttachmentBytes {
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
