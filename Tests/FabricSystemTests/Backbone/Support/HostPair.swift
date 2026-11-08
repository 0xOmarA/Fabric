import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import FabricTestServer
import FabricTestTime
import Testing

/// An agent and an app on one `HostRig` root sharing Alice's account, and Bob, an `InProcessPeer` who shares an
/// encrypted direct chat and a plain room with her (BB 3.4, 3.5; PN 1.3; EI 1.2): the handover cases' fixture
/// (docs/TESTING.md 2 "Processes"), replacing the timed storms, which handed over every few seconds of wall time and
/// so tried whichever interleavings the scheduler chose.
///
/// A case cuts the owner at one crash point of the pipeline (`cut(_:at:by:while:)`): it arms a `.pause` at the point's
/// next reach in the owner's crash world, gives the stimulus that reaches it, and while the owner is parked there
/// hands the account over in one of the `HandoverKind`s. Every request is a tracked wait of the member that sent it and
/// every clock is manual, so each step ends at a settle of the whole rig and nothing waits on wall time.
///
/// Bob's traffic reaches Alice through the rig's sync gate (`deliver(_:)`): her device's `/sync`s are held while Bob
/// rotates his Megolm session (its new room key goes to her device over his Olm session) and sends into both rooms,
/// then let go, so the room key and both messages arrive in one batch of whichever member owns the account.
struct HostPair: Sendable {
    /// The rig.
    let rig: HostRig
    /// The agent member that owned Alice's account first.
    let agent: RigHost
    /// Alice's account.
    let alice: RigAccount
    /// Bob, the other member of both rooms.
    let bob: InProcessPeer
    /// The encrypted direct chat.
    let direct: RoomId
    /// The plain room.
    let plain: RoomId
    /// The agent's generation of the account.
    let first: Int64

    /// How far `settle()` moves the rig's clocks after it settled: past the reconciler's coalescing delay and the final
    /// pass's bound (PN 1.8.3), well short of the 30 s long poll, so every decision is presented and no poll times out.
    static let presentationDelay = Duration.seconds(2)

    /// How many messages Alice's Megolm sessions in the direct chat encrypt before she starts a new one (the room's
    /// `rotation_period_msgs`, EI 1.19): two, so three sends use two indices of one session and the first of the next,
    /// and two of her room keys go to Bob's device over one Olm session, so both a reused index and a reused chain step
    /// would show on the wire.
    static let rotationPeriodMessages: Int64 = 2

    /// Runs `body` on a fresh rig named `name` on which the agent owns Alice's account, she joined both rooms Bob made
    /// (the direct chat rotating its sessions every `rotationPeriodMessages`), and one message of Bob's into each was
    /// delivered and presented: Alice's device then holds an inbound Olm session from Bob's device, which every later
    /// room key of his and every key share of hers uses (EI S10). The agent's coordinator sends through what
    /// `agentTransport` makes of its wire to the rig: the wire itself unless a test of the rest rule puts a gate between
    /// them (`HandOffGate`, `HostPairRestTests`).
    static func with<Result: Sendable>(
        named name: String, agentTransport: @escaping @Sendable (RigMemberWire) -> any HTTPTransport = { $0 },
        _ body: (HostPair) async throws -> Result
    ) async throws -> Result {
        try await HostRig.with(named: name) { rig in
            let agent = try await rig.launch(.agent, [], through: agentTransport)
            let alice = try await rig.signIn("alice", through: agent)
            let first = try await agent.waitForOwning(alice.key)
            try await rig.time.settle()
            let bobAccount = try rig.model.registerUser("bob")
            let bob = try InProcessPeer(connection: rig.server, account: bobAccount)
            try await bob.uploadKeys(oneTimeKeys: 5)
            let direct = try await bob.createRoom(inviting: [alice.user.userId])
            let plain = try await bob.createRoom(inviting: [alice.user.userId], encrypted: false)
            try await rotateEveryTwoMessages(direct, as: bobAccount, on: rig.server)
            try await rig.time.settle()
            for room in [direct, plain] {
                try await agent.command(
                    "submit", ["account": .string(alice.key.rawValue), "membership": ["room": .string(room.rawValue), "action": "join"]])
            }
            try await rig.time.settle()
            _ = try await bob.sync()
            let pair = HostPair(rig: rig, agent: agent, alice: alice, bob: bob, direct: direct, plain: plain, first: first)
            _ = try await pair.deliver("opening")
            try await pair.settle()
            return try await body(pair)
        }
    }

