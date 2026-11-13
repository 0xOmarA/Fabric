import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// The production grant directory over the registry's anchored grants (agent access 4.3, 5.9 step 2) and the persisted
/// quotas (12.1): a connection's standing follows the module at each request, and a quota survives a new agent start.
@Suite(.scratchDirectory)
struct RegistryGrantDirectoryTests {
    /// The measured client.
    private static let client = AccessWorld.measured()
    /// Its identity as the app copies it.
    private static let identity = ClientIdentity(code: client.code, kind: client.kind, displayName: "measured", iconPath: nil)

    /// A registry, anchor and writer in a fresh folder, with alice's key.
    private static func world(_ name: String) async throws -> DirectoryWorld {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: name))
        let registry = try await AgentAccessRegistry.open(paths, profile: .host)
        let anchor = MemoryAnchor()
        let sealing = OneKeySealing()
        let grants = AgentAccessGrants(registry: registry, anchor: anchor, sealing: sealing, rooms: EveryRoom())
        let writer = AccessGrantWriter(registry: registry, anchor: anchor, sealing: sealing, signals: SilentSignals())
        return DirectoryWorld(
            paths: paths, grants: grants, writer: writer, sealing: sealing,
            directory: RegistryGrantDirectory(grants: grants, users: KnownUsers(users: [AccessWorld.aliceKey: AccessWorld.alice])))
    }

    /// The request the reader verifies for alice.
    private static func request(_ sealing: OneKeySealing) throws -> VerifiedAccessRequest {
        let fields = AccessRequestFields(
            identity: identity, teamName: nil, declaredName: nil, code: RequestCode("K7Q-42F")!, activationHash: Array(repeating: 1, count: 32))
        let keys = [AccessKeyring(account: AccessWorld.aliceKey, source: sealing)]
        guard case .verified(let request) = AccessRequestReader.listing(of: [StoredAccessRequest(fields: fields, macs: fields.macs(under: keys))], accounts: keys).first
        else {
            throw DirectoryWorldError.unverified
        }
        return request
    }

    /// The standing follows the module: not approved, then approved with the grant's scope, account, user and its file,
    /// first-contact and joining options (both asked here, off by default), then denied; an unmeasured principal is
    /// unidentifiable.
    @Test func standingFollowsTheRegistryAtEachRequest() async throws {
        // Arrange
        let world = try await Self.world("standing")
        let peer = AccessWorld.measuredPeer(Self.client).principal
        let options = GrantOptions(encrypted: .included, newPeople: .ask, joining: .ask, files: .dontAsk, sends: .notify, pushes: .off)
        let body = GrantBody(scope: .readAndSend, options: options, consentedClasses: [.read, .converse], grantedAt: nil)

        // Act
        let before = await world.directory.standing(of: peer)
        try await world.writer.approve(try Self.request(world.sealing), grants: [AccessWorld.aliceKey: body])
        await world.grants.noteChanged()
        let approved = await world.directory.standing(of: peer)
        try await world.writer.deny(try Self.request(world.sealing))
        let denied = await world.directory.standing(of: peer)
        let stranger = await world.directory.standing(of: AccessWorld.peer("stranger").principal)

        // Assert
        #expect(before == .notApproved(Self.client.key))
        guard case .approved(let standing) = approved else {
            Issue.record("expected approved, got \(approved)")
            return
        }
        #expect(standing.grants.map(\.user) == [AccessWorld.alice])
        #expect(standing.grants.first?.scope == .readAndSend)
        #expect(standing.grants.first?.consentedClasses == [.read, .converse])
        #expect(standing.grants.first?.files == .sendWithoutAsking)
        #expect(standing.grants.first?.newPeople == .ask)
        #expect(standing.grants.first?.joining == .ask)
        #expect(denied == .denied(Self.client.key))
        #expect(stranger == .unidentifiable)
    }

    /// A Read Only approval reads back Read Only, consenting to read alone, so dispatch's step 3 refuses the client
    /// every tool above Read Only (`CatalogGuaranteeTests`): the writer never widens the scope the user chose.
    @Test func readOnlyApprovalReadsBackReadOnly() async throws {
        // Arrange
        let world = try await Self.world("read-only")
        let peer = AccessWorld.measuredPeer(Self.client).principal
        let options = GrantOptions(encrypted: .included, newPeople: .dontAsk, joining: .dontAsk, files: .dontAsk, sends: .notify, pushes: .off)
        let body = GrantBody(scope: .read, options: options, consentedClasses: [.read], grantedAt: nil)

        // Act
        try await world.writer.approve(try Self.request(world.sealing), grants: [AccessWorld.aliceKey: body])
        await world.grants.noteChanged()
        let approved = await world.directory.standing(of: peer)

        // Assert
        guard case .approved(let standing) = approved else {
            Issue.record("expected approved, got \(approved)")
            return
        }
        #expect(standing.grants.map(\.scope) == [.read])
        #expect(standing.grants.first?.consentedClasses == [.read])
    }

    /// AA-T11's quota leg through the production quotas: the new conversations charged by one agent start are still
    /// charged after `agent.sqlite` is reopened by the next, and the upload byte quota refuses the byte past 200 MiB.
    @Test func quotasSurviveANewAgentStart() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "quotas"))
        let clock = FixedServerClock(now: ServerInstant(milliseconds: 1_728_000_000_000))
        let first = AgentStoreQuotas(store: try await AgentStatusStore.open(paths, profile: .host), clock: clock)
        for _ in 0..<9 {
            _ = await first.charge([.newConversation], client: AccessWorld.client, account: AccessWorld.aliceKey)
        }

        // Act
        let next = AgentStoreQuotas(store: try await AgentStatusStore.open(paths, profile: .host), clock: clock)
        let last = await next.charge([.newConversation], client: AccessWorld.client, account: AccessWorld.aliceKey)
        let over = await next.charge([.newConversation], client: AccessWorld.client, account: AccessWorld.aliceKey)
        let allBytes = await next.charge(bytes: 200 * 1_024 * 1_024, client: AccessWorld.client, account: AccessWorld.aliceKey)
        let oneMore = await next.charge(bytes: 1, client: AccessWorld.client, account: AccessWorld.aliceKey)
        let reads = await next.charge([.read], client: AccessWorld.client, account: AccessWorld.aliceKey)

        // Assert
        #expect(last == .charged(QuotaReceipt(client: AccessWorld.client, account: AccessWorld.aliceKey, classes: [.newConversation], at: clock.now)))
        #expect(over == .refused(retryAfter: .milliseconds(86_400_000)))
        #expect(allBytes == .granted)
        #expect(oneMore != .granted)
        #expect(reads == .charged(QuotaReceipt(client: AccessWorld.client, account: AccessWorld.aliceKey, classes: [], at: nil)))
    }
}

