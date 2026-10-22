import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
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
    /// PN-S16, under the plain proxy and under the `skewed-age` profile (C106: ages shifted +70 s and −300 s): in an
    /// encrypted DM, 50 messages and then a call invite arrive in one batch with a malformed event, every room key held
    /// back (the batch's timeline holds the invite and the last messages, within the 20-event limit) and let through
    /// 2 s after the batch is placed, inside the 8 s decryption grace: the invite rings (category `ring`, the ring
    /// sound) and its add comes before every notification of the batch's messages; the ring lasts until its 60 s
    /// lifetime less its age bounded at 10 s, and a missed call follows. The batch is let through once the invite is
    /// 12 s old, so the invite's real age and its response's window (which clamps the age from above) are both over the
    /// 10 s plausibility bound: unskewed and +70 s the ring ends 50 s after the batch was let through, −300 s (an age
    /// clamped at zero) 60 s after it.
    ///
    /// The keys reach the server while the batch's answer is held at the proxy (`AnswerGate`), so they are not in it,
    /// and the next answer, which carries them all at once, is let through 2 s after the batch is placed: how late they
    /// come is the test's choice, not the time nio takes to send 51 to-device messages under load. A run whose keys
    /// cannot be shown to have arrived within the grace (the batch let through to the keys decrypted took 8 s or more,
    /// as on a machine too loaded to apply one response in 6 s) is cancelled with a warning, not judged: its order
    /// would be the after-grace order PN-S16a checks.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)), arguments: CallSkew.allCases)
    func incomingCallRingsBeforeQueuedMessagesDespiteDelayedKey(skew: CallSkew) async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let call = try await DelayedKeyCall.batchHeld(in: scenario, skew: skew, label: "s16")

            // Act
            let opened = try await call.letBatchThrough()
            let placed = ContinuousClock.now
            try await call.gate.waitForAnswer()
            try await Task.sleep(until: placed + DelayedKeyCall.keyHold)
            try await call.gate.open()
            let decrypted = try await call.waitForDecryption()
            if opened.duration(to: decrypted) >= DelayedKeyCall.decryptionGrace {
                let refusal: Comment = "PN-S16 not judged: the keys were decrypted \(opened.duration(to: decrypted)) after the batch was let through, not provably within the 8 s grace"
                Issue.record(refusal, severity: .warning)
                try Test.cancel(refusal)
            }
            let ring = try await call.center.waitForAdd("the ring") { $0.kind == .ring }
            let posted = try await call.center.waitForEvents(call.batchTexts)
            let batchIdentifiers = posted.values.flatMap { $0 }.identifiers
            let order = try call.center.adds().map(\.request.identifier)
            let firstMessage = order.firstIndex { batchIdentifiers.contains($0) }
            let ended = try await call.ringEnd(ring, from: opened)
            let missed = try await call.center.waitForAdd("the missed call", timeout: .seconds(90)) { $0.kind == .missedCall }

            // Assert
            #expect(ring.request.category == .ring)
            #expect(ring.request.sound == .ring)
            #expect(try #require(order.firstIndex(of: ring.request.identifier)) < (firstMessage ?? Int.max))
            #expect(try call.center.removals().contains(ring.request.identifier))
            #expect(skew.acceptsAgedInviteEnd(ended), "the ring ended \(ended) after the batch was let through")
            #expect(missed.request.category == .missedCall)
        }
    }

    /// PN-S16a, PN-S16's call whose keys come after the 8 s decryption grace (PN 1.9 "Encrypted DM"), under the same
    /// profiles: the grace presents the invite's DM placeholder first; the keys are let through only once that
    /// placeholder was added, so the order is the product's, not the machine's. The key then turns the invite into a
    /// ring that replaces its placeholder (the placeholder withdrawn, the ring added after it) and still ends its
    /// lifetime less its bounded age after the invite's receipt, not after the key's response: 50 s after the batch
    /// was let through unskewed and at +70 s, 60 s at −300 s; a missed call follows.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)), arguments: CallSkew.allCases)
    func lateKeyRingReplacesTheInvitePlaceholderAndEndsFromReceipt(skew: CallSkew) async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let call = try await DelayedKeyCall.batchHeld(in: scenario, skew: skew, label: "s16a")

            // Act
            let opened = try await call.letBatchThrough()
            try await call.gate.waitForAnswer()
            let invite = try call.inviteSubject()
            let placeholder = try await call.center.waitForAdd("the invite's placeholder", timeout: .seconds(60)) { $0.names(event: invite) }
            try await call.gate.open()
            let ring = try await call.center.waitForAdd("the ring") { $0.kind == .ring }
            let order = try call.center.adds().map(\.request.identifier)
            let ended = try await call.ringEnd(ring, from: opened)
            let missed = try await call.center.waitForAdd("the missed call", timeout: .seconds(90)) { $0.kind == .missedCall }

            // Assert
            #expect(placeholder.request.category == .placeholder)
            #expect(ring.names(invite: invite))
            #expect(try #require(order.firstIndex(of: placeholder.request.identifier)) < (try #require(order.firstIndex(of: ring.request.identifier))))
            #expect(try call.center.removals().contains(placeholder.request.identifier))
            #expect(ring.request.category == .ring)
            #expect(ring.request.sound == .ring)
            #expect(skew.acceptsAgedInviteEnd(ended), "the ring ended \(ended) after the batch was let through")
            #expect(missed.request.category == .missedCall)
        }
    }

    /// PN-S17. An invite and its hangup that arrive together after an outage never ring; an invite whose lifetime (60 s)
    /// ended before it arrives (an outage of over two minutes) gives only a missed call; a catch-up invite
    /// without `unsigned.age` (stripped by the proxy, in the first response of an owner started after the machine slept
    /// three minutes) never rings. Under the
    /// `skewed-age` profile a live invite with a 60 s lifetime, arriving in a response whose window (which bounds the
    /// clamped age) is over the 10 s plausibility bound of PN 1.9 (a `WindowJump` makes it so), rings about 50 s with
    /// ages shifted by +70 s and about 60 s with ages shifted by −300 s, never under 10 s nor over the 120 s cap. The
    /// proxy runs on a virtual clock, which the jump's `SyncGate` needs.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)), arguments: EndedCall.allCases)
    func endedOrExpiredCallsNeverRing(call: EndedCall) async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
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
    /// `/sync` long poll per 30 s poll period while ringing; an invite while the user's own call is active (its events
    /// still on their way to the owner, held at the proxy, when the invite is sent) gives a silent `callWaiting` alert; a hangup within 1 s of a re-alert deadline withdraws the ring and nothing re-adds it; the user
    /// closing the ring banner stops the re-alerts (the row recorded dismissed) and a later hangup still gives a missed
    /// call. Each scenario runs under the plain proxy and under the `skewed-age` profile (C106: ages shifted +70 s and
    /// −300 s, the invite's response window over the 10 s plausibility bound): the outcome and the missed calls are the
    /// same, a ring ended by an answer, a hangup or a closed banner lasts as long, and a ring that runs to its lifetime
    /// lasts the lifetime less its age bounded at 10 s (+70 s) or clamped at zero (−300 s).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)), arguments: RingEnd.allCases, CallSkew.allCases)
    func ringStopsWhenAnsweredElsewhereCancelledOrExpired(end: RingEnd, skew: CallSkew) async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("ringend", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let second = try await SecondSession.login(account.user, in: scenario)
            try await skew.apply(to: scenario)
            let ringing = RingingCall(scenario: scenario, account: account, agent: agent, bob: bob, room: room, second: second, skew: skew)

            // Act
            let outcome = try await end.run(ringing)

            // Assert
            #expect(outcome.ringWithdrawn)
            #expect(outcome.missedCalls == end.expectedMissedCalls)
            #expect(outcome.ringAddsAfterWithdrawal == 0)
            #expect(outcome.extraExpectation)
            #expect(end.acceptsRingSeconds(outcome.ringSeconds, under: skew), "the ring lasted \(outcome.ringSeconds.map { "\($0) s" } ?? "until no removal")")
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
    /// The proxy profile the scenario runs under.
    let skew: CallSkew

    /// The center.
    var center: CenterRecords {
        CenterRecords(file: scenario.center)
    }

    /// Sends an invite with `lifetime` and waits for its ring; returns the ring's add.
    func ring(_ callID: String, lifetime: Int) async throws -> CenterAdd {
        try await invite(callID, lifetime: lifetime)
        return try await center.waitForAdd("the ring of \(callID)") { $0.kind == .ring && $0.text.isEmpty == false }
    }

    /// Sends bob's invite with `lifetime`; returns the proxy log's length just before it was sent, so a scenario can
    /// count the `/sync` requests that came after it.
    ///
    /// Under a skew the invite is sent inside a `WindowJump`, so the window of the response that carries it is over
    /// the 10 s plausibility bound and a shifted age is cut to the bound (+70 s) or clamped at zero (−300 s), with
    /// earlier traffic (the user's own call in the busy case) placed before the jump.
    @discardableResult
    func invite(_ callID: String, lifetime: Int) async throws -> Int {
        guard skew.ageShift != nil else {
            let mark = try await scenario.logMark()
            try await bob.send("m.call.invite", CallEvents.invite(callID: callID, lifetime: lifetime), to: room)
            return mark
        }
        let jump = try await WindowJump.begin(scenario, account: account, through: agent) { try await bob.sendText("gate-\(callID)", to: room) }
        let mark = try await scenario.logMark()
        try await bob.send("m.call.invite", CallEvents.invite(callID: callID, lifetime: lifetime), to: room)
        try await jump.end()
        return mark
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

/// A `/sync` response still on its way to the owner when a scenario goes on (PN-S18's busy case: the user's own call,
/// sent just before bob's invite): the proxy holds the owner's next continuation's answer before its first byte, on
/// the virtual clock, until `deliver` or `RingingCall.invite`'s sync point lets it through. It makes the race of a
/// response landing after the skewed clock jump certain instead of a matter of load: an `invite` without its sync
/// point jumps while the response is held, the response then arrives after the jump and the invite comes in a
/// fresh poll whose short window, not the 10 s bound, cuts its age.
struct ResponseOnItsWay: Sendable {
    /// The ringing call the response belongs to.
    let call: RingingCall
    /// The gate holding the continuation the response answers.
    let gate: SyncGate

    /// Holds the owner's next continuation (at its request, then before its answer's first byte): a first gate
    /// leaves a long poll waiting at the server that arrived before the first-byte rule, so the rule (applied once)
    /// takes only the continuation the second gate holds, which comes after that long poll returns the marker.
    static func prepare(_ call: RingingCall) async throws -> ResponseOnItsWay {
        let scenario = call.scenario
        let before = try await SyncGate.close(scenario, account: call.account, through: call.agent) { try await call.bob.sendText("before-hold", to: call.room) }
        try await scenario.proxy.addRule(SystemSync.continuation, .delay(SyncGate.hold, at: .firstByte), times: 1)
        try await before.open()
        let gate = try await SyncGate.close(scenario, account: call.account, through: call.agent) { try await call.bob.sendText("hold", to: call.room) }
        return ResponseOnItsWay(call: call, gate: gate)
    }

    /// Forwards the held continuation, so the server answers it with what was sent since `prepare`, and waits until
    /// that answer is held before its first byte.
    func answerAndHold() async throws {
        try await gate.open()
        try await eventually("the answer is held before its first byte", timeout: .seconds(60), interval: .milliseconds(50)) {
            !(try await call.scenario.proxy.pending().waitingMilliseconds.isEmpty)
        }
    }

    /// Lets through whatever the proxy still holds; nothing when `RingingCall.invite`'s sync point already did.
    func deliver() async throws {
        try await call.scenario.proxy.advanceClock(by: SyncGate.hold)
    }
}

/// Makes the window of the `/sync` response that carries an invite longer than PN 1.9's 10 s plausibility bound,
/// deterministically (PN-S17 and PN-S18 under the `skewed-age` profile): the window runs from the receipt of the
/// response that gave the request its `since` to the response's own receipt and clamps the invite's age from above
/// (PN 1.3.4), so a shifted age is cut to the bound (+70 s) or clamped at zero (−300 s) only when that window is over
/// the bound. `begin` closes a `SyncGate` (a marker sent after every earlier message is placed and the owner's next
/// continuation is held, so the response that gave its `since` was received already) and then jumps the owner's clocks
/// by `CallSkew.windowJump`; the caller sends the invite and `end` opens the gate, so the invite comes in the held
/// request's response. No response can land between the jump and the invite: without the gate an idle long poll
/// returning just before the invite (or earlier traffic still on its way) would start a fresh window, cut the
/// invite's age to that short window instead of the bound, and the ring would last its whole lifetime. The scenario's
/// proxy must run on a virtual clock (`SyncGate`).
struct WindowJump: Sendable {
    /// The gate holding the continuation the invite's response answers.
    let gate: SyncGate

    /// Closes the gate with the marker `flush` sends, then jumps `host`'s clocks past the bound.
    static func begin(
        _ scenario: SystemScenario, account: SystemAccount, through host: SystemHost, flush: @Sendable () async throws -> EventId
    ) async throws -> WindowJump {
        let gate = try await SyncGate.close(scenario, account: account, through: host, flush: flush)
        try await host.command("advanceClock", ["milliseconds": .number(JSONNumber(HostDurations.milliseconds(CallSkew.windowJump)))])
        return WindowJump(gate: gate)
    }

    /// Lets the held continuation through, so its response carries what was sent since `begin`.
    func end() async throws {
        try await gate.open()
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
    /// How long the ring (the call-waiting alert when busy) lasted from the agent's add to its first removal, in whole
    /// seconds; `nil` when the agent never removed it.
    let ringSeconds: Int64?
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
    /// The user's own call is active when an invite arrives; the response carrying the own call is still on its way
    /// when the invite is sent (`ResponseOnItsWay`).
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

    /// Whether the ring lasted as the scenario expects under `skew` (`seconds` from the agent's add to its first
    /// removal, `nil` without a removal): an answer or a hangup right after the ring ends it within seconds, a hangup
    /// 24.5 s after it ends it then, whatever the skew; a ring the lifetime ends (the dropped network: 30 s; the poll
    /// period: 60 s; the call-waiting alert: 30 s) lasts its lifetime less its age as `skew` cuts it; a ring the user
    /// closed is never removed by the agent (its row is `dismissed`, so the hangup withdraws nothing).
    func acceptsRingSeconds(_ seconds: Int64?, under skew: CallSkew) -> Bool {
        switch self {
        case .answeredElsewhere, .callerHangsUp: seconds.map { (0...6).contains($0) } ?? false
        case .hangupAtRealert: seconds.map { (24...28).contains($0) } ?? false
        case .networkDropped, .busy: skew.acceptsLifetimeRing(seconds, lifetime: 30)
        case .pollPeriodWhileRinging: skew.acceptsLifetimeRing(seconds, lifetime: 60)
        case .bannerClosed: seconds == nil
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
                extraExpectation: true, ringSeconds: call.ringSpan(of: ring.request.identifier)?.seconds)
        case .callerHangsUp:
            let ring = try await call.ring("s18-hangup", lifetime: 60_000)
            try await call.bob.send("m.call.hangup", CallEvents.hangup(callID: "s18-hangup"), to: call.room)
            try await call.waitWithdrawn(ring)
            try await center.waitForAdd("the missed call") { $0.kind == .missedCall }
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count, ringAddsAfterWithdrawal: try call.addsAfterWithdrawal(of: ring),
                extraExpectation: true, ringSeconds: call.ringSpan(of: ring.request.identifier)?.seconds)
        case .networkDropped:
            let ring = try await call.ring("s18-dropped", lifetime: 30_000)
            let offline = try await call.scenario.proxy.addRule(.any, .blackHole)
            try await call.agent.command("wake")
            try await call.waitWithdrawn(ring, timeout: .seconds(60))
            try await center.waitForAdd("the missed call") { $0.kind == .missedCall }
            try await call.scenario.proxy.removeRule(offline)
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count, ringAddsAfterWithdrawal: try call.addsAfterWithdrawal(of: ring),
                extraExpectation: true, ringSeconds: call.ringSpan(of: ring.request.identifier)?.seconds)
        case .pollPeriodWhileRinging:
            let mark = try await call.invite("s18-poll", lifetime: 60_000)
            let ring = try await center.waitForAdd("the ring of s18-poll") { $0.kind == .ring && $0.text.isEmpty == false }
            try await call.waitWithdrawn(ring, timeout: .seconds(90))
            try await center.waitForAdd("the missed call") { $0.kind == .missedCall }
            let syncs = try await call.scenario.syncLog(since: mark)
            #expect(syncs.count <= 6, "\(syncs.count) /sync requests from the ring's start: \(syncs.map { "\($0.query["timeout"] ?? "-")/\($0.status.map(String.init) ?? "-")/\($0.bytesOut) B" })")
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count, ringAddsAfterWithdrawal: try call.addsAfterWithdrawal(of: ring),
                extraExpectation: syncs.count <= 6, ringSeconds: call.ringSpan(of: ring.request.identifier)?.seconds)
        case .busy:
            let carol = try await call.scenario.peer("carol")
            let ownRoom = try await call.scenario.sharedRoom(call.account, with: carol, encryption: .plain)
            let ownCall = try await ResponseOnItsWay.prepare(call)
            try await call.scenario.sendDirect("m.call.invite", CallEvents.invite(callID: "s18-own", lifetime: 120_000, partyID: "own-party"), to: ownRoom, as: call.account.user)
            try await carol.send("m.call.answer", CallEvents.answer(callID: "s18-own", partyID: "carol-party"), to: ownRoom)
            try await ownCall.answerAndHold()
            try await call.invite("s18-busy", lifetime: 30_000)
            try await ownCall.deliver()
            let waiting = try await center.waitForAdd("the call-waiting alert") { $0.request.category == .callWaiting }
            try await call.waitWithdrawn(waiting, timeout: .seconds(60))
            let waitingAdds = try center.adds().filter { $0.request.identifier == waiting.request.identifier }.count
            return RingEndOutcome(
                ringWithdrawn: true, missedCalls: try center.adds(of: .missedCall).count,
                ringAddsAfterWithdrawal: try call.addsAfterWithdrawal(of: waiting), extraExpectation: waiting.request.sound == .none && waitingAdds == 1,
                ringSeconds: call.ringSpan(of: waiting.request.identifier)?.seconds)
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
                extraExpectation: true, ringSeconds: call.ringSpan(of: ring.request.identifier)?.seconds)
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
                extraExpectation: state == .dismissed, ringSeconds: call.ringSpan(of: ring.request.identifier)?.seconds)
        }
    }
}

