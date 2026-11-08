package import FabricAccount
internal import FabricAPI
package import FabricCore
internal import FabricE2EE
internal import FabricNet
internal import FabricSearch
package import FabricRuntime
package import FabricStore
package import FabricSync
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
        AccountReadScope(readers: try await readers(of: grant.account), migrations: migrations, rooms: grant.rooms)
    }

    /// The grant's one resolver (4.10).
    package func visibleRoom(_ reference: ConversationRef, in memberships: Set<OwnMembership>, under grant: AccessGrant) async throws(ToolError)
        -> VisibleRoom
    {
        let room: RoomId
        switch reference {
        case .room(let id): room = id
        case .alias(let alias): room = try await resolve(alias, under: grant).room
        }
        let readers = try await readers(of: grant.account)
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

    /// The room of `event`, resolved through the grant's resolver at every call (4.6, 4.8: a media handle's read); an
    /// event the store does not hold and an event of a room the grant hides both answer `event_not_found`.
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
            return try await visibleRoom(.room(room), in: Set(OwnMembership.allCases), under: grant)
        } catch {
            if case .conversationNotFound = error {
                throw .eventNotFound
            }
            throw error
        }
    }

    /// The account's readers; a store that cannot be read now is `account_unavailable(storage)`.
    private func readers(of account: AccountKey) async throws(ToolError) -> ReaderPool {
        switch await access.readers(for: account) {
        case .readers(let readers): return readers
        case .unavailable: throw .accountUnavailable(.storage)
        }
    }

    /// Whether `person` exists (6.2): `M_NOT_FOUND` from `GET /profile` says no; any other answer, a profile the
    /// server will not show or a server that cannot be reached, does not say the person is unknown.
    package func personExists(_ person: UserId, under grant: AccessGrant) async throws(ToolError) -> Bool {
        guard case .sender(let sender) = await access.requestSender(for: grant.account) else {
            throw .waitingForOwner
        }
        switch await ServerPeopleDirectory(account: grant.account, user: grant.user, sender: sender).profile(of: person) {
        case .notFound: return false
        case .found, .failed, .cancelled: return true
        }
    }

    /// The room an alias names and the servers it names for joining, as `grant`'s homeserver answers (6.2); an alias it
    /// does not know is `conversation_not_found`, an unreachable server `server_unreachable`.
    package func resolve(_ alias: RoomAlias, under grant: AccessGrant) async throws(ToolError) -> ResolvedAlias {
        let registered: RegisteredAccount?
        do {
            registered = try await access.registry.accounts().first { $0.key == grant.account }
        } catch {
            throw .accountUnavailable(.storage)
        }
        guard let registered else {
            throw .accountNotFound
        }
        guard case .sender(let sender) = await access.requestSender(for: grant.account) else {
            throw .waitingForOwner
        }
        let reader = DirectoryReader(device: OwnDevice(user: registered.userId, device: registered.deviceId, account: grant.account), sender: sender)
        do throws(NetworkFailure) {
            return try await reader.resolve(alias)
        } catch {
            throw ToolError(directory: error, server: alias.server, notFound: .conversationNotFound)
        }
    }
}

/// What the resolver reads of one room in one snapshot (agent access 4.10): the account's own membership and whether
/// encryption is on, from current state or, for an invitation, the stripped state. The resolver and an account-wide
/// read model that lists rooms (the fixtures' `FixtureRoomTally`) decide with the same rule, `shown(in:under:)`, so a
/// model never lists a room the resolver would answer `conversation_not_found` for.
package struct RoomVisibilityReading: Sendable {
    /// The membership as a room gate names it; absent for a room the store does not hold or holds as knocked, left or
    /// banned, which no tool may name.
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
        case .known(.knocked), .known(.left), .known(.banned), .confirmedAbsent, .unknown, .unavailable: membership = nil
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
            Log.agentAccess.error("a room's encryption could not be read for the grant view: \(String(describing: error), privacy: .public)")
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
            Log.agentAccess.error("the registry could not be read for a grant's user: \(String(describing: error), privacy: .public)")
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

/// The process's homeserver clocks answer agent access's (agent access 4.7, 11, 12.1).
extension HomeserverClockBook: AccessServerClock {}
