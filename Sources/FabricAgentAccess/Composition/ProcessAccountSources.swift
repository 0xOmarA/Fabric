package import FabricAccount
internal import FabricAPI
package import FabricCore
internal import FabricE2EE
internal import FabricNet
package import FabricSearch
package import FabricRuntime
package import FabricStore
internal import FabricSync
internal import os

/// The production facts and reads of agent access (agent access 4.10, 5.6, 6.0, 6.1): every account's capabilities
/// from `ProcessAccess`'s facts, and every room through the grant's one resolver over `RoomFactsRepository`, whoever
/// owns the account. It backs `AccountFactsSource` (the dispatcher's gates) and `AccountReadSource` (`AccountReads`), so
/// a gate and a body resolve a conversation the same way.
///
/// The resolver (4.10): a room ID names a room the store holds in one of the asked memberships; an alias is resolved
/// by the account's homeserver through the episode's request sender (a read any process may make, 6.2) and then
/// treated as its room ID. A room is hidden when the grant excludes encrypted conversations and its current state (or,
/// for an invitation, its stripped state) has `m.room.encryption`; a hidden room answers `conversation_not_found`
/// exactly as an unknown one, so nothing tells the two apart.
///
/// ```swift
/// let sources = ProcessAccountSources(access: processAccess, migrations: .empty)
/// let gated = try await sources.room(.room(id), under: grant)
/// ```
package struct ProcessAccountSources: AccountFactsSource, AccountReadSource {
    /// The process's accounts.
    private let access: ProcessAccess
    /// The build's data migrations, for the scopes' "migrating" state.
    private let migrations: DataMigrationCatalog

    /// Sources over `access`, reporting `migrations`.
    package init(access: ProcessAccess, migrations: DataMigrationCatalog) {
        self.access = access
        self.migrations = migrations
    }

    /// The account's capabilities (5.6); an account the registry no longer holds or whose store cannot be read is
    /// `account_unavailable(storage)`.
    package func capabilities(of grant: AccessGrant) async throws(ToolError) -> AccountCapabilities {
        switch await access.facts(of: grant.account) {
        case .facts(let facts): return facts.capabilities
        case .unavailable: throw .accountUnavailable(.storage)
        }
    }

    /// The conversation `reference` names, through `grant`'s resolver, with its capabilities read once.
    package func room(_ reference: ConversationRef, under grant: AccessGrant) async throws(ToolError) -> GatedRoom {
        let visible = try await visibleRoom(reference, in: Set(OwnMembership.allCases), under: grant)
        let scope = try await scope(under: grant)
        do {
            return GatedRoom(room: visible.id, capabilities: try await RoomFactsRepository(scope: scope, room: visible).capabilities())
        } catch {
            throw ToolError(store: error)
        }
    }

    /// The scope of `grant`'s account: its readers, the build's migrations and the grant's room filter.
    package func scope(under grant: AccessGrant) async throws(ToolError) -> AccountReadScope {
        AccountReadScope(account: grant.account, readers: try await readers(of: grant.account), migrations: migrations, rooms: grant.rooms)
    }

    /// The grant's one resolver (4.10). A conversation given by address resolves only against the addresses the rooms the
    /// store holds publish (`storedRoom(publishing:in:)`), for every tool and every scope: nothing is asked of any server,
    /// the account's own included, and an address no held room publishes answers `conversation_not_found` word for word as
    /// a room ID nobody has (the review of programs and links, 2026-11-17, rows 3 to 5: a read or a command's plan used
    /// to look the address up on the account's server, which asks the address's server, before the grant was applied).
    package func visibleRoom(_ reference: ConversationRef, in memberships: Set<OwnMembership>, under grant: AccessGrant) async throws(ToolError)
        -> VisibleRoom
    {
        let readers = try await readers(of: grant.account)
        let room: RoomId
        switch reference {
        case .room(let id): room = id
        case .alias(let alias): room = try await Self.storedRoom(publishing: alias, in: readers)
        }
        let reading: RoomVisibilityReading
        do {
            reading = try await readers.read { snapshot throws(StoreFailure) in try RoomVisibilityReading.read(room, in: snapshot) }.value
        } catch {
            throw ToolError(store: error)
        }
        guard reading.shown(in: memberships, under: grant.rooms) else {
            throw .conversationNotFound
        }
        return VisibleRoom(resolvedByGrant: room)
    }

    /// The one room the store holds whose canonical alias is `alias` (`KnownRoomAddresses`); none, or several, is
    /// `conversation_not_found`. A store read only.
    static func storedRoom(publishing alias: RoomAlias, in readers: ReaderPool) async throws(ToolError) -> RoomId {
        let rooms: [RoomId]
        do {
            rooms = try await readers.read { snapshot throws(StoreFailure) in try KnownRoomAddresses.rooms(publishing: alias, in: snapshot) }.value
        } catch {
            throw ToolError(store: error)
        }
        guard rooms.count == 1, let room = rooms.first else {
            throw .conversationNotFound
        }
        return room
    }

    /// The room of `event`, resolved through the grant's resolver at every call (4.6, 4.8: a media handle's read) in the
    /// memberships a read shows events of: joined, invited, and left, whose messages `read_messages` reads (15.4). An
    /// event the store does not hold, an event of a room the grant hides and one of a room the user was banned from or
    /// only knocked on all answer `event_not_found`.
    package func visibleRoom(ofEvent event: EventId, under grant: AccessGrant) async throws(ToolError) -> VisibleRoom {
        let readers = try await readers(of: grant.account)
        let room: RoomId?
        do {
            room = try await readers.read { snapshot throws(StoreFailure) -> RoomId? in
                guard case .interned(let reference) = try snapshot.lookup(event), case .interned(let room) = try snapshot.identifier(of: reference.container)
                else {
                    return nil
                }
                return room
            }.value
        } catch {
            throw ToolError(store: error)
        }
        guard let room else {
            throw .eventNotFound
        }
        do {
            return try await visibleRoom(.room(room), in: [.joined, .invited, .left], under: grant)
        } catch {
            if case .conversationNotFound = error {
                throw .eventNotFound
            }
            throw error
        }
    }

    /// The homeserver reads of `grant`'s account (6.2): the registry's device, and for each read the newest episode's
    /// request sender, waited for inside the read's deadline on the process's clock; an account the registry no longer
    /// holds is `account_not_found`.
    package func directory(under grant: AccessGrant) async throws(ToolError) -> DirectoryReads {
        guard let registered = try await registration(of: grant.account) else {
            throw .accountNotFound
        }
        return DirectoryReads(
            account: grant.account, user: registered.userId, device: registered.deviceId, source: access, time: access.time,
            reach: DirectoryReach(scope: grant.scope), rooms: grant.rooms, access: registered.access)
    }

    /// Whether a read of `grant`'s account that has not answered yet waits for an owner (2.4, 6.2): a homeserver read
    /// whose call deadline passes meanwhile answers `waiting_for_owner`.
    package func awaitsOwner(under grant: AccessGrant) async -> Bool {
        await access.awaitsOwner(of: grant.account)
    }

    /// `grant`'s account's standing (15.1): `signed_out` for a row the server signed out, `needs_attention` for a stage
    /// this build does not know, `unavailable` while its store, facts or sealing key cannot be read, or while the
    /// registry itself cannot be read (its kind then reads as a full account's, which nothing on it can be told from),
    /// `ready` otherwise; `nil` for a row being created, retired or logging out, or one the registry no longer holds,
    /// which is never listed.
    package func standing(under grant: AccessGrant) async -> AccountStanding? {
        let found: RegisteredAccount?
        do throws(ToolError) {
            found = try await registration(of: grant.account)
        } catch {
            return AccountStanding(state: .unavailable, kind: .member, device: nil, capabilities: nil)
        }
        guard let registered = found else {
            return nil
        }
        let kind: AccountKindValue
        switch registered.access {
        case .guest: kind = .guest
        case .member, .unknown: kind = .member
        }
        let capabilities: AccountCapabilities?
        switch await access.facts(of: grant.account) {
        case .facts(let facts): capabilities = facts.capabilities
        case .unavailable: capabilities = nil
        }
        let state: AccountState
        switch registered.stage {
        case .creating, .retired, .loggingOut:
            return nil
        case .softLoggedOut:
            state = .signedOut
        case .unknown:
            state = .needsAttention
        case .active:
            await access.ensureSealingKey(of: grant.account)
            let sealed: Bool
            if case .available = access.sealing(for: grant.account).currentSealingKey() { sealed = true } else { sealed = false }
            state = capabilities != nil && sealed ? .ready : .unavailable
        }
        return AccountStanding(state: state, kind: kind, device: registered.deviceId, capabilities: capabilities)
    }

    /// `grant`'s account's message search (15.17): built for this call over the grant's scope, through the process's
    /// one search seam (`ProcessMessageSearch`); an account the registry no longer holds is `account_not_found`.
    package func messageSearch(under grant: AccessGrant) async throws(ToolError) -> any MessageSearchSource {
        guard let registered = try await registration(of: grant.account) else {
            throw .accountNotFound
        }
        return await ProcessMessageSearch(scope: try await scope(under: grant), user: registered.userId, access: access)
    }

    /// The registry row of `account`, `nil` when the registry no longer holds it; a registry that cannot be read is
    /// `account_unavailable(storage)`.
    private func registration(of account: AccountKey) async throws(ToolError) -> RegisteredAccount? {
        do {
            return try await access.registry.accounts().first { $0.key == account }
        } catch {
            throw .accountUnavailable(.storage)
        }
    }

    /// The account's readers; a store that cannot be read now is `account_unavailable(storage)`.
    private func readers(of account: AccountKey) async throws(ToolError) -> ReaderPool {
        switch await access.readers(for: account) {
        case .readers(let readers): return readers
        case .unavailable: throw .accountUnavailable(.storage)
        }
    }

    /// `person`'s profile (6.2) through the people directory's own lookup, a directory read: found, `M_NOT_FOUND`, or
    /// no answer.
    package func profile(of person: UserId, under grant: AccessGrant) async throws(ToolError) -> ProfileLookup {
        try await directory(under: grant).profile(of: person)
    }
}

