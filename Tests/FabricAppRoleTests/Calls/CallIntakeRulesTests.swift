import FabricAccount
import FabricAppRole
import FabricCore
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricVoIP
import Synchronization
import Testing

/// The production intake over a store and the production registry, on a manual clock (ES 1.6.4, 1.6.7): the caller
/// leaving or being banned ends a presented call as a hangup and sends nothing (R150), any other member event of the
/// caller leaves it presented, and an invite in a public room is never presented (R149). Each wait is for the
/// registry's next change, which the intake causes; nothing waits on real time.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallIntakeRulesTests {
    /// The caller's leave and a ban of the caller each reach the presented session through the intake: it ends as the
    /// caller leaving, with no hangup sent on the call's lane. The caller's hangup stored after the departure ends the
    /// call otherwise, so a departure that is not forwarded fails the test instead of leaving it waiting.
    @Test(arguments: [CallerDeparture.leave, CallerDeparture.ban])
    func counterpartLeaveAndBanReachTheSessionThroughTheIntake(_ departure: CallerDeparture) async throws {
        // Arrange
        let rig = try await IntakeRig()
        var updates = await rig.registry.updates().makeAsyncIterator()
        let running = Task { await rig.intake.run() }
        try await rig.sync(.callInvite("$invite:fabric.test", call: "c1", in: rig.room, at: 1_700_000_100_000))
        let presented = await updates.next()

        // Act
        try await rig.sync(departure.event(in: rig.room))
        try await rig.sync(Self.hangup(in: rig.room))
        let ended = await updates.next()
        running.cancel()
        let outcome = await rig.registry.outcome(of: CallKey(room: rig.room, call: try CallID("c1")))

        // Assert
        #expect(presented?.phase.isIncoming == true)
        #expect(ended?.phase == .ended(.remoteHangup(.leftRoom)))
        #expect(outcome == .remoteHangup(.leftRoom))
        #expect(rig.signals.sent.isEmpty)
    }

    /// A profile change of the caller (a `join` member event) is no departure: the call stays presented, and the
    /// caller's later hangup is what ends it.
    @Test func callerProfileChangeLeavesTheCallPresented() async throws {
        // Arrange
        let rig = try await IntakeRig()
        var updates = await rig.registry.updates().makeAsyncIterator()
        let running = Task { await rig.intake.run() }
        try await rig.sync(.callInvite("$invite:fabric.test", call: "c1", in: rig.room, at: 1_700_000_100_000))
        _ = await updates.next()

        // Act
        try await rig.sync(CallerDeparture.renamed(in: rig.room))
        try await rig.sync(Self.hangup(in: rig.room))
        let ended = await updates.next()
        running.cancel()

        // Assert
        #expect(ended?.phase == .ended(.remoteHangup(.hangup(.userHangup))))
        #expect(rig.signals.sent.isEmpty)
    }

    /// An invite in a room whose join rule is public reaches no session, while an invite stored after it in a private
    /// room does: the registry's first change is the private room's call, and it holds no other session.
    @Test func intakeDoesNotPresentAnInviteInAPublicRoom() async throws {
        // Arrange
        let open = try RoomId("!open:fabric.test")
        let rig = try await IntakeRig(publicRoom: open)
        var updates = await rig.registry.updates().makeAsyncIterator()
        let running = Task { await rig.intake.run() }

        // Act
        try await rig.sync(.callInvite("$public:fabric.test", call: "in-public", in: open, at: 1_700_000_100_000))
        try await rig.sync(.callInvite("$private:fabric.test", call: "in-private", in: rig.room, at: 1_700_000_200_000))
        let first = await updates.next()
        running.cancel()
        let sessions = await rig.registry.sessions()

        // Assert
        #expect(first?.call == CallKey(room: rig.room, call: try CallID("in-private")))
        #expect(sessions.map(\.call.room) == [rig.room])
    }

    /// Alice's hangup of call `c1`.
    private static func hangup(in room: RoomId) -> SceneMessage {
        SceneMessage(
            room: room, id: "$hangup:fabric.test", type: "m.call.hangup",
            content: #"{"call_id":"c1","version":"1","party_id":"alicedev","reason":"user_hangup"}"#, timestamp: 1_700_000_300_000)
    }
}

