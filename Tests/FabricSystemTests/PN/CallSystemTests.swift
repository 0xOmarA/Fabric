import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Call ringing at the presenter boundary (PN 1.9, 1.8.7; PN-S16 to PN-S20; C106 and the V rows): nio sends the
/// spec's `m.call.*` events, the second session answers or rejects, and the ring lane is observed in the shared
/// center and in the owner's presenter events, whose host-clock stamps give a ring's duration.
@Suite(.serialized, .scratchDirectory)
struct CallSystemTests {
    /// PN-S16: in an encrypted DM, 50 messages and then a call invite arrive in one batch with a malformed event, every
    /// room key held back for 5 s (the batch's timeline holds the invite and the last messages, within the 20-event
    /// limit): when the keys arrive the invite rings (category `ring`, the ring sound) and its add comes before every
    /// notification of the batch's messages; the ring lasts until its 30 s lifetime and a missed call follows. The keys
    /// arrive together, in one response (a `SyncGate` holds the owner's next request while nio releases them): a long
    /// poll woken by the first of the 51 to-device messages would otherwise bring the messages' keys in an earlier
    /// response than the invite's, at a moment no test controls.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func incomingCallRingsBeforeQueuedMessagesDespiteDelayedKey() async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            try PeerExtension.enable(in: scenario)
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("ringfirst", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let center = CenterRecords(file: scenario.center)
            let gate = try await SyncGate.close(scenario, account: account, through: agent) { try await bob.sendText("marker-s16", to: room) }
            let texts = (0..<50).map { BurstText.text("queued-s16", $0) }
            var withheld = try await KeyWithholding.send(texts, to: room, from: bob, withholdingFrom: account)
            withheld.append(try await PeerExtension.sendWithheld("m.call.invite", CallEvents.invite(callID: "s16", lifetime: 30_000), to: room, from: bob, withholdingFrom: account))
            let malformed: JSONValue = [
                "type": "m.room.message", "event_id": "$malformed-s16", "sender": .string(bob.account.userID.rawValue), "origin_server_ts": 1,
                "content": "not an object",
            ]
            try await scenario.proxy.addRule(SystemSync.continuation, .rewrite([.append(path: "rooms/join/\(room.rawValue)/timeline/events", values: [malformed])]))

            // Act
            try await gate.open()
            try await scenario.waitForPlaced(withheld.map(\.event), account: account, through: agent)
            try await Task.sleep(for: .seconds(5))
            let keys = try await SyncGate.close(scenario, account: account, through: agent) { try await bob.sendText("keys-marker-s16", to: room) }
            try await KeyWithholding.release(withheld, from: bob, to: account)
            try await keys.open()
            let ring = try await center.waitForAdd("the ring") { $0.kind == .ring }
            let batch = Array(texts.suffix(19))
            let posted = try await center.waitForEvents(batch)
            let batchIdentifiers = posted.values.flatMap { $0 }.identifiers
            let order = try center.adds().map(\.request.identifier)
            let firstMessage = order.firstIndex { batchIdentifiers.contains($0) }
            let missed = try await center.waitForAdd("the missed call", timeout: .seconds(90)) { $0.kind == .missedCall }

            // Assert
            #expect(ring.request.category == .ring)
            #expect(ring.request.sound == .ring)
            #expect(try #require(order.firstIndex(of: ring.request.identifier)) < (firstMessage ?? Int.max))
            #expect(try center.removals().contains(ring.request.identifier))
            #expect(missed.request.category == .missedCall)
        }
    }

    /// PN-S17. An invite and its hangup that arrive together after an outage never ring; an invite whose lifetime (60 s)
    /// ended before it arrives (an outage of over two minutes) gives only a missed call; a catch-up invite
    /// without `unsigned.age` (stripped by the proxy, in the first response of a fresh owner) never rings. Under the
    /// `skewed-age` profile a live invite with a 60 s lifetime, arriving after 15 s without other traffic (so its response's
    /// window, which bounds the clamped age, is longer than the 10 s plausibility bound of PN 1.9), rings about 50 s with
    /// ages shifted by +70 s and about 60 s with ages shifted by −300 s, never under 10 s nor over the 120 s cap.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)), arguments: EndedCall.allCases)
    func endedOrExpiredCallsNeverRing(call: EndedCall) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("ended", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)

            // Act
            let outcome = try await call.run(scenario: scenario, account: account, agent: agent, bob: bob, room: room, center: center)

            // Assert
            #expect(outcome.rings == call.expectedRings)
            #expect(call.expectedMissedCalls.map { $0 == outcome.missedCalls } ?? true)
            #expect(call.acceptsDuration(outcome.ringSeconds), "the ring lasted \(outcome.ringSeconds.map { "\($0) s" } ?? "not at all")")
        }
    }

    /// PN-S18, one scenario per way a ring ends: the second session answers (ring withdrawn, no missed call); the caller
    /// hangs up (missed call); the network drops while it rings (the ring ends at its lifetime, offline); at most one
    /// `/sync` long poll per 30 s poll period while ringing; an invite while the user's own call is active gives a silent
    /// `callWaiting` alert; a hangup within 1 s of a re-alert deadline withdraws the ring and nothing re-adds it; the user
    /// closing the ring banner stops the re-alerts (the row recorded dismissed) and a later hangup still gives a missed
    /// call.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)), arguments: RingEnd.allCases)
    func ringStopsWhenAnsweredElsewhereCancelledOrExpired(end: RingEnd) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("ringend", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let second = try await SecondSession.login(account.user, in: scenario)
            let ringing = RingingCall(scenario: scenario, account: account, agent: agent, bob: bob, room: room, second: second)

            // Act
            let outcome = try await end.run(ringing)

            // Assert
            #expect(outcome.ringWithdrawn)
            #expect(outcome.missedCalls == end.expectedMissedCalls)
            #expect(outcome.ringAddsAfterWithdrawal == 0)
            #expect(outcome.extraExpectation)
        }
    }

    /// PN-S19, under each response routing with only the agent running: Decline on the ring sends `m.call.reject` from
    /// the user's device (the owner's) and asks for no activation; Answer asks for the call's activation (navigation in
    /// process under `ui`, a relayed launch under `headless`).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)), arguments: ["ui", "headless"])
    func declineFromAgentNotificationRejectsWithoutAWindow(routing: String) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent, arguments: ["--response-routing", routing])
            let account = try await scenario.signedIn("decline", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await bob.send("m.call.invite", CallEvents.invite(callID: "s19-decline", lifetime: 60_000), to: room)
            let declined = try await center.waitForAdd("the first ring") { $0.kind == .ring }

            // Act
            let declineOutcome = try await agent.respond(to: declined, action: "decline")
            let reject = try await scenario.waitForCallEvent("m.call.reject", callID: "s19-decline", in: room, as: bob.account)
            let activationsAfterDecline = agent.channel.events(named: "activation").count + agent.channel.events(named: "launch").count
            try await bob.send("m.call.invite", CallEvents.invite(callID: "s19-answer", lifetime: 60_000), to: room)
            let answered = try await center.waitForAdd("the second ring") { $0.kind == .ring && $0.request.identifier != declined.request.identifier }
            try await agent.respond(to: answered, action: "answer")
            let activation = try await agent.channel.waitForEvent(named: routing == "ui" ? "activation" : "launch", timeout: .seconds(30))

            // Assert
            #expect(try reject.decode(String.self, at: "sender") == account.user.userID.rawValue)
            #expect(activationsAfterDecline == 0)
            #expect(declineOutcome.contains("submit"))
            #expect(activation.name == (routing == "ui" ? "activation" : "launch"))
        }
    }

    /// PN-S20: invites with `version` `"1"`, `1` (a number) and a v0 invite without `party_id` each ring once; a MatrixRTC
    /// notify event (`m.rtc.notification`, and the unstable `org.matrix.msc4075.rtc.notification`) never rings and gives
    /// at most an `unsupportedCall` notification.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func callVersionVariantsAndUnstableNotifyTypes() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("variants", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let variants: [(String, JSONValue, String?)] = [("s20-string", "1", "p1"), ("s20-number", 1, "p2"), ("s20-v0", 0, nil)]

            // Act
            for (callID, version, party) in variants {
                let ringsBefore = try center.adds(of: .ring).identifiers.count
                try await bob.send("m.call.invite", CallEvents.invite(callID: callID, lifetime: 60_000, version: version, partyID: party), to: room)
                try await eventually("\(callID) rings", timeout: .seconds(60), interval: .milliseconds(100)) {
                    try center.adds(of: .ring).identifiers.count > ringsBefore
                }
                try await bob.send("m.call.hangup", CallEvents.hangup(callID: callID, partyID: party ?? "bob-party"), to: room)
            }
            let rtc = [
                try await bob.send("m.rtc.notification", ["notification_type": "ring", "m.mentions": ["room": true]], to: room),
                try await bob.send("org.matrix.msc4075.rtc.notification", ["notification_type": "ring", "m.mentions": ["room": true]], to: room),
            ]
            try await scenario.waitForPlaced(rtc, account: account, through: agent)
            try await eventually("three missed calls follow the three rings", timeout: .seconds(60), interval: .milliseconds(200)) {
                try center.adds(of: .missedCall).identifiers.count == 3
            }
            let rings = try center.adds(of: .ring)
            let unsupported = try center.adds().filter { $0.request.category == .unsupportedCall }

            // Assert
            #expect(rings.identifiers.count == 3)
            #expect(Dictionary(grouping: rings.alerting, by: \.request.identifier).values.allSatisfy { $0.count == 1 })
            #expect(unsupported.identifiers.count <= 2)
        }
    }
}