    /// Bob sets `room`'s encryption to rotate every `rotationPeriodMessages`, before Alice joins.
    private static func rotateEveryTwoMessages(_ room: RoomId, as bob: ModelAccount, on server: MemoryHomeserver) async throws {
        let content: JSONValue = ["algorithm": "m.megolm.v1.aes-sha2", "rotation_period_msgs": .number(JSONNumber(rotationPeriodMessages))]
        let request = ServerRequest(
            .put, "/_matrix/client/v3/rooms/\(RigPath.segment(room.rawValue))/state/m.room.encryption/", body: .bytes(content.encoded()),
            caller: .bearer(bob.accessToken))
        guard case .answered(let answer) = await server.exchange(request), (200..<300).contains(answer.status) else {
            throw SendRigFailure.refused("PUT m.room.encryption")
        }
    }

    /// Bob's traffic through the sync gate: Alice's `/sync`s are held, Bob starts a new Megolm session in the direct chat
    /// and sends `<text>/direct` there and `<text>/plain` into the plain room, then her `/sync`s are let go. Returns once
    /// the gate is open; the batch is the owner's to apply (`settle()`).
    func deliver(_ text: String) async throws -> Delivery {
        rig.model.holdSyncs(of: alice.user)
        await bob.rotate(direct)
        let encrypted = try await bob.send(text: Delivery.directText(text), in: direct)
        let unencrypted = try await bob.send(text: Delivery.plainText(text), in: plain)
        rig.model.releaseSyncs(of: alice.user)
        return Delivery(text: text, encrypted: encrypted, plain: unencrypted)
    }

    /// Settles the rig, then moves its clocks by `presentationDelay`, settling after every wake.
    func settle() async throws {
        try await rig.time.settle()
        try await rig.time.advance(by: Self.presentationDelay)
    }

    /// The account's owner a case of `kind` cuts: for `yield` the agent, which an app's launch asks to yield; for `quit`
    /// and `failAndAbandon` an app launched now, which takes the account from the agent, so that the agent stands by on
    /// `app.lock` and takes the account back once the app has gone.
    func owner(for kind: HandoverKind) async throws -> Ownership {
        switch kind {
        case .yield:
            return Ownership(host: agent, generation: first)
        case .quit, .failAndAbandon:
            let app = try await rig.launch(.app)
            let generation = try await app.waitForOwning(alice.key, after: first)
            try await settle()
            return Ownership(host: app, generation: generation)
        }
    }

    /// Cuts `owner` at the next reach of the crash point `point` and hands the account over by `kind` while it is parked
    /// there; `stimulus` is what makes the owner reach the point (a delivery, a submitted send, a presentation pass on
    /// the owner's own clock), and what it made comes back in the cut. Returns once the successor owns the account and
    /// the rig settled (`settle()`).
    ///
    /// - `yield`: once the agent settled around the cut, an app is launched, whose launch asks the agent to yield; once
    ///   the agent wrote `yielding`, the point is let go, the agent finishes what it is in and yields, and the app owns.
    /// - `quit`: the owner gets `SIGTERM`; once it wrote `yielding`, the point is let go and the owner quits; the agent
    ///   standing by owns.
    /// - `failAndAbandon`: the owner dies at the point (`RigHost.sever()`): the point fails in its dead world, so nothing
    ///   after it commits or goes on the wire, its locks are released and its parked requests closed at once, and the
    ///   agent standing by owns.
    ///
    /// No settle of the whole rig runs between the stimulus and the successor's `owning`: a member standing by on a lock
    /// is settled (its wait is one only another member ends), so a settle while the lock changes hands would end before
    /// the waiter wakes and find its work after it. Each step of the handover waits on the event that ends it instead.
    func cut<Made: Sendable>(
        _ owner: Ownership, at point: String, by kind: HandoverKind, while stimulus: @escaping @Sendable () async throws -> Made
    ) async throws -> HandoverCut<Made> {
        let host = owner.host
        let pause = CrashPause(listedAs: Self.cutWait)
        host.scope.arm(CrashScopeRule(name: point, match: .occurrence(host.scope.occurrences(of: point) + 1), action: .pause(pause)))
        let transitions = host.ownership(of: alice.key).count
        let driving = Task { try await stimulus() }
        let boundary = await pause.arrival()
        // The parked task is listed at the cut, so what the stimulus still does around it (the rest of a delivery, the
        // rest of the owner's clock motion) ends before the handover starts.
        let made = try await driving.value
        let successor: RigHost
        switch kind {
        case .yield:
            try await settleAroundTheCut(host)
            successor = try await rig.launch(.app)
            try await host.waitForState("yielding", of: alice.key, skipping: transitions)
        case .quit:
            successor = agent
            host.signalTerminate()
            try await host.waitForState("yielding", of: alice.key, skipping: transitions)
        case .failAndAbandon:
            successor = agent
            host.sever()
            // The dead member's tasks run on in its dead world until its run is brought to its end, as no task of a
            // killed process outlives it; a stimulus parked on its clock wakes only once they ended.
            try await host.bringToEnd(.leave)
        }
        rig.time.stimulus()
        pause.release()
        if case .quit = kind {
            _ = await host.runEnd()
        }
        let generation = try await successor.waitForOwning(alice.key, after: owner.generation)
        try await settle()
        return HandoverCut(boundary: boundary, successor: Ownership(host: successor, generation: generation), made: made)
    }

