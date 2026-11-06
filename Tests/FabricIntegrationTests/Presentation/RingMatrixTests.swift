import FabricCore
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// PN 1.9's ring ends on the owner's own clocks (PN-S17, PN-S18; C106): the production `LedgerDeadlines` runs as a
/// tracked root of the fixture's manual clock, the ledger decides, and the reconciler presents into the shared center,
/// so a ring's end, its re-alerts and its missed call are read exactly, at the millisecond, with no real time.
///
/// Every scenario starts with the homeserver's clock at `start` (the invites' `origin_server_ts`), places one invite of
/// bob's in a live segment and runs a reconciler pass after each stimulus and after each timer that fires, as the
/// owner's reconciler follows each commit; it ends with a further minute of awake time, after which nothing may re-add
/// the ring and no deadline of the ledger may still sleep.
@Suite(.scratchDirectory, .scenarioAudit)
struct RingMatrixTests {
    /// The caller.
    static let bob = try! UserId("@bob:example.org")
    /// The other member of the user's own call (PN-S18's busy case).
    static let carol = try! UserId("@carol:example.org")
    /// The direct room bob calls in.
    static let room = try! RoomId("!dm:example.org")
    /// The room of the user's own call.
    static let ownRoom = try! RoomId("!own:example.org")
    /// The homeserver's time when every scenario's invite arrives.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)

    /// PN-S18, one case per way a ring ends, each exact on the injected clocks: an answer on another own device ends
    /// it at once with no missed call; the caller's hangup ends it at once with one silent missed call; a ring nobody
    /// ends is still delivered 1 ms before its end and withdrawn at it (its lifetime less its age, the age clamped by
    /// its response's window and bounded at 10 s: 70 s of sender skew cut to the bound, 300 s the other way clamped
    /// at zero), re-alerting once per 25 s of awake time meanwhile; an invite while the user's own call is answered is a
    /// silent call-waiting alert that never re-alerts and ends at its lifetime; a hangup 1 ms before a re-alert
    /// deadline, or at it after the re-alert it brought, leaves nothing re-added; a ring whose banner the user closed is never re-added by its re-alerts, stays
    /// dismissed, and its hangup still gives the missed call.
    @Test(arguments: RingEnding.allCases)
    func ringEndsExactlyOnAnswerCancelOrLifetime(_ ending: RingEnding) async throws {
        // Arrange
        let rig = try await RingRig.make()
        try await ending.prepare(rig)

        // Act
        let observed = try await ending.play(on: rig)

        // Assert
        #expect(observed == ending.expected)
        await rig.end()
    }

    /// PN-S17: invites that ended or expired before they arrived never ring and leave no ring deadline: an invite and
    /// its hangup in one live response add nothing; an invite older than its lifetime in a catch-up response is one
    /// silent missed call; a catch-up invite with no `unsigned.age` is one silent "Call from"; and nothing is added
    /// over the next two minutes.
    @Test(arguments: EndedInvite.allCases)
    func endedOrExpiredInvitesAddNoRing(_ invite: EndedInvite) async throws {
        // Arrange
        let rig = try await RingRig.make()

        // Act
        try await rig.sync(Self.room, invite.events, kind: invite.kind)
        let ring = try await rig.ring()
        let placed = try rig.fixture.center.state().adds
        try await rig.advance(by: .seconds(120))
        let later = try rig.fixture.center.state().adds

        // Assert
        #expect(ring == nil)
        #expect(placed.map(\.request.category) == invite.expectedCategories)
        #expect(placed.allSatisfy { $0.request.sound == NotificationSound.none })
        #expect(later == placed)
        #expect(rig.fixture.time.sleeperCount == 0)
        await rig.end()
    }
}

/// A `PosterFixture` with the room bob calls in, the homeserver's clock at `RingMatrixTests.start`, and the production
/// ledger deadlines running on the fixture's clock.
struct RingRig: Sendable {
    /// The owner and its poster.
    let fixture: PosterFixture
    /// The deadlines' run, a tracked root of the fixture's clock.
    let deadlines: Task<Void, Never>

    /// A fresh rig, settled with the deadlines waiting for the first committed segment.
    static func make() async throws -> RingRig {
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        fixture.homeserver.set(RingMatrixTests.start)
        try await fixture.createRoom(RingMatrixTests.room, members: [RingMatrixTests.bob])
        let deadlines = LedgerDeadlines(
            ledger: fixture.ledger, writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, homeserver: fixture.homeserver,
            time: fixture.time.timeSource)
        let running = fixture.time.activity.root("ledgerDeadlines.ringMatrix") { _ = try? await deadlines.run() }
        await fixture.time.settle()
        return RingRig(fixture: fixture, deadlines: running)
    }