/// PN-S16's encrypted call as it stands before its batch is let through: 50 messages and an invite sent with every
/// room key withheld from Fabric, the owner's next continuation held by an `AnswerGate` whose held request carries the
/// malformed event, and the invite 12 s old.
struct DelayedKeyCall: Sendable {
    /// How long after the batch is placed PN-S16 lets the keys through: well inside the grace, with 6 s left for
    /// one response to be applied on a loaded machine.
    static let keyHold = Duration.seconds(2)
    /// PN 1.7.6's decryption grace (`LedgerDeadlines.decryptionGrace`, which the system tests cannot import).
    static let decryptionGrace = Duration.seconds(8)

    /// The scenario.
    let scenario: SystemScenario
    /// The account.
    let account: SystemAccount
    /// The owner.
    let agent: SystemHost
    /// The encrypted DM.
    let room: RoomId
    /// The caller.
    let bob: NioPeer
    /// The held messages, then the held invite.
    let withheld: [WithheldMessage]
    /// The texts of the messages the batch's timeline holds (the last 19; the invite is the 20th event).
    let batchTexts: [String]
    /// The gate.
    let gate: AnswerGate

    /// The center.
    var center: CenterRecords {
        CenterRecords(file: scenario.center)
    }

    /// Sets the call up in `scenario` under `skew`; `label` makes the scenario's texts unique. The flush marker goes
    /// to a plain room of its own, so the malformed event, appended to the DM's timeline, rides on the batch alone.
    static func batchHeld(in scenario: SystemScenario, skew: CallSkew, label: String) async throws -> DelayedKeyCall {
        try PeerExtension.enable(in: scenario)
        let agent = try await scenario.launch(.agent)
        let account = try await scenario.signedIn("ringfirst", through: agent)
        let bob = try await scenario.peer("bob")
        let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
        let markers = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
        try await skew.apply(to: scenario)
        let malformed: JSONValue = [
            "type": "m.room.message", "event_id": .string("$malformed-\(label)"), "sender": .string(bob.account.userID.rawValue),
            "origin_server_ts": 1, "content": "not an object",
        ]
        let gate = try await AnswerGate.close(
            scenario, account: account, through: agent, name: label,
            batch: [.rewrite([.append(path: "rooms/join/\(room.rawValue)/timeline/events", values: [malformed])])]
        ) { try await bob.sendText("marker-\(label)", to: markers) }
        let texts = (0..<50).map { BurstText.text("queued-\(label)", $0) }
        var withheld = try await KeyWithholding.send(texts, to: room, from: bob, withholdingFrom: account)
        withheld.append(
            try await PeerExtension.sendWithheld(
                "m.call.invite", CallEvents.invite(callID: label, lifetime: CallSkew.agedInviteLifetime), to: room, from: bob,
                withholdingFrom: account))
        let inviteSent = ContinuousClock.now
        try await Task.sleep(until: inviteSent + CallSkew.agedInviteAge)
        return DelayedKeyCall(
            scenario: scenario, account: account, agent: agent, room: room, bob: bob, withheld: withheld, batchTexts: Array(texts.suffix(19)), gate: gate)
    }