/// A directory world.
private struct DirectoryWorld {
    /// The root.
    let paths: FabricPaths
    /// The reader.
    let grants: AgentAccessGrants
    /// The app's writer.
    let writer: AccessGrantWriter
    /// The keys.
    let sealing: OneKeySealing
    /// The directory under test.
    let directory: RegistryGrantDirectory
}

/// Why a world step failed.
private enum DirectoryWorldError: Error {
    /// The request did not verify.
    case unverified
}

/// One fixed sealing key for every account.
struct OneKeySealing: AccountSealingSource {
    /// The provider of `account`.
    func sealing(for account: AccountKey) -> any SealingKeyProvider {
        FixedKey()
    }
}

/// A fixed key.
struct FixedKey: SealingKeyProvider {
    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(try! SealingKey(SecretBytes(Array(repeating: 0x42, count: 32))))
    }
}

/// The anchor in memory.
private actor MemoryAnchor: GrantAnchorWriting {
    /// The entries, `nil` while missing.
    private var entries: [AccountKey: GrantAnchorEntry]?

    /// The contents.
    func contents() throws(GrantAnchorFailure) -> GrantAnchorContents {
        entries.map(GrantAnchorContents.present) ?? .missing
    }

    /// Stages.
    func stage(_ next: AccessMAC, for account: AccountKey) throws(GrantAnchorFailure) {
        var table = entries ?? [:]
        table[account] = GrantAnchorEntry(current: table[account]?.current, next: next)
        entries = table
    }

    /// Promotes.
    func promote(_ account: AccountKey) throws(GrantAnchorFailure) {
        guard let next = entries?[account]?.next else {
            return
        }
        entries?[account] = GrantAnchorEntry(current: next, next: nil)
    }

    /// Removes.
    func remove(_ account: AccountKey) throws(GrantAnchorFailure) {
        entries?[account] = nil
    }

    /// Deletes.
    func deleteAll() throws(GrantAnchorFailure) {
        entries = nil
    }
}

/// Every room visible.
private struct EveryRoom: GrantRoomVisibility {
    /// Visible.
    func visible(_ room: RoomId, on account: AccountKey, encrypted: EncryptedConversations) async -> Bool {
        true
    }
}

/// Fixed user IDs.
private struct KnownUsers: GrantedAccountUsers {
    /// The users.
    let users: [AccountKey: UserId]

    /// The user of `account`.
    func user(of account: AccountKey) async -> UserId? {
        users[account]
    }
}

/// Signals posted nowhere.
struct SilentSignals: ProcessSignals {
    /// Drops the post.
    func post(_ signal: ProcessSignal) {}

    /// None.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}

/// A homeserver clock fixed at one instant.
struct FixedServerClock: AccessServerClock {
    /// The instant.
    let now: ServerInstant

    /// The instant on every account.
    func now(on account: AccountKey) -> Knowledge<ServerInstant> {
        .known(now)
    }

    /// The instant, whichever account is asked.
    func nowOnAnyAccount() -> ServerInstant? {
        now
    }
}
