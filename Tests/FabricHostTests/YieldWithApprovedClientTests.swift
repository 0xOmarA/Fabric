import CryptoKit
import FabricAccount
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricMCPRelay
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// One writer of an account's store at every moment (backbone 3.2, 3.4) while agent access serves a client approved at
/// Read and Send: the agent's server composed from the host's production parts (`CompositionWorld`), the client reading
/// Alice's conversations, and the agent yielding Alice's account as it does on the app's `yieldRequested` (the app's
/// role lock held, so it stays observing and nobody owns the store). Once it released the store, the agent holds no
/// writer connection (no descriptor on the write-ahead log can write; the database file's read-write descriptor `lsof`
/// still lists is the one SQLite parks for the closed writer beside the agent's open readers), the client still reads,
/// a send it asks for waits in the inbox for the next owner (agent access 6.3), and the store's database file and log
/// stay byte-identical through the reads, the send and the clock running on. Once the role lock is free the agent owns
/// again with one writer connection and imports the send it held.
@Suite(.scratchDirectory)
struct YieldWithApprovedClientTests {
    /// The agent's host on manual clocks, its signals relayed.
    static let manualAgent = ["--host-role", "agent", "--clock", "manual", "--signals", "relay", "--boot-session", "0123456789abcdef0123456789abcdef"]

    @Test func agentServingAnApprovedClientWritesNothingToTheStoreOnceItYielded() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "yield-descriptors", arguments: Self.manualAgent)
        let serving = try await world.serve()
        let connection = try await world.connectionApprovedByTheApp(on: serving, scope: .readAndSend)
        try await world.syncs.answerNext(with: CompositionWorld.joinedRoom(next: "s2"))
        try await world.settle()
        let store = StoreLocation(root: world.host.environment.options.paths, account: world.account).paths.store
        let listedWhileOwning = await connection.call(5, "list_conversations", "{}")
        try await world.settle()
        let logWhileOwning = try HeldDescriptors.held(onLogOf: store)
        let states = OwnershipStates(world.runtime.coordinator, account: world.account)
        let appLock = try #require(await RoleLock.acquireApp(world.host.environment.options.paths, retryFor: .zero, time: world.manual.timeSource).heldLock)
        let operations = ProcessOperationsSource(access: world.access, kinds: try AgentAccessKinds.table(), relays: AccountChangeRelays())

        // Act
        let yielded = await world.send("yield", ["account": .string(world.account.rawValue)])
        try await world.settle()
        let stateAfterYield = await world.runtime.coordinator.state(of: world.account)
        let bytesAfterYield = try Self.digests(of: store)
        let logAfterYield = try HeldDescriptors.held(onLogOf: store)
        let storeAfterYield = try HeldDescriptors.held(on: store)
        let listedAfterYield = await connection.call(6, "list_conversations", "{}")
        let sent = await connection.call(7, "send_message", #"{"conversation":"!room:fabric.test","markdown":"While the app owns","wait_seconds":0}"#)
        try await world.settle()
        await world.manual.advance(by: .seconds(30))
        try await world.settle()
        let inboxWhileNobodyOwns = try await operations.statuses(of: world.account)
        let logAfterTheCalls = try HeldDescriptors.held(onLogOf: store)
        let bytesAfterTheCalls = try Self.digests(of: store)
        appLock.release()
        await states.waitForOwning(times: 1)
        try await world.settle()
        let logOwningAgain = try HeldDescriptors.held(onLogOf: store)
        let inboxOwningAgain = try await operations.statuses(of: world.account)
        await connection.connection.close(.clientExited)
        await world.stop(serving)

        // Assert
        #expect(logWhileOwning.writable == 1, "while it owns, the agent's writer connection: \(logWhileOwning)")
        #expect(yielded[member: "ok"] == true)
        #expect(stateAfterYield == .observing(.lowerPriority))
        #expect(logAfterYield.writable == 0, "no writer connection after the yield: \(logAfterYield)")
        #expect(storeAfterYield.writable <= 1, "at most the parked descriptor of the closed writer: \(storeAfterYield)")
        #expect(logAfterTheCalls.writable == 0, "no writer connection after the client's calls: \(logAfterTheCalls)")
        #expect(bytesAfterTheCalls == bytesAfterYield)
        #expect(Self.conversations(listedWhileOwning) == ["!room:fabric.test"])
        #expect(Self.conversations(listedAfterYield) == ["!room:fabric.test"])
        #expect(sent[member: "result"][member: "isError"] != true, "the send: \(sent)")
        #expect(inboxWhileNobodyOwns == [.queued])
        #expect(logOwningAgain.writable == 1, "owning again, one writer connection: \(logOwningAgain)")
        #expect(!inboxOwningAgain.contains(.queued), "the owner imported the send: \(inboxOwningAgain)")
    }

    /// An account logged out while agent access serves a client approved on it: once the journal wiped the account's
    /// folder, this process holds no descriptor on any file of it (the store, its log and index, under the account's
    /// folder or the tombstone the wipe renamed it to), so nothing of the wiped store stays readable or keeps its blocks.
    @Test func wipedAccountLeavesNoDescriptorOnItsFilesWhileAClientIsApproved() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "wipe-descriptors", arguments: Self.manualAgent)
        let serving = try await world.serve()
        let connection = try await world.connectionApprovedByTheApp(on: serving, scope: .read)
        try await world.syncs.answerNext(with: CompositionWorld.joinedRoom(next: "s2"))
        try await world.settle()
        let listed = await connection.call(5, "list_conversations", "{}")
        try await world.settle()
        let folder = StoreLocation(root: world.host.environment.options.paths, account: world.account).paths.directory
        let heldBefore = try OpenFiles.named(containing: world.account.rawValue)

        // Act
        let loggedOut = await world.send("logout", ["account": .string(world.account.rawValue)])
        try await world.settle()
        await world.manual.advance(by: .seconds(5))
        try await world.settle()
        let folderAfterTheWipe = FileManager.default.fileExists(atPath: folder.path(percentEncoded: false))
        let heldAfterTheWipe = try OpenFiles.named(containing: world.account.rawValue)
        let listedAfterTheWipe = await connection.call(6, "list_conversations", "{}")
        await connection.connection.close(.clientExited)
        await world.stop(serving)

        // Assert
        #expect(Self.conversations(listed) == ["!room:fabric.test"])
        #expect(loggedOut[member: "ok"] == true, "the logout: \(loggedOut)")
        #expect(!heldBefore.isEmpty)
        #expect(!folderAfterTheWipe)
        #expect(heldAfterTheWipe.isEmpty, "held after the wipe: \(heldAfterTheWipe)")
        #expect(Self.conversations(listedAfterTheWipe).isEmpty, "listed after the wipe: \(listedAfterTheWipe)")
    }

    /// The digests of the store's database file and of its write-ahead log.
    private static func digests(of store: URL) throws -> [String] {
        let log = URL(filePath: store.path(percentEncoded: false) + "-wal")
        return try [store, log].map { file in
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
                return "absent"
            }
            return SHA256.hash(data: try Data(contentsOf: file)).map { String($0, radix: 16) }.joined()
        }
    }

    /// The conversation ids a `list_conversations` answer lists.
    private static func conversations(_ answer: JSONValue) -> [String] {
        guard case .array(let rows) = answer[member: "result"][member: "structuredContent"][member: "conversations"] else {
            return []
        }
        return rows.compactMap { row in
            guard case .string(let id) = row[member: "id"] else {
                return nil
            }
            return id
        }
    }
}

