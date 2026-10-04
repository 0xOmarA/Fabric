import FabricCore
import FabricJSON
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
    /// The clock.
    let clock: ManualClock

    /// A fresh registry handing out `servers`.
    init(servers: [IceServer] = []) {
        engine = FakeEngine()
        sender = FakeSender()
        clock = ManualClock()
        registry = CallSessionRegistry(
            ownUser: Self.alice, engine: engine, sender: sender, iceServers: FixedIceServers(servers: servers),
            time: TimeSource(continuous: clock, suspending: clock))
    }

    /// Moves the clock and applies the deadlines it passed.
    func advance(_ duration: Duration) async {
        clock.advance(by: duration)
        await registry.fireDueTimers()
    }

    /// Delivers a call event of `room` sent by `sender`.
    func remote(_ type: String, _ content: JSONValue, from sender: UserId = bob, in room: RoomId, age: Knowledge<EventAge> = .unknown(.notReportedByServer)) async {
        await registry.receive(Signals.decode(type, content, from: sender), in: room, age: age)
    }

    /// The phase of `room`'s live session, `nil` when it has none.
    func phase(in room: RoomId) async -> CallSessionPhase? {
        await registry.sessions().first { $0.call.room == room }?.phase
    }

}