    /// Forwards the held request, sends every withheld key to the server while the batch's answer waits at the
    /// proxy, lets the batch through and waits until the events its timeline carries (the invite and the last 19
    /// messages) are placed; returns the instant just before the batch was let through.
    func letBatchThrough() async throws -> ContinuousClock.Instant {
        try await gate.forward()
        try await KeyWithholding.release(withheld, from: bob, to: account)
        let opened = try await gate.release()
        try await scenario.waitForPlaced(withheld.suffix(batchTexts.count + 1).map(\.event), account: account, through: agent)
        return opened
    }

    /// Returns the first instant at which the owner holds the clear text of every held message the batch carries.
    func waitForDecryption() async throws -> ContinuousClock.Instant {
        let events = Array(withheld.dropLast().suffix(batchTexts.count).map(\.event))
        try await eventually("the batch's messages are decrypted", timeout: .seconds(60), interval: .milliseconds(50)) {
            let states = try await agent.eventStates(events, account: account.key)
            return states.count == events.count && states.allSatisfy { $0.body != nil }
        }
        return ContinuousClock.now
    }

    /// The room and event integers of the invite in the owner's store, which its notifications' identifiers name.
    func inviteSubject() throws -> StoredSubject {
        let store = StoreRows(account, in: scenario)
        guard let invite = withheld.last else {
            throw HarnessFailure.timedOut(what: "the invite, which was never sent")
        }
        return StoredSubject(
            room: try store.roomNid(room), event: try store.integer("SELECT event_nid FROM event_ref WHERE event_id = '\(invite.event.rawValue)'"))
    }

