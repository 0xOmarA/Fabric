import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Call ringing at the presenter boundary (PN 1.9, 1.8.7; PN-S19, PN-S20; the V rows): nio sends the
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
