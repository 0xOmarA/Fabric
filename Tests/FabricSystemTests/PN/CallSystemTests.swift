import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// Call ringing through the host's composition (PN 1.9, 1.8.7; PN-S17 to PN-S20; C106 and the V rows), one smoke per
/// behaviour on the in-process `HostRig`: bob and the account's other device are in-process peers of the rig's
/// `MemoryHomeserver`, which scripts the invites' `unsigned.age` and dates every answer on its own clock, the agent
/// member runs the production owner on its manual clocks, and every read of the shared notification center follows a
/// settle. Durations are exact: the rig moves the agent's clocks and the server's as one timeline, so a ring's end is
/// checked to the millisecond. The matrices behind these smokes (every way a ring ends, every invite that must not
/// ring, the order of the key and the grace) are `RingMatrixTests`, `ReconcilerOrderTests` and `RingLedgerTests`.
@Suite(.scratchDirectory)
struct CallSystemTests {
    /// PN-S18 under C106's sender skews: a 65 s live invite from a sender whose clock runs slow (`unsigned.age` 70 s)
    /// or fast (−300 s), in a response whose window is 15 s, rings at once with the ring sound, re-alerts at 25 s and
    /// 50 s of awake time, and ends its lifetime less its age after the response: the age cut to the 10 s bound (55 s)
    /// or clamped at zero (65 s). The presenter still holds the ring 1 ms before the end's pass (the reconciler's 50 ms
    /// coalescing after the end), removes it at that pass, and adds one silent missed call; nothing re-adds it later.
    /// Ringing changes nothing of the long poll: the agent asks for one `/sync` per 30 s period while it rings.
    @Test(arguments: RigSenderSkew.allCases)
    func skewedLiveRingEndsAtItsLifetimeLessItsBoundedAge(_ skew: RigSenderSkew) async throws {
        try await HostRig.with(named: "ring-skew-\(skew.rawValue)") { rig in
            // Arrange
            let call = try await RigCallRoom.make(in: rig)
            try await rig.time.advance(by: RigCallRoom.window)
            rig.server.shape(.sync, .unsignedAge(.fixed(skew.age)))
            try await call.bobSends("m.call.invite", CallEvents.invite(callID: "skew", lifetime: 65_000))
            let ring = try #require(try call.center().adds.first { $0.kind == .ring })
            let pollsAtTheRing = rig.server.exchanges(matching: .sync).count

            // Act
            try await rig.time.advance(by: skew.ringLasts - .milliseconds(1))
            let before = try call.center()
            try await rig.time.advance(by: .milliseconds(1))
            let after = try call.center()
            let pollsWhileRinging = rig.server.exchanges(matching: .sync).count - pollsAtTheRing
            try await rig.time.advance(by: .seconds(60))
            let later = try call.center()

            // Assert
            #expect(ring.request.category == .ring)
            #expect(ring.request.sound == .ring)
            #expect(before.isDelivered(ring.request.identifier))
            #expect(before.adds(of: ring.request.identifier).count == 3)
            #expect(!after.isDelivered(ring.request.identifier))
            #expect(after.removals == [ring.request.identifier])
            #expect(after.adds.filter { $0.kind == .missedCall }.map(\.request.sound) == [NotificationSound.none])
            #expect(later.adds == after.adds)
            #expect(pollsWhileRinging == skew.longPollsWhileRinging)
        }
    }

    /// PN-S18: an answer from the account's other device ends the ring at the next pass with no missed call; the
    /// caller's hangup ends it at the next pass with one silent missed call.
    @Test(arguments: RigRingEnding.allCases)
    func ringEndsAtOnceOnAnAnswerElsewhereOrAHangup(_ ending: RigRingEnding) async throws {
        try await HostRig.with(named: "ring-end-\(ending.rawValue)") { rig in
            // Arrange
            let call = try await RigCallRoom.make(in: rig)
            try await call.bobSends("m.call.invite", CallEvents.invite(callID: "end", lifetime: 60_000))
            let ring = try #require(try call.center().adds.first { $0.kind == .ring })

            // Act
            try await ending.end(call)
            let state = try call.center()

            // Assert
            #expect(!state.isDelivered(ring.request.identifier))
            #expect(state.removals == [ring.request.identifier])
            #expect(state.adds(of: ring.request.identifier).count == 1)
            #expect(state.adds.filter { $0.kind == .missedCall }.map(\.request.sound) == ending.missedCallSounds)
        }
    }

