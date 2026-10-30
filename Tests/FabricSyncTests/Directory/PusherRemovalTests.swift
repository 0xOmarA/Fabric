import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Removing a pusher another client registered (`pusher.yaml` `postPusher` with `"kind": null`; DC 12.1, PN pusher
/// removal): a durable `sync.removePusher` intent that sends the app ID and push key the list gave.
@Suite(.scratchDirectory)
struct PusherRemovalTests {
    /// The removal sends `POST /pushers/set` with exactly the app ID, the push key and an explicit `"kind": null`, the
    /// key never left out.
    @Test func pusherRemovalSendsExplicitNullKind() async throws {
        // Arrange
        let server = AdminServer()
        server.script(RemovePusher.self, always: .json("{}"))
        let kind = RemovePusherKind(device: PusherRemovalUnit.own, sender: server)
        let identity = PusherIdentity(appId: "org.example.app", pushkey: PusherKey("secret-device-key"))

        // Act
        _ = try await kind.runRemote(.remove, RemovePusherPayload(command: RemovePusherCommand(identity)), trace: TraceID.random())

        // Assert
        #expect(server.bodies(of: RemovePusher.self) == [#"{"app_id":"org.example.app","pushkey":"secret-device-key","kind":null}"#])
        #expect(server.scopes(of: RemovePusher.self) == [PusherRemovalUnit.own.scope])
        #expect(RemovePusher.operation == .postPusher)
    }

    /// A removal recorded through the inbox survives the owner it was imported under: the next owner's engine, over the
    /// same store, sends it once and the intent is done, its row kept as succeeded for Settings to follow; a server that
    /// no longer has the pusher (`M_NOT_FOUND`) also ends it done, never failed.
    @Test func pusherRemovalSurvivesRestart() async throws {
        // Arrange
        let server = AdminServer()
        server.script(RemovePusher.self, first: [.failure(.rejected(.notFound, status: 404))], then: .json("{}"))
        let unit = try await PusherRemovalUnit.make(server: server)
        let first = PusherIdentity(appId: "org.example.app", pushkey: PusherKey("key-1"))
        let second = PusherIdentity(appId: "org.example.app", pushkey: PusherKey("key-2"))
        try await unit.record(RemovePusherCommand(first))
        try await unit.record(RemovePusherCommand(second))
        let queued = try await unit.liveIntents()
        let next = try await unit.restarted()

        // Act
        try await next.runEngine()
        let left = try await next.liveIntents()
        let succeeded = try await next.succeededIntents()

        // Assert
        #expect(queued == 2)
        #expect(server.count(of: RemovePusher.self) == 2)
        #expect(Set(server.bodies(of: RemovePusher.self)).count == 2)
        #expect(left == 0)
        #expect(succeeded == 2)
    }
}

/// A store of DC's modules with pusher removal's kind and import registered, an inbox, and an engine on a manual clock.
private struct PusherRemovalUnit {
    /// The account's device.
    static let own = OwnDevice(user: try! UserId("@me:example.org"), device: try! DeviceId("PUSHERDEVICE"), account: try! AccountKey("0123456789abcdef0123456789abcdef"))

    /// The store.
    let schema: SchemaFixture
    /// The writer.
    let writer: FencedWriter
    /// The writer's feed.
    let feed: ChangeFeed
    /// The kinds.
    let kinds: IntentKindRegistry
    /// The inbox submitter.
    let submitter: InboxCommandSubmitter
    /// The importer.
    let importer: CommandImporter
    /// The server.
    let server: AdminServer
    /// The clocks.
    let time: ManualTimeSource

    /// A fresh store owned by a first owner.
    static func make(server: AdminServer) async throws -> PusherRemovalUnit {
        try await owner(of: try SchemaFixture.fresh(), server: server)
    }

    /// The next owner of the same store, after this one released it.
    func restarted() async throws -> PusherRemovalUnit {
        await writer.release()
        return try await Self.owner(of: schema, server: server)
    }

    /// An owner of `schema`'s store.
    private static func owner(of schema: SchemaFixture, server: AdminServer) async throws -> PusherRemovalUnit {
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber).acquire(schema.store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: .empty, sealing: schema.keys, feed: feed)
        let removal = PusherRemoval(device: own, sender: server)
        var kinds = IntentKindRegistry()
        try removal.register(into: &kinds)
        var handlers = CommandHandlerRegistry()
        try removal.register(into: &handlers, kinds: kinds)
        let time = ManualTimeSource()
        let inbox = try await InboxWriter.open(schema.store.paths, profile: ConnectionProfile(.app), sealing: schema.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: schema.store.account, role: .app, signals: NoSignals(), localImports: ImportTrigger())
        return PusherRemovalUnit(
            schema: schema, writer: writer, feed: feed, kinds: kinds, submitter: submitter,
            importer: CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: time.timeSource), server: server, time: time)
    }

    /// Records `command` in the inbox as the settings pane does and imports it.
    func record(_ command: RemovePusherCommand) async throws {
        _ = try await submitter.submit(try Command(command, lane: .independent, origin: .ui))
        _ = try await importer.importPending()
    }

    /// Runs the engine until it is quiescent.
    func runEngine() async throws {
        let engine = IntentEngine(
            writer: writer, readers: try schema.readers(), feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
    }

    /// How many intents are live.
    func liveIntents() async throws -> Int64 {
        try await schema.readers().read { snapshot throws(StoreFailure) in try snapshot.query(PusherIntentCount.live, NoBindings()).first ?? 0 }.value
    }

    /// How many intents succeeded (kept for display).
    func succeededIntents() async throws -> Int64 {
        try await schema.readers().read { snapshot throws(StoreFailure) in try snapshot.query(PusherIntentCount.succeeded, NoBindings()).first ?? 0 }
            .value
    }
}

/// Counts `sync.removePusher` intents by state.
private enum PusherIntentCount: StoreQuery {
    /// The live ones.
    case live
    /// The succeeded ones, kept for display.
    case succeeded

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .live: "SELECT count(*) FROM intent WHERE kind = 'sync.removePusher' AND state IN (1, 2, 3)"
        case .succeeded: "SELECT count(*) FROM intent WHERE kind = 'sync.removePusher' AND state = 4"
        }
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