    /// Places `events` in one final segment of `kind`, lets the deadlines take the commit in, runs a reconciler pass, and
    /// lets the deadlines take the pass's own commit in.
    func sync(_ room: RoomId, _ events: [PosterEvent], kind: SyncBatchKind = PosterFixture.liveKind) async throws {
        try await fixture.sync(room, events, kind: kind)
        await fixture.time.settle()
        try await passAndSettle()
    }

    /// Moves awake time by `duration`, one sleeper's deadline at a time, and runs a reconciler pass after each, as the
    /// owner's reconciler follows every ledger commit (a deadline's commit at its instant: a re-alert, a ring's end)
    /// before the next timer fires; a last pass follows the end of the move. The next deadline is read only once the
    /// deadlines took the pass's commit in and slept again: read while they still refresh, it would be missing, and the
    /// rest of the move would run every later timer without a pass between them.
    func advance(by duration: Duration) async throws {
        var left = duration
        while let next = fixture.time.nextDeadline, next.after > .zero, next.after < left {
            await fixture.time.advance(by: next.after)
            try await passAndSettle()
            left -= next.after
        }
        await fixture.time.advance(by: left)
        try await passAndSettle()
    }

    /// A reconciler pass, then quiescence: the pass records what it added in a commit the deadlines take in.
    private func passAndSettle() async throws {
        try await fixture.reconciler.pass()
        await fixture.time.settle()
    }

    /// The ring of bob's call `c1`.
    func ring() async throws -> LedgerRing? {
        try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.ring(room: RingMatrixTests.room, callId: "c1", in: snapshot) }
    }

    /// Stops the deadlines and releases the store.
    func end() async {
        deadlines.cancel()
        await deadlines.value
        await fixture.release()
    }
}

/// What a PN-S18 scenario observed of its ring.
struct RingObservation: Sendable, Equatable {
    /// The category and sound of the ring's first add.
    let first: RingAdd?
    /// The ring's end on the homeserver's clock, as an offset from `RingMatrixTests.start`.
    let endsAfter: Duration?
    /// Whether the ring was still delivered just before the moment that ends it (1 ms before a deadline, or the
    /// stimulus that ends it); a ring the user closed is not.
    let deliveredBeforeTheEnd: Bool
    /// Whether it was delivered just after that moment.
    let deliveredAfterTheEnd: Bool
    /// How the ring ended.
    let outcome: RingOutcome?
    /// Adds of the ring's identifier up to its end: the first one and each re-alert.
    let ringAdds: Int
    /// Adds of the ring's identifier after its end, over a further minute.
    let addsAfterTheEnd: Int
    /// The sounds of the missed calls added.
    let missedCalls: [NotificationSound]
    /// The ring's row at the scenario's end.
    let rowState: PresentedState?
    /// Sleepers left on the fixture's clocks at the end: every deadline of an ended ring is gone.
    let sleepersLeft: Int
}

/// An invite of a PN-S18 scenario: its lifetime and `unsigned.age` in milliseconds, and the window of the response
/// carrying it.
struct RingInvite: Sendable {
    /// `lifetime`.
    let lifetime: Int64
    /// `unsigned.age`, shifted by the sender's skew.
    let age: Int64
    /// How long the owner observed the response's window.
    let window: Duration
}

/// One add's category and sound.
struct RingAdd: Sendable, Equatable {
    /// The category.
    let category: NotificationCategory
    /// The sound.
    let sound: NotificationSound
}