    /// Waits until `ring` is no longer delivered; returns how long after `opened` that was seen.
    func ringEnd(_ ring: CenterAdd, from opened: ContinuousClock.Instant) async throws -> Duration {
        try await eventually("the ring ends", timeout: .seconds(120), interval: .milliseconds(100)) {
            try !center.state().isDelivered(ring.request.identifier)
        }
        return opened.duration(to: ContinuousClock.now)
    }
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

/// The proxy profiles PN-S16 to PN-S18 run under (C106; ARCHITECTURE 4.2): the plain proxy and the `skewed-age` profile,
/// which shifts every event's `unsigned.age` and, the other way, its `origin_server_ts`, as a federated sender's clock
/// shifts them on tuwunel (BB F21). PN 1.9 cuts a live invite's ring by its age clamped at zero, clamped from above by
/// its response's window, and bounded at 10 s, so no remote clock shortens a ring by more than 10 s or lengthens it.
enum CallSkew: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The plain proxy: ages as tuwunel reports them.
    case unskewed
    /// Ages +70 s, timestamps −70 s: a sender whose clock runs slow.
    case slow
    /// Ages −300 s, timestamps +300 s: a sender whose clock runs fast.
    case fast

    /// The lifetime of PN-S16's invite, in milliseconds: long enough that its ring outlasts the 10 s age bound, the
    /// 5 s the keys are held and the batch's own delays.
    static let agedInviteLifetime = 60_000
    /// How old PN-S16's invite is, in real time, when its batch is let through: over the 10 s bound, so its real age
    /// alone is cut to the bound.
    static let agedInviteAge = Duration.seconds(12)
    /// How far a `WindowJump` (PN-S17, PN-S18) jumps the owner's clocks before a skewed invite, so the window of the
    /// response carrying it is over the 10 s bound.
    static let windowJump = Duration.seconds(15)

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The shift of every age, `nil` under the plain proxy.
    var ageShift: Duration? {
        switch self {
        case .unskewed: nil
        case .slow: .seconds(70)
        case .fast: .seconds(-300)
        }
    }

