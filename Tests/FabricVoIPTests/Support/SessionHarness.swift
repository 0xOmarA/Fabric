import FabricCore
import FabricJSON
import FabricTestTime
import FabricVoIP

/// A registry for `alice` over the fake engine, the fake sender and a manual clock.
struct SessionHarness {
    /// The account's user.
    static let alice = TestIDs.user("@alice:fabric.test")
    /// The peer.
    static let bob = TestIDs.user("@bob:fabric.test")
    /// The capture every test uses (no device is touched).
    static let capture = CapturePlan(audio: .receiveOnly, video: .none)

    /// The registry under test.
    let registry: CallSessionRegistry
    /// The engine.
    let engine: FakeEngine
    /// The signalling path.
    let sender: FakeSender
    /// The clocks the registry measures its deadlines on.
    let time: ManualTimeSource

    /// A fresh registry handing out `servers`.
    init(servers: [IceServer] = []) {
        self.init(source: FixedIceServers(servers: servers))
    }

    /// A fresh registry asking `source` for its servers, on `time` (a test that needs the clock before the registry makes
    /// its own).
    init(source: any IceServerSource, time: ManualTimeSource = ManualTimeSource()) {
        engine = FakeEngine()
        sender = FakeSender()
        self.time = time
        registry = CallSessionRegistry(ownUser: Self.alice, engine: engine, sender: sender, iceServers: source, time: time.timeSource)
    }

    /// Moves the clocks and applies the deadlines they passed.
    func advance(_ duration: Duration) async {
        await time.advance(by: duration)
        await registry.fireDueTimers()
    }

    /// Delivers a call event of `room` sent by `sender`, received `sinceReceipt` ago in a room of `joinRule`.
    func remote(
        _ type: String, _ content: JSONValue, from sender: UserId = bob, in room: RoomId,
        age: Knowledge<EventAge> = .unknown(.notReportedByServer), sinceReceipt: Duration = .zero,
        joinRule: InviteJoinRule = .notPublic
    ) async {
        await registry.receive(
            Signals.decode(type, content, from: sender), in: room, age: age, sinceReceipt: sinceReceipt, joinRule: joinRule)
    }

    /// The phase of `room`'s live session, `nil` when it has none.
    func phase(in room: RoomId) async -> CallSessionPhase? {
        await registry.sessions().first { $0.call.room == room }?.phase
    }

}