/// The ways a ring ends in PN-S18, and the two sender skews of C106 on a lifetime ring.
enum RingEnding: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The user's other device answers.
    case answeredElsewhere
    /// The caller hangs up.
    case callerHangsUp
    /// Nobody ends it (the network dropped): its 30 s lifetime does.
    case lifetime
    /// A 62 s ring from a sender whose clock runs slow (`unsigned.age` 70 s too high) in a response whose window is
    /// 15 s, over the 10 s bound: the age is cut to the bound.
    case slowSendersLifetime
    /// The same ring from a sender whose clock runs fast (`unsigned.age` 300 s too low): the age is clamped at zero.
    case fastSendersLifetime
    /// An invite while the user's own call is answered: call waiting, its 30 s lifetime ends it.
    case busy
    /// The caller hangs up 1 ms before the first re-alert deadline.
    case hangupJustBeforeReAlert
    /// The caller hangs up at the first re-alert deadline, after the re-alert it brought.
    case hangupAtReAlert
    /// The user closes the ring banner; the caller hangs up 55 s later.
    case bannerClosed

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The invite bob sends.
    private var invite: RingInvite {
        switch self {
        case .answeredElsewhere, .callerHangsUp: RingInvite(lifetime: 60_000, age: 1_000, window: .seconds(10))
        case .lifetime, .busy: RingInvite(lifetime: 30_000, age: 1_000, window: .seconds(10))
        case .slowSendersLifetime: RingInvite(lifetime: 62_000, age: 71_000, window: .seconds(15))
        case .fastSendersLifetime: RingInvite(lifetime: 62_000, age: -299_000, window: .seconds(15))
        case .hangupJustBeforeReAlert, .hangupAtReAlert, .bannerClosed: RingInvite(lifetime: 90_000, age: 1_000, window: .seconds(10))
        }
    }

    /// The user's own answered call, for `busy`; nothing for the others.
    func prepare(_ rig: RingRig) async throws {
        guard self == .busy else {
            return
        }
        try await rig.fixture.createRoom(RingMatrixTests.ownRoom, members: [RingMatrixTests.carol])
        var own = PosterEvent.invite("$own", from: PosterFixture.me, call: "own", lifetime: 120_000)
        own.age = 1_000
        try await rig.sync(RingMatrixTests.ownRoom, [own, .answer("$own-answer", from: RingMatrixTests.carol, call: "own", party: "CAROL")])
    }

    /// Rings bob's call, ends it as the case says, and observes.
    func play(on rig: RingRig) async throws -> RingObservation {
        let room = RingMatrixTests.room
        var invite = PosterEvent.invite("$call", from: RingMatrixTests.bob, call: "c1", lifetime: self.invite.lifetime)
        invite.age = self.invite.age
        try await rig.sync(room, [invite], kind: .incremental(.continuous(span: self.invite.window)))
        let identifier = try await rig.fixture.ringIdentifier()
        let first = try rig.fixture.center.state().adds(of: identifier).first.map { RingAdd(category: $0.request.category, sound: $0.request.sound) }
        let before: Bool
        switch self {
        case .answeredElsewhere:
            before = try rig.fixture.center.state().isDelivered(identifier)
            try await rig.sync(room, [.answer("$answer", from: PosterFixture.me, call: "c1", party: "OTHER-DEVICE")])
        case .callerHangsUp:
            before = try rig.fixture.center.state().isDelivered(identifier)
            try await rig.sync(room, [.hangup("$hangup", from: RingMatrixTests.bob, call: "c1")])
        case .lifetime, .busy, .slowSendersLifetime, .fastSendersLifetime:
            let end = try #require(try await rig.ring()?.endsAt)
            try await rig.advance(by: RingMatrixTests.start.duration(to: end) - .milliseconds(1))
            before = try rig.fixture.center.state().isDelivered(identifier)
            try await rig.advance(by: .milliseconds(1))
        case .hangupJustBeforeReAlert, .hangupAtReAlert:
            try await rig.advance(by: LedgerDeadlines.reAlertInterval - (self == .hangupAtReAlert ? .zero : .milliseconds(1)))
            before = try rig.fixture.center.state().isDelivered(identifier)
            try await rig.sync(room, [.hangup("$hangup", from: RingMatrixTests.bob, call: "c1")])
        case .bannerClosed:
            try rig.fixture.center.dismiss(identifier)
            try await rig.advance(by: .seconds(55))
            before = try rig.fixture.center.state().isDelivered(identifier)
            try await rig.sync(room, [.hangup("$hangup", from: RingMatrixTests.bob, call: "c1")])
        }
        let atTheEnd = try rig.fixture.center.state()
        let ring = try await rig.ring()
        try await rig.advance(by: .seconds(60))
        let state = try rig.fixture.center.state()
        let missed = state.adds.filter { $0.request.category == .missedCall }.map(\.request.sound)
        return RingObservation(
            first: first, endsAfter: ring?.endsAt.map { RingMatrixTests.start.duration(to: $0) }, deliveredBeforeTheEnd: before,
            deliveredAfterTheEnd: atTheEnd.isDelivered(identifier), outcome: ring?.outcome, ringAdds: atTheEnd.adds(of: identifier).count,
            addsAfterTheEnd: state.adds(of: identifier).count - atTheEnd.adds(of: identifier).count, missedCalls: missed,
            rowState: try await rig.fixture.row(identifier)?.state, sleepersLeft: rig.fixture.time.sleeperCount)
    }

    /// What the case must observe.
    var expected: RingObservation {
        let ring = RingAdd(category: .ring, sound: .ring)
        switch self {
        case .answeredElsewhere:
            return RingObservation(
                first: ring, endsAfter: .seconds(59), deliveredBeforeTheEnd: true, deliveredAfterTheEnd: false, outcome: .answeredElsewhere, ringAdds: 1,
                addsAfterTheEnd: 0, missedCalls: [], rowState: .withdrawn, sleepersLeft: 0)
        case .callerHangsUp:
            return RingObservation(
                first: ring, endsAfter: .seconds(59), deliveredBeforeTheEnd: true, deliveredAfterTheEnd: false, outcome: .callerEnded, ringAdds: 1,
                addsAfterTheEnd: 0, missedCalls: [NotificationSound.none], rowState: .withdrawn, sleepersLeft: 0)
        case .lifetime:
            return RingObservation(
                first: ring, endsAfter: .seconds(29), deliveredBeforeTheEnd: true, deliveredAfterTheEnd: false, outcome: .expired, ringAdds: 2,
                addsAfterTheEnd: 0, missedCalls: [NotificationSound.none], rowState: .withdrawn, sleepersLeft: 0)
        case .slowSendersLifetime:
            return RingObservation(
                first: ring, endsAfter: .seconds(52), deliveredBeforeTheEnd: true, deliveredAfterTheEnd: false, outcome: .expired, ringAdds: 3,
                addsAfterTheEnd: 0, missedCalls: [NotificationSound.none], rowState: .withdrawn, sleepersLeft: 0)
        case .fastSendersLifetime:
            return RingObservation(
                first: ring, endsAfter: .seconds(62), deliveredBeforeTheEnd: true, deliveredAfterTheEnd: false, outcome: .expired, ringAdds: 3,
                addsAfterTheEnd: 0, missedCalls: [NotificationSound.none], rowState: .withdrawn, sleepersLeft: 0)
        case .busy:
            return RingObservation(
                first: RingAdd(category: .callWaiting, sound: NotificationSound.none), endsAfter: .seconds(29), deliveredBeforeTheEnd: true,
                deliveredAfterTheEnd: false, outcome: .expired, ringAdds: 1, addsAfterTheEnd: 0, missedCalls: [NotificationSound.none], rowState: .withdrawn,
                sleepersLeft: 0)
        case .hangupJustBeforeReAlert:
            return RingObservation(
                first: ring, endsAfter: .seconds(89), deliveredBeforeTheEnd: true, deliveredAfterTheEnd: false, outcome: .callerEnded, ringAdds: 1,
                addsAfterTheEnd: 0, missedCalls: [NotificationSound.none], rowState: .withdrawn, sleepersLeft: 0)
        case .hangupAtReAlert:
            return RingObservation(
                first: ring, endsAfter: .seconds(89), deliveredBeforeTheEnd: true, deliveredAfterTheEnd: false, outcome: .callerEnded, ringAdds: 2,
                addsAfterTheEnd: 0, missedCalls: [NotificationSound.none], rowState: .withdrawn, sleepersLeft: 0)
        case .bannerClosed:
            return RingObservation(
                first: ring, endsAfter: .seconds(89), deliveredBeforeTheEnd: false, deliveredAfterTheEnd: false, outcome: .callerEnded, ringAdds: 1,
                addsAfterTheEnd: 0, missedCalls: [NotificationSound.none], rowState: .dismissed, sleepersLeft: 0)
        }
    }
}

