import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricVoIP
import Testing

/// A call that already rings when the app starts is mirrored in the app once a sync response received after the start
/// has been applied (`LaunchRings`, spec `voip_events.md` "Call Event Liveness"). "After the start" is judged by the
/// position's machine receipt against the machine's stamp of the app's start, taken when the calls are built with no
/// store read, never by a position read when the launch rings' task first runs: on a busy Mac the first response after
/// the start can be applied before that task runs, and a baseline taken then waited for a second response, so the
/// person got the system's ring and no ring mirror or Join until the next sync (tonight's build batch, 2026-11-17).
/// Each order is forced on the scene's store.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LaunchRingBaselineTests {
    /// The conversation.
    static let room = try! RoomId("!call:fabric.test")
    /// Bob's call, ringing when the app starts.
    static let call = try! CallID("launch-call")
    /// The machine's boot session.
    static let boot = [UInt8](repeating: 7, count: 16)
    /// The machine's stamp of the app's start.
    static let started = ReceiptStamp.machine(MachineReceipt(bootSession: boot, nanoseconds: 10_000))

    /// A response received after the start is applied before the launch rings' task runs: the call still ringing is
    /// presented in the app, without waiting for another response.
    @Test func responseAppliedBeforeTheLaunchRingsRunStillRingsInTheApp() async throws {
        // Arrange
        let launched = try await Self.launched()

        // Act
        try await Self.storePosition("s2", received: 20_000, launched, feed: launched.feed)
        let sessions = try await Self.run(launched)

        // Assert
        #expect(sessions.map(\.call) == [CallKey(room: Self.room, call: Self.call)])
        #expect(sessions.first.map { if case .incoming = $0.phase { true } else { false } } == true)
    }

    /// The only response applied was received before the start: the call is not presented yet, as a hangup or an
    /// answer elsewhere may still be on its way.
    @Test func noResponseSinceTheStartPresentsNothingYet() async throws {
        // Arrange
        let launched = try await Self.launched()

        // Act
        let sessions = try await Self.run(launched)

        // Assert
        #expect(sessions.isEmpty)
    }

    /// A response stamped in another boot session, however late its clock reads, was received before this boot: the
    /// call is not presented on its account.
    @Test func responseOfAnotherBootDoesNotCount() async throws {
        // Arrange
        let launched = try await Self.launched()

        // Act
        try await Self.storePosition("s2", received: 90_000, boot: [UInt8](repeating: 9, count: 16), launched, feed: launched.feed)
        let sessions = try await Self.run(launched)

        // Assert
        #expect(sessions.isEmpty)
    }

    /// What one test runs: the scene, the account, the feed the launch rings follow, the registry and the launch rings.
    struct Launched {
        let scene: AppScene
        let account: AccountKey
        let feed: ChangeFeed
        let registry: CallSessionRegistry
        let rings: LaunchRings
    }

    /// Runs the launch rings until the scene rests and returns the registry's sessions then.
    static func run(_ launched: Launched) async throws -> [CallSessionSnapshot] {
        let running = launched.scene.start("test.launchRings") { await launched.rings.run() }
        await launched.scene.time.settle()
        let sessions = await launched.registry.sessions()
        running.cancel()
        return sessions
    }

    /// A store holding Bob's invite, its ring open in the notification ledger and a sync position received before the
    /// start, with the launch rings built as the app builds them.
    static func launched() async throws -> Launched {
        let scene = try AppScene()
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: room, name: "Call")], in: account.key)
        try await scene.sync([.callInvite("$ring:fabric.test", call: call.rawValue, in: room, at: 1_700_000_100_000)], in: account.key)
        try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
            try txn.execute(OpenRingWrite.ringing, NoBindings(), effect: .bookkeeping)
        }
        let readers = try scene.readers(of: account.key)
        let start = await CallIntake.start(of: readers)
        let feed = ChangeFeed()
        let registry = CallSessionRegistry(
            ownUser: AppScene.me, engine: ScriptedCallEngine(), sender: AcceptingSignals(), iceServers: NoTurn(), time: scene.time.timeSource)
        let intake = CallIntake(readers: readers, feed: feed, registry: registry, turn: nil, time: scene.time.timeSource, start: start)
        let rings = LaunchRings(readers: readers, feed: feed, registry: registry, intake: intake, start: start, started: started)
        let launched = Launched(scene: scene, account: account.key, feed: feed, registry: registry, rings: rings)
        try await storePosition("s1", received: 5_000, launched, feed: ChangeFeed())
        return launched
    }

    /// Stores the sync position `token`, received at `received` nanoseconds of `boot`, in one commit published on `feed`,
    /// as a sync response's final unit does.
    static func storePosition(_ token: String, received: Int64, boot: [UInt8] = boot, _ launched: Launched, feed: ChangeFeed) async throws {
        let next = try SyncToken(token)
        let receipt = ReceiptStamp.machine(MachineReceipt(bootSession: boot, nanoseconds: received))
        try await launched.scene.writeAsOwner(of: launched.account, projections: false, feed: feed) { txn throws(StoreFailure) in
            try StreamPositionStore.advance(.skeleton(epoch: .first), to: next, filterDigest: SyncFilter.live(.app).digest, receipt: receipt, in: &txn)
        }
    }
}

/// Opens the ledger's ring for every stored invite, as the store's owner does when it rings for one.
enum OpenRingWrite: StoreStatement {
    /// Ringing, ending at no known instant.
    case ringing

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO notify_ring (room_nid, call_id, invite_nid, lifetime_ms, end_basis, ends_at, state, outcome)
        SELECT room_nid, 'launch-call', event_nid, 90000, 2, NULL, 1, NULL FROM event WHERE type = 'm.call.invite'
        """
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