    /// PN-S17: calls that ended or expired while no owner ran never ring when the next owner catches up. With the agent
    /// quit, bob sends an invite and its hangup, then a second invite, and the server's clock moves on 130 s (every age
    /// counted on it), past the second invite's 60 s lifetime; the next agent's first response carries all three: the
    /// first call adds nothing, the second one silent missed call, and no ring is ever added.
    @Test func invitesThatEndedOrExpiredWithNoOwnerRunningAddNoRing() async throws {
        try await HostRig.with(named: "ring-ended") { rig in
            // Arrange
            let call = try await RigCallRoom.make(in: rig)
            _ = try await call.agent.quit()
            rig.server.shape(.sync, .unsignedAge(.fromServerClock))
            try await call.bob.send(CallEvents.invite(callID: "hung-up", lifetime: 60_000), type: "m.call.invite", in: call.room)
            try await call.bob.send(CallEvents.hangup(callID: "hung-up"), type: "m.call.hangup", in: call.room)
            try await call.bob.send(CallEvents.invite(callID: "expired", lifetime: 60_000), type: "m.call.invite", in: call.room)
            try await rig.time.advance(by: .seconds(130))

            // Act
            let next = try await rig.launch(.agent)
            _ = try await next.waitForOwning(call.account.key)
            try await rig.time.settle()
            try await rig.time.advance(by: PresentationReconciler.coalescing)
            let adds = try next.member.environment.center.state().adds

            // Assert
            #expect(adds.filter { $0.kind == .ring }.isEmpty)
            #expect(adds.map(\.kind) == [.missedCall])
            #expect(adds.map(\.request.sound) == [NotificationSound.none])
        }
    }

    /// PN-S19, under each response routing with only the agent running: Decline on the ring sends `m.call.reject` from
    /// the user's device (the owner's) and asks for no activation; Answer asks for the call's activation (navigation in
    /// process under `ui`, a relayed launch under `headless`).
    @Test(arguments: ["ui", "headless"])
    func declineFromAgentNotificationRejectsWithoutAWindow(routing: String) async throws {
        try await HostRig.with(named: "ring-decline-\(routing)") { rig in
            // Arrange
            let call = try await RigCallRoom.make(in: rig, agentArguments: ["--response-routing", routing])
            try await call.bobSends("m.call.invite", CallEvents.invite(callID: "s19-decline", lifetime: 60_000))
            let declined = try #require(try call.center().adds.first { $0.kind == .ring })

            // Act
            let declineOutcome = try await call.agent.respond(to: declined, action: "decline")
            try await rig.time.settle()
            let rejects = rig.model.timeline(of: call.room).filter { $0.type == "m.call.reject" }
            let activationsAfterDecline = call.agent.events(named: "activation").count + call.agent.events(named: "launch").count
            try await call.bobSends("m.call.invite", CallEvents.invite(callID: "s19-answer", lifetime: 60_000))
            let answered = try #require(try call.center().adds.first { $0.kind == .ring && $0.request.identifier != declined.request.identifier })
            try await call.agent.respond(to: answered, action: "answer")
            try await rig.time.settle()

            // Assert
            #expect(rejects.map(\.sender) == [call.account.user.userId.rawValue])
            #expect(rejects.map(\.callID) == ["s19-decline"])
            #expect(activationsAfterDecline == 0)
            #expect(declineOutcome.contains("submit"))
            #expect(call.agent.events(named: "activation").count == (routing == "ui" ? 1 : 0))
            #expect(call.agent.events(named: "launch").count == (routing == "ui" ? 0 : 1))
        }
    }

    /// PN-S20: invites with `version` `"1"`, `1` (a number) and a v0 invite without `party_id` each ring once and their
    /// hangups leave one missed call each; a MatrixRTC notify event (`m.rtc.notification`, and the unstable
    /// `org.matrix.msc4075.rtc.notification`) mentioning the room, which the push rules notify, never rings and is one
    /// `unsupportedCall` notification each (PN 1.9, "Not v1.19").
    @Test func callVersionVariantsAndUnstableNotifyTypes() async throws {
        try await HostRig.with(named: "ring-variants") { rig in
            // Arrange
            let call = try await RigCallRoom.make(in: rig)
            let variants: [CallVariant] = [
                CallVariant(callID: "s20-string", version: "1", party: "p1"), CallVariant(callID: "s20-number", version: 1, party: "p2"),
                CallVariant(callID: "s20-v0", version: 0, party: nil),
            ]

            // Act
            var ringsPerInvite: [Int] = []
            for variant in variants {
                let before = try call.center().adds.filter { $0.kind == .ring }.count
                try await call.bobSends("m.call.invite", CallEvents.invite(callID: variant.callID, lifetime: 60_000, version: variant.version, partyID: variant.party))
                ringsPerInvite.append(try call.center().adds.filter { $0.kind == .ring }.count - before)
                try await call.bobSends("m.call.hangup", CallEvents.hangup(callID: variant.callID, partyID: variant.party ?? "bob-party"))
            }
            try await call.bobSends("m.rtc.notification", ["notification_type": "ring", "m.mentions": ["room": true]])
            try await call.bobSends("org.matrix.msc4075.rtc.notification", ["notification_type": "ring", "m.mentions": ["room": true]])
            let state = try call.center()

            // Assert
            #expect(ringsPerInvite == [1, 1, 1])
            #expect(state.adds.filter { $0.kind == .ring }.count == 3)
            #expect(Set(state.adds.filter { $0.kind == .ring }.map(\.request.identifier)).count == 3)
            #expect(state.adds.filter { $0.kind == .missedCall }.count == 3)
            #expect(state.delivered.filter { $0.request.category == .ring }.isEmpty)
            #expect(state.adds.filter { $0.request.category == .unsupportedCall }.count == 2)
        }
    }
}