/// What the resolver reads of one room in one snapshot (agent access 4.10): the account's own membership and whether
/// encryption is on, from current state or, for an invitation, the stripped state. The resolver and an account-wide
/// read model that lists rooms (the fixtures' `FixtureRoomTally`) decide with the same rule, `shown(in:under:)`, so a
/// model never lists a room the resolver would answer `conversation_not_found` for. A room the user left is one a tool
/// may name when it asks for left rooms (`read_messages`, `get_conversation`, 15.3, 15.4): its last known state.
package struct RoomVisibilityReading: Sendable {
    /// The membership as the resolver names it, the store's own one: a knocked or banned room is never `left`, so a
    /// tool that reads left rooms never reads it; absent for a room the store does not hold, or holds only because anyone
    /// may read it without joining (owner 2026-11-22), which no tool may name.
    let membership: OwnMembership?
    /// Whether the room's state, or an invitation's stripped state, has `m.room.encryption`.
    let encrypted: Bool

    /// Whether the grant shows the room: held in one of `memberships`, and not encrypted when `rooms` leaves encrypted
    /// conversations out.
    package func shown(in memberships: Set<OwnMembership>, under rooms: GrantRoomFilter) -> Bool {
        guard let membership, memberships.contains(membership) else {
            return false
        }
        if case .unencryptedOnly = rooms, encrypted {
            return false
        }
        return true
    }

    /// Reads `room` in `snapshot`.
    package static func read(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomVisibilityReading {
        guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
            return RoomVisibilityReading(membership: nil, encrypted: false)
        }
        let facts = RoomFacts(account: user)
        let membership: OwnMembership?
        switch try facts.ownMembership(of: room, in: snapshot) {
        case .known(.joined): membership = .joined
        case .known(.invited): membership = .invited
        case .known(.knocked): membership = .knocked
        case .known(.left): membership = .left
        case .known(.banned): membership = .banned
        case .known(.outsider), .confirmedAbsent, .unknown, .unavailable: membership = nil
        }
        switch try facts.encryption(of: room, in: snapshot) {
        case .encrypted: return RoomVisibilityReading(membership: membership, encrypted: true)
        case .unencrypted, .unknown: break
        }
        return RoomVisibilityReading(membership: membership, encrypted: try facts.strippedStateShowsEncryption(of: room, in: snapshot))
    }
}

