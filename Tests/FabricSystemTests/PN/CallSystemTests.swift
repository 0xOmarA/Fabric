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