/// A ring in progress for PN-S18.
struct RingingCall: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The account.
    let account: SystemAccount
    /// The owner.
    let agent: SystemHost
    /// The caller.
    let bob: NioPeer
    /// The DM.
    let room: RoomId
    /// The user's other device.
    let second: SecondSession

    /// The center.
    var center: CenterRecords {
        CenterRecords(file: scenario.center)
    }

    /// Sends an invite with `lifetime` and waits for its ring; returns the ring's add.
    func ring(_ callID: String, lifetime: Int) async throws -> CenterAdd {
        try await bob.send("m.call.invite", CallEvents.invite(callID: callID, lifetime: lifetime), to: room)
        return try await center.waitForAdd("the ring of \(callID)") { $0.kind == .ring && $0.text.isEmpty == false }
    }

    /// Waits until `ring` is removed.
    func waitWithdrawn(_ ring: CenterAdd, timeout: Duration = .seconds(90)) async throws {
        try await eventually("the ring is withdrawn", timeout: timeout, interval: .milliseconds(100)) {
            try !center.state().isDelivered(ring.request.identifier)
        }
    }

    /// The adds of `ring`'s identifier journaled after its first removal or dismissal.
    func addsAfterWithdrawal(of ring: CenterAdd) throws -> Int {
        var ended = false
        var adds = 0
        for entry in try center.journal() {
            switch entry {
            case .remove(let identifiers, _) where identifiers.contains(ring.request.identifier): ended = true
            case .dismiss(let identifier) where identifier == ring.request.identifier: ended = true
            case .add(let request, _, _) where ended && request.identifier == ring.request.identifier: adds += 1
            default: break
            }
        }
        return adds
    }

    /// The `presenter` events of the agent's add and first removal of `identifier`, in host-clock milliseconds.
    func ringSpan(of identifier: NotificationIdentifier) -> RingSpan? {
        let events = agent.channel.events(named: "presenter")
        guard
            let added = events.first(where: { (try? $0.data.decode(String.self, at: "identifier")) == identifier.rawValue }),
            let removed = events.first(where: { event in
                (try? event.data.decode([String].self, at: "identifiers"))?.contains(identifier.rawValue) == true
            }),
            let start = try? added.data.decode(Int64.self, at: "at"), let end = try? removed.data.decode(Int64.self, at: "at")
        else {
            return nil
        }
        return RingSpan(added: start, removed: end)
    }
}