/// How the caller leaves the room.
enum CallerDeparture: String, Sendable, CaseIterable {
    /// Alice leaves.
    case leave
    /// The account bans Alice.
    case ban

    /// The member event of the departure.
    func event(in room: RoomId) -> SceneMessage {
        switch self {
        case .leave:
            SceneMessage(
                room: room, id: "$leave:fabric.test", type: "m.room.member", content: #"{"membership":"leave"}"#, timestamp: 1_700_000_200_000,
                sender: AppScene.alice, stateKey: AppScene.alice.rawValue)
        case .ban:
            SceneMessage(
                room: room, id: "$ban:fabric.test", type: "m.room.member", content: #"{"membership":"ban"}"#, timestamp: 1_700_000_200_000,
                sender: AppScene.me, stateKey: AppScene.alice.rawValue)
        }
    }

    /// Alice changing her display name.
    static func renamed(in room: RoomId) -> SceneMessage {
        SceneMessage(
            room: room, id: "$renamed:fabric.test", type: "m.room.member", content: #"{"membership":"join","displayname":"Alice A."}"#,
            timestamp: 1_700_000_200_000, sender: AppScene.alice, stateKey: AppScene.alice.rawValue)
    }
}

/// A signed-in scene with a two-member room (and optionally a public one), the production registry and intake over its
/// store on a manual clock, and a sender that records every signal.
@MainActor
struct IntakeRig {
    /// The scene.
    let scene: AppScene
    /// The account.
    let account: AccountKey
    /// The private two-member room.
    let room: RoomId
    /// The registry.
    let registry: CallSessionRegistry
    /// The intake.
    let intake: CallIntake
    /// The signals the registry sent.
    let signals: RecordingSignals
    /// The feed the intake follows, to which each sync publishes.
    let feed: ChangeFeed

    /// The rig, with `publicRoom` joined too and its join rule public when given.
    init(publicRoom: RoomId? = nil) async throws {
        scene = try AppScene()
        let signedIn = try await scene.signIn()
        account = signedIn.key
        room = try RoomId("!call:fabric.test")
        var rooms = [SceneRoom(room: room, name: "Call")]
        if let publicRoom {
            rooms.append(SceneRoom(room: publicRoom, name: "Open", state: [SceneState(type: "m.room.join_rules", content: #"{"join_rule":"public"}"#)]))
        }
        try await scene.join(rooms, in: account)
        let readers = try scene.readers(of: account)
        let time = ManualTimeSource()
        signals = RecordingSignals()
        registry = CallSessionRegistry(ownUser: AppScene.me, engine: ScriptedCallEngine(), sender: signals, iceServers: NoTurn(), time: time.timeSource)
        feed = ChangeFeed()
        intake = CallIntake(
            readers: readers, feed: feed, registry: registry, turn: nil, time: time.timeSource, start: await CallIntake.start(of: readers))
    }

    /// Stores `message` in one live sync commit published to the intake's feed.
    func sync(_ message: SceneMessage) async throws {
        try await scene.sync([message], in: account, feed: feed)
    }
}

/// A signalling path that records every signal and reports nothing.
final class RecordingSignals: CallSignalSender {
    /// The signals, in order.
    private let recorded = Mutex<[OutgoingCallSignal]>([])

    /// Nothing recorded.
    init() {}

    /// The signals sent, in order.
    var sent: [OutgoingCallSignal] {
        recorded.withLock { $0 }
    }

    /// Records the signal.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {
        recorded.withLock { $0.append(signal) }
    }

    /// Nothing is pending.
    func cancelPending(_ call: CallKey) async {}
}

extension CallSessionPhase {
    /// Whether the phase is a presented invite.
    var isIncoming: Bool {
        guard case .incoming = self else {
            return false
        }
        return true
    }
}