    /// Kills `owner` in its last reconciler pass (PN 1.3.2, 1.8.4): once `stimulus` gave it a batch and the owner applied
    /// it, with nothing presented yet (no clock moved), the handover `handover` starts; the yielding owner's last pass
    /// adds the batch's first notification and parks at `notify.midLastPass`, before it records the add; there the owner
    /// dies (`RigHost.sever()`), so its add stays in the center unrecorded, and the member standing by owns. Returns once
    /// the successor owns the account and the rig settled (`settle()`).
    func dieInTheLastPass<Made: Sendable>(
        _ owner: Ownership, by handover: LastPassHandover, while stimulus: @Sendable () async throws -> Made
    ) async throws -> HandoverCut<Made> {
        let host = owner.host
        let point = LastPassHandover.point
        let pause = CrashPause(listedAs: Self.cutWait)
        host.scope.arm(CrashScopeRule(name: point, match: .occurrence(host.scope.occurrences(of: point) + 1), action: .pause(pause)))
        let made = try await stimulus()
        try await rig.time.settle()
        let successor = try await begin(handover, of: host)
        let boundary = await pause.arrival()
        host.sever()
        try await host.bringToEnd(.leave)
        rig.time.stimulus()
        pause.release()
        let generation = try await successor.waitForOwning(alice.key, after: owner.generation)
        try await settle()
        return HandoverCut(boundary: boundary, successor: Ownership(host: successor, generation: generation), made: made)
    }

    /// Hands the account over from `owner` by `handover` with no cut: once the owner wrote `yielding` and, for a quit,
    /// its run ended, the member standing by owns. Returns the successor once it owns; nothing is settled after.
    func handOver(_ owner: Ownership, by handover: LastPassHandover) async throws -> Ownership {
        let host = owner.host
        let transitions = host.ownership(of: alice.key).count
        let successor = try await begin(handover, of: host)
        try await host.waitForState("yielding", of: alice.key, skipping: transitions)
        if case .appQuitting = handover {
            _ = await host.runEnd()
        }
        let generation = try await successor.waitForOwning(alice.key, after: owner.generation)
        return Ownership(host: successor, generation: generation)
    }

    /// Starts `handover` from `host`, which owns the account: an app's launch for the agent, `SIGTERM` for the app.
    /// Returns the member that is to own the account next.
    private func begin(_ handover: LastPassHandover, of host: RigHost) async throws -> RigHost {
        switch handover {
        case .agentYielding:
            return try await rig.launch(.app)
        case .appQuitting:
            host.signalTerminate()
            return agent
        }
    }

    /// The external wait a cut owner's parked task is listed under (`CrashPause(listedAs:)`).
    static let cutWait = "handover.cut"

    /// Returns once `host`, parked at a cut, has settled around it: no other task of it is busy and every wait it is
    /// parked at is the cut or one only something outside it ends. An app launched before that could find the agent
    /// probing `app.lock` with `LOCK_SH` (after a commit, in a health pass) and, trying the lock once on its manual
    /// clock, be refused, where a process on the system clock retries for half a second (`RoleLock.acquireApp`). It is
    /// a rest of the member, so it holds the member's rest rule (`RigHost.settle(waitingOnlyOn:what:)`, CR-W13-168): a
    /// request of the member's that has not reached the server throws `RigFailure.exchangesUnmatched`. Internal, not
    /// private, so the rule's own test (`HostPairRestTests`) reaches it.
    func settleAroundTheCut(_ host: RigHost) async throws {
        try await host.settle(waitingOnlyOn: HostQuiescence.outsideWaits.union([Self.cutWait]), what: "\(host.name) to settle around the cut")
    }