/// The `owning` states one account reaches on a coordinator from the moment this was made.
private final class OwnershipStates: Sendable {
    /// How many times the account was owned.
    private let owned = OwnedCount()
    /// Woken at each owning state.
    private let changed = WakeSignal()
    /// The task reading the coordinator's changes.
    private let reading: Task<Void, Never>

    /// Follows `account` on `coordinator`.
    init(_ coordinator: OwnershipCoordinator, account: AccountKey) {
        let changes = coordinator.stateChanges()
        let owned = owned
        let changed = changed
        reading = Task {
            for await change in changes where change.account == account {
                if case .owning = change.state {
                    owned.count.withLock { $0 += 1 }
                    changed.notify()
                }
            }
        }
    }

    /// Stops following.
    deinit {
        reading.cancel()
    }

    /// Returns once the account was owned `count` times since this was made.
    func waitForOwning(times count: Int) async {
        while !Task.isCancelled {
            let generation = changed.generation
            if owned.count.withLock({ $0 }) >= count {
                return
            }
            await changed.wait(since: generation)
        }
    }
}

/// A count shared with the task that reads a coordinator's changes.
private final class OwnedCount: Sendable {
    /// The count.
    let count = Mutex(0)
}

extension RoleLockAttempt {
    /// The held lock of an `acquired` attempt, nil when the lock was held elsewhere or could not be taken.
    fileprivate var heldLock: HeldRoleLock? {
        if case .acquired(let lock) = self {
            return lock
        }
        return nil
    }
}

extension CompositionWorld {
    /// A connection of the test client whose request was recorded and then approved at `scope` the way the app approves
    /// it (`AccessGrantWriter` over the root's registry and anchor item; only the app writes grants, so an agent host's
    /// own `approveAgentClient` line refuses), Alice's account granted.
    func connectionApprovedByTheApp(on serving: AccessServing, scope: AccessScope) async throws -> InProcessClient {
        let connection = serving.listener.open(clientNamed: CompositionWorld.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await settle()
        let environment = host.environment
        let sealing = CustodianSealing(custodian: environment.custodian)
        let rows = try await environment.agentStore.accessRequests()
        let verified = AccessRequestReader.listing(of: rows, accounts: [AccessKeyring(account: account, source: sealing)]).compactMap {
            entry -> VerifiedAccessRequest? in
            guard case .verified(let request) = entry, request.identity.displayName == CompositionWorld.client else {
                return nil
            }
            return request
        }
        let request = try #require(verified.first)
        let writer = AccessGrantWriter(
            registry: try await AgentAccessRegistry.open(environment.paths, profile: .app),
            anchor: KeychainGrantAnchorWriter(backend: environment.keychain, item: environment.namespace.grantAnchorItem), sealing: sealing,
            signals: environment.signals)
        let body = GrantBody(scope: scope, options: .defaults, consentedClasses: HostController.admitted(by: scope), grantedAt: nil)
        try await writer.approve(request, grants: [account: body])
        try await settle()
        return connection
    }
}
