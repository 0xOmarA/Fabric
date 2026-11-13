import FabricAccount
import FabricCore
import FabricPlatform
@testable import FabricHostKit
import FabricJSON
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// One writer of an account's store at every moment (backbone 3.2, 3.4) while agent access serves an approved client:
/// the agent's server composed from the host's production parts (`CompositionWorld`), a client approved at Read Only
/// that lists Alice's conversations, and the agent yielding Alice's account as it does on the app's `yieldRequested`
/// (the app's role lock held, so it stays observing). The store's descriptors are read as the kernel reports them
/// (`lsof`), never from a log line: once the agent released the store it holds no descriptor that can write it, the
/// client still reads, and once the role lock is free the agent owns again with exactly one.
@Suite(.scratchDirectory)
struct YieldStoreDescriptorsTests {
    /// The agent's host on manual clocks, its signals relayed.
    static let manualAgent = ["--host-role", "agent", "--clock", "manual", "--signals", "relay", "--boot-session", "0123456789abcdef0123456789abcdef"]

    @Test func agentServingAnApprovedClientHoldsNoWritableStoreDescriptorOnceItYielded() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "yield-descriptors", arguments: Self.manualAgent)
        let serving = try await world.serve()
        let connection = try await world.connectionApprovedByTheApp(on: serving, scope: .read)
        try await world.syncs.answerNext(with: CompositionWorld.joinedRoom(next: "s2"))
        try await world.settle()
        let store = StoreLocation(root: world.host.environment.options.paths, account: world.account).paths.store
        let listedWhileOwning = await connection.call(5, "list_conversations", "{}")
        try await world.settle()
        let whileOwning = try StoreDescriptors.held(on: store)
        let stateWhileOwning = await world.runtime.coordinator.state(of: world.account)
        let appLock = try #require(await RoleLock.acquireApp(world.host.environment.options.paths, retryFor: .zero, time: world.manual.timeSource).heldLock)

        // Act
        let yielded = await world.send("yield", ["account": .string(world.account.rawValue)])
        try await world.settle()
        let stateAfterYield = await world.runtime.coordinator.state(of: world.account)
        let afterYield = try StoreDescriptors.held(on: store)
        let listedAfterYield = await connection.call(6, "list_conversations", "{}")
        try await world.settle()
        let afterRead = try StoreDescriptors.held(on: store)
        await connection.connection.close(.clientExited)
        await world.stop(serving)
        appLock.release()

        // Assert
        #expect(stateWhileOwning.isOwning)
        #expect(whileOwning.writers == 1, "while it owns, the agent's writer: \(whileOwning)")
        #expect(yielded[member: "ok"] == true)
        #expect(stateAfterYield == .observing(.lowerPriority))
        #expect(afterYield.writers == 0, "after the yield: \(afterYield)")
        #expect(afterRead.writers == 0, "after the client's read: \(afterRead)")
        #expect(Self.conversations(listedWhileOwning) == ["!room:fabric.test"])
        #expect(Self.conversations(listedAfterYield) == ["!room:fabric.test"])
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

extension OwnershipState {
    /// Whether the state is `owning`, at any generation.
    fileprivate var isOwning: Bool {
        if case .owning = self {
            return true
        }
        return false
    }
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