    /// Sets the profile at the proxy; the plain proxy needs nothing.
    func apply(to scenario: SystemScenario) async throws {
        guard let shift = ageShift else {
            return
        }
        try await scenario.proxy.setProfiles([.skewedAge(age: shift, timestamp: .zero - shift, date: nil)])
    }

    /// Whether a fresh invite's ring of `seconds` (nil when nothing removed it) lasted `lifetime` less its age as the
    /// skew makes it: a real age under a second unskewed, the 10 s bound at +70 s (the window is over it), zero at
    /// −300 s (an age clamped at zero). The ring is added a moment after the invite's receipt, which shortens it, and
    /// removed a moment after its deadline, which lengthens it. Under the sweep's `spec-minimum` profile the server
    /// sends no `unsigned.age`, so no skew has an age to shift and every live invite rings its lifetime from its receipt
    /// (PN 1.9 "Unknown age", at most 60 s): the +70 s case then lasts as long as the others.
    func acceptsLifetimeRing(_ seconds: Int64?, lifetime: Int64) -> Bool {
        guard let seconds else {
            return false
        }
        switch (self, Self.agesSent) {
        case (.unskewed, _), (.slow, false): return (lifetime - 4...lifetime + 1).contains(seconds)
        case (.slow, true): return (lifetime - 13...lifetime - 9).contains(seconds)
        case (.fast, _): return (lifetime - 3...lifetime + 1).contains(seconds)
        }
    }