/// The production room visibility of `AgentAccessGrants` (agent access 4.10): the grant view the event hub and the
/// push routes apply, read from the account's store whoever owns it. A room whose store cannot be read is hidden.
package struct ProcessGrantRoomVisibility: GrantRoomVisibility {
    /// The process's accounts.
    private let access: ProcessAccess

    /// Visibility over `access`.
    package init(access: ProcessAccess) {
        self.access = access
    }

    /// Whether `room` on `account` is visible under `encrypted`.
    package func visible(_ room: RoomId, on account: AccountKey, encrypted: EncryptedConversations) async -> Bool {
        guard case .excluded = encrypted else {
            return true
        }
        guard case .readers(let readers) = await access.readers(for: account) else {
            return false
        }
        do {
            return try await !readers.read { snapshot throws(StoreFailure) in try RoomVisibilityReading.read(room, in: snapshot) }.value.encrypted
        } catch {
            Log.agentAccess.error("a room's encryption could not be read for the grant view: \(cases: error)")
            return false
        }
    }
}

/// The production keys of agent access (agent access 4.8): derived from each account's sealing key as this process's
/// custodian knows it, for the store whose identity the account's binding names. A locked Keychain is
/// `account_unavailable(locked)`, never a dialog.
package struct ProcessAccessKeys: AccessKeySource, AccountSealingSource {
    /// The process's accounts.
    private let access: ProcessAccess

    /// Keys over `access`.
    package init(access: ProcessAccess) {
        self.access = access
    }

    /// The keys of `account`: the store's identity and a 32-byte code under the account's `agentAccessServer` key over
    /// it, from which the token, command and step keys are derived (4.8).
    package func keys(for account: AccountKey) async throws(ToolError) -> AccountAccessKeys {
        guard case .readers(let readers) = await access.readers(for: account) else {
            throw .accountUnavailable(.storage)
        }
        let store: StoreID
        do {
            store = try await readers.read { snapshot throws(StoreFailure) in try snapshot.storeMeta().storeID }.value
        } catch {
            throw ToolError(store: error)
        }
        guard case .available = access.sealing(for: account).currentSealingKey() else {
            throw .accountUnavailable(.locked)
        }
        do {
            let code = try access.sealing(for: account).derivedKey(.agentAccessServer).authenticationCode(for: Array("fabric.agentAccess.server|".utf8) + store.bytes)
            return AccountAccessKeys(derivingFrom: SecretBytes(code), store: store)
        } catch {
            throw ToolError(store: error)
        }
    }

    /// The sealing key of `account`, for the MACs of requests, controls and activity (4.3, 11).
    package func sealing(for account: AccountKey) -> any SealingKeyProvider {
        access.sealing(for: account)
    }
}