    /// Runs `host`'s presentation pass on its own clock: once `host` applied what it was given, its clocks alone move by
    /// `presentationDelay`, waking its reconciler's coalescing delay; no settle of the whole rig runs (`cut`). A pass
    /// parked at a cut is listed there, so the clocks move on to the end of the delay. The member's settle before the
    /// clocks move holds its rest rule (`RigHost.settle()`), so the delay never carries the member's clock past a request
    /// of it that has not reached the server; the wakes inside the delay rest as `ManualTimeSource.advance` rests (every
    /// tracked task parked), outside the rule.
    func present(on host: RigHost) async throws {
        try await host.settle()
        await host.time.advance(by: Self.presentationDelay)
    }

    /// Alice's device as a caller of the server.
    var aliceCaller: CallerPattern {
        .only(.bearer(alice.user.accessToken))
    }

    /// The most `/sync`s of Alice's device the server had in flight at once so far.
    var peakSyncsInFlight: Int {
        rig.server.peakInFlight(matching: RequestPattern(.get, "/_matrix/client/v3/sync", caller: aliceCaller))
    }

    /// How many `/keys/claim` requests Alice's device made so far: a claim means an Olm session was built again.
    var claims: Int {
        rig.server.count(matching: RequestPattern(.post, "/_matrix/client/v3/keys/claim", caller: aliceCaller))
    }

    /// Every add of the root's notification center whose text holds `text`, oldest first, read through `host`.
    func adds(containing text: String, through host: RigHost) throws -> [CenterAdd] {
        try host.member.environment.center.state().adds.filter { $0.kind == .event && $0.text.contains(text) }
    }
}

/// How a case hands the account over while its owner is parked at a crash point.
enum HandoverKind: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The agent owns and an app's launch asks it to yield (BB 3.4).
    case yield
    /// The app owns and quits on `SIGTERM`, yielding to the agent standing by (BB 3.5).
    case quit
    /// The app owns and dies at the point: the point fails and the agent standing by takes over (BB 3.5, DC 20.3).
    case failAndAbandon

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

/// How an owner starts the handover whose last reconciler pass a case cuts (PN 1.3.2: every yield but a logout's or a
/// fenced writer's runs one).
enum LastPassHandover: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The agent owns and yields to an app launched on the root (BB 3.4).
    case agentYielding
    /// The app owns and quits on `SIGTERM`, yielding to the agent standing by (BB 3.5).
    case appQuitting

    /// The crash point a last pass reaches after its first add and before it records it.
    static let point = "notify.midLastPass"

    /// The handover kind whose owner this one starts from (`HostPair.owner(for:)`).
    var ownerKind: HandoverKind {
        switch self {
        case .agentYielding: .yield
        case .appQuitting: .quit
        }
    }

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

/// A member that owns Alice's account, and its generation.
struct Ownership: Sendable {
    /// The member.
    let host: RigHost
    /// Its generation of the account.
    let generation: Int64
}

/// Where a cut parked the owner, who owns the account after it, and what the cut's stimulus made.
struct HandoverCut<Made: Sendable>: Sendable {
    /// The boundary the owner was parked at.
    let boundary: CrashBoundary
    /// The member that owns the account afterwards.
    let successor: Ownership
    /// What the stimulus made (the delivery it sent, the commands it submitted).
    let made: Made
}

/// One delivery of Bob's: a message into each room, both named by one text.
struct Delivery: Sendable {
    /// The text both messages are named by.
    let text: String
    /// The encrypted message in the direct chat.
    let encrypted: EventId
    /// The message in the plain room.
    let plain: EventId

    /// The encrypted message's body for a delivery named `text`.
    static func directText(_ text: String) -> String {
        "\(text)/direct"
    }

    /// The plain message's body for a delivery named `text`.
    static func plainText(_ text: String) -> String {
        "\(text)/plain"
    }

    /// Both bodies, encrypted first.
    var texts: [String] {
        [Self.directText(text), Self.plainText(text)]
    }

    /// The decrypted bodies the store keeps for both events (EI 1.6): the encrypted message's, and none for the plain
    /// one, whose body is its event's own.
    var decryptedBodies: [String?] {
        [Self.directText(text), nil]
    }

    /// Both events, encrypted first.
    var events: [EventId] {
        [encrypted, plain]
    }
}