    /// Whether Fabric receives the events' `unsigned.age`: the sweep's `spec-minimum` profile leaves it out (bookkeeping a
    /// server may omit), so a skew applied after it has nothing to shift.
    static var agesSent: Bool {
        HarnessEnvironment.current.profileSweep.age != .omitted
    }

    /// Whether PN-S16's ring ended `elapsed` after its batch was let through: its deadline is the batch's receipt plus
    /// the 60 s lifetime less the invite's age, which is 12 s real (cut to the 10 s bound) unskewed, 82 s (cut to the
    /// bound) at +70 s and negative (clamped at zero) at −300 s; the receipt and the removal each come a moment later.
    /// Under the sweep's `spec-minimum` profile the server sends no `unsigned.age` (bookkeeping a server may omit) and a
    /// skew has none to shift, so the invite's age is unknown and it rings its whole lifetime (PN 1.9 "Unknown age").
    func acceptsAgedInviteEnd(_ elapsed: Duration) -> Bool {
        let cut: Duration =
            switch self {
            case .unskewed, .slow: Self.agesSent ? .seconds(10) : .zero
            case .fast: .zero
            }
        let deadline = Duration.milliseconds(Self.agedInviteLifetime) - cut
        return elapsed >= deadline - .seconds(1) && elapsed <= deadline + .seconds(5)
    }
}