/// The registry's user IDs answer who each granted account is (agent access 4.3).
package struct RegistryGrantedUsers: GrantedAccountUsers {
    /// The registry.
    private let registry: AccountRegistry

    /// Users from `registry`.
    package init(registry: AccountRegistry) {
        self.registry = registry
    }

    /// The user of `account`, absent when the registry no longer holds it or cannot be read.
    package func user(of account: AccountKey) async -> UserId? {
        do {
            return try await registry.accounts().first { $0.key == account }?.userId
        } catch {
            Log.agentAccess.error("the registry could not be read for a grant's user: \(cases: error)")
            return nil
        }
    }
}

/// Each account's staging folder (DC 12.5, agent access 7.7) under the data root, with the census staging counts in.
package struct ProcessStagingFolders: StagingFolders {
    /// The census.
    package let census: ResourceCensus
    /// The data root.
    private let paths: FabricPaths

    /// Folders under `paths`, counted in `census`.
    package init(paths: FabricPaths, census: ResourceCensus) {
        self.paths = paths
        self.census = census
    }

    /// The staging folder of `account`.
    package func folder(for account: AccountKey) throws(ToolError) -> AccountFolder {
        paths.account(account).stagingFolder
    }
}

/// Each account's homeserver clock as agent access reads it (agent access 4.7, 11, 12.1; CR-W12-114): the process's
/// estimate through `ProcessAccess.serverTime(of:)`, which reads the homeserver's `Date` itself while this process has
/// seen none for the account, so an agent that only observes an account the app owns (production's default) still
/// charges daily quotas, dates step expiries and stamps activity rows on the homeserver's clock.
struct ProcessServerClocks: AccessServerClock {
    /// The process's access.
    let access: ProcessAccess

    /// `account`'s homeserver time now.
    func now(on account: AccountKey) async -> Knowledge<ServerInstant> {
        await access.serverTime(of: account)
    }

    /// The homeserver time now of the first registered account, in the registry's order, whose clock this process
    /// already knows, read without a request; only while it knows none does it ask the first account's server once.
    /// Dating an entry never asks a server whose clock is unknown while another is known: such a request would be the
    /// one in flight when that account's own call needs its clock, so the call would wait on it (one request per
    /// account at a time) instead of asking for itself.
    func nowOnAnyAccount() async -> ServerInstant? {
        guard let accounts = try? await access.registry.accounts(), let first = accounts.first else {
            return nil
        }
        for account in accounts {
            if case .known(let now) = access.serverClocks.now(on: account.key) {
                return now
            }
        }
        guard case .known(let now) = await access.serverTime(of: first.key) else {
            return nil
        }
        return now
    }
}