/// The sender skews of C106 on a live invite in the rig: `unsigned.age` as the server scripts it.
enum RigSenderSkew: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// A sender whose clock runs slow: the age reads 70 s, over the response's 15 s window, which cuts it to the window,
    /// and the 10 s bound cuts that.
    case slow
    /// A sender whose clock runs fast: the age reads −300 s, clamped at zero.
    case fast

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The scripted `unsigned.age`.
    var age: Duration {
        switch self {
        case .slow: .seconds(70)
        case .fast: .seconds(-300)
        }
    }

    /// The long polls the agent starts while the ring lasts: one each time the server answers the waiting one empty at
    /// its 30 s timeout.
    var longPollsWhileRinging: Int {
        switch self {
        case .slow: 1
        case .fast: 2
        }
    }

    /// How long the 65 s ring lasts after the response that carries it.
    var ringLasts: Duration {
        switch self {
        case .slow: .seconds(55)
        case .fast: .seconds(65)
        }
    }
}

/// The ways PN-S18's smoke ends a ring at once.
enum RigRingEnding: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The account's other device answers.
    case answeredElsewhere
    /// The caller hangs up.
    case callerHangsUp

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The missed calls' sounds the ending leaves.
    var missedCallSounds: [NotificationSound] {
        switch self {
        case .answeredElsewhere: []
        case .callerHangsUp: [NotificationSound.none]
        }
    }

    /// Ends the ring of `call` and lets the presenter's next pass run.
    func end(_ call: RigCallRoom) async throws {
        switch self {
        case .answeredElsewhere:
            try await call.otherDevice.send(CallEvents.answer(callID: "end", partyID: "other-device"), type: "m.call.answer", in: call.room)
            try await call.rig.time.settle()
            try await call.rig.time.advance(by: PresentationReconciler.coalescing)
        case .callerHangsUp:
            try await call.bobSends("m.call.hangup", CallEvents.hangup(callID: "end"))
        }
    }
}

/// One invite of PN-S20: its call, `version` and `party_id` (none for v0).
struct CallVariant: Sendable {
    /// The call ID.
    let callID: String
    /// `version`, a string or a number.
    let version: JSONValue
    /// `party_id`, absent in v0.
    let party: String?
}

/// An event as the owner's store numbers it: its room's and its own integer.
struct StoredSubject: Sendable, Equatable {
    /// The room integer.
    let room: Int64
    /// The event integer.
    let event: Int64
}

extension CenterAdd {
    /// Whether the add is the notification of the event `subject` (an individual notification or its placeholder).
    func names(event subject: StoredSubject) -> Bool {
        guard case .event(let room, let event) = try? request.identifier.parts.subject else {
            return false
        }
        return room.value == subject.room && event.value == subject.event
    }

    /// Whether the add is the ring of the invite `subject`.
    func names(invite subject: StoredSubject) -> Bool {
        guard case .ring(let room, let invite) = try? request.identifier.parts.subject else {
            return false
        }
        return room.value == subject.room && invite.value == subject.event
    }
}

extension SystemScenario {
    /// Waits until the server holds an event of `type` for `callID` in `room` (read as `user`); returns it.
    func waitForCallEvent(_ type: String, callID: String, in room: RoomId, as user: TestAccount) async throws -> JSONView {
        try await eventuallyFinds("\(type) of \(callID) reaches the server", timeout: .seconds(60), interval: .milliseconds(300)) {
            try await serverMessages(in: room, as: user).first { event in
                (try? event.decode(String.self, at: "type")) == type && (try? event.member("content").decode(String.self, at: "call_id")) == callID
            }
        }
    }
}