/// The calls of PN-S17 that must not ring as live calls.
enum EndedCall: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// Invite and hangup together after an outage.
    case hungUpWhileOffline
    /// Arrives after a night: its age and timestamp skewed by an hour (`Night`), so its 60 s lifetime ended long before.
    case expiredOnArrival
    /// A catch-up invite with no `unsigned.age`: the machine slept three minutes before the next owner started, so that
    /// owner's first window, from the receipt the killed agent stored, is over 120 s (BB CR-W13-4).
    case catchUpWithoutAge
    /// A live invite with ages shifted +70 s.
    case skewedSlow
    /// A live invite with ages shifted −300 s.
    case skewedFast

    /// How long the machine slept before `catchUpWithoutAge`'s next owner started: past the 120 s live bound.
    static let sleptBeforeRelaunch = Duration.seconds(180)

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
    /// for −300 s, within 10 s to 120 s; nothing for the others. Under the sweep's `spec-minimum` profile no age reaches
    /// Fabric (`CallSkew.agesSent`), so the +70 s invite has an unknown age and rings its 60 s lifetime (PN 1.9
    /// "Unknown age"), as the −300 s one does.
    func acceptsDuration(_ seconds: Int64?) -> Bool {
        switch (self, CallSkew.agesSent) {
        case (.hungUpWhileOffline, _), (.expiredOnArrival, _), (.catchUpWithoutAge, _): seconds == nil
        case (.skewedSlow, true): seconds.map { (42...58).contains($0) } ?? false
        case (.skewedSlow, false), (.skewedFast, _): seconds.map { (52...68).contains($0) } ?? false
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
            let next = try await scenario.launch(.agent, arguments: ["--machine-slept", String(HostDurations.milliseconds(Self.sleptBeforeRelaunch))])
            try await next.waitForOwning(account.key)
            try await scenario.waitForPlaced([invite], account: account, through: next)
        case .skewedSlow, .skewedFast:
            let skew: CallSkew = self == .skewedSlow ? .slow : .fast
            try await skew.apply(to: scenario)
            let jump = try await WindowJump.begin(scenario, account: account, through: agent) { try await bob.sendText("gate-s17", to: room) }
            try await bob.send("m.call.invite", CallEvents.invite(callID: "s17-\(rawValue)", lifetime: 60_000), to: room)
            try await jump.end()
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