/// When a ring was added and removed, in host-clock milliseconds.
struct RingSpan: Sendable, Equatable {
    /// The add.
    let added: Int64
    /// The removal.
    let removed: Int64

    /// The ring's length in whole seconds.
    var seconds: Int64 {
        (removed - added) / 1_000
    }
}

/// What a PN-S18 scenario observed.
struct RingEndOutcome: Sendable {
    /// The ring was removed.
    let ringWithdrawn: Bool
    /// Missed calls presented.
    let missedCalls: Int
    /// Adds of the ring after it was removed or dismissed.
    let ringAddsAfterWithdrawal: Int
    /// The scenario's own extra check.
    let extraExpectation: Bool
}

/// The ways a ring ends in PN-S18.
enum RingEnd: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The second session answers.
    case answeredElsewhere
    /// The caller hangs up.
    case callerHangsUp
    /// The network drops while it rings; the lifetime ends it.
    case networkDropped
    /// The long poll keeps its period while ringing.
    case pollPeriodWhileRinging
    /// The user's own call is active when an invite arrives.
    case busy
    /// The caller hangs up just before a re-alert deadline.
    case hangupAtRealert
    /// The user closes the ring banner.
    case bannerClosed

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The missed calls the scenario expects.
    var expectedMissedCalls: Int {
        switch self {
        case .answeredElsewhere: 0
        case .busy, .callerHangsUp, .networkDropped, .pollPeriodWhileRinging, .hangupAtRealert, .bannerClosed: 1
        }
    }

    /// Runs the scenario.
    func run(_ call: RingingCall) async throws -> RingEndOutcome {
        let center = call.center
        switch self {
        case .answeredElsewhere:
            let ring = try await call.ring("s18-answered", lifetime: 60_000)
            try await call.second.send("m.call.answer", CallEvents.answer(callID: "s18-answered", partyID: "second-party"), to: call.room)
            try await call.waitWithdrawn(ring)
            let marker = try await call.bob.sendText("marker-s18", to: call.room)
            try await call.scenario.waitForPlaced([marker], account: call.account, through: call.agent)
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count, ringAddsAfterWithdrawal: try call.addsAfterWithdrawal(of: ring),
                extraExpectation: true)
        case .callerHangsUp:
            let ring = try await call.ring("s18-hangup", lifetime: 60_000)
            try await call.bob.send("m.call.hangup", CallEvents.hangup(callID: "s18-hangup"), to: call.room)
            try await call.waitWithdrawn(ring)
            try await center.waitForAdd("the missed call") { $0.kind == .missedCall }
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count, ringAddsAfterWithdrawal: try call.addsAfterWithdrawal(of: ring),
                extraExpectation: true)
        case .networkDropped:
            let ring = try await call.ring("s18-dropped", lifetime: 30_000)
            let offline = try await call.scenario.proxy.addRule(.any, .blackHole)
            try await call.agent.command("wake")
            try await call.waitWithdrawn(ring, timeout: .seconds(60))
            try await center.waitForAdd("the missed call") { $0.kind == .missedCall }
            try await call.scenario.proxy.removeRule(offline)
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count, ringAddsAfterWithdrawal: try call.addsAfterWithdrawal(of: ring),
                extraExpectation: (call.ringSpan(of: ring.request.identifier)?.seconds ?? 0) >= 20)
        case .pollPeriodWhileRinging:
            let mark = try await call.scenario.logMark()
            let ring = try await call.ring("s18-poll", lifetime: 60_000)
            try await call.waitWithdrawn(ring, timeout: .seconds(90))
            try await center.waitForAdd("the missed call") { $0.kind == .missedCall }
            let syncs = try await call.scenario.syncLog(since: mark).count
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count, ringAddsAfterWithdrawal: try call.addsAfterWithdrawal(of: ring),
                extraExpectation: syncs <= 6)
        case .busy:
            let carol = try await call.scenario.peer("carol")
            let ownRoom = try await call.scenario.sharedRoom(call.account, with: carol, encryption: .plain)
            try await call.scenario.sendDirect("m.call.invite", CallEvents.invite(callID: "s18-own", lifetime: 120_000, partyID: "own-party"), to: ownRoom, as: call.account.user)
            try await carol.send("m.call.answer", CallEvents.answer(callID: "s18-own", partyID: "carol-party"), to: ownRoom)
            try await call.bob.send("m.call.invite", CallEvents.invite(callID: "s18-busy", lifetime: 30_000), to: call.room)
            let waiting = try await center.waitForAdd("the call-waiting alert") { $0.request.category == .callWaiting }
            try await call.waitWithdrawn(waiting, timeout: .seconds(60))
            let waitingAdds = try center.adds().filter { $0.request.identifier == waiting.request.identifier }.count
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count,
                ringAddsAfterWithdrawal: try call.addsAfterWithdrawal(of: waiting), extraExpectation: waiting.request.sound == .none && waitingAdds == 1)
        case .hangupAtRealert:
            let ring = try await call.ring("s18-realert", lifetime: 90_000)
            let start = ContinuousClock.now
            try await Task.sleep(until: start + .milliseconds(24_500))
            try await call.bob.send("m.call.hangup", CallEvents.hangup(callID: "s18-realert"), to: call.room)
            try await call.waitWithdrawn(ring)
            try await center.waitForAdd("the missed call") { $0.kind == .missedCall }
            try await Task.sleep(until: start + .seconds(55))
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count, ringAddsAfterWithdrawal: try call.addsAfterWithdrawal(of: ring),
                extraExpectation: true)
        case .bannerClosed:
            let ring = try await call.ring("s18-closed", lifetime: 90_000)
            try center.dismiss(ring.request.identifier)
            let start = ContinuousClock.now
            try await Task.sleep(until: start + .seconds(55))
            let dismissedAdds = try call.addsAfterWithdrawal(of: ring)
            try await call.bob.send("m.call.hangup", CallEvents.hangup(callID: "s18-closed"), to: call.room)
            try await center.waitForAdd("the missed call") { $0.kind == .missedCall }
            let state = try StoreRows(call.account, in: call.scenario).presentedStates()[ring.request.identifier.rawValue]
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count, ringAddsAfterWithdrawal: dismissedAdds,
                extraExpectation: state == .dismissed)
        }
    }
}

