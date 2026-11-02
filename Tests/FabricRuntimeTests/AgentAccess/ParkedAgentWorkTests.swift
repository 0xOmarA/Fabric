import FabricAPI
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
@testable import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
@testable import FabricWork
import Testing

/// `ParkedAgentWork` with `AgentAttribution` (agent access 4.7, CR-W12-53 (7), CR-W14-30): the "Needs you" list holds only
/// live agent-access operations whose registered status needs the user, and the park and record sheets' "Requested by"
/// block names the client, the command's preview read back from the intent and whether the client's grant still
/// covers the account; the user's own parked work is not an agent's.
@Suite(.scratchDirectory)
struct ParkedAgentWorkTests {
    /// Of an agent invite parked on user-interactive auth, an agent leave still running and the user's own parked invite,
    /// only the agent invite is listed, attributed to its client with its preview and the grant's coverage; asking who
    /// requested the user's invite answers that no agent did.
    @Test func onlyAgentOperationsThatNeedTheUserAreListed() async throws {
        // Arrange
        let store = try await ParkedStore.make()
        let room = try RoomId("!parked:fabric.test")
        let bob = try UserId("@bob:fabric.test")
        let origin = AgentAccessOrigin(
            client: try ClientKey(bytes: Array(repeating: 1, count: 16)), tool: try CommandTag("invite_person"),
            arguments: try ArgumentDigest(bytes: Array(repeating: 2, count: 32)))
        let invite = MembershipCommand(room: room, action: .invite(bob))
        let parked = CommandID.random()
        let running = CommandID.random()
        let users = CommandID.random()
        try await store.insert(parked, invite, origin: .agentAccess(origin), parkedFor: .interactiveAuthRequired)
        try await store.insert(running, MembershipCommand(room: room, action: .leave), origin: .agentAccess(origin), parkedFor: nil)
        try await store.insert(users, invite, origin: .ui, parkedFor: .interactiveAuthRequired)
        let work = ParkedAgentWork(
            kinds: try RegisteredKinds(RoomKindRegistrations.all), clients: NamedClients(), grants: ChangedGrants(changed: origin.client))

        // Act
        let operations = try await work.operations(of: ParkedStore.account, readers: store.readers)
        let requested = try await work.attribution(of: parked, account: ParkedStore.account, readers: store.readers)
        let notRequested = try await work.attribution(of: users, account: ParkedStore.account, readers: store.readers)

        // Assert
        let attribution = AgentAttribution(
            client: origin.client, display: .verified(name: "Claude Code", icon: .generic), preview: .preview(invite.preview), coverage: .changed)
        #expect(operations.map(\.command) == [parked])
        #expect(operations.first?.tool == origin.tool)
        #expect(operations.first?.reason.destination == .parkedIntent(parked))
        #expect(operations.first?.attribution == attribution)
        #expect(requested == .requested(attribution))
        #expect(notRequested == .notRequestedByAnAgent)
    }
}

/// An account store with the production modules, its writer and readers, and `sync.membership` registered.
private struct ParkedStore {
    /// The account.
    static let account = try! AccountKey("abcdefabcdefabcdefabcdefabcdefab")
    /// This device.
    static let own = OwnDevice(user: try! UserId("@me:fabric.test"), device: try! DeviceId("PARKEDDEV"), account: account)

    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// Creates the intents.
    let creator: IntentCreator

    /// A fresh store.
    static func make() async throws -> ParkedStore {
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "parked")), account: account)
        let modules = try AccountComposition.accountModules()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let keys = FixtureSealingKey()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed())
        let readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: keys)
        var kinds = IntentKindRegistry()
        try kinds.register(MembershipKind(device: own, sender: UnreachableServer(), kinds: IntentKindRegistry(), route: .member, versions: UnknownVersions()))
        return ParkedStore(writer: writer, readers: readers, creator: IntentCreator(kinds: kinds))
    }

    /// Inserts the intent of command `id` with `payload` from `origin`, parked for `reason` when one is given.
    func insert(_ id: CommandID, _ payload: MembershipCommand, origin: CommandOrigin, parkedFor reason: ParkReason?) async throws {
        let creator = creator
        _ = try await writer.write(.commandImport(TraceID.random()), context: CryptoStore.context) { txn throws(StoreFailure) in
            let new = NewIntent<MembershipKind>(
                id: IntentID(id), payload: payload, key: IdempotencyKey(kind: MembershipKind.id, command: id), source: .command(origin),
                dependencies: [], trace: TraceID.random())
            _ = try creator.insert(new, in: &txn)
            guard let reason, case .found(let header) = try IntentRecords.header(of: IntentID(id), in: txn) else {
                return
            }
            try IntentWrites.park(header, reason: reason, in: &txn)
        }
    }
}

/// Server versions never recorded: the membership kind is registered, never run.
private struct UnknownVersions: SupportedVersionsReading {
    /// Not loaded.
    func supportedVersions() async -> Knowledge<SupportedVersions> {
        .unknown(.notYetLoaded)
    }
}

/// Every client is "Claude Code" with the generic icon.
private struct NamedClients: AgentClientDirectory {
    /// The one name.
    func display(of client: ClientKey) async -> ClientDisplay {
        .verified(name: "Claude Code", icon: .generic)
    }
}

/// The grant of `changed` no longer covers any account; every other client's does.
private struct ChangedGrants: AgentGrantCoverage {
    /// The client whose access changed.
    let changed: ClientKey

    /// `changed` for that client, `covered` otherwise.
    func coverage(of client: ClientKey, account: AccountKey) async -> GrantCoverage {
        client == changed ? .changed : .covered
    }
}
