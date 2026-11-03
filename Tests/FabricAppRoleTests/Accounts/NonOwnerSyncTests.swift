import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// C55 (BB 2.6, ES 2.1): a process that does not own an account sends no `/sync` for its token, with or without
/// `since`, however long the holder keeps the lease, and starts its `/sync` once it owns. Through the production
/// composition (`AppScene`) on its manual clock, the wire an in-process homeserver that logs every request, the holder
/// a foreign lease double that never yields and that the app's probe cannot confirm, so the app's escalation by
/// liveness (backbone 3.3, 10 s) asks once and signals nothing.
@MainActor
@Suite(.scratchDirectory)
struct NonOwnerSyncTests {
    /// The capability reads C55 allows a process that does not own the account (they have no stream effect).
    static let capabilityProbes: Set<String> = [
        "/_matrix/client/versions", "/_matrix/client/v3/capabilities", "/_matrix/client/v1/auth_metadata", "/_matrix/client/v1/media/config",
    ]

    /// While a foreign holder keeps the lease and twelve seconds of awake time pass in 2 s steps, the app keeps waiting
    /// for the holder to yield, escalates once and is refused (the probe cannot confirm the holder), and the server sees no `/sync`
    /// and no other request with the account's token than the capability probes; once the holder lets go, the app owns
    /// the account and its first `/sync` arrives.
    @Test func nonOwnerAppSendsNoSyncWhileTheHolderNeverYields() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let holder = try await scene.holdLeaseAsForeignProcess(of: account.key)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let coordinator = try #require(composition.process?.runtime.coordinator)
        await Self.waitForState(.observing(.waitingForYield), of: account.key, on: coordinator)

        // Act
        for _ in 0..<6 {
            await scene.time.advance(by: .seconds(2))
        }
        let stateWhileHeld = await coordinator.state(of: account.key)
        let syncsWhileHeld = scene.server.count(matching: .sync)
        let tokenRequests = scene.server.exchanges(matching: RequestPattern(.get, pathPrefix: "/", caller: .only(.bearer(AppScene.accessToken))))
            + Self.writes(of: scene.server)
        let identified = scene.probe.identified
        let signalled = scene.probe.signalled
        scene.release(holder)
        await scene.settle { scene.server.count(matching: .sync) >= 1 }
        let owned = await coordinator.state(of: account.key)
        let firstSync = scene.server.exchanges(matching: .sync).first
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(stateWhileHeld == .observing(.waitingForYield), "\(stateWhileHeld)")
        #expect(syncsWhileHeld == 0)
        #expect(tokenRequests.allSatisfy { Self.capabilityProbes.contains($0.request.path) }, "\(tokenRequests.map(\.request.path))")
        #expect(identified == [ProcessInfo.processInfo.processIdentifier])
        #expect(signalled.isEmpty)
        #expect(Self.isOwning(owned))
        #expect(firstSync?.request.caller == .bearer(AppScene.accessToken))
        #expect(end == .quit)
    }

    /// Returns once `account`'s ownership state is `wanted`, its current one included. The holder's lock wait is an
    /// external wait that ends by itself in general, so the scene is not at rest while the app waits on it; this waits
    /// on the coordinator's own changes.
    static func waitForState(_ wanted: OwnershipState, of account: AccountKey, on coordinator: OwnershipCoordinator) async {
        let changes = coordinator.stateChanges()
        guard await coordinator.state(of: account) != wanted else {
            return
        }
        for await change in changes where change.account == account && change.state == wanted {
            return
        }
    }

    /// Every request of the account's token that is not a `GET`.
    static func writes(of server: MemoryHomeserver) -> [ServerExchange] {
        [HTTPMethod.post, .put, .delete].flatMap { method in
            server.exchanges(matching: RequestPattern(method, pathPrefix: "/", caller: .only(.bearer(AppScene.accessToken))))
        }
    }

    /// Whether `state` is owning.
    static func isOwning(_ state: OwnershipState) -> Bool {
        guard case .owning = state else {
            return false
        }
        return true
    }
}