/// The calls of PN-S17 that must not ring as live calls.
enum EndedCall: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// Invite and hangup together after an outage.
    case hungUpWhileOffline
    /// Arrives after a night: its age and timestamp skewed by an hour (`Night`), so its 60 s lifetime ended long before.
    case expiredOnArrival
    /// A catch-up invite with no `unsigned.age`.
    case catchUpWithoutAge
    /// A live invite with ages shifted +70 s.
    case skewedSlow
    /// A live invite with ages shifted −300 s.
    case skewedFast

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The rings expected.
    var expectedRings: Int {
        switch self {
        case .hungUpWhileOffline, .expiredOnArrival, .catchUpWithoutAge: 0
        case .skewedSlow, .skewedFast: 1
        }
    }

    /// The missed calls expected, `nil` where PN-S17 states only that nothing rings (a settled or catch-up invite may
    /// still be shown as a missed call or a "Call from" notification, PN 1.9).
    var expectedMissedCalls: Int? {
        switch self {
        case .hungUpWhileOffline, .catchUpWithoutAge: nil
        case .expiredOnArrival, .skewedSlow, .skewedFast: 1
        }
    }

    /// Whether a ring of `seconds` (nil when nothing rang) is what the case expects: about 50 s for +70 s, about 60 s
    /// for −300 s, within 10 s to 120 s; nothing for the others.
    func acceptsDuration(_ seconds: Int64?) -> Bool {
        switch self {
        case .hungUpWhileOffline, .expiredOnArrival, .catchUpWithoutAge: seconds == nil
        case .skewedSlow: seconds.map { (42...58).contains($0) } ?? false
        case .skewedFast: seconds.map { (52...68).contains($0) } ?? false
        }
    }

    /// Runs the case; returns the rings, missed calls and the ring's length.
    func run(scenario: SystemScenario, account: SystemAccount, agent: SystemHost, bob: NioPeer, room: RoomId, center: CenterRecords)
        async throws -> EndedCallOutcome
    {
        switch self {
        case .hungUpWhileOffline:
            let offline = try await Offline.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s17", to: room) }
            try await bob.send("m.call.invite", CallEvents.invite(callID: "s17-offline", lifetime: 60_000), to: room)
            let hangup = try await bob.send("m.call.hangup", CallEvents.hangup(callID: "s17-offline"), to: room)
            try await offline.end(waking: [agent])
            try await scenario.waitForPlaced([hangup], account: account, through: agent)
        case .expiredOnArrival:
            let night = try await Night.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s17", to: room) }
            let invite = try await bob.send("m.call.invite", CallEvents.invite(callID: "s17-expired", lifetime: 60_000), to: room)
            try await night.end(waking: [agent])
            try await scenario.waitForPlaced([invite], account: account, through: agent)
            try await center.waitForAdd("the missed call") { $0.kind == .missedCall }
        case .catchUpWithoutAge:
            try await agent.kill()
            let invite = try await bob.send("m.call.invite", CallEvents.invite(callID: "s17-ageless", lifetime: 60_000), to: room)
            try await scenario.proxy.addRule(SystemSync.any, .rewrite([.delete(path: "rooms/join/*/timeline/events/*/unsigned/age")]))
            let next = try await scenario.launch(.agent)
            try await next.waitForOwning(account.key)
            try await scenario.waitForPlaced([invite], account: account, through: next)
        case .skewedSlow, .skewedFast:
            let shift: Duration = self == .skewedSlow ? .seconds(70) : .seconds(-300)
            try await scenario.proxy.setProfiles([.skewedAge(age: shift, timestamp: .zero - shift, date: nil)])
            try await Task.sleep(for: .seconds(15))
            try await bob.send("m.call.invite", CallEvents.invite(callID: "s17-\(rawValue)", lifetime: 60_000), to: room)
            let ring = try await center.waitForAdd("the ring") { $0.kind == .ring }
            try await eventually("the ring ends", timeout: .seconds(130), interval: .milliseconds(200)) {
                try !center.state().isDelivered(ring.request.identifier)
            }
            try await center.waitForAdd("the missed call") { $0.kind == .missedCall }
        }
        let rings = try center.adds(of: .ring)
        let span = rings.first.flatMap { ring -> Int64? in
            let events = agent.channel.events(named: "presenter")
            guard
                let added = events.first(where: { (try? $0.data.decode(String.self, at: "identifier")) == ring.request.identifier.rawValue }),
                let removed = events.first(where: { ($0.data[JSONKey("identifiers")].flatMap { try? $0.decode([String].self) })?.contains(ring.request.identifier.rawValue) == true }),
                let start = try? added.data.decode(Int64.self, at: "at"), let end = try? removed.data.decode(Int64.self, at: "at")
            else {
                return nil
            }
            return (end - start) / 1_000
        }
        return EndedCallOutcome(rings: rings.identifiers.count, missedCalls: try center.adds(of: .missedCall).identifiers.count, ringSeconds: span)
    }
}

/// What a PN-S17 case observed.
struct EndedCallOutcome: Sendable {
    /// Distinct rings.
    let rings: Int
    /// Distinct missed calls.
    let missedCalls: Int
    /// The ring's length in seconds, when one rang and ended.
    let ringSeconds: Int64?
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