/// The invites of PN-S17 that must not ring.
enum EndedInvite: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// An invite and its hangup in one live response (they came together after an outage).
    case hungUpInTheSameResponse
    /// An invite 130 s old, past its 60 s lifetime, in a catch-up response.
    case expiredOnArrival
    /// A catch-up invite without `unsigned.age`.
    case catchUpWithoutAge

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The events of the response.
    var events: [PosterEvent] {
        var invite = PosterEvent.invite("$call", from: RingMatrixTests.bob, call: "c1", lifetime: 60_000)
        switch self {
        case .hungUpInTheSameResponse:
            return [invite, .hangup("$hangup", from: RingMatrixTests.bob, call: "c1")]
        case .expiredOnArrival:
            invite.age = 130_000
            return [invite]
        case .catchUpWithoutAge:
            invite.age = nil
            return [invite]
        }
    }

    /// The response's kind: live, or a catch-up whose window nobody observed.
    var kind: SyncBatchKind {
        switch self {
        case .hungUpInTheSameResponse: PosterFixture.liveKind
        case .expiredOnArrival, .catchUpWithoutAge: .incremental(.unobserved)
        }
    }

    /// The categories of what is added, in order.
    var expectedCategories: [NotificationCategory] {
        switch self {
        case .hungUpInTheSameResponse: []
        case .expiredOnArrival: [.missedCall]
        case .catchUpWithoutAge: [.missedCall]
        }
    }
}

extension PosterEvent {
    /// An `m.call.answer` of `call` from `sender`'s party `party`.
    static func answer(_ id: String, from sender: UserId, call: String, party: String) -> PosterEvent {
        PosterEvent(
            id: try! EventId(id), sender: sender, type: "m.call.answer",
            content: ["call_id": .string(call), "version": "1", "party_id": .string(party), "answer": ["type": "answer", "sdp": "v=0\r\n"]])
    }
}
