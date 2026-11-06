import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricWork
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

    /// While a foreign holder keeps the lease, the app reads the account's store as a non-owner may (its stream
    /// position, its ownership row, its intents, its device bootstrap and its row counts, through the window's own
    /// readers), records a room creation in the account's inbox, and twelve seconds of awake time pass in 2 s steps: the
    /// app keeps waiting for the holder to yield, escalates once and is refused (the probe cannot confirm the holder),
    /// never owns the account, writes nothing to its store and leaves the creation in the inbox, and the server sees no
    /// `/sync` and no other request with the account's token than the capability probes. Once the holder lets go, the
    /// app owns the account, its first `/sync` arrives and the owner imports the creation.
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
        await scene.settle(untilAsync: { await coordinator.state(of: account.key) == .observing(.waitingForYield) })
        let surface = try #require(composition.window?.session?.surface)
        let before = try await Self.probe(surface.readers)
        let creation = try Command(CreateRoomCommand(request: CreateRoomRequest(name: "c55")), lane: .independent, origin: .ui)

        // Act
        _ = try await scene.settled(throwing: { try await surface.commands.submit(creation) })
        var ownedWhileHeld: [Bool] = []
        for _ in 0..<6 {
            await scene.time.advance(by: .seconds(2))
            ownedWhileHeld.append(await coordinator.runtime(of: account.key) != nil)
        }
        let stateWhileHeld = await coordinator.state(of: account.key)
        let after = try await Self.probe(surface.readers)
        let syncsWhileHeld = scene.server.count(matching: .sync)
        let tokenRequests = scene.server.exchanges(matching: RequestPattern(.get, pathPrefix: "/", caller: .only(.bearer(AppScene.accessToken))))
            + Self.writes(of: scene.server)
        let identified = scene.probe.identified
        let signalled = scene.probe.signalled
        scene.release(holder)
        await scene.settle { scene.server.count(matching: .sync) >= 1 }
        try await scene.waitForIntent(CreateRoomKind.id.rawValue, of: account.key, feed: surface.feed)
        let owned = await coordinator.state(of: account.key)
        let ownedProbe = try await Self.probe(surface.readers)
        let firstSync = scene.server.exchanges(matching: .sync).first
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(stateWhileHeld == .observing(.waitingForYield), "\(stateWhileHeld)")
        #expect(ownedWhileHeld == [false, false, false, false, false, false])
        #expect(after == before)
        #expect(!after.intents.contains(CreateRoomKind.id.rawValue))
        #expect(syncsWhileHeld == 0)
        #expect(tokenRequests.allSatisfy { Self.capabilityProbes.contains($0.request.path) }, "\(tokenRequests.map(\.request.path))")
        #expect(identified == [ProcessInfo.processInfo.processIdentifier])
        #expect(signalled.isEmpty)
        #expect(Self.isOwning(owned))
        #expect(ownedProbe.generation > before.generation)
        #expect(ownedProbe.intents.contains(CreateRoomKind.id.rawValue))
        #expect(firstSync?.request.caller == .bearer(AppScene.accessToken))
        #expect(end == .quit)
    }

    /// What a non-owner reads of the account's store through `readers` (the host's `position`, `ownership`, `intents` and
    /// `deviceBootstrap` probes, PN 4.4, and the store's row counts).
    static func probe(_ readers: ReaderPool) async throws -> NonOwnerProbe {
        try await readers.read { snapshot throws(StoreFailure) in
            NonOwnerProbe(
                commit: try snapshot.storeMeta().commitSeq.value, position: try snapshot.streamPosition(),
                generation: try snapshot.query(OwnershipGeneration.row, NoBindings()).first ?? 0,
                intents: try snapshot.query(IntentKinds.all, NoBindings()), bootstrap: try DeviceBootstrap.rows(in: snapshot),
                rows: try StoreRowCensus.rows(in: snapshot))
        }.value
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

/// What one read of the account's store as a non-owner saw.
struct NonOwnerProbe: Equatable, Sendable {
    /// The store's commit sequence.
    let commit: Int64
    /// The stored stream position.
    let position: StoredStreamPosition
    /// The ownership row's lease generation.
    let generation: Int64
    /// The kinds of the live intents, oldest first.
    let intents: [String]
    /// The device bootstrap's items and states.
    let bootstrap: [BootstrapRow]
    /// The rows of every table.
    let rows: StoreRowCounts
}

/// The lease generation of the store's ownership row.
enum OwnershipGeneration: StoreQuery {
    /// The one row.
    case row

    /// No parameters.
    typealias Bindings = NoBindings
    /// The generation.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT generation FROM ownership WHERE id = 1" }
    /// `core`.
    var module: SchemaModuleID { .core }
}
