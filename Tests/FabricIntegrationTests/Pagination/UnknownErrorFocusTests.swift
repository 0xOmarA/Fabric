import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricTestStore
import Testing

/// A permalink whose `/context` the server answers `404 M_UNKNOWN` (Synapse's "Not a known room"; client-server API
/// `_index.md`, "Standard error response": with `M_UNKNOWN` the status decides, ES 1.3.4, CR-W3-12), through the
/// production coordinator and classifier over an in-process server and the owner's `ContextLoader` over a fresh
/// account store.
@Suite(.scratchDirectory)
struct UnknownErrorFocusTests {
    /// The focused view reports the event as not found, the state its placeholder names, rather than a request
    /// failure it would offer to retry.
    @Test func contextAnswered404UnknownIsNotFound() async throws {
        // Arrange
        let account = try AccountKey("0d0e0d0e0d0e0d0e0d0e0d0e0d0e0d0e")
        let wire = try InProcessWire.make(account: account)
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "context-404")), account: account)
        let modules = try AccountSchema.dataCoreModuleSet()
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let secrets = EphemeralSecretStore()
        try secrets.provisionSealingKey(.sealingKey, seed: 7)
        let keys = secrets.sealingKeyProvider(for: .sealingKey)
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: try ProjectionRegistry([]), sealing: keys, feed: ChangeFeed())
        let readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: keys)
        let context = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/")
        wire.answerAlways(context, status: 404, errcode: "M_UNKNOWN")
        let loader = ContextLoader(
            sender: wire.coordinator, account: account, readers: readers, writer: writer,
            settlement: FetchedEventSettlement(account: try UserId("@me:example.org"), payloads: NoStoredPayloads()), time: wire.time.timeSource)

        // Act
        let result = await loader.focus(on: try EventId("$asked-for:example.org"), in: try RoomId("!room:example.org"), trace: .random())
        await writer.release()

        // Assert
        #expect(result == .notFound)
        #expect(wire.server.exchanges(matching: context).map(\.request.path).allSatisfy { $0.contains("/context/") })
        #expect(wire.server.count(matching: context) == 1)
    }
}
